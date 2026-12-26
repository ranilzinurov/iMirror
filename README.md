<div align="center">

<img src=".github/assets/hero.svg" alt="iMirror: mirror and control a real iPhone or Android phone from macOS while the phone stays live" width="100%">

# iMirror

![License](https://img.shields.io/badge/License-MIT-yellow.svg)
![Swift](https://img.shields.io/badge/Swift-F05138?logo=swift&logoColor=white)
![Python](https://img.shields.io/badge/Python-3776AB?logo=python&logoColor=white)
[![Release](https://img.shields.io/github/v/release/kwamerex101/phone_screen_mirror?label=download)](https://github.com/kwamerex101/phone_screen_mirror/releases/latest)

**Mirror a USB-connected iPhone or Android phone to a macOS window and control it from the Mac, while the phone stays physically usable.**

</div>

Unlike Apple's "iPhone Mirroring", the phone is never locked. iMirror is two
tools in one:

1. **A desktop mirror + remote control** — watch and drive the phone from a Mac
   window.
2. **An agent-driven test rig for real devices** — the bundled
   [MCP server](mcp-server/) lets an AI agent (e.g. Claude) run test flows on the
   physical phone — tap, scroll, type, assert by visible text — and emit a
   self-contained HTML report with screenshots, pass/fail sections, and a
   timelapse. Neither Appium nor Maestro packages real-device evidence reports
   this way; in practice this is the most distinctive part of the project.

Features:

- **Fast USB video.** The native capture preview reached about 55 FPS on one
  tested phone, with an isolated probe reaching 59.4 FPS. These are observed
  capture rates, not a guarantee for every device or workload. See the
  [measurement summary](docs/performance/usb-capture-2026-11-06.json).
  The preview follows screen-size and orientation changes and copies PNG screenshots to the clipboard.
- **Recording on the iPhone during mirroring.** In Direct USB, leave
  **Видео через CoreDevice (эксперимент)** unchecked. AVFoundation supplies
  the screen while CoreDevice still handles input. On the tested iPhone,
  iOS reported an active, unmuted T3 Code recording session in this mode.
  USB capture may redirect playback to the Mac. Switching sources restarts
  video and disarms Control. Start a new recording after switching.
  The selection persists across launches.
  **Controls → Пауза для голосового сообщения** (⇧⌘M) stops both capture
  and control if needed. Press ⇧⌘M again to reconnect, then enable Control
  if needed. The pause lasts until resumed or the app exits.
- **Experimental CoreDevice video.** Checking the box requests only the
  screen over the wired developer tunnel. Even without an audio stream,
  iOS can silence microphone input during remote display (observed with
  `OnenessIsActive` and `IsRecordingMutedForRemoteDevice` in the iPhone log).
  The phone picker skips AVFoundation capture discovery in this mode
  and uses go-ios and incoming frames to detect the phone.
  This mode uses the pinned ipb-video helper and private Apple frameworks.
  macOS may ask to allow incoming packets for ipb-video.
  The ipb-surface1 bridge sends a Mach right for each decoded IOSurface.
  iMirror verifies the helper PID and wraps that same surface in a pixel buffer
  for Metal. The preview skips JPEG encoding and decoding. The channel holds
  at most one pending surface and the pixel buffer pins it until GPU completion.
  CoreDevice can stop sending frames on a static screen. iMirror waits
  up to 90 seconds while idle, or five seconds after the first unanswered
  input from the Mac. Connection probes do not count as input. During a
  timeout retry the last image stays visible with a recovery message.
  Control switches off and screenshots wait for a fresh frame. Enable
  Control again after recovery. Each new stream gets 20 seconds to deliver
  its first frame. A disconnect clears the image.
  CoreDevice sends pixels in panel coordinates on the tested iPhone 11.
  The wired probe checks panel geometry and orientation. For native streams,
  the preview and PNG screenshots trim up to 16 pixels of right and bottom
  padding using the integrated panel size before rotation. Pointer mapping
  uses the visible image. Scaled streams retain the full frame.
  Metal rotates the
  preview during rendering and the pointer maps touches back to panel axes.
  Rotation can take one probe interval (about four seconds).
  After layer setup, capture submits directly to a Metal worker. It takes the
  newest pending frame after acquiring a drawable. The capture log reports
  arrival and presentation rates and maximum gaps separately every five seconds.
  Idle screen intervals count toward gaps. If the stream fails, iMirror retries
  the same source without starting System
  Capture. Audio routing remains under iOS control. Older installations should
  run Set Up Wired Control to install the matching helper.
  WebDriverAgent mode can fall back to MJPEG when USB video is unavailable.
- **Android over adb (MCP).** The MCP server can also drive one USB-connected
  Android phone (`imirror-android` profile) with the same `device_*` tools. It
  needs adb and USB debugging, and was developed against a Samsung Galaxy A54 on
  Android 17. See [mcp-server/README.md](mcp-server/README.md#running-against-an-android-phone).
- **Toolbar** — Screenshot, an input status dot, Control, Settings, App Switcher, and Home.
- **Control** — tap, drag, two-finger trackpad scroll (with flick detection),
  type, Home, driven from the preview.
- **Agent control + test reports** — a full set of `device_*` MCP tools (`ios_*` kept as
  deprecated aliases on the iOS profiles), opt-in run
  recording, cover/TOC/infographics HTML reports (see
  [MCP server](#mcp-server-drive-the-phone-from-claude)).
- **USB + Bluetooth** is the default. USB carries the picture and Bluetooth carries
  local input. This mode requires no WDA runner, signing, tunnel or port forwarding.
  The selected mode persists across launches. A disconnect disarms Control.
- **Direct USB** is an alternative. On an Apple silicon Mac with
  macOS 27 and Xcode 27 or later, choose **Set Up Wired Control** in Settings to
  control an iPhone running iOS 27 or later with Developer Mode enabled.
  Turn on Control when Wired Control is ready. Single-panel phones such as
  iPhone 11 can report an unnamed touchscreen. Direct USB accepts that
  fallback only for a single integrated panel. Ordinary drags stream during contact.
  Direct USB limits vertical mouse wheel bursts to 8% of the preview height
  plus 1.25 heights per second. Excess motion is discarded. Each accepted
  wheel tick starts immediately when idle and is spread across five samples
  at a target of 60 Hz. Successive ticks overlap. Reversing direction drops
  the remaining movement. The timer stops when idle. Phased trackpad
  gestures and horizontal swipes keep their existing sensitivity.
  The pinned ipb build applies scripts/ipb-usb.patch. The ipb-surface1 helper
  keeps a single UniversalHID connection for touches, scrolling, physical
  keystrokes, Home and App Switcher. App Switcher releases any held touch
  and sends two Home presses together on the USB queue, without AssistiveTouch.
  The app waits for a barrier before enabling Control.
  Only consecutive pending movement updates coalesce. Closing the pipe
  releases held contact. After a failure, re-enable Control when ready.
  Photo holds keep their selection delay. Text paste and unmapped keys
  can still use the command-line bridge.
- **WebDriverAgent** in Settings starts XCTest control and supports accessibility
  tools. It needs a runner signed for the connected device. iOS may show the
  "Automation Running" overlay.
- **Auto-installs the runner** — in WebDriverAgent mode, the app checks whether the
  WebDriverAgent app is on the connected iPhone and installs the bundled build if
  it's missing or older than the bundled one, with progress and actionable errors
  (e.g. "not signed for this iPhone — re-sign for this device"). It never
  downgrades, and if an upgrade fails it keeps the runner already on the phone. A
  pre-provisioned device just works.
- **iOS Simulator support** — no physical phone required: **Settings (⚙) → iOS
  Simulator** picks a booted simulator, brings up WebDriverAgent on it, and
  registers a dedicated `imirror-sim` MCP server, so an agent can drive and test
  simulator builds too. You view the sim in Apple's Simulator app; requires Xcode.

The app code uses Apple frameworks: AppKit, AVFoundation, CoreMediaIO, Network,
CoreGraphics and ImageIO.
Control rides on two vetted, source-built tools —
[`go-ios`](https://github.com/danielpaulus/go-ios) and
[`WebDriverAgent`](https://github.com/appium/WebDriverAgent) — that live under
`tools/` (gitignored) and are bundled into the `.app` at package time.

## Screenshots

<div align="center">

<img src="docs/images/mirror.png" alt="iPhone mirrored live to the Mac" width="300">
&nbsp;&nbsp;
<img src="docs/images/settings.png" alt="iMirror Settings popover" width="360">

</div>

Left: an iPhone mirrored live to the Mac while the phone stays usable — the
mirror follows the phone's **physical orientation**, and tap/drag coordinates
adapt automatically. Right: the **Settings (⚙)** popover — scroll-speed, the
on-device **WebDriverAgent app status**, one-click **MCP server install**, and
the app version/build. (This screenshot predates the current toolbar, which is
now Screenshot, WDA, Control, Settings, Home.)

<div align="center">

<img src="docs/images/android-mirror.png" alt="Galaxy A54 mirrored live to the Mac" width="300">
&nbsp;&nbsp;
<img src="docs/images/android-settings.png" alt="iMirror Settings with an Android phone connected" width="330">

</div>

Android: a Samsung Galaxy A54 (Android 17) mirrored over USB with scrcpy, here
showing its Calculator. With an Android phone connected, Settings leads with the
**Android phone** section: the phone's status, the adb in use, the bundled scrcpy
server version and the Android MCP install. The iPhone settings follow below.
See [Android mirroring](#android-mirroring).

## Install

Grab the notarized DMG from the
[**latest release**](https://github.com/kwamerex101/phone_screen_mirror/releases/latest),
open it, and drag **iMirror** to Applications. The DMG bundles everything the app
needs — the `go-ios` helper and the WebDriverAgent runner — so there's no Xcode,
no Go, and no `tools/` setup.

1. Connect your iPhone by USB, unlock it, and tap **Trust**.
2. Open iMirror and allow Camera access if prompted. macOS uses this permission
   for the phone's USB screen video. The phone stays unlocked; fast capture may
   route its audio to the Mac.
3. Allow Bluetooth, pair the Mac through AssistiveTouch and turn on **Control**
   once the dot turns green. For XCTest automation explicitly select **WebDriverAgent**.
   Only that mode uses the signed runner described below.

> **One Apple caveat:** the bundled runner is dev-signed for registered devices.
> A brand-new iPhone that isn't in the signing profile can't be auto-installed —
> the app says so and points you at the re-sign step
> (`WDA_DESTINATION=id=<udid> ./scripts/build-wda.sh`). This is an Apple
> code-signing constraint, not a choice. See **Build from source** below.

## Build from source

Everything below is for **building the app yourself** (and producing the DMG
above). `tools/` is gitignored, so a fresh clone starts empty — the `go-ios`
binary and the WebDriverAgent `.ipa` are built here and then bundled into the
`.app` by `scripts/package.sh`.

### Requirements

- macOS 14+ on **Apple Silicon or Intel** — the released DMG is a universal2
  build (built/tested on macOS 26, Xcode 26, Swift 6.3)
- An iPhone connected by USB, unlocked, "Trust This Computer" accepted, with
  **Developer Mode** on (Settings → Privacy & Security → Developer Mode)
- A **paid Apple Developer account** to sign WebDriverAgent (a free account works
  but its cert expires every 7 days)
- For building the `go-ios` helper from source: **Go** and **osv-scanner**
  (`brew install go osv-scanner`)

### Set up `tools/` (one-time)

`tools/` is not committed (it holds large third-party clones). Populate it at the
audited, pinned versions — see [SECURITY-AUDIT.md](SECURITY-AUDIT.md) for the
exact commits and scan results:

```bash
mkdir -p tools && cd tools
git clone --depth 1 --branch v1.3.2 https://github.com/danielpaulus/go-ios
git clone --depth 1 --branch v16.14.2 https://github.com/appium/WebDriverAgent

# (optional but recommended) scan before building:
osv-scanner scan source -r --no-ignore --include-git-root go-ios
osv-scanner scan source -r --no-ignore --include-git-root WebDriverAgent

# build the go-ios CLI from source as a universal2 (arm64 + x86_64) binary,
# patching vulnerable transitive deps — one helper that runs on both Intel and
# Apple Silicon, so the packaged DMG does too:
cd ..            # back to repo root
./scripts/build-go-ios.sh
```

Then install WebDriverAgent on the device once (Xcode):

1. Open `tools/WebDriverAgent/WebDriverAgent.xcodeproj`.
2. Scheme **WebDriverAgentRunner**, destination = your iPhone.
3. For targets **WebDriverAgentRunner** + **WebDriverAgentLib**: Signing &
   Capabilities → *Automatically manage signing* → select your paid Team.
4. **Product → Test (⌘U)** — builds, signs, installs WDA; trust the developer
   cert on the phone when prompted. You can stop the test afterward — the app
   relaunches WDA itself (see below).

   Note: on newer Xcode (tested on Xcode 26), WDA's vendored XCTest headers trip
   clang's `-Wreserved-identifier`; a GUI build needs `-Wno-reserved-identifier`
   in `WARNING_CFLAGS`.

   **Command-line / rebranded build:** [`scripts/build-wda.sh`](scripts/build-wda.sh)
   builds, signs, and packages the runner into an installable `.ipa` from the
   terminal — handling the Xcode 26 accommodations for you (`-allowProvisioningUpdates`,
   warnings-as-errors off) — and fully rebrands the runner: **bundle id**
   (`com.local.imirror.WebDriverAgentRunner`), on-device **name** ("iMirror"), and
   **app icon** (the same logo as the Mac app, applied as a post-build patch +
   re-sign). So it installs as a first-class "iMirror" app under your own identity
   rather than `com.facebook.*`. Run it with your paid Team:
   `DEVELOPMENT_TEAM=<TEAMID> ./scripts/build-wda.sh`, then install with
   `tools/go-ios/bin/ios install --path=build/WebDriverAgent.ipa`. See the
   [rebrand design](docs/2026-07-03-rebrand-wda-and-improvements-design.md) for the
   why/how. (The macOS app's `runwda` is already wired to launch the branded id.)

### Run (from source)

```bash
./scripts/run.sh            # debug build → bundle (with go-ios + icon) → launch
./scripts/run.sh release    # optimized build
```

On launch the app starts USB video and restores the selected control mode.
The phone stays unlocked. Fast USB capture may move its audio to the Mac.
iOS shows the "Automation Running" overlay while WebDriverAgent runs.
The mirror appears as soon as frames start arriving. **Screenshot** (⌘S)
copies the current frame to the Mac clipboard as PNG without creating a file.
Use ⌘V to paste. A fixed 36-point status strip below the video shows up to two lines. Hover to read the full message. The × dismisses the message without resizing the preview.
A different status makes the strip visible again.

In USB + Bluetooth mode, the overlapping rectangles next to Home send mouse
button 2. In AssistiveTouch → Devices → your Mac, choose Customize Additional
Buttons, press the overlapping rectangles in iMirror and assign App Switcher.
If Button 2 is already listed, edit its action directly. Home stays on button 3.

Flip the **Control** switch to send taps / swipes / typing from the preview; an
accent-colored outline around the mirror shows while Control is on.
(On a narrow window, Control collapses into the toolbar's `»` overflow menu,
where it still works.) The Settings (⚙) popover also holds a scroll-speed
slider and the one-click **MCP server install** described below.

## How it works

**Video.** CoreMediaIO exposes the connected phone as a USB capture device.
AVFoundation displays its video directly in an `AVCaptureVideoPreviewLayer`.
The normal preview does not convert each frame to an image or JPEG. Screenshot
conversion runs only when requested. Frame dimensions drive the window shape;
touch mapping uses the capture layer's displayed rectangle.

In WebDriverAgent mode, if USB capture is unavailable, the app uses the MJPEG stream on device port
9100, forwarded to localhost:9110. This fallback captures individual screenshots
and can be much slower. Pending frame updates keep only the newest image so a
busy UI does not replay a backlog. To force this backend for diagnostics:

```bash
IMIRROR_VIDEO_MODE=mjpeg /Applications/iMirror.app/Contents/MacOS/iMirror
```

**Control.** The preview uses Bluetooth by default, Apple’s CoreDevice in Direct USB
mode or through XCTest in WebDriverAgent mode. Control starts off for a new pair. Use the toolbar switch when the status dot is green. Standalone Bluetooth mode remembers the last enabled combination of USB capture device and Bluetooth host as a local hash. Turning Control off clears that choice. A new pairing may require enabling it again.

In standalone Bluetooth mode, closing the window (red button or ⌘W) stops input, USB capture and media sharing, keeping the app and any connected HID session running. Finish imports before closing. Reopen via Dock, Spotlight or Window → Показать iMirror (⌘1). Quit with ⌘Q to stop Bluetooth as well.

**USB + Bluetooth.** The mouse starts when USB video is live. Grant Bluetooth access and pair only your own
iPhone. Enable AssistiveTouch under Settings → Accessibility → Touch →
AssistiveTouch. Open Devices → Bluetooth Devices there and select the Mac's
computer name (it can already say Connected) or iMirror. Confirm matching
pairing codes on both devices. A Bluetooth connection alone does not confirm
that the mouse reports have been subscribed to.
The menu shows subscription status. Once one host subscribes to both mouse
reports, local left clicks, holds, live drags, vertical scrolling and horizontal swipes use BLE.
The preview positions the pointer before pressing the mouse button. A drag
streams during contact and is never replayed via WDA on release. Control resumes after live video and both pointer subscriptions return for the remembered pair. Horizontal trackpad motion uses one held drag until lift. For continuous
drawing turn off Perform Touch Gestures in AssistiveTouch. This affects all
pointer devices on iPhone. USB video is unchanged.
When iOS subscribes to the keyboard report, Controls → Клавиатура Bluetooth
sends physical letter, number and punctuation keys, Shift, Tab, Return,
Space and Backspace using the iPhone hardware layout. Use ⇧⌘L or Controls →
Сменить раскладку iPhone to cycle the iPhone language via Control-Space.
Disabling the keyboard stops key forwarding in Bluetooth mode. Home (⇧⌘H) sends mouse button 3. To assign it once, open AssistiveTouch → Devices → your Mac →
Customise Additional Buttons on the iPhone, click Home in the iMirror toolbar, then select Home on the iPhone.
This mapping applies to button 3 for that Mac while AssistiveTouch is enabled. A cached mouse-only pairing may require
pairing again before the keyboard appears.
Select WebDriverAgent in Settings for fallback input or accessibility tools. Embedded remote control is unavailable in Bluetooth mode. Adapted from
[iphone-use](https://github.com/xhoantran/iphone-use/tree/bc0fe36e78ec5a3af095c813574e3a8b7bbea4dd)
under MIT (Resources/iPhoneUse-LICENSE.txt).

Local wheel and trackpad scrolling reverse only the vertical axis relative to the original preview.
In WDA mode, two-finger scrolling starts during contact. Only one swipe runs at a time. Motion while busy is combined into one
pending swipe and discarded after 120 ms of inactivity, cancellation, or
disarming control. Local WDA scrolls request 40–55 ms per step, softening bursts beyond 10% of the screen. WDA mouse flicks still request 70 ms. WDA
drags still replay on release to preserve the path. The tap indicator means
the client accepted the request, not that the phone completed it. Note WDA can't trigger iOS inertial momentum — a
swipe moves content ~1:1 and stops on release — so distance comes from a longer
swipe, not a faster one (the macOS momentum tail is intentionally dropped, since
the phone can't coast). The XCUITest "wait for quiescence" idle-wait is disabled
on session creation, which removes the multi-second stall that previously hit the
first swipe of a session.

**Self-managed transport.** On launch the app spawns `go-ios` as child processes
and runs an in-process loopback relay:

```
iMirror (AVFoundation preview) <---------------------- USB screen video

iMirror (CFNetwork)  → 127.0.0.1:8100 (relay) → :8101 (ios forward) --USB--> WDA HTTP  :8100
iMirror (raw socket) -------------------------→ :9110 (ios forward) --USB--> WDA MJPEG :9100
   ios tunnel start --userspace   iOS 17+ RSD tunnel (userspace = no root)
   ios runwda                     launches WebDriverAgent (no Xcode)
   ios forward 8101 8100          USB relay of WDA's HTTP port
   ios forward 9110 9100          USB relay of WDA's MJPEG stream
```

The MJPEG stream is read directly off its forwarded port over a raw socket, so
it skips the CFNetwork relay entirely — only the WDA HTTP path needs the relay
(see "Why the relay" below).

Children run with a writable working dir (`~/Library/Application Support/iMirror`)
and auto-restart on crash. `runwda` carries a readiness deadline: if WDA isn't
serving within ~40 s the runner is killed and respawned, since a wedged runner
otherwise never exits on its own. If that keeps failing, an escalation ladder
does a full chain restart (fresh tunnel, runner, and both forwards); if the
chain still won't come up, the app stops retrying and shows a "tap WDA to
retry" state instead of looping forever. A separate MJPEG no-frame watchdog
covers the case where WDA is healthy but no video frames arrive — it bounces
the MJPEG forward first, then escalates the same way. Before each bring-up the
app also sweeps any stray go-ios children left by a previously crashed
instance — most often a tunnel reparented to `launchd` that would otherwise
keep holding the device's RSD state and port 60105 and pin the dot on red. The
health dot shows **green**/**yellow**/**red** and the app auto-reconnects.

Why the relay: `go-ios forward` alone is incompatible with macOS CFNetwork
(URLSession gets `NSURLErrorNetworkConnectionLost` -1005, while plain socket
clients work). The loopback relay normalises the connection, keeping the USB
transport and loopback-only security. If the bundled go-ios is ever missing,
`scripts/wda-up.sh` + `scripts/wda_relay.py` are a manual fallback.

## Dependency security policy

Supply-chain risk is treated as a first-class constraint:

- **The app itself has zero third-party packages** — Apple system frameworks only.
- **The two control tools are vetted before use** (see [SECURITY-AUDIT.md](SECURITY-AUDIT.md)):
  pinned to exact tags + verified commits, scanned with `osv-scanner`, vulnerable
  transitive deps patched, and **built from source** (no prebuilt-binary trust).
- **No `curl | sh`, no unsigned binaries.** Anything executable is subject to
  macOS Gatekeeper / notarization.
- WebDriverAgent has no auth on the wire, so it is reached over **loopback only**;
  the go-ios host identity (`selfIdentity.plist`) is gitignored.

## MCP server (drive the phone from Claude)

[`mcp-server/`](mcp-server/) turns the phone into an **agent-driven test rig**.
An MCP client (e.g. Claude) controls the device directly — screenshot, tap,
swipe, scroll (by direction or until an element is visible), type, hardware
buttons, find-and-tap / wait-for by text, orientation, accessibility source,
app lifecycle (launch / terminate / activate / state / install), deep links,
clipboard, and pass/fail assertions — a full set of `ios_*` tools.

The standout is **test-run recording**: the agent starts a run, names the
sections it tests, asserts checkpoints as pass/fail, and finishes with a
self-contained HTML report — cover page with verdict, pass/fail donut and stat
cards, a failures-first panel, a "what was tested" table of contents, every
step with embedded screenshots, and a looping timelapse of the whole run.
Ask Claude to "test the login flow and give me a report" and you get reviewable
evidence from a *real* device — the distinctive part. (Prefer a simulator? See
**iOS Simulator** below.)

**One-click install.** The app's **Settings (⚙) → MCP server** section registers
this server with your MCP client(s) in one click — it makes a Python venv
(**requires Python 3.10+**; e.g. `brew install python`), installs `mcp[cli]`, and
registers with both **Claude Code** (`claude mcp add`) and **Claude Desktop** (a
safe merge into `claude_desktop_config.json` that leaves your other servers
untouched). It shows installed status + version and flags when a re-register is
needed. Prefer the manual route? See [mcp-server/README.md](mcp-server/README.md).

It talks to the same loopback WDA the app brings up — open iMirror and wait for
the green dot before driving the phone. See
[mcp-server/README.md](mcp-server/README.md) for the tool table and report
walkthrough.

**Headless automation.** The MCP server can also bring WebDriverAgent up on its
own, without the Mac app: set `IMIRROR_AUTOWDA=1`. WDA is brought up on first
use (the server itself starts instantly, phone or no phone) through the same
go-ios tunnel / runwda / forward chain, and the server then talks to WDA
directly. It is shared by all agent sessions, left running when a session
ends, and restarted if it stops answering. Child logs go to
`~/Library/Application Support/iMirror/autowda/`.

**iOS Simulator (optional).** No phone handy, or testing a simulator build?
**Settings (⚙) → iOS Simulator** lists your iOS simulators (iPhone and iPad; watchOS
and tvOS can't run the simulator WebDriverAgent build); pick one and **Enable** to
boot it and bring WebDriverAgent up on it (loopback `:8201`, so it coexists with a
physical device on `:8100`), then **Install** the `imirror-sim` MCP server. You
view and drive the sim through Apple's Simulator app and Claude — same `ios_*`
tools, plus simulator-only `sim_push` / `sim_privacy` / `sim_status_bar`.
**Requires Xcode**; the packaged app bundles the WebDriverAgent source and builds
it once with your Xcode on first Enable (cached afterward).

**Android (optional).** The same server can drive a USB-connected Android phone
over adb. Install adb (`brew install --cask android-platform-tools`), enable USB
debugging on the phone, and use the **Android** row under **Settings (⚙) → MCP
server** to register the `imirror-android` profile. Tools are the platform-neutral
`device_*` names; the `ios_*` names on the iOS profiles are deprecated aliases and
are planned for removal in server 1.5.0. Android is USB only, and clipboard tools
are not supported yet. Details are in [mcp-server/README.md](mcp-server/README.md).

## Android mirroring

iMirror can mirror and control a USB-connected Android phone in the main window,
using the [scrcpy](https://github.com/Genymobile/scrcpy) server (Apache-2.0).

**Requirements.** adb (`brew install --cask android-platform-tools`), USB debugging
turned on in the phone's developer options, and a tap on the "Allow USB debugging"
prompt the first time you connect.

**Works.** Live video, click, drag, scroll wheel, typing, Home, Back (right-click
also goes Back), screenshots, and the Warp embed. With only one phone connected it
is chosen automatically. When an iPhone and an Android phone are both connected, a
toolbar switch picks which one to mirror.

**Not yet.** Audio, wireless debugging, and live-streamed drags (a drag is sent when
you release the mouse). Typing characters that scrcpy's text injection cannot
produce (some accented letters, emoji) may be dropped silently; plain text types fine.

**Background work.** iMirror checks for devices every 2 seconds and lists iPhones
through go-ios at launch. On a Mac with adb installed, the adb poll also starts adb's
background server if it is not already running.

The app pushes the pinned scrcpy server to the phone, reaches it through an
`adb forward` bound to 127.0.0.1, and removes the forward when the session ends.
scrcpy's own cleanup deletes the pushed server file when it exits (best effort; a
leftover file is overwritten on the next launch). See
[SECURITY-AUDIT.md](SECURITY-AUDIT.md) for the checksum pin.

## Packaging / distribution

```bash
swift scripts/make_icon.swift   # regenerate Resources/AppIcon.icns (one-off)
./scripts/package.sh            # build a DMG (build/iMirror.dmg)
```

`package.sh` builds the release `.app` (bundling go-ios + icon) and makes a DMG.
With a **Developer ID Application** certificate it signs with hardened runtime +
the camera entitlement (and signs the nested go-ios), ready for notarization:

```bash
# one-time:
xcrun notarytool store-credentials ListenToMe --apple-id <apple-id> --team-id 6697RW78AJ   # prompts for the app-specific password
# then:
NOTARY_PROFILE=ListenToMe ./scripts/package.sh   # signs, notarizes, staples
```

Without that cert it ad-hoc signs (runs locally; other Macs show a Gatekeeper
warning). The Mac App Store is not a target: the app spawns go-ios child
processes and drives WebDriverAgent, which the App Sandbox doesn't allow;
distribute the notarized DMG directly.

## Status / limitations

- **Working:** video mirror, screenshot, and control (tap, drag, two-finger
  trackpad scroll with flick detection, type incl. backspace/return/tab, Home).
  iMirror disables separate audio input ports before USB video capture and does
  not play audio. iOS may still list only System Capture as the playback
  destination. Close the mirror window (⌘W in USB + Bluetooth mode) to stop
  capture, then reopen it with ⌘1 to resume video.
- **Not currently available:** recording to mp4.
- **macOS only** by design. Cross-platform would mean the libusb /
  `quicktime_video_hack` path — a different architecture.
- **Performance:** fast USB video averaged about 55 FPS on the tested phone.
  Rates vary with hardware, screen transitions and workload. The MJPEG fallback
  was around 5 FPS on that phone. These measurements do not establish end-to-end
  latency. Control still adds a WDA round-trip and has no inertial coast.
- **Not reachable** (XCUITest limitation): App Switcher, Control Center, Siri.
- **One physical device at a time** — the transport assumes a single phone and
  fixed loopback ports (8100/8101 for WDA HTTP, 9110/9100 for the MJPEG
  stream). Multi-device would need per-device port plumbing. A booted **iOS
  Simulator** runs on a separate WDA (`:8201`), so it can be enabled alongside a
  physical device.
- **Maintenance reality:** control depends on go-ios + WebDriverAgent tracking
  Apple's private wire protocols, so a new iOS major version can break the chain
  until those projects catch up. Pinned versions in
  [SECURITY-AUDIT.md](SECURITY-AUDIT.md) are what's actually tested.
- **Display changes:** portrait, landscape and open/closed screen changes were
  checked on the test phone. Exhaustive gesture-coordinate testing across all
  display states remains incomplete.
- Relaunching the app in quick succession can still briefly wedge the device's
  `testmanagerd`. Recovery now escalates in stages: a readiness-deadline
  auto-restart of the runner, then a full chain restart, then (if the chain
  still won't come up) a hard-stop "tap WDA to retry" state rather than
  looping forever. A hard crash (rather than a clean quit) can orphan a go-ios
  child; the next launch sweeps it automatically.

## Credits

iMirror is independent software and contains no scrcpy source; it was inspired by
[scrcpy](https://github.com/Genymobile/scrcpy)'s "mirror + control over USB" idea
and applies the equivalent approach to iOS. Control is built on open-source
tools, fetched into `tools/` at build time (see [SECURITY-AUDIT.md](SECURITY-AUDIT.md)):

- [go-ios](https://github.com/danielpaulus/go-ios) — MIT
- [WebDriverAgent](https://github.com/appium/WebDriverAgent) — Apache-2.0
- [scrcpy](https://github.com/Genymobile/scrcpy) server v5.1 (Android mirroring), Apache-2.0

Distributions that bundle the `go-ios` binary should include its MIT notice, and
those that bundle the scrcpy server should include its Apache-2.0 license (the
packaged app ships it as `licenses/scrcpy-LICENSE.txt`).

## Author

Theophilus RexDanquah — [rexdanquah.dev](https://rexdanquah.dev)

## License

MIT — see [LICENSE](LICENSE).

### USB photo and video export (local macOS build)

With Bluetooth Control on, open the three-column Photos Library grid (English or Russian). Wait for the ready message. Right-drag a recognized thumbnail in any direction to export immediately, with no hold delay or scroll threshold. Releasing the right button without moving cancels the preview. With the left button, drag sideways or hold for 150 ms and drag in any direction. A quick vertical motion scrolls on the phone. A tap still opens the item. The live image stays visible beneath an invisible grid. iMirror prepares visible file bindings and previews in the background, checks the grid against the displayed frame on press and falls back to matching one tile if needed. Check the drag preview before releasing. Use ⇧⌘P to refresh. A single missed Library heading scan no longer clears gallery mode immediately. When the original is already cached, iMirror offers an independent local APFS clone if supported. The first drag advertises a standard file URL for apps accepting Finder drops. Large videos can take time to preview or import. Keep iMirror open and the iPhone connected until the destination finishes copying. For persistent links, copy to Finder first.

Local Vision header detection triggers indexing of available JPEG previews in PhotoData/Thumbnails/V2 for DCIM stills and MOV, MP4 and M4V files. No item count or original size cap. Matching estimates row boundaries from repeated horizontal edges. For similar thumbnails it checks two distinct neighbouring images and allows one skipped file on either side when the grid is aligned. When too few cells match, the background scan tries alternate row offsets and checks file ordering. Duplicate file assignments are rejected in the prepared grid. For up to six unresolved cells between two distinct matches, iMirror checks ordered runs of thumbnails with up to two skipped files. A cell is assigned only if all plausible runs agree on its file. iMirror remembers directly adjacent matched cells in both directions for the current USB index. It checks each inferred thumbnail against the current grid, uses these links when comparing possible row offsets, and discards conflicting links on reordering. Recovered cells do not teach additional links. Neighbour links survive restarts. The app remaps them by thumbnail identity and drops links when either endpoint changes or the number of files between them changes. A trailing scan covers the last frame after scrolling stops. A right press before that scan finishes checks one layout immediately. This is a visual estimate and can fail on duplicates or reordered items. Unrecognised gestures stay on the phone. Cloud-only originals and Live Photo motion components without their own thumbnail are unavailable.

Requires one trusted USB device and the uv iMount environment at ~/.local/share/uv/tools/imount/bin/python. PhonePhotos.py verifies device identity and uses AFC with a read-only iMount WebDAV server bound to 127.0.0.1 on a random port. macOS mounts it privately with nobrowse. The root lists no files. A 150 ms left-button hold on a matched cell or a drag grants a random path for one original and starts a shared sequential download in 1 MiB chunks. Reads wait for their requested range. A hold without dragging or a cancelled drag may populate the cache. The pasteboard chooses a complete local clone if available at the first URL request, otherwise it uses the mounted URL. Applications can request this early. The preview is never substituted for the original. The helper unmounts and removes the cache on normal disconnect or exit. If mounting fails, file promises remain available. URL-only apps may then need another drag after the download.

After the first successful scan, iMirror keeps JPEG thumbnails, matching samples and neighbour links under `~/Library/Caches/com.local.imirror/PhotoIndex-v1`, separated by a hash of the USB device identifier. On the next scan it lists DCIM and compares thumbnail paths, sizes, creation and modification times before reusing local data. The phone must still be connected and accessible. Removed previews are pruned on the next successful scan. Originals remain temporary. Use Controls → Очистить кэш медиатек iPhone to erase saved indexes for all phones. Existing session thumbnails remain available until exit. A subsequent scan builds a new cache.

The bridge checks temporary originals and private APFS copies once a minute and removes idle data after 30 minutes. Downloads in progress and active WebDAV readers are excluded. Later WebDAV reads can fetch the original again while the phone remains available. Fallback transfers schedule removal 30 minutes after the last drag, behind queued copies. Disconnect or quit clears session transfers. On startup iMirror also checks tagged temporary folders left by dead processes and skips mounted or nonempty Media directories. Only use a permanent Finder copy for editors that retain links.

Run the USB-free bridge tests with `~/.local/share/uv/tools/imount/bin/python -IB Tests/PhonePhotosTests.py`.

### Bluetooth reconnection (local macOS build)

When USB video pauses with the same capture device still present, iMirror disarms Control but keeps the Bluetooth service and media volume alive. A disconnect tears them down. When USB video returns, iMirror waits for both pointer reports from the iPhone. With no subscriptions it retries advertising twice at six-second intervals. If the phone subscribed to Service Changed but did not finish registering the pointer, iMirror can request rediscovery. If Control stays grey, select this Mac in AssistiveTouch → Devices → Bluetooth Devices on the iPhone. Click the grey connection dot to restart the Bluetooth service manually. Enable Control once the dot turns green.

### USB preview on Metal (local macOS build)

Core Image renders the captured pixel buffer directly into an sRGB Metal drawable. The renderer keeps one pending frame and replaces it with the newest frame during GPU work. Screenshots and thumbnail matching still request full-size sRGB images on demand. The library heading scan uses the pixel buffer directly. Brightness and the control outline are separate layers.

If Metal is unavailable or three consecutive draw attempts fail, the current capture session falls back to Core Graphics. To force the previous preview, quit iMirror with ⌘Q, run `defaults write com.local.imirror imirror.disableMetal -bool true`, then reopen. To restore automatic selection, quit, run `defaults delete com.local.imirror imirror.disableMetal`, and reopen.

To inspect the presentation rate, run `log stream --level info --predicate 'process == "iMirror" AND eventMessage CONTAINS "Metal presented"'` while the window is visible. Each sample covers approximately ten seconds. Occlusion and sleep can pause presentation. These figures measure drawable presentation, not input latency or the number of unique source images.
