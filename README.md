<p align="center"><img src="assets/icon.png" width="88" alt=""></p>

<h1 align="center">get_iplayer Web</h1>

<p align="center">A friendly, modern front-end for <a href="https://github.com/get-iplayer/get_iplayer">get_iplayer</a> on Windows.<br>
Search BBC iPlayer, download episodes or whole box sets, and follow series so new episodes record themselves.</p>

<p align="center"><img src="docs/screenshots/search.png" width="800" alt="Searching for a programme"></p>

> **Unofficial.** get_iplayer Web is not made by, affiliated with or endorsed by the BBC or the get_iplayer project. It is for personal use in the UK, and you need a [TV Licence](https://www.tvlicensing.co.uk/) to watch or download BBC iPlayer programmes.

---

## What it does

- **Search everything on iPlayer**, including box sets and older series, with programme pictures and how many days each episode has left.
- **Download** a single episode, **a whole series**, or **every episode** of a programme with one click.
- **Follow a programme** and new episodes are downloaded automatically (it checks every 4 hours).
- **See what's going on**: a download bar on every page and a Downloads view with overall progress, speed, time left and a tile for every episode.
- **Works with Jellyfin, Plex and Emby**: recordings are organised the way media servers expect, with the programme's TVDB ID in the folder name so it's always identified correctly:
  ```
  Jonathan Creek (1997) [tvdbid-75033]\
      Season 01\Jonathan Creek - S01E01 - The Wrestler's Tomb.mp4   (+ .srt subtitles)
      Season 00\Jonathan Creek - S00E01 - The Black Canary.mp4      (specials)
  ```
  Episode numbers and IDs come from [TVmaze](https://www.tvmaze.com/) TV listings, so specials (which iPlayer often numbers as ordinary episodes) end up in Season 00. It can tell Jellyfin to rescan when something new arrives.
- **Runs in the background** on the PC that does the recording, starting with Windows. Use it from that PC, from any other PC in the house, or from your phone's browser.
- **Optional password** if other people share your network.

| Episodes of a box set | Downloads |
|---|---|
| ![Episode list with Download series buttons](docs/screenshots/episodes.png) | ![Downloads overview](docs/screenshots/downloads.png) |

## What you need

- Windows 10 or 11 (64-bit), or Windows Server 2016 or newer.
- **get_iplayer for Windows**. It does the actual downloading. Get the *Windows x64 setup* from the [get_iplayer releases page](https://github.com/get-iplayer/get_iplayer/releases/latest) and install it with the default options.
- A UK internet connection and a TV Licence.

## Install

1. **Install get_iplayer** (see above) if you haven't already.
2. **Download** `get_iplayer-web-setup-x.y.z.exe` from this project's [Releases page](../../releases/latest).
3. **Run it** and choose **Full install**.
   - Windows may show "Windows protected your PC" because the installer isn't code-signed. Click **More info → Run anyway**.
4. **Pick the folder for recordings.** If you use Jellyfin or Plex, choose the folder your TV library reads from.
5. Leave the port at **8190** unless something else uses it, and click **Install**.

That's it. get_iplayer Web opens in its own window, and there's a shortcut in the Start menu.

The first search takes a few minutes while it fetches the list of recent programmes from iPlayer. After that searches are quick.

### Using it from other PCs

On any other Windows PC in the house, run the same installer and choose **App only**. Enter the name or IP address of the PC that does the recording (for example `mediaserver` or `192.168.1.20`).

Phones, tablets and Macs don't need anything installed: open a browser and go to `http://<recording-pc-name>:8190`.

## Using it

| To... | Do this |
|---|---|
| Find something | Type in the search box. *Recently on TV* shows what's been broadcast lately. *On iPlayer* covers the whole catalogue, including box sets. |
| Download one episode | Press **Download** on it. |
| Download a whole series or box set | Press **Episodes** on the programme, then **Download series N** or **Download all**. |
| Get new episodes automatically | Press **Follow series** (or **Follow** in the episode list). See and remove them on the **Series** tab. |
| Grab something from a link | Paste an iPlayer link into the search box and press Enter. |
| Change where recordings go | ⚙ Settings → **Save recordings to** → **Browse…** |
| Make Jellyfin pick up new recordings straight away | ⚙ Settings → paste a Jellyfin API key (Jellyfin: Dashboard → API Keys). |
| Add a password | ⚙ Settings → **Set a new password**. Every device then needs to sign in once. |
| Choose the video quality | ⚙ Settings → **Video quality**. *Best available* (the default) gets 1080p where iPlayer offers it, otherwise 720p, always at the highest bitrate. Each download shows the resolution it got. |
| Control how recordings are named and filed | ⚙ Settings → **Organising recordings**. Sorting into programme/season folders is on by default; renaming recordings that were already in the folder is off unless you tick it. |

## Updating

Download the newest installer from [Releases](../../releases/latest) and run it. Your settings, followed series and download queue are kept. Downloads that were in progress carry on by themselves once it's back up.

If downloads start failing after the BBC changes something on iPlayer, **update get_iplayer** first. That's usually all that's needed.

## Uninstalling

Use **Settings → Apps → get_iplayer Web → Uninstall**. Your recordings are never deleted. You'll be asked whether to keep the settings and history as well.

## Troubleshooting

- **"This site can't be reached" from another PC.** Check the recording PC is on, and that you're using its correct name or IP address. The installer opens port 8190 in Windows Firewall for your local network only.
- **A programme you can see on iPlayer doesn't show up.** Copy its link from the iPlayer website and paste it into the search box.
- **Downloads fail.** Update get_iplayer, then press **Retry all failed** on the Downloads page.
- **Logs** are in `C:\ProgramData\get_iplayer-web\logs`. `server.log` covers the app, and there's one log file per download.
- **Settings and data** are in `C:\ProgramData\get_iplayer-web`. The background task is called *get_iplayer Web* in Task Scheduler.

## How it works

The installer adds a small web server, written in PowerShell, that runs as a background task under the SYSTEM account and listens on port 8190. Behind the scenes it runs get_iplayer for searching, downloading and following series, using its own get_iplayer profile in `C:\ProgramData\get_iplayer-web\profile`. To find older series and box sets, it also reads iPlayer's public search page. After each download it looks the programme up on TVmaze's free public API to correct episode numbering; set `"tvmaze": false` in `config.json` to turn that off. The app window is Microsoft Edge in app mode, pointed at that server.

## Building from source

The installer is built with [Inno Setup 6](https://jrsoftware.org/isinfo.php):

```
iscc /DAppVersion=1.0.0 installer\get_iplayer-web.iss
```

GitHub Actions builds it automatically on every push. Pushing a tag such as `v1.0.0` publishes a release with the installer attached.

To run the server without installing, use `powershell -File src\server.ps1 -ConfigPath config.json`. Your `config.json` needs at least `outputDir` and `port` set.

## Licence

[MIT](LICENSE). get_iplayer itself is a separate project licensed under GPL-3.0. get_iplayer Web runs it as a separate program and does not include or modify it.

"BBC" and "iPlayer" are trademarks of the British Broadcasting Corporation. They are used here only to describe what this software works with.
