# Changelog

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
