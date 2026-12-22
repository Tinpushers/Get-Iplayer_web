# Changelog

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
