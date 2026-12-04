<p align="center">
  <img src="assets/ISO-Update-Checker.png" alt="ISO Update Checker icon" width="128">
</p>

# ISO Update Checker

Checks your folder of disc images for newer versions and downloads them, checksum checked.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/ISO-Update-Checker)

## ✨ Features

ISO Update Checker is a PowerShell/WPF tool that keeps a folder of disc images up to date. It looks through your folders of ISOs, checks each one against the project's own release list (the same place you'd download it from), and downloads the new ones for you, checksum checked and named the way you name them.

- **Checks against the source**: Ubuntu and its flavours, Debian, Arch, Fedora, FreeBSD, openSUSE, CentOS Stream, Linux Mint, Manjaro, KDE neon, Linux Lite, GParted, Clonezilla, Rescuezilla, Hiren's BootCD PE, OpenMediaVault, TrueNAS, XigmaNAS, Unraid, XCP-ng, VMware Tools, Daphile, and Windows 10 and 11. No accounts, keys or paid services.
- **Newer release or new version**: a newer release of a version you have (Ubuntu 24.04.5 for 24.04.4) and a whole new version (26.10 when your newest is 26.04) are told apart. A new version is shown on your newest image only, and not when you already have it.
- **Your naming kept**: `kubuntu-24.04.4-desktop-amd64.iso` becomes `kubuntu-24.04.5-desktop-amd64.iso`, `Windows_11_25H2_26200.7171.iso` becomes `Windows_11_25H2_26200.7462.iso`. A new version goes in a new folder beside the old one when your folders are named by version (`26.04` then `26.10`).
- **Checksum checked**: the SHA-256 (or SourceForge's MD5) the project publishes is checked as the file comes in, and a file that doesn't match is thrown away. A stopped download carries on from where it got to.
- **Windows with UUP dump**: Windows 10 and 11 images are checked by build number against Windows Update, and an up-to-date ISO can be made from Microsoft's own update files with the free UUP dump tools.
- **Sections**: each folder of images gets a tab of its own (Linux, Windows, NAS ...), like ISO Library. Inside a tab each kind of image has a heading of its own, from the folder under it (Linux\Kubuntu, Linux\Debian ...), and All shows every image under a heading for each folder.
- **Wrong folder?**: files that look out of place are marked, such as Ubuntu Budgie in the Ubuntu MATE folder.
- **Ignore**: leave an image out of checks and downloads (an old version you want to keep as it is). It shows faded, and Stop ignoring brings it back.
- **Tick and download**: tick the images you want and press **Download ticked**: they come in one at a time, in the order they are listed.
- **One at a time, in order**: press Download on several and they queue up, coming in the order you picked them; the list shows which is downloading now and which are waiting, and the queue under the progress bar lets you move one up or take it out. **Pause** holds the downloads and **Resume** carries on from where they got to. **Download all newer** queues every newer release and can move the old ones to the Recycle Bin.
- Light, dark or the same as Windows, and it remembers its window.

## 🖼️ Screenshots

![ISO Update Checker main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.

## 📦 Installation

1. Download `ISO-Update-Checker-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **ISO Update Checker.cmd** in the unzipped folder. It makes a **ISO Update Checker** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start ISO Update Checker.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\ISO Update Checker v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\ISO Update Checker.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start ISO Update Checker (the shortcut, the Start menu, or **ISO Update Checker.cmd**).
2. **Add folder...** and pick the folder you keep your disc images in (folders inside it are looked through too).
3. It checks every image it knows. Pick one marked **Newer** or **New release** to see what's out, then **Download**: check the name and folder, and choose whether the old one goes to the Recycle Bin.
4. For Windows, **Make ISO with UUP dump...** picks the language and editions and opens UUP dump's window, which downloads the files and builds the ISO (it asks for administrator rights, needs about 20 GB free and takes a while). The app names the ISO your way and puts it in the folder when it's ready.

Images it can't check (ESXi needs a Broadcom sign-in, Office and old Windows aren't updated, your own discs) show as **Not checked**, with the reason on the right. **Help** explains everything.

> UUP dump is a third-party service. If it's busy, or Microsoft changes something, a Windows build can fail: try again later.

## ⚙️ Configuration

**Where settings live:** everything ISO Update Checker stores is in `%APPDATA%\ISO Update Checker\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

`settings.json` holds your folders, the look and your UUP dump language and editions; `results.json` remembers the last check.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
