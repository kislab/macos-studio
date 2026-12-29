## OS Studio 1.32.2 — Customer command uses “https://”

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.32.2/OS-Studio-1.32.2-Universal.dmg)** · **[Website](https://osstudio.shop/)**

- **Error-free start:** the copyable customer command is now `curl -fsSL https://osstudio.shop/p | bash`. With the explicit `https://` there is no http→https redirect, so a “301 Moved Permanently” error page can no longer end up in the terminal — even if `-L` is dropped or lower-cased.

Pure bug-fix release over 1.32.1; otherwise unchanged.

Universal for Intel and Apple Silicon, macOS 13 or later. Build 122.
