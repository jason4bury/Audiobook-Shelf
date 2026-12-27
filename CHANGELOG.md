# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.04] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Your books, The shelf, Playing and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.03] - 2026-12-26
### Changed
- Tidier code behind the scenes: each place where the app quietly steps past a small problem (such as a picture or setting it can't read) now says why. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.02] - 2026-12-25

### Changed
- **Help** now names every button: Add a library folder, Find it, Open folder, and -30s and +30s.

## [1.01] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.00] - 2026-12-10
First release.

### Added
- A shelf of covers for the audiobooks and audio dramas in your library folders (several allowed; only read, never changed), with a progress bar and New / NN% heard / Finished under each.
- Books found by folder: MP3, M4A, M4B, AAC, WMA, WAV and FLAC, played in name order; CD 1 / CD 2 folders count as one book; a single file in a library folder, or several M4Bs in one folder, are books of their own. Author\Title folders give the author and title (Author\Series\Title adds a series; a Settings switch reads the first folder as the company instead); otherwise they come from the tags. Narrator and the company that released it (publisher/label/copyright tags) from the tags.
- Covers from any picture in the book's folder or its CD folders (cover/folder/front first, else the biggest; JPG, PNG, BMP, GIF, WebP), else the picture inside the first of its audio files that has one (FFmpeg or Windows' own thumbnail), else a plain Sage cover with the title. Covers taken from files are kept in %LOCALAPPDATA%, never in your folders.
- Audiobook or audio drama for every book: from the genre tag (drama, radio play, full cast) or a list of names in Settings whose releases are audio dramas. Show: Everything / Audiobooks / Audio dramas.
- Remove from shelf (button or right-click a cover): the files stay where they are and Scan again puts it back; a tick box also moves its files to the Recycle Bin (never deleted outright). Its progress is forgotten.
- Sort by who released it (the default), grouped under company headings with Unknown company last.
- Edit details: change a book's narrator, who released it, and audiobook or audio drama; kept in book-details.json (your files aren't changed).
- Tabs: Continue listening, All books and Finished. Search with a Clear button, in everything or just the title, author, narrator or who released it; sort by released by, title, author, last played or recently added.
- Player: play/pause, back/forward 30 seconds, previous/next chapter, a chapter slider, time left in the chapter and the book, speed 0.75x-2x, volume and a sleep timer (15/30/45/60 minutes or end of chapter, fading out).
- Chapters: each file is a chapter; M4B chapters read with FFprobe if it's found (or set in Settings). Click a chapter to jump to it.
- Remembers where you stopped in every book (progress.json, saved every 5 seconds, on pause and on close) and carries on a few seconds back (5 by default). Mark finished / not finished and Start again.
- M4B playback through an .m4a hard link (or a copy on another drive) in %LOCALAPPDATA%\Audiobook Shelf\Play, tidied away on close.
- A library cache, so it starts at once and only reads new or changed files.
- Keys: Space, Left/Right, Page Up/Down, media keys, F1.
- Light, Dark or the same as Windows; Sage colour (#5F8A68, darker #4A6E52 behind white text); slim rounded scroll bars; Help; About; remembers the window's size and place, speed and volume.
