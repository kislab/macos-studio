## OS Studio 1.28.0 — Rescue drives with the rescue stick

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.28.0/OS-Studio-1.28.0-Universal.dmg)** · **[Website](https://osstudio.shop/)**

- **Rescue stick with OSStudio Revive:** OS Studio creates a USB stick that starts Intel Macs and PCs (with UEFI) straight into a simple rescue program (in German). The faulty drive is only read, and interrupted rescues can be continued.
- **Starts like its own app:** its own start animation, a setup assistant (resolution, text size, keyboard, internet) and then only the rescue program, no desktop.
- **Remote rescue:** if the screen or keyboard is broken, control the whole rescue from OS Studio. A Wi-Fi network for this can be stored on the stick when creating it. The computer appears in all locations until one of them takes it.
- **Six rescue methods and all common formats:** reads APFS, HFS+, FAT32, ExFAT, NTFS, ext, XFS, Btrfs and more. The target is an ExFAT drive.
- **“Data rescue” tab in the workshop:** all rescues of the location with progress and result. “Open data” shows the rescued files.
- **Own login per stick:** sticks only see their own reports and orders and can be locked.

The workshop server needs the migrations `1766400000_rescue.js` (reports), `1766500000_rescue_remote.js` (remote rescue), `1766600000_rescue_assign.js` (assignment to a location), `1766700000_rescue_delete.js` (deleting remotely) and `1766800000_rescue_central.js` (reports without a location, unlocking remotely) and `1766900000_rescue_checks.js` (check reports) from `server/pb_migrations` once. The stick is based on [SystemRescue](https://www.system-rescue.org/).

Universal for Intel and Apple Silicon, macOS 13 or later. Build 112.
