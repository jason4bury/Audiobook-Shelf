<p align="center">
  <img src="assets/Audiobook-Shelf.png" alt="Audiobook Shelf icon" width="128">
</p>

# Audiobook Shelf

A player for audiobooks and audio dramas that remembers where you stopped.

![Version](https://img.shields.io/badge/version-v1.02-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Audiobook-Shelf)

## ✨ Features

Audiobook Shelf is a PowerShell/WPF player for the audiobooks and audio dramas on your PC or network drive. It shows them as a shelf of covers, plays them, and remembers where you stopped in every book, so you can pick any of them up again later. It only reads your folders: nothing in them is ever changed.

- **A shelf of covers**: each book's cover is any picture in its folder or its CD folders (`cover`, `folder` or `front` first, else the biggest), or else the picture inside its MP3 or M4A/M4B files; books with none get a plain cover with their title. Under each one is a bar and **New**, **45% heard · 2h 10m left** or **Finished**.
- **Remembers where you stopped** in every book, saved every few seconds, when you pause and when you close. Carrying on goes back 5 seconds first (you can change it), so you don't miss a word.
- **Continue listening**: the books you've started and not finished, the last one you played first. **All books** and **Finished**. **Show** picks everything, just audiobooks or just audio dramas.
- **Finds books by itself**: a folder of MP3, M4A, M4B, AAC, WMA, WAV or FLAC files is a book, played in the right order (01, 02 ... 10). Books split into `CD 1`, `CD 2` folders count as one book. Filed as `Author\Title` folders, the folder names give the author and title (or, with one Settings switch, `Company\Title`); narrators and the company that released a book come from the tags.
- **Audiobooks and audio dramas**: a book is an audio drama when its genre tag says drama, radio play or full cast, or when it's released by (or filed under) one of the names you list in Settings. **Edit details** sets any book either way, and fixes a missing narrator or company. Your files are never changed: these are kept in `book-details.json`.
- **Chapters**: each file is a chapter, and M4B books show the chapters inside them (with the free FFprobe). Click a chapter to jump to it.
- **The player**: play/pause, back and forward 30 seconds, previous and next chapter, a slider for the chapter, and the time left in the chapter and the whole book.
- **Speed** from 0.75x to 2x, keeping the voice's normal pitch.
- **Sleep timer**: 15, 30, 45 or 60 minutes, or the end of the chapter. The sound fades out, then it pauses and remembers where you were.
- **Book details**: cover, title, author, narrator, who released it, audiobook or audio drama, length and chapters, with Play / Carry on, Start again, Mark finished, Open folder, Remove and Edit details (also on a right-click menu on each cover).
- **Remove a book** from the shelf: its files stay where they are, and **Scan again** puts removed books back. Tick a box to move its files to the Recycle Bin too (never deleted outright).
- **Keys**: Space play/pause, Left/Right 30 seconds, Page Up/Down chapters, and your keyboard's media keys.
- **Starts quickly**: what it finds is kept, so only new or changed files are read again. Search (with a Clear button) in everything, or just the title, author, narrator or who released it; sort by who released it (grouped under each company's name), title, author, last played or recently added.
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About. It remembers the window's size and place, the speed and the volume.

## 🖼️ Screenshots

![Audiobook Shelf playing a book with chapters](docs/screenshots/main-window.png)

![Just the audio dramas](docs/screenshots/audio-dramas.png)

![The dark look](docs/screenshots/main-window-dark.png)

![Continue listening](docs/screenshots/continue-listening.png)

*The books in the screenshots are made up.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Optional: [FFmpeg](https://ffmpeg.org/) (for example `winget install Gyan.FFmpeg`). Its FFprobe reads the chapters inside M4B books and the files' tags; without it, Windows' own file details are used and each M4B plays as one chapter.

## 📦 Installation

1. Download `Audiobook-Shelf-v1.02.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Audiobook Shelf.cmd** in the unzipped folder. It makes an **Audiobook Shelf** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Audiobook Shelf.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Audiobook Shelf v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Audiobook Shelf.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1 -Colour '#RRGGBB'` draws the icon in the app's colour; it isn't part of the release.

## 🚀 Usage

1. Start Audiobook Shelf (the shortcut, the Start menu, or **Audiobook Shelf.cmd**).
2. The first time, click **Add a library folder** (or **Settings** > **Add folder**) and pick the folder your audiobooks are in. Add as many as you like.
3. Keep your books as `Author\Title` folders (`CD 1`, `CD 2` folders inside a book are fine).
4. Click a book to see its details and chapters; double-click it, or click **Play**, to start or carry on.
5. Close it whenever you like: next time, **Continue listening** has the book ready where you stopped.

**M4B books:** Windows won't play a file ending in `.m4b`, although it's the same kind of file as an `.m4a`. Audiobook Shelf gives Windows a second name for it ending in `.m4a` (a hard link, which takes no extra room) in `%LOCALAPPDATA%\Audiobook Shelf\Play`, and plays that. If the book is on another drive or a network drive, a copy is made there instead. These are tidied away when you close the app; your own file is never changed.

## ⚙️ Configuration

Everything is set in **Settings**: your library folders (Add folder / Remove folder), where `ffprobe.exe` is (found by itself if it's on your PATH), whether the first folder is the author or the company that released the book, the names whose releases count as audio dramas, how far back to go when you carry on, and the look (Light, Dark or the same as Windows). Settings stays open after Save.

**Where settings live:** your settings and where you stopped in each book are in `%APPDATA%\Audiobook Shelf\` (`settings.json`, `progress.json` and `book-details.json`). The list of books and the covers it keeps so it starts quickly are in `%LOCALAPPDATA%\Audiobook Shelf\`. They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them. Nothing is sent anywhere.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
