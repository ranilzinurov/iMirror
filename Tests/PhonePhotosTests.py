"""Run with ~/.local/share/uv/tools/imount/bin/python -IB Tests/PhonePhotosTests.py."""
import asyncio
import json
import os
import sys
import tempfile
import unittest
import uuid
from unittest.mock import patch
from pathlib import Path
from types import SimpleNamespace

from pymobiledevice3.exceptions import AfcFileNotFoundError

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
from PhonePhotos import DragFiles, CHUNK, index


class Device:
    data = b"a" * CHUNK + b"last frame"
    opens = 0
    truncated = False

    async def os_stat(self, path):
        return SimpleNamespace(st_size=len(self.data))

    async def stat(self, path):
        return {"st_size": len(self.data), "st_ifmt": "S_IFREG"}

    async def fopen(self, path, mode):
        self.opens += 1
        return 0

    async def fread(self, handle, size):
        await asyncio.sleep(0)
        if size == CHUNK:
            return self.data[:size]
        return b"" if self.truncated else self.data[CHUNK:]

    async def fclose(self, handle):
        pass


class DragTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        grants = self.root / "grants"
        grants.mkdir()
        self.key = str(uuid.uuid4())
        self.grant = grants / self.key
        self.grant.write_text(json.dumps(["100APPLE", "test.MOV"]))
        self.path = "/" + self.key + "/test.MOV"
        self.files = DragFiles(Device(), grants)

    async def test_only_granted_file_is_readable(self):
        self.assertEqual(await self.files.listdir("/"), [])
        self.assertEqual(await self.files.listdir(self.key), ["test.MOV"])
        with self.assertRaises(PermissionError):
            await self.files.fopen(self.path, "w")
        for path in [self.path + ".jpg", "/DCIM/100APPLE/test.MOV", self.path + "/.."]:
            with self.assertRaises(AfcFileNotFoundError):
                self.files.resolve(path)
        self.grant.write_text(json.dumps(["..", "test.MOV"]))
        with self.assertRaises(AfcFileNotFoundError):
            self.files.resolve(self.path)

    async def test_concurrent_reads_and_seek_share_download(self):
        a, b = await asyncio.gather(*(self.files.fopen(self.path, "r") for _ in range(2)))
        await self.files.fseek(b, CHUNK, os.SEEK_SET)
        head, tail = await asyncio.gather(self.files.fread(a, 3), self.files.fread(b, 100))
        self.assertEqual((head, tail), (b"aaa", b"last frame"))
        self.assertEqual(await self.files.fread(b, 1), b"")
        self.assertEqual(self.files.afc.opens, 1)
        self.assertEqual((self.root / self.key).read_bytes(), Device.data)

    async def test_interruption_does_not_publish_partial_file(self):
        self.files.afc.truncated = True
        handle = await self.files.fopen(self.path, "r")
        await handle[0].task
        self.assertFalse((self.root / self.key).exists())
        self.assertFalse(handle[0].partial.exists())
        self.assertTrue((self.root / (self.key + ".error")).exists())
        with self.assertRaises(OSError):
            await self.files.fread(handle, 10)


    async def test_idle_cleanup_preserves_reader_and_allows_reopen(self):
        handle = await self.files.fopen(self.path, "r")
        original = handle[0]
        await original.task
        original.last_use -= 3600
        self.files.expire()
        self.assertTrue(original.target.exists())
        await self.files.fclose(handle)
        self.files.expire()
        self.assertTrue(original.target.exists())
        original.last_use -= 3600
        self.files.expire()
        self.assertFalse(original.target.exists())
        self.assertTrue(original.target.with_suffix(".expired").exists())
        again = await self.files.fopen(self.path, "r")
        await again[0].task
        self.assertEqual(await self.files.fread(again, 3), b"aaa")
        self.assertEqual(self.files.afc.opens, 2)
        await self.files.fclose(again)

    async def test_only_idle_staging_copies_expire(self):
        copy = self.root / "copies" / str(uuid.uuid4()).upper() / "video.MOV"
        copy.parent.mkdir(parents=True)
        copy.write_bytes(b"test")
        saved = self.root / "video.MOV"
        saved.write_bytes(copy.read_bytes())
        self.files.expire()
        self.assertTrue(copy.exists())
        with patch("PhonePhotos.time.time", return_value=copy.stat().st_ctime + 3600):
            self.files.expire()
        self.assertFalse(copy.exists())
        self.assertEqual(saved.read_bytes(), b"test")


class IndexTests(unittest.IsolatedAsyncioTestCase):
    async def test_incremental_index(self):
        class Library:
            names = ["a.png", "b.mov"]
            reads = 0
            changed = False

            async def listdir(self, path):
                return ["100APPLE"] if path == "/DCIM" else self.names

            async def stat(self, path):
                return dict(st_size=4, st_mtime=int(self.changed and "/a.png/" in path), st_birthtime=1)

            async def get_file_contents(self, path):
                self.reads += 1
                return bytes([255,216,255,217])

        with tempfile.TemporaryDirectory() as tmp:
            device = Library()
            root = Path(tmp)
            async def scan(name, cache="device1"):
                folder = root / name
                folder.mkdir()
                self.assertEqual(await index(device, folder, root / cache), 0)
                return json.loads((folder / ".keys").read_text())

            before = await scan("first")
            self.assertEqual(before, await scan("second"))
            self.assertEqual(device.reads, 2)
            await scan("other", "device2")
            self.assertEqual(device.reads, 4)
            device.changed = True
            after = await scan("edit")
            self.assertNotEqual(before["100APPLE/a.png"], after["100APPLE/a.png"])
            self.assertEqual(device.reads, 5)
            device.names = ["a.png", "new.png"]
            await scan("remove")
            self.assertEqual(device.reads, 6)
            self.assertFalse((root / "device1" / (before["100APPLE/b.mov"] + ".jpg")).exists())
            self.assertTrue((root / "first/100APPLE/b.mov").exists())


if __name__ == "__main__":
    unittest.main()
