## OS Studio 1.33.0 — Full-screen status window on the customer Mac

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.33.0/OS-Studio-1.33.0-Universal.dmg)** · **[Website](https://osstudio.shop/)**

- **Native full-screen window:** as soon as the customer runs the command, a window in OS Studio’s look opens on their Mac. It shows the live state — *registered*, *check running* (with the selected areas), *finished* — and at the end *“This Mac is clean”* with a close button. Findings are **not** shown there; they stay with the workshop.
- **No install:** the window is a small signed program (~250 KB) downloaded once from the latest release and launched. Nothing stays on the customer Mac.
- **Password via a dialog:** the customer’s Mac password (only for the deeper, read-only checks) is now asked through its own dialog, so it also works behind the full-screen window. Without a password only the few deep checks are skipped.

It still only reads and changes nothing.

Universal for Intel and Apple Silicon, macOS 13 or later. Build 123.
