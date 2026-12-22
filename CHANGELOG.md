# Changelog

## 1.0.2
- **Fix:** episode numbering and programme tagging never ran on Windows. TVmaze lists came back from Windows PowerShell 5.1 as a single item, so every lookup failed ("Cannot convert System.Object[] to System.Int32"). The build now tests the organiser on Windows PowerShell 5.1.
- **Video quality setting**: *Best available* (default: 1080p50 where iPlayer offers it, otherwise 720p50, at the highest bitrate), *720p HD* or *540p SD*, plus *Prefer smaller files* (25fps / lower-bitrate streams). It also applies to followed series.
- Each download shows the resolution it actually got, e.g. "Saved · 1080p".
- **New settings** under *Organising recordings*: turn sorting into programme/season folders on or off, and choose whether recordings already in the folder are renamed and moved too (off by default; only new downloads are touched, and they're filed alongside any existing folder for that programme).
- One-offs that iPlayer lists as a programme of their own but TV listings treat as a special of a series (e.g. "Smith and Jones: The Homemade Xmas Video", a special of *Alas Smith and Jones*) are now found and filed under that series, e.g. `Alas Smith and Jones (1984) [tvdbid-83246]\Season 00\Alas Smith and Jones - S00E01 - The Homemade Xmas Video.mp4`, so Jellyfin identifies them straight away.

## 1.0.1
- One-off programmes (a single recording with no series/episode number and no TV-listings match) are saved as `Season 01\Show - S01E01`, so Jellyfin no longer shows them under "Season Unknown".
- Unnumbered extras go in `Season 00` with proper S00Exx numbers, after any specials TVmaze already knows about.
- The iPlayer picture is now saved with each recording (used as the episode image), and for programmes media servers can't look up online it's also used as the programme's poster and background.

## 1.0.0
First public release.
- Search recent programmes and the whole iPlayer catalogue (box sets and older series).
- Download single episodes, a whole series, or every episode of a programme.
- Follow programmes so new episodes download automatically.
- Download bar on every page and a visual Downloads overview.
- Choose the recordings folder in Settings; optional Jellyfin rescan; optional password.
- Windows installer with "Full install" and "App only" options.
- Downloads interrupted by a restart resume automatically.
- Recordings are organised as `Show (Year) [tvdbid-N]\Season NN\Show - SxxEyy - Title.mp4`, so Jellyfin, Plex and Emby identify them reliably. Episode numbers come from TVmaze listings (matched by title), and specials, which iPlayer often numbers as ordinary episodes, go in `Season 00`. Earlier recordings are reorganised automatically.
