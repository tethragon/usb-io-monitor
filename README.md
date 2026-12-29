# USB I/O & Kernel Write-Cache Monitor

A lightweight, zero-dependency, real-time TUI (Terminal User Interface) monitor for tracking **physical USB/SD write activity** alongside the **Linux Kernel Write Cache** — with one-key `sync` and Safe Eject.

## Table of Contents

- [Why This Exists (The Problem It Solves)](#why-this-exists-the-problem-it-solves)
- [Screenshots](#screenshots)
- [Key Features](#key-features)
- [Requirements](#requirements)
- [Installation & Usage](#installation--usage)
- [Keyboard Controls](#keyboard-controls)
- [Author](#author)
- [License](#license)
- [Contributing](#contributing)

## Why This Exists (The Problem It Solves)

If you have ever copied large files to a USB flash drive or SD card on Linux, you have probably experienced this frustrating behavior:

1. Your file manager (Nemo, Nautilus, Dolphin, Thunar) or `cp` races to **99% or 100%** in seconds.
2. Then it either **freezes at the very end** for minutes, or **closes the progress window** while the drive's LED is still blinking furiously.

This happens because the Linux kernel aggressively buffers disk writes in RAM (**Page Cache** — reported as `Dirty` and `Writeback` in `/proc/meminfo`) to keep the desktop responsive. While great for system performance, it creates a dangerous blind spot for removable media: **you can't easily tell whether your files are actually on the flash drive or still sitting in RAM.** Unplugging the drive too early leads to silent data corruption or broken filesystems.

**USB I/O & Cache Monitor** bridges this gap by showing you **both sides of the transfer in one clean dashboard**:

* How much data is still queued in RAM (`Dirty` / `Writeback`).
* The **actual physical read/write speed**, in-flight I/O queue, and write trend sparkline hitting your USB/SD devices.
* When it is truly safe to unplug — plus a single keypress to flush buffers or safely power off the drive.

## Screenshots

![USB I/O & Kernel Write-Cache Monitor Screenshot](assets/Screenshot_001.png)

![USB I/O & Kernel Write-Cache Monitor Screenshot](assets/Screenshot_002.png)

## Key Features

* **Real-Time Kernel Write Cache Card:** Tracks `Dirty` (queued in RAM) and `Writeback` (actively flushing to disk) from `/proc/meminfo` with dynamic status badges (`CLEAN`, `PENDING`, `FLUSHING`).
* **Physical Device Monitoring:** Reads directly from `/sys/block/*/stat` to display true hardware write/read speeds, in-flight I/O queue depth, session totals, and a 24-sample write trend sparkline.
* **Smart Cooldown Hysteresis:** Keeps a `SYNCING` status badge briefly after writes finish (or while kernel cache is still high) so you don't get fooled by brief pauses between write bursts.
* **Safe Eject & Instant Sync:**
  * Press `S` to run `sync` in the background without freezing the UI.
  * Press `1`–`9` to safely unmount all partitions and power off the corresponding drive via `udisksctl`.
* **Automatic Filtering:** Automatically excludes your root (`/`) system disk, virtual block devices (`loop`, `zram`, `dm-*`), and empty card readers.
* **Zero Flicker & Low Overhead:** Written in pure Bash using an atomic frame buffer, alternate screen mode, and zero-fork math inside the render loop.
* **24-bit TrueColor UI:** Modern Catppuccin Mocha–inspired palette with responsive layout (`72` to `124` columns).
* **Desktop-Friendly:** Can be launched directly from a desktop shortcut or file manager — it automatically detects and spawns your installed terminal emulator (`gnome-terminal`, `xfce4-terminal`, `mate-terminal`, `konsole`, `kitty`, `alacritty`, `xterm`, etc.).
* **No Root Required:** Runs completely as a standard user.

## Requirements

Most Linux distributions include everything out of the box:

* **Bash 5.0+** (uses `$EPOCHREALTIME` for millisecond-accurate throughput)
* `util-linux` (`lsblk`, `findmnt`)
* `udisks2` (`udisksctl` — required only for the `[1-9]` Safe Eject feature)
* A terminal emulator supporting **24-bit TrueColor** and **UTF-8** box-drawing characters

## Installation & Usage

### Option 1: Direct Download (GUI — No Git Required)

Since the script includes built-in terminal detection and auto-launching, you can download and run it directly from your Desktop or file manager:

1. Click on **`usb-io-monitor.sh`** in the file list above.
2. Click the **Download raw file** button (top-right of the code view) and save it to your Desktop or any preferred folder.
3. Make the script executable:
   * **Via File Manager (GUI):** Right-click `usb-io-monitor.sh` → **Properties** → **Permissions** → check **Allow executing file as program**.
   * **Or via Terminal:**
     ```bash
     chmod +x ~/Desktop/usb-io-monitor.sh
     ```
4. **Double-click** `usb-io-monitor.sh` and select **Run** (or **Run in Terminal**, depending on your desktop environment). The script will automatically detect your terminal emulator and launch in a properly sized window.

> **Tip:** On desktop environments where double-clicking a `.sh` file opens it in a text editor by default (e.g., GNOME Files / Nautilus), right-click the file and choose **Run as a Program**, or launch it from a terminal with `./usb-io-monitor.sh`.

### Option 2: Clone via Git (Terminal)

```bash
git clone https://github.com/tethragon/usb-io-monitor.git
cd usb-io-monitor
chmod +x usb-io-monitor.sh
./usb-io-monitor.sh
```

### Optional: Install Globally

```bash
sudo install -m 755 usb-io-monitor.sh /usr/local/bin/usb-io-monitor
```

Then run it from anywhere:

```bash
usb-io-monitor
```

## Keyboard Controls

| Key | Action |
| :--- | :--- |
| **`S`** | **Sync All** — Flushes all pending kernel write buffers to disk (`sync`) in the background |
| **`1`–`9`** | **Safe Eject** — Unmounts all partitions and powers off the selected drive via `udisksctl` |
| **`P`** | **Pause / Resume** — Freezes the live display for inspection |
| **`R`** | **Reset** — Clears session transfer counters, peaks, and sparklines |
| **`Q`** | **Quit** — Cleanly restores the terminal and exits |

## Author

**George Petrakis** — Creator & Program Architect

## License

Copyright (C) 2026 George Petrakis

This program is free software: you can redistribute it and/or modify it under the terms of the **GNU General Public License** as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

See the [LICENSE](LICENSE) file for the full license text.

## Contributing

Issues, feature suggestions, and pull requests are welcome! If you test it on a different Linux distribution or terminal emulator, feel free to share your feedback.
