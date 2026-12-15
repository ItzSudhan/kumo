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
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/home.jpg" alt="Kumo's Home screen" width="900">
</p>

## Features

- **Wallpaper browser** with a featured hero, carousels, search and topic chips (Anime, Games, Japan, Space and more). Hover any card to preview it, then click **Download & Set** in 4K or HD.
- **Live lock screen (macOS 26+)**. Video wallpapers are also handed to macOS as a native Aerial, so the system itself plays them live on your lock screen and as you unlock.
- **Desktop widgets** in Liquid Glass, 15 of them: clock, calendar (with dots on busy days), Up Next with today's and tomorrow's events, reminders you can tick off, weather, wallpaper controls, Now Playing for any app (Spotify, Apple Music, YouTube in your browser, podcasts and more), photo frame, world clock, countdown, sticky note, battery, CPU and memory, network speed and storage. Drag them anywhere. Pick Liquid Glass, Clear Glass, Frosted or no background, three sizes and a tint (including **Match wallpaper** and **Match album art**), and have them fade back or hide while you work in an app. Right-click any widget to give it its own style, tint and size. Now Playing has compact, album-art-background and text-only layouts.
- **Bring your own** MP4, MOV, GIF or image files. Drag them onto the window.
- **Built to save battery**:
  - Each video is converted once into a copy sized for your display (HEVC, a few seconds), so a 4K file isn't decoded for a smaller screen. That roughly halves the video work.
  - The frame rate you pick is baked into that copy, so skipped frames are never decoded.
  - On battery it can switch to 1080p at 24 fps, or pause.
  - Silent wallpapers skip AVPlayer entirely: compressed frames go straight to the screen and are decoded in hardware just in time, so playback never depends on the audio system.
  - Playback pauses when the screen is locked or asleep, when windows cover the desktop (including a maximized window that leaves only the menu bar showing), when you're away from the Mac, and in Low Power Mode.
  - About 35 to 45 MB of memory in the menu bar. The gallery window is built when you open it and released when you close it, images are decoded at the size they're shown, and Kumo doesn't open the gallery when it starts at login.
- Multiple displays, every Space, sits below your desktop icons and lets clicks through.
- **Make it yours** in Settings: Fill, Fit or Stretch scaling, dim the wallpaper so icons stay readable, sound with volume, frame rate (Original, 60, 30, 24 or 15 fps), playback speed, all displays or just the main one, Dock icon, start quietly in the menu bar, default download quality, and storage cleanup.
- Favorites, shuffle, auto-rotate (every 15 minutes to once a day, from all wallpapers or favorites only), launch at login and a menu bar menu.
- **Automatic updates** from GitHub Releases.

## Install

1. Download [**Kumo.dmg**](https://github.com/ItzSudhan/kumo/releases/latest/download/Kumo.dmg) and open it.
2. Drag **Kumo** onto the **Applications** folder in the window. Updates need it to live there. (Prefer a zip? [**Kumo.zip**](https://github.com/ItzSudhan/kumo/releases/latest/download/Kumo.zip) works too.)
3. Open it. Kumo isn't notarized by Apple yet, so the first launch is blocked. Allow it once with either of these:
   - **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Kumo, or
   - in Terminal: `xattr -dr com.apple.quarantine /Applications/Kumo.app`

Kumo lives in the menu bar. Close the window any time and reopen it from the menu bar icon.

**Requirements:** macOS 14 Sonoma or later. The live lock screen needs macOS 26 or later. Universal build for Apple silicon and Intel.

## How the live lock screen works

macOS doesn't let apps draw on the lock screen. From macOS 26 on, the lock screen always shows the desktop wallpaper, and Apple's Aerial wallpapers are videos the system plays live. So Kumo registers your video as an extra Aerial:

1. The video is converted to HEVC (video only) and saved next to Apple's Aerials in `~/Library/Application Support/com.apple.wallpaper/aerials/videos/`. The loop is rotated to start one second in, because macOS uses a clip's first frame as its still image and first frames are often blurry transitions.
2. It is added to an Aerial catalog under a **Kumo** category. On macOS 27 Kumo writes its own catalog (Apple's list plus the Kumo entry) and points the system at it with the `com.apple.wallpaper.aerial` preferences `AerialManifestLocalPathOverride` and `AerialManifestForceLocal`.
3. The system wallpaper is set to that Aerial and the wallpaper service is restarted.

macOS plays Aerials live on the lock screen but freezes them to a still on the desktop to save power, so Kumo keeps playing the video on your desktop itself.

Everything is reversible. Your original settings are backed up to `~/Library/Application Support/Kumo/Backups`, and picking a GIF or image, deleting the wallpaper, turning off **Live Lock Screen** in Settings, or clicking **Restore Original Wallpaper** removes every change. If you pick another wallpaper in System Settings, Kumo steps aside instead of switching it back. GIFs and still images put a high-resolution still on the lock screen instead.

No admin password, private frameworks or system file edits are involved. Only files in your own user Library.

## Automatic updates

Kumo checks this repo's [latest release](https://github.com/ItzSudhan/kumo/releases/latest) at launch and every 6 hours. When there's a newer version it downloads `Kumo.zip` in the background, checks it against `Kumo.zip.sha256`, confirms it's a valid Kumo build, and shows **Restart to update** in the top bar and menu bar. You can turn automatic downloads off or check manually in **Settings → Updates**.

## Build from source

You need Xcode 16 or later (Swift 6 toolchain).

```bash
git clone https://github.com/ItzSudhan/kumo.git
cd kumo
./build.sh            # builds build/Kumo.app (universal)
./build.sh --install  # also copies it to /Applications and launches it
```

`swift run` works for quick iteration, but some features (launch at login, updates) need the `.app` bundle.

## Releasing

```bash
scripts/release.sh 1.1.0 "What's new in this version"
```

This bumps `VERSION`, builds, zips `Kumo.app`, writes the SHA-256 checksum, makes a drag-to-Applications `Kumo.dmg`, tags `v1.1.0`, pushes, and publishes a GitHub Release with `Kumo.dmg`, `Kumo.zip` and `Kumo.zip.sha256`. Every installed copy picks it up automatically. Requires the [GitHub CLI](https://cli.github.com) (`gh auth login`).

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

No accounts, analytics or tracking. Kumo only talks to `motionbgs.com` (browsing and downloads, with a `Kumo/1.0` user agent), `api.github.com` / `github.com` (update checks) and, if you turn on the Weather widget, `open-meteo.com` (it receives only the city you type). Calendar events, reminders and photos are read on your Mac and never sent anywhere.

## Credits

The Now Playing widget reads macOS media info using the approach from [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). Online wallpapers come from [MotionBGs](https://motionbgs.com). Their artwork belongs to its creators and is for personal use. Kumo is not affiliated with MotionBGs or Apple.

## License

[MIT](LICENSE)
