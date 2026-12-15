<p align="center">
  <img src="docs/icon.png" width="128" alt="Kumo icon">
</p>

<h1 align="center">Kumo</h1>

<p align="center">
  <b>Live wallpapers for macOS.</b> 10,000+ anime, aesthetic and game wallpapers,<br>
  and a <b>live lock screen</b> on macOS 26 and later. Native Swift, tiny on battery.
</p>

<p align="center">
  <a href="https://github.com/ItzSudhan/kumo/releases/latest/download/Kumo.dmg"><b>Download Kumo</b></a>
  ·
  <a href="https://github.com/ItzSudhan/kumo/releases">Releases</a>
  ·
  <a href="#install">Install</a>
</p>

<p align="center">
  <img src="docs/home.jpg" alt="Kumo's Home screen" width="900">
</p>

## Install

1. Download [**Kumo.dmg**](https://github.com/ItzSudhan/kumo/releases/latest/download/Kumo.dmg), open it and drag **Kumo** into **Applications**.
2. Kumo isn't notarized yet, so macOS blocks the first launch. Run this once in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Kumo.app
   ```

   Or go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Open Kumo. It lives in the menu bar.

Needs macOS 14+ (live lock screen needs macOS 26+). Universal: Apple silicon and Intel.

## Features

- **10,000+ wallpapers** to browse, search and preview, downloadable in 4K or HD.
- **Live lock screen** on macOS 26+.
- **15 desktop widgets** in Liquid Glass: clock, calendar, reminders, weather, Now Playing, battery, system stats and more.
- **Your own files**: drop in MP4, MOV, GIF or images.
- **Easy on battery and memory**: videos are re-encoded to fit your display, and playback pauses when the desktop is hidden, you're away, or in Low Power Mode. About 40 MB in the menu bar.
- Multiple displays, favorites, shuffle, auto-rotate, launch at login.
- **Automatic updates** from GitHub Releases.

## How the live lock screen works

macOS 26+ plays Apple's Aerial wallpapers live on the lock screen. Kumo adds your video as an extra Aerial (stored in your user Library, no admin access needed) and sets it as the system wallpaper. Everything is backed up and reversible from **Settings → Restore Original Wallpaper**.

## Build from source

Needs Xcode 16+.

```bash
git clone https://github.com/ItzSudhan/kumo.git
cd kumo
./build.sh --install   # builds, copies to /Applications and launches
```

Release with `scripts/release.sh 1.5.0 "notes"` (needs the [GitHub CLI](https://cli.github.com)). It builds, publishes `Kumo.dmg` and `Kumo.zip`, and installed copies update automatically.

## Project layout

```
Sources/Kumo/
  KumoApp.swift      App entry, menu bar menu
  Engine/            Desktop windows and pausing (WallpaperEngine), library and imports,
                     video/GIF playback, lock screen still (SystemWallpaper),
                     live lock screen (NativeAerial), auto-updater (Updater)
  Online/            MotionBGs client (listing, search, paging) and download store
  Widgets/           Desktop widgets (glass windows, clock, calendar, battery, system stats)
  UI/                Top bar and tabs, Home, Explore, Library, shared cards, Settings
Resources/           Info.plist and the app icon
Helpers/             Now Playing reader (KumoNowPlaying.m), loaded into /usr/bin/perl
scripts/             release.sh, make_icon.swift
```

## Privacy

No accounts or tracking. Kumo only talks to `motionbgs.com` (wallpapers), GitHub (updates) and `open-meteo.com` (Weather widget, if enabled). Calendar, reminders and photos never leave your Mac.

## Credits

Now Playing uses the approach from [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). Wallpapers come from [MotionBGs](https://motionbgs.com) and belong to their creators. Kumo is not affiliated with MotionBGs or Apple.

## License

[MIT](LICENSE)
