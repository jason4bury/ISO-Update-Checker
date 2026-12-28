# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.08] - 2026-12-28

### Added
- **F1** opens Help, like the other Home apps. The Help button says so when you point at it.

## [1.07] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Checking, Downloading, Windows and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.06] - 2026-12-26

### Changed
- Tidy-up behind the scenes: the places where the app quietly carries on after a harmless hiccup (for example a picture that isn't really a picture) are now explained in the code. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.05] - 2026-12-19

### Fixed
- A check no longer seems to hang when one project's server is slow. A release list now gets 15 seconds to answer (it was 60, tried twice), and a server that doesn't answer in time isn't tried a second time. Downloads keep their longer wait.
- Linux Mint and LMDE are checked from a second mirror (ftp.fau.de) when the kernel.org mirror doesn't answer.

### Changed
- When only a few images are left to check, the status line says which ones it is still waiting for an answer about.

## [1.04] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.03] - 2026-12-07

### Fixed
- The taskbar and title bar icon is sharp and full size: Windows now gets every size of the icon, not just the small one.

### Removed
- The hidden Colour setting in settings.json. The app always uses its Teal colour; Light, Dark and the same as Windows are unchanged.

## [1.02] - 2026-12-04

### Changed
- The question before Download ticked and Download all newer is easier to read: each image is a block of its own with its name in bold and numbered, the old file in grey and an arrow to the new file on the line below, so long names never wrap. A new version says which folder it goes in. The button says how many (Download 3).

## [1.01] - 2026-12-04

### Changed
- About now says what the app does in full: checking disc images for newer versions and downloading them.
- Help names every button: Look again, Check this one, Download page, Show in folder, Make the ISO, Open on UUP dump and Stop watching.

## [1.00] - 2026-12-04
First release.

### Added
- Checks disc images against each project's own release list: Ubuntu and its flavours, Debian, Arch, Fedora, FreeBSD, openSUSE, CentOS Stream, Linux Mint, Manjaro, KDE neon, Linux Lite, GParted, Clonezilla, Rescuezilla, Hiren's BootCD PE, OpenMediaVault, TrueNAS, XigmaNAS, Unraid, XCP-ng, VMware Tools, Daphile, Windows 10 and 11.
- Newer releases and new versions told apart; a new version is shown on the newest image only.
- Downloads named like the old file with the new version in, checksum checked as they come in, carried on after a stop; new versions go in a new version-named folder.
- Tick boxes on images with something newer, Download ticked (one at a time, in list order) and Untick all.
- One download at a time: more Downloads join a queue and come in the order you picked them, marked in the list, with the queue shown under the progress bar (move up, take out), and Pause / Resume (carries on from where it got to). Download all newer queues every newer release; old images to the Recycle Bin if you choose.
- Windows: build numbers checked against Windows Update (UUP dump), and Make ISO with UUP dump.
- A tab for each folder of images (sections, like ISO Library), with a heading inside each tab for each kind of image (the folder under it), and All showing every image under a heading for each folder.
- Each image shows when it was last checked.
- Marks images that look like they're in the wrong folder.
- Ignore / Stop ignoring for an image, left out of checks and downloads; Show > Ignored lists them.
- Clear buttons by the find, name and folder boxes; slim scroll bars; light, dark or the same as Windows; version in the title bar.
