"""Read thumbnails or stream one original from the same trusted USB device."""
import asyncio
import hashlib
import os
import json
import shutil
import re
import sys
import time
from pathlib import Path

from pymobiledevice3.usbmux import list_devices
from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.afc import AfcService

MEDIA = re.compile(r"[^/]+\.(jpg|jpeg|png|heic|heif|webp|gif|dng|tiff?|avif|mov|mp4|m4v)", re.I)
FOLDER = re.compile(r"[A-Za-z0-9_-]+")
CHUNK = 1024 * 1024
IDLE_SECONDS = 30 * 60


def valid(folder, name):
    return FOLDER.fullmatch(folder) and MEDIA.fullmatch(name) and not name.startswith(".")


async def stream(afc, remote, dest, progress=None):
    info = await afc.stat(remote)
    remaining = info["st_size"]
    if info["st_ifmt"] != "S_IFREG" or remaining <= 0:
        raise ValueError("No local original")
    handle = await afc.fopen(remote, "r")
    try:
        with dest.open("xb") as output:
            while remaining:
                data = await afc.fread(handle, min(remaining, CHUNK))
                if not data or len(data) > remaining:
                    raise IOError("Interrupted transfer")
                output.write(data)
                remaining -= len(data)
                if progress:
                    output.flush()
                    async with progress.changed:
                        progress.available += len(data)
                        progress.changed.notify_all()
    finally:
        await afc.fclose(handle)


async def index(afc, dest, cache=None):
    # A private versioned directory per paired device. Only previews persist.
    keys = {}
    if cache is not None:
        try:
            cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        except OSError:
            cache = None

    async def preview(folder, name):
        path = f"/PhotoData/Thumbnails/V2/DCIM/{folder}/{name}/5005.JPG"
        try:
            target = dest / folder / name
            key = None
            if cache is not None:
                info = await afc.stat(path)
                stamp = [folder, name, info["st_size"], str(info["st_mtime"]), str(info["st_birthtime"])]
                key = hashlib.sha256(json.dumps(stamp).encode()).hexdigest()
                saved = cache / (key + ".jpg")
                try:
                    if saved.stat().st_size == info["st_size"]:
                        os.link(saved, target)
                        keys[folder + "/" + name] = key
                        return True
                except OSError:
                    pass
            data = await afc.get_file_contents(path)
            if not data.startswith(b"\xff\xd8") or (key and len(data) != info["st_size"]):
                return False
            temp = target.with_name("." + name)
            temp.write_bytes(data)
            temp.rename(target)
            if key:
                keys[folder + "/" + name] = key
                try:
                    # Publish atomically. Session links survive pruning and refresh.
                    staging = cache / (key + "." + str(os.getpid()) + ".tmp")
                    os.link(target, staging)
                    staging.replace(saved)
                except OSError:
                    pass
            return True
        except Exception:
            return False

    count = 0
    for folder in sorted(await afc.listdir("/DCIM"), reverse=True):
        if not FOLDER.fullmatch(folder):
            continue
        names = sorted((n for n in await afc.listdir("/DCIM/" + folder) if valid(folder, n)), reverse=True)
        if not names:
            continue
        (dest / folder).mkdir(exist_ok=True)
        for start in range(0, len(names), 8):
            result = await asyncio.gather(*(preview(folder, n) for n in names[start:start+8]))
            count += sum(result)
    if cache is not None:
        (dest / ".keys").write_text(json.dumps(keys))
        keep = set(keys.values())
        for old in cache.glob("*.jpg"):
            if old.stem not in keep:
                try:
                    old.unlink()
                except OSError:
                    pass
    return 0 if count else 3



class Original:
    """One sequential USB download shared by concurrent readers and seeks."""

    def __init__(self, afc, remote, target):
        self.target = target
        self.partial = target.with_suffix(".part")
        self.changed = asyncio.Condition()
        self.available = 0
        self.done = False
        self.readers = 0
        self.last_use = time.monotonic()
        self.task = asyncio.create_task(self.download(afc, remote))

    async def download(self, afc, remote):
        try:
            await stream(afc, remote, self.partial, self)
            self.partial.rename(self.target)
        except Exception:
            self.partial.unlink(missing_ok=True)
            self.target.with_suffix(".error").touch()
        finally:
            async with self.changed:
                self.last_use = time.monotonic()
                self.done = True
                self.changed.notify_all()

    async def read(self, offset, size):
        async with self.changed:
            await self.changed.wait_for(lambda: self.done or self.available >= offset + size)
            with (self.target if self.done else self.partial).open("rb") as src:
                src.seek(offset)
                return src.read(size)


class DragFiles:
    """An empty directory with unlisted, per-drag capability paths."""

    def __init__(self, afc, grants):
        self.afc = afc
        self.grants = grants
        self.originals = {}
        self.stats = {}

    def resolve(self, path):
        from pymobiledevice3.exceptions import AfcFileNotFoundError
        parts = path.strip("/").split("/")
        if parts == [""]:
            return None, None
        if len(parts) <= 2 and re.fullmatch(r"[0-9a-fA-F-]{36}", parts[0]):
            try:
                folder, name = json.loads((self.grants / parts[0]).read_text())
                if valid(folder, name):
                    if len(parts) == 1:
                        return None, name
                    if parts[1] == name:
                        return f"/DCIM/{folder}/{name}", None
            except (OSError, ValueError, TypeError):
                pass
        raise AfcFileNotFoundError("Not shared", 8, path)

    async def os_stat(self, path):
        remote, _ = self.resolve(path)
        if not remote:
            return self.grants.stat()
        if remote not in self.stats:
            info = await self.afc.os_stat(remote)
            self.stats[remote] = info
        return self.stats[remote]

    async def listdir(self, path):
        _, name = self.resolve(path)
        return [name] if name else []

    async def fopen(self, path, mode):
        remote, _ = self.resolve(path)
        if not remote or mode != "r":
            raise PermissionError
        original = await self.prepare(path)
        original.readers += 1
        return [original, 0]

    async def prepare(self, path):
        remote, _ = self.resolve(path)
        if not remote:
            raise PermissionError
        if remote in self.originals and self.originals[remote].done and not self.originals[remote].target.exists():
            del self.originals[remote]
        if remote not in self.originals:
            info = await self.os_stat(path)
            key = path.strip("/").split("/")[0]
            target = self.grants.parent / key
            target.with_suffix(".expired").unlink(missing_ok=True)
            target.with_suffix(".size").write_text(str(info.st_size))
            if remote not in self.originals:
                self.originals[remote] = Original(self.afc, remote, target)
        return self.originals[remote]

    async def fread(self, handle, size):
        data = await handle[0].read(handle[1], min(size, 256 * 1024))
        handle[1] += len(data)
        return data

    async def fseek(self, handle, offset, whence):
        if whence != os.SEEK_SET or offset < 0:
            raise ValueError
        handle[1] = offset

    async def fclose(self, handle):
        if handle[0] is not None:
            handle[0].readers -= 1
            handle[0].last_use = time.monotonic()
            handle[0] = None

    def expire(self):
        # Keep grants so a late WebDAV open can request the original again.
        for remote, original in list(self.originals.items()):
            if not original.done or original.readers or time.monotonic() - original.last_use < IDLE_SECONDS:
                continue
            try:
                original.target.with_suffix(".expired").touch()
                original.target.unlink(missing_ok=True)
            except OSError:
                continue
            del self.originals[remote]
            self.stats.pop(remote, None)

        # These private APFS copies are independent of Finder destinations.
        copies = self.grants.parent / "copies"
        if not copies.is_dir() or copies.is_symlink():
            return
        cutoff = time.time() - IDLE_SECONDS
        for folder in copies.iterdir():
            try:
                if folder.is_symlink() or not re.fullmatch(r"[A-F0-9-]{36}", folder.name):
                    continue
                if folder.stat().st_mtime >= cutoff:
                    continue
                for item in folder.iterdir():
                    if item.is_symlink() or not MEDIA.fullmatch(item.name):
                        continue
                    info = item.stat()
                    if max(info.st_mtime, info.st_atime, info.st_ctime) < cutoff:
                        item.unlink()
                folder.rmdir()
            except OSError:
                continue


async def bridge(afc, dest):
    from imount.backends.webdav import serve_afc, unmount_webdav
    from imount.util import run_command, is_mounted
    volume = dest / "Media"
    volume.mkdir()
    grants = dest / "grants"
    grants.mkdir()
    ready = dest / "ready"
    parent = os.getppid()
    files = DragFiles(afc, grants)
    server = await serve_afc(files, host="127.0.0.1", readonly=True)
    try:
        code, _ = await run_command(["/sbin/mount_webdav", "-S", "-o", "rdonly,nobrowse",
                                     "-v", "iMirror", server.url, str(volume)])
        if code:
            raise RuntimeError("Mount failed")
        for _ in range(50):
            if await is_mounted(volume):
                break
            await asyncio.sleep(.1)
        else:
            raise RuntimeError("Mount timeout")
        ready.touch()
        seen = set()
        next_cleanup = time.monotonic() + 60
        while os.getppid() == parent and not (dest / "stop").exists():
            if time.monotonic() >= next_cleanup:
                files.expire()
                next_cleanup = time.monotonic() + 60
            for grant in grants.iterdir():
                if grant.name in seen or grant.name.startswith("."):
                    continue
                try:
                    _, name = files.resolve(grant.name)
                    await files.prepare(grant.name + "/" + name)
                    seen.add(grant.name)
                except Exception:
                    seen.add(grant.name)
                    (dest / (grant.name + ".error")).touch()
            await asyncio.sleep(.025)
    finally:
        ready.unlink(missing_ok=True)
        if await unmount_webdav(volume):
            await server.stop()
            shutil.rmtree(dest)
        else:
            await server.stop()


async def run(dest, mode):
    phones = [d for d in await list_devices() if d.connection_type == "USB"]
    if len(phones) != 1:
        return 2
    token = hashlib.sha256(phones[0].serial.encode()).hexdigest()
    if mode == "bridge":
        if token != sys.argv[3]:
            return 4
    elif mode != "index":
        folder, name, expected = sys.argv[3:]
        if expected != token or not valid(folder, name):
            return 4
    async with await create_using_usbmux(serial=phones[0].serial, connection_type="USB", autopair=False) as phone:
        async with AfcService(phone) as afc:
            if mode == "bridge":
                return await bridge(afc, dest)
            if mode == "index":
                (dest / ".device").write_text(token)
                return await index(afc, dest, Path(sys.argv[3]) / token if len(sys.argv) > 3 else None)
            await stream(afc, f"/DCIM/{folder}/{name}", dest)
            return 0


if __name__ == "__main__":
    os.umask(0o077)
    sys.exit(asyncio.run(run(Path(sys.argv[1]), sys.argv[2])))
