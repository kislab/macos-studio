## OS Studio 1.29.0 — Software problems: a more thorough Mac check

**[Download the app (DMG)](https://github.com/kislab/macos-studio/releases/download/v1.29.0/OS-Studio-1.29.0-Universal.dmg)** · **[Website](https://osstudio.shop/)**

The Werkstatt "Software problems" check now inspects the connected customer Mac more thoroughly — still read-only, nothing is changed:

- **Battery:** condition, cycle count and maximum capacity (laptops).
- **Memory:** detects heavy swapping (too little RAM → slow).
- **Temperature:** reports CPU thermal throttling (dust, fans, cooling).
- **Device management (MDM):** warns when a second-hand Mac is still enrolled.
- **Failing background services** and third-party **system extensions**.
- **System clock** (a wrong date breaks updates and secure connections) and **long uptime** without a restart.

Also more robust: network-dependent checks (such as the update query) now have a hard time limit and can no longer stall the check.

Universal for Intel and Apple Silicon, macOS 13 or later. Build 115.
