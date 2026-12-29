## OS Studio 1.33.1 — password first, progress bar, location label

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.33.1/OS-Studio-1.33.1-Universal.dmg)** · **[Website](https://osstudio.shop/)**

Small refinements to the full-screen window on the customer Mac (from 1.33.0):

- **Password first:** the customer’s Mac password (only for the deeper, read-only checks) is now asked right at the start — before the full-screen window opens. Without it only the few deep checks are skipped.
- **Progress bar:** while the check runs the window shows a progress bar with a percentage.
- **Location label:** as soon as the workshop assigns the Mac to a location, the window reads *“Assigned to &lt;location&gt; — one moment please”*.

The location label needs the one-time database add-on `1767500000_software_assigned.js` (adds the “assigned” field).

Universal for Intel and Apple Silicon, macOS 13 or later. Build 124.
