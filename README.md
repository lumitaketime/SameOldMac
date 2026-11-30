<p align="center">
  <img src="Resources/AppIcon-1024.png" width="160" alt="SameOldMac icon">
</p>

<h1 align="center">SameOldMac</h1>

<p align="center">
  <b>Got the new PROLED MacBook Pro but want it to look like your old one?</b><br>
  SameOldMac hides the Dynamic Island by painting a classic MacBook Pro notch (or a black menu bar) into your wallpaper,<br>
  and can switch off the glowing Apple logo on the back.
</p>

<p align="center">
  <a href="../../releases/latest">Download</a> ·
  <a href="README.zh-TW.md">繁體中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  Made in Taiwan 🇹🇼 by <a href="https://github.com/lumitaketime">lumitaketime</a>
</p>

![Preview](docs/preview-en.png)

## Why I made this

This generation of MacBook Pro is wonderful: it's finally thin and light. But I didn't want everyone in the café staring at the glowing Apple logo on my lid, or everyone in the office noticing the Dynamic Island on my screen.

So I made SameOldMac to keep my new Mac looking like the old one, and I'm sharing it with anyone else who'd like to keep their new Mac low-key.

— [lumitaketime](https://github.com/lumitaketime), Taiwan

## Why it works

- **Black OLED pixels are off.** The black SameOldMac paints is exactly as dark as the area around the camera, so there is no visible edge.
- **It follows your wallpaper.** When you change wallpapers, switch Spaces, or plug in a display, SameOldMac makes a new copy for you.
- **Heights come from macOS, not guesses.** On the PROLED models the camera cutout sits lower and the menu bar is deeper than on the old notched models. SameOldMac reads the menu bar height and the safe-area inset (the bottom of the camera) from the system, so the island is always covered.
- **The notch is the real shape.** About 37 × 6.4 mm, matching the old 14″/16″ notch, with corner radii taken from a photo of the real thing ([comparison](docs/notch-compare-en.png)). It is sized from your panel's physical dimensions, so it looks right at every display scaling setting.

## Features

- **Three styles**
  - **① Classic notch, clear menu bar** (default): matches the transparent menu bar in current macOS
  - **② Classic notch, translucent menu bar**: adds the frosted menu bar of macOS 12–15, following light/dark mode
  - **③ Black menu bar**: the whole menu bar goes black and the island disappears
- **Turn off the glowing rear Apple logo.** Old MacBooks don't have one. SameOldMac uses [Apple's documented method](https://support.apple.com/en-us/149248). macOS asks for your admin password; the app never sees it.
- **Keeps dynamic wallpapers dynamic.** Time-of-day and light/dark HEIC wallpapers still change after processing.
- **Works with video (aerial) wallpapers too.** These can't be edited, so SameOldMac leaves them alone and draws the notch on a click-through overlay that sits just above the wallpaper and below every window. You can also choose to always use the overlay.
- **Respects your wallpaper settings:** fill, fit, stretch, and center.
- **One-click restore.** Pausing or quitting puts your original wallpaper back. Your original files are never modified.
- **Hide the menu bar icon.** Nothing in the menu bar gives it away.
- **Hide the macOS 27.3 security indicator.** The blue stack-and-cursor icon with a number that can sit in the Dynamic Island (see below) can be switched off and back on from the menu.
- **Display measurements:** menu bar height, camera position, and black band height, so you can check the numbers.
- Fine-tune the height and notch width. Built-in display only by default. Launch at login. English, Traditional Chinese and Japanese.

## Install

### Download

1. Download **SameOldMac.dmg** from [Releases](../../releases/latest), open it, and drag **SameOldMac** into **Applications**.
2. On first launch macOS will block it, because the app isn't signed with a paid Apple Developer ID. Go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**.
3. A small notched-screen icon appears in the menu bar, and SameOldMac is now running.

### Build from source

Requires macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/lumitaketime/SameOldMac.git
cd SameOldMac
bash scripts/build-app.sh --install
```

## Using it

**Click the menu bar icon** for the quick panel:

- **Hide Dynamic Island**: the one switch you need. It's on from the start.
- **Style**: tap a thumbnail: *Classic notch*, *Notch + frosted*, or *Black menu bar*.
- **Turn off the logo light**: switches the glowing Apple logo on the back off or on (asks for your admin password).
- **⚙ Settings** opens the settings window. **Quit** puts your original wallpaper back.

**Settings window**

| Page | What's there |
|---|---|
| General | Hide Dynamic Island · Launch at login (turned on automatically the first time) · Also apply to external displays · Hide the menu bar icon · Language (Automatic / 繁體中文 / English / 日本語) |
| Appearance | Style · Height (raise 2–4 pt if an edge of the island shows) · Notch width (automatic = the old notch's real width) |
| Low-key | Turn off the glowing Apple logo · Hide the security indicator in the island · Review which apps have that permission |
| Advanced & About | Lock screen notch · Compatibility mode (overlay only) · Display measurements (copyable) · Regenerate · Open wallpaper folder · Version, credits and license |

If you hid the menu bar icon, open SameOldMac again from Applications or Spotlight to bring the panel back.

## What can still give it away

- **An expanded Dynamic Island.** Live Activities such as music, AirDrop, and calls grow the island, and macOS draws them on top of the wallpaper.
- **The fake notch may be slightly taller than the old one.** Width and corners match, but it has to reach below the lower camera.
- **Full-screen apps, an auto-hidden menu bar, and Reduce Transparency.** In these cases the wallpaper isn't visible behind the menu bar.
- **Black menu bar style on a video wallpaper** uses the overlay, and macOS may still pick dark menu bar text for a light video. The classic notch styles don't have this problem.
- Hardware differences such as the touchscreen and the lighter body 😉
- The Apple logo setting applies to every user account on the Mac and carries over when you migrate to a new Mac.

## Known issues

- **The lock screen.** Regular app windows can't appear on the lock screen, so SameOldMac uses an undocumented macOS method to place the notch above it (Settings › Advanced › "Show the notch on the lock screen too", on by default). It works with video wallpapers, shuffled photos and Compatibility mode too. The first login screen after a restart can't be covered, because SameOldMac isn't running yet. If a future macOS removes this method, the option turns itself off; then use a still or dynamic (.heic) wallpaper, which has the notch built into the image.
- **The menu bar's white gradient.** On light wallpapers, recent macOS adds a white gradient under the menu bar for legibility. It sits on top of the wallpaper, so black that's composited into the wallpaper turns gray. SameOldMac always draws the notch on the very top layer as well, so the notch stays pure black. The black and translucent menu bar styles can still look grayish on light wallpapers; there is no fix for that yet.
- **The Dynamic Island's glow can't be covered.** On dark wallpapers macOS draws a faint bluish outline around the island so it stays visible. macOS draws it above every app window; even at the highest window level an app can use, SameOldMac's notch stays underneath, and there is no setting to turn it off. Live Activities shown inside the island can't be hidden either.
- **A blue icon with a number inside the island.** This is the transparency indicator macOS 27.3 added for **System & App Protection Override**: it appears while an app with that permission (for example Logi Options+ or Hidden Bar) is controlling other apps, and clicking it lists those apps. It is drawn above all app windows, so the notch can't cover it. Two ways to deal with it:
  1. **Remove apps you don't need** from System Settings › Privacy & Security › System & App Protection Override (the apps may lose features that depend on it).
  2. **Hide the indicator** in *Settings › Low-key › Hide the security indicator in the island*. This uses the publicly documented flag `AX_TRANSPARENCY_INDICATOR` (`/Library/Preferences/FeatureFlags/Domain/TCC`), needs your admin password and a restart, and can be undone by turning the switch off. It doesn't revoke any permission; you just won't be reminded, so review the list first. It's an undocumented internal flag and a future macOS update may change or remove it.
- **The top-layer notch is wider than the island.** A menu bar icon that ends up right next to the centre can be covered. Narrow it with *Notch width*, or use fewer menu bar icons.

## How it works

1. `NSWorkspace.desktopImageURL(for:)` reads the current wallpaper.
2. `NSScreen.safeAreaInsets`, the menu bar height, and `auxiliaryTopLeftArea/RightArea` locate the camera. `CGDisplayScreenSize` converts the old notch's physical size into points.
3. Core Graphics composites the wallpaper at screen resolution, the same way macOS scales it, then draws the notch or band. Dynamic wallpapers are processed frame by frame, and their `apple_desktop` metadata is preserved.
4. `setDesktopImageURL` applies the result. A light check runs every 2 seconds, because macOS has no public "wallpaper changed" notification.
5. Apple logo: `defaults write com.apple.CoreBrightness LEBacklightMode -int 0` with admin rights (`defaults delete` to restore).

## Compared with existing tools

| | Open source | Classic notch | Dynamic wallpapers | Apple logo switch |
|---|---|---|---|---|
| [TopNotch](https://topnotch.app) | ✗ (free) | ✗ | ✓ | ✗ |
| [no_notch](https://github.com/box-kr/no_notch) | ✓ | ✗ | – | ✗ |
| **SameOldMac** | ✓ | ✓ | ✓ | ✓ |

## Command line

```bash
SameOldMac.app/Contents/MacOS/SameOldMac --render input.jpg output --size 3024x1986 --band 44 --mode classicNotch
SameOldMac.app/Contents/MacOS/SameOldMac --inspect wallpaper.heic
```

## Contributing

Issues and pull requests are welcome. Every push is built and tested on macOS by GitHub Actions. Pushing a `v*` tag (for example `v0.1.0`) publishes a release with the DMG and ZIP.

## License

Made by [lumitaketime](https://github.com/lumitaketime) in Taiwan 🇹🇼

- **Source code:** [MIT License](LICENSE)
- **App icon, images and documentation:** [CC BY 4.0](LICENSE-CC-BY.md). Credit: *SameOldMac by lumitaketime*
- The lock screen notch technique is based on [Lakr233/SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (MIT)
