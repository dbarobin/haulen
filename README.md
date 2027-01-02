<div align="center">

<img src="assets/logo/haulen.svg" width="112" alt="">

# Haulen

**Haul it in, steady and quiet.**

[Download](#install) · [Sponsor](https://github.com/sponsors/dbarobin) · [Donate](https://ko-fi.com/robinwen) · [简体中文](README.zh-CN.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/main-en-dark.png">
  <img src="assets/screenshots/main-en-light.png" width="760" alt="Haulen's window with six downloads, the tag list and the speed gauge">
</picture>

</div>

Haulen is a download manager for the Mac. Paste a link, and it works out whether that is a file, a torrent or a video page. It is free, open source and native, with no account and no tracking.

## What it does

| | |
|---|---|
| **Files** | Several connections per download, continue after a restart, checksums, login for protected servers |
| **Torrents** | Magnet links and `.torrent` files, choose files before they start, seeding limits by ratio or time, port mapping over NAT-PMP and UPnP |
| **Video and audio** | Any site yt-dlp can read: choose quality, format and subtitles, or keep only the sound |
| **Tags** | Rules by kind, name, extension, domain or address. A tag can have its own folder, go to Finder as a tag, and add songs to Music |
| **Scheduler** | Paint a week of hours: everything, only downloads, only seeding, or off |
| **Smart Speed** | Slow down while Safari is in front, or at certain hours |
| **Search** | Look for media, or connect your own Jackett or Prowlarr over Torznab |

It also has a menu bar panel, a floating basket for links, Quick Look, and [browser extensions](browser-extension/README.md).

## Install

Haulen needs macOS 14 or later and runs on Apple silicon and Intel. Homebrew also installs aria2, which Haulen needs:

```sh
brew tap dbarobin/haulen https://github.com/dbarobin/haulen
brew install --cask dbarobin/haulen/haulen
```

Or download `Haulen-x.y.z.dmg` from the [latest release](https://github.com/dbarobin/haulen/releases/latest).

**First launch.** Haulen is not yet signed with a paid developer certificate, so macOS may stop it once. Open System Settings → Privacy & Security and choose **Open Anyway**.

## Engines

Haulen is the window. Three open source programs do the downloading, and the welcome screen helps you install them.

| Program | For | Where it comes from |
|---|---|---|
| [aria2](https://aria2.github.io) | Files and torrents | Homebrew, since aria2 publishes no build for macOS |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | Video pages, media search | Its official GitHub release, or Homebrew |
| [FFmpeg](https://ffmpeg.org) | Joining picture and sound, converting audio | The third-party [ffmpeg-static](https://github.com/eugeneware/ffmpeg-static) builds, or Homebrew |

What Haulen downloads itself is checked against its published SHA-256 before it is used. YouTube also needs a JavaScript runtime: `brew install deno`.

## Privacy and permissions

Haulen has no statistics, no account and no server. It connects to what you download, the search sources you turn on, your router for port mapping, and GitHub for engines and updates. Behind a VPN that answers DNS with made-up addresses, it looks up the real ones of torrent trackers at 1.1.1.1. aria2 only listens for commands on this Mac, with a new random secret each time. Passwords are in your Keychain.

| Permission | When |
|---|---|
| Notifications | The first time a download finishes or fails |
| Local network | For port mapping, or if you turn on LPD |
| Automation (Music) | If a tag adds songs to Music |
| Full Disk Access | Only to read Safari's sign-in for video sites. Other browsers do not need it |

## Good to know

- **Proxies** cover files, web trackers and video. aria2 always contacts torrent peers directly.
- **VPNs.** Haulen asks all trackers of a torrent itself and passes the peers to aria2, which misreads them behind some VPNs. Some VPNs also accept connections for peers that are not there, so Haulen checks which ones answer and can fetch the file list of a magnet link itself. Peers are still slower to reach that way.
- **µTP** and BitTorrent v2-only torrents are not supported by aria2.
- **Port is mapped** means your router agreed. Haulen has no server that could test the port from outside.
- **DRM-protected media** cannot be downloaded.
- **Tested on** macOS 27.3 with Apple silicon. [Reports](https://github.com/dbarobin/haulen/issues) from older systems and Intel Macs are welcome.

Please download only what you have the right to.

## Contributing

Found a bug? [Open an issue](https://github.com/dbarobin/haulen/issues). To build Haulen yourself, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Support

If Haulen helps you, you can [sponsor me on GitHub](https://github.com/sponsors/dbarobin) or [buy me a coffee on Ko-fi](https://ko-fi.com/robinwen).

## License

[MIT](LICENSE). aria2, yt-dlp and FFmpeg are separate programs under their own licenses.
