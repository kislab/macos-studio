## OS Studio 1.28.0 — Rescue drives with the rescue stick

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.28.0/OS-Studio-1.28.0-Universal.dmg)** · **[Website](https://osstudio.shop/)**

- **Rescue stick with OSStudio Revive:** OS Studio creates a USB stick that starts Intel Macs and PCs (with UEFI) straight into a simple rescue program (in German). The faulty drive is only read, and interrupted rescues can be continued.
- **Starts like its own app:** its own start animation, a setup assistant (resolution, text size, keyboard, internet) and then only the rescue program, no desktop.
- **“Data rescue” tab in the workshop:** all rescues of the location with progress and result. “Open data” shows the rescued files.
- **Own login per stick:** sticks can only send reports and can be locked.

For the reports, the workshop server needs the migration `server/pb_migrations/1766400000_rescue.js` once. The stick is based on [SystemRescue](https://www.system-rescue.org/).

Universal for Intel and Apple Silicon, macOS 13 or later. Build 112.
