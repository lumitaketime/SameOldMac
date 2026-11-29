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
- **Tidy menu bar icons.** A built-in Hidden Bar-style divider: ⌘-drag icons to the left of “│” and collapse them off-screen, so they don't spill into the Dynamic Island.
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

## Menu

| Item | What it does |
|---|---|
| Disguise as old Mac | On/off (⌘E) |
| Style | Classic notch (clear) / Classic notch (translucent) / Black menu bar |
| Height adjustment | Raise or lower the notch and menu bar band. Add 2–4 pt if an edge of the island still shows. |
| Notch width | Auto (old notch's physical width) or a fixed size |
| Rear Apple logo | Turn glow off / Restore default |
| Also apply to external displays | Off by default |
| Restore original wallpaper on quit | On by default |
| Tidy menu bar icons | Hidden Bar-style divider: ⌘-drag icons left of “│” to hide them; collapses again after 15 s |
| Hide SameOldMac's icon… | Hides SameOldMac's own icon. Open SameOldMac again from Applications or Spotlight to bring it back. |
| Launch at login | Move the app to Applications first |
| Notch on top | Draws the notch above the menu bar and the island (on by default) |
| Always use overlay | Never change the wallpaper; draw the notch on an overlay instead |
| Language · 語言 · 言語 | Automatic / 繁體中文 / English / 日本語 |
| Display measurements… | Shows the measured values and lets you copy them |
| About SameOldMac | Version, credits and license |

## What can still give it away

- **An expanded Dynamic Island.** Live Activities such as music, AirDrop, and calls grow the island, and macOS draws them on top of the wallpaper.
- **The fake notch may be slightly taller than the old one.** Width and corners match, but it has to reach below the lower camera.
- **Full-screen apps, an auto-hidden menu bar, and Reduce Transparency.** In these cases the wallpaper isn't visible behind the menu bar.
- **Black menu bar style on a video wallpaper** uses the overlay, and macOS may still pick dark menu bar text for a light video. The classic notch styles don't have this problem.
- Hardware differences such as the touchscreen and the lighter body 😉
- The Apple logo setting applies to every user account on the Mac and carries over when you migrate to a new Mac.

## Known issues

- **The menu bar's white gradient.** On light wallpapers, recent macOS adds a white gradient under the menu bar for legibility. It sits on top of the wallpaper, so black that's composited into the wallpaper turns gray. By default SameOldMac also draws the notch on the very top layer (menu: *Notch on top*), so the notch stays pure black. The black and translucent menu bar styles can still look grayish on light wallpapers; there is no fix for that yet.
- **The Dynamic Island's glow and contents can't be covered.** On dark wallpapers macOS draws a faint bluish outline around the island so it stays visible, and it also shows things inside the island (Live Activities, and on macOS 27 an indicator for menu bar icons that didn't fit). macOS draws all of this above every app window; even at the highest window level an app can use, SameOldMac's notch stays underneath. We couldn't find any setting that turns the outline off.
  - To keep menu bar icons from overflowing: use fewer icons, turn on **Tidy menu bar icons** (same idea as [Hidden Bar](https://github.com/dwarvesf/hidden); use one or the other, not both), or tighten the icon spacing with these undocumented commands, then log out and back in:
    ```bash
    defaults -currentHost write -globalDomain NSStatusItemSpacing -int 8
    defaults -currentHost write -globalDomain NSStatusItemSelectionPadding -int 8
    ```
    To undo: `defaults -currentHost delete -globalDomain NSStatusItemSpacing` and the same for `NSStatusItemSelectionPadding`.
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
