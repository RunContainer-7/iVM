<p align="center">
  <img src="iVM/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="160" height="160" alt="iVM app icon">
</p>

<h1 align="center">iVM</h1>

<p align="center">
  <strong>iOS Virtual Machine</strong> — a virtual machine app for iPhone and iPad, in Swift, that installs from an unsigned IPA.
</p>

iVM is deliberately small: a library of machines, a boot flow, and a real terminal —
written with care instead of feature piles. The part that makes it usable on a
sideloaded build is that **it brings its own CPU**.

```
┌─────────────────────────────┐
│ iVM                         │
│                             │
│  ┌───────────────────────┐  │
│  │ Alpine sandbox        │  │
│  │ ● Running    ▣ box    │  │
│  │ ───────────────────── │  │
│  │ cpu RISC-V 32  64 MB  │  │
│  └───────────────────────┘  │
└─────────────────────────────┘
```

## Why this is different from UTM

UTM on iOS is QEMU plus a JIT workaround. JIT needs `dynamic-codesigning`-class
entitlements, so the full build only runs when you have TrollStore, a jailbreak, or
a debugger attached — otherwise you fall back to UTM SE, which is a slower interpreter.

iVM takes the honest interpreter route from the start and owns it:

| | iVM (now) | iVM (next) |
|---|---|---|
| Engine | RV32IMA interpreter, ARM64 block translator and an RFB client | + QEMU for ARM64 / x86-64 |
| Entitlements | `get-task-allow` (sideload) | same |
| JIT | real when the kernel allows pages; interpreter otherwise | same |
| Install | any certificate, re-signing safe | same |

## What it does today

- **Library and overview** — create, rename, delete machines; each keeps its own colour and folder.
  Tapping a machine opens its overview — system, boot medium, snapshots and a controls page — instead of
  powering it on. Powering on is always a separate action (Start on the overview, the console's power button
  or Restart), so a tap cannot allocate RAM or run an installer by accident.
- **Five-page create flow** — mode, system, medium, hardware, review. The mode page is always
  first, so Virtualise / Emulate / Simulate / Teleoperate is a real choice; the pages after it
  change with the mode. Continue is disabled with the reason attached when a page has nothing
  to continue with.
- **Modes** — **Emulate** is a whole modelled machine; **Simulate** runs one program with its
  `ecall` handled in-app (write, exit) and no firmware at all; **Teleoperate** is a real VNC
  remote desktop. **Virtualise** (no hypervisor API on iOS) is listed, disabled, with the reason
  attached.
- **Teleoperate** — an RFB (VNC) client written here: 3.3 / 3.7 / 3.8, None and VNC
  authentication (DES), Raw / CopyRect / RRE / Hextile, the desktop-size extension, and
  pointer, drag, scroll, keys, modifiers and Unicode text sent back. Passwords live in the
  Keychain, never in `library.json`. The server must offer plain RFB (not TLS, VeNCrypt or
  Apple Remote Management).
- **CPU** — RV32IMA: the base set plus multiply/divide, machine-mode CSRs, traps and a
  machine timer that can interrupt a guest.
- **Your own kernel** — a flat `.bin`, an ELF32 RISC-V executable linked at `0x8000_0000`, or the same image
  as an ISO's El Torito entry. In Emulate, attaching a disc the engine can boot makes it the boot medium, on
  either create page; an existing machine can switch to it from its overview or Settings.
- **Discs** — open a `.iso` or `.img` from Files and iVM inspects it before it runs: volume label, file count,
  El Torito entry, and the boot image's own header — ELF machine, PE machine and UEFI subsystem. ISO 9660 volumes
  and El Torito catalogs are parsed on the host; the guest reads sectors through a 2 KB window at
  `0x1000_2000`. A disc can be the boot medium: with no `.bin`, its El Torito image is loaded and run, so a disc
  built for RV32IMA boots. A Windows or desktop-Linux image is identified from its PE/ELF header or, when it is a
  flat BIOS stub such as `etfsboot.com`, from the medium's label and files; either way it is **refused before it
  executes** — x86 or ARM64 code is never handed to the RISC-V CPU, and the overview disables Start instead of
  leading into a halt. UTM
  boots those because it bundles QEMU and UEFI firmware; the QEMU test screen has its own UEFI
  firmware since 0.8.0, and iVM's honest alternative on the RV32 engine is Teleoperate.
- **x86 engine test (QEMU)** — since 0.6.0 the device build embeds UTM SE's QEMU x86-64 engine
  (TCI interpreter, no JIT) behind About → x86 engine test. Since 0.7.0 the test screen attaches an
  installer ISO as a read-only IDE CD and a sparse writable disk (512 MB / 2 GB / 4 GB) as a raw IDE
  hard disk, boots the CD first under SeaBIOS and then the disk (OVMF keeps its own boot order in
  `efivars.fd`; press Esc for its boot manager), adds no NIC (`-nic none`), and shows QEMU's loopback VNC
  server through iVM's RFB client. Since 0.8.0 it hands QEMU the staged edk2 UEFI firmware through pflash, with a
  writable settings file (`efivars.fd`) that keeps UEFI boot entries, or SeaBIOS for BIOS-era media.
  Still a 512 MB test screen, not a machine type; a device run is still to be confirmed.
- **JIT** — RV32IMA basic blocks compiled to ARM64 and executed from executable memory, with
  the interpreter as the fallback and the oracle. Needs `get-task-allow` plus StikDebug; enabling
  it while a machine runs installs the translator between slices. The engine strip always says
  which one actually ran.
- **Settings** — name, RAM (32–512 MB), live speed (Eco / Balanced / Fast), disc detach, delete.
- **Console** — a real terminal over the machine's UART: scrollback, selectable text,
  keys a phone keyboard cannot send (esc, tab, ⌃C, ⌃D, arrows, return), and an engine strip
  that says whether JIT was granted and why.
- **Session control** — start, pause, resume, restart, stop, with a halt reason when a
  guest faults instead of a silent freeze.
- **Snapshots** — Save state on the overview writes the registers, CSRs, timer, cycle count and RAM to
  `Documents/iVM/<uuid>/snapshots/`, at an instruction boundary on the worker thread. Restore replaces the
  machine with that moment and leaves it paused; a truncated, foreign or newer-format file is refused with a
  reason. The format is a fixed 208-byte little-endian header and then RAM.
- **First-start controls** — the first Start on a machine shows a one-page tour of Start/Stop, the keyboard,
  the key bar, the engine strip, snapshots and discs. It is shown once, and can be reopened from the overview.

The bundled firmware prints a banner and echoes what you type back in upper case, which
proves the whole path: fetch → decode → execute → RAM → UART → screen → keyboard → UART.

### JIT

`JITSupport` asks the kernel for executable pages at launch and runs an ARM64 block translator
only when the answer can be trusted. On iOS 18.4 and later on a device the translator is refused:
those systems block the writable-to-executable page flip, and iOS 26 can accept it and still fault
on the first block. The console then reads `Emulate · Interpreter (no JIT)`, the same engine UTM SE
ships. On iOS before 18.4, a `get-task-allow` signature plus StikDebug enables it, and the strip
says `Emulate · JIT · ARM64 blocks` once a block has really run.

A start also checks `os_proc_available_memory()` before allocating guest RAM, and stops with a
message naming Settings → Hardware when the machine does not fit (`MemoryBudget`). The local engine
appends what it is doing to `Documents/ivm-engine.log` (`EngineLog`), so an instant close leaves a
last line behind.

Every translated block runs inside a C signal guard (`JITFaultGuard.c/.h`, called from
`JITFaultGuard.swift`): if generated code faults, the guard catches SIGSEGV, SIGBUS or SIGILL,
disables the translator and returns the signal to the worker, which lets the interpreter continue
from that block's starting PC. Fatal signals on any thread write `[crash] signal N at 0x…` and a
fault inside generated code writes `[jit-fault] signal N at 0x…` to the engine log before the
normal crash path runs; each launch logs the app build and iOS version. Start refuses a `boot.bin`
over 64 MB before reading it, and Restore reads the 208-byte snapshot header first, checks the
memory budget, and streams RAM into the machine one chunk at a time.

## Architecture

```
iVM/
  App/            iVMApp
  Design/         Theme (colour, radii, surfaces)
  Models/         MachineSpec, CreateDraft (wizard rules), VirtualMachine, VMLibrary
                  SnapshotStore — saved-state files and their index
                  RemoteCredentialStore — VNC passwords in the Keychain
  Engine/
    Core/         RV32Machine — RV32IMA CPU, bus, UART, timer, disc device
                  DiscImage — ISO 9660 + El Torito parser, boot-image architecture
                  MachineSnapshot — the saved-state format
                  JITSupport — runtime executable-memory probe
                  FirmwareImage — generated boot image
    QEMU/         QEMUEngine — UTM SE's QEMU x86-64 in-process (TCI)
                  QEMUFirmware — UEFI (edk2 pflash) or SeaBIOS
                  QEMUSpikeMedia — the test screen's installer ISO, sparse disk and efivars.fd
    ConsoleBuffer  byte stream → displayable text
    MachineSession thread, slices, input queue, lifecycle, remote mirror
  Remote/         RFBProtocol, RFBFramebuffer, RFBDes, RFBTransport, RFBKeysym
                  RemoteSession + RemoteProbe
  Views/          Library, MachineOverview (system, media, snapshots, Start),
                  CreateMachine (five pages), Console, ControlTips, RemoteDesktop,
                  MachineSettings, KeyCapture, About
```

`MachineSession` is engine-agnostic on purpose: it owns the thread, the console and the
state machine, and asks an engine to run a slice. Swapping in a QEMU engine means
implementing that one loop, not touching the UI.

Machine folders live in `Documents/iVM/<uuid>/`, visible in the Files app. `boot.bin`, `disc.img`
and `snapshots/` sit beside each other, so a saved state is a file you can copy out, not a private database.

## Getting the IPA

Push to `main`, open a pull request, or run the workflow by hand:

**Actions → Build iVM → Run workflow**

The run has two jobs:

1. `firmware` — assembles the RV32I image and **boots it** on a reference CPU, asserting
   the console output is exactly what the app should show.
2. `ipa` — generates the Xcode project with XcodeGen, builds for `iphoneos` with code
   signing disabled, and uploads `iVM-unsigned.ipa` as an artifact.

Tagging `v0.1.0` attaches the IPA to a GitHub Release.

Use the artifact from the run summary page — it needs no signing setup and no secrets.

## Installing it on your phone

| Tool | Notes |
|---|---|
| **TrollStore** | Drop the IPA in. Nothing is revoked, nothing expires. |
| **SideStore / AltStore** | Re-signs with your Apple ID; refresh every 7 days on a free account. |
| **Sideloadly** | Works over USB; good for a paid account (1 year per signing). |
| **Xcode** | `xcodegen generate`, open `iVM.xcodeproj`, pick your team, run. |

No capability, entitlement or provisioning change is needed — that is the point.

## Building locally

Requires Xcode 15 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen generate
open iVM.xcodeproj
```

The project file is generated, not committed — `project.yml` is the source of truth.

## Testing

There is no way to run SwiftUI on a Linux or Windows box, so the tests run where
the app can actually exist — on the macOS runner, in a simulator:

| Layer | How |
|---|---|
| CPU, bus, UART | `Tests/iVMTests` — a real Swift toolchain runs the firmware image, plus hand-assembled programs for wrapping, signed shifts and byte round trips |
| Whole app | `Tests/iVMUITests` — XCUITest creates a machine, opens the console, waits for the banner and asserts typed input echoes back |
| Visuals | The run attaches screenshots, exports them, and publishes them to the `ci-shots` branch |

```sh
xcodegen generate
xcodebuild test -scheme iVM -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Regenerating the firmware

The boot image is emitted by a reference implementation that runs the same program on a
CPU mirroring `RV32Machine.swift`:

```sh
python3 Tools/assemble_firmware.py          # rewrites FirmwareImage.swift
python3 Tools/assemble_firmware.py --check  # CI: assemble, boot, assert output
```

Change the program in `build_program()`, add bytes to `BANNER`, or drop in a completely
different RV32I image — the tool checks that it still boots before it writes the Swift.

## Roadmap

1. ~~Snapshot and restore machine state~~ — **shipped in 0.5.0**: registers, CSRs, timer and RAM to
   `snapshots/<uuid>.ivms`, restored paused. A saved machine survives force-quitting the app.
2. A measured interpreter: pre-decoded words, threaded dispatch, registers in locals.
3. virtio-blk, so a guest can keep files instead of reading a window.
4. Teleoperate: an outbound SSH or serial transport for the existing console.
5. An ARM64 engine, which is what makes ISO boot meaningful.

## Licence

MIT. See [LICENSE](LICENSE).
