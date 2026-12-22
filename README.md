# Rondelle

**Shake the mouse. Land on any window, on any desktop.**

Shake the mouse and your apps gather in a ring around the cursor. Rest on one to see every window it has open, on every desktop, then click to go straight there. Free and open source.

![Shaking the mouse opens the ring; hovering the browser lists its three windows; clicking one jumps to it on another desktop](docs/demo.gif)

[**Download**](https://github.com/stargif/rondelle/releases/latest) · [中文说明](#中文说明)

- **Every window, on every desktop**: hover an app to see its windows and where they are. Click one to go straight to it, even on another desktop.
- **Drop files on an app**: drag a file, shake the mouse, and drop it on any app in the ring to open it there.
- **Shake to open**: a quick left-right shake of the mouse brings Rondelle up anywhere. Or press ⌃⌥H; you can pick ⌃\`, ⇧⌘Space or ⌃⌥Space instead.
- **Flick to open**: hold the shortcut, flick the mouse toward an app and let go. One motion, no click. Move back to the middle to cancel.
- **Trackpad haptics**: a tap as you move from app to app, light, medium, strong or off (Force Touch trackpads).
- **Your ring, your way**: starts with your Dock apps; add, remove and reorder apps in Settings, or right-click an icon to remove it. Running apps can be shown too, marked with a dot.
- **Right-click an icon** to hide or quit that app, show it in Finder, or keep it in the ring.
- **Keyboard-friendly**: press 1–9 to open the matching app, Esc to close.
- **Light and private**: a native Swift app that sits in the menu bar. No account, no network. One optional permission: Accessibility, only to show window titles and jump to a window. Everything else works without it.

Requires macOS 13 Ventura or later. Works on Apple silicon and Intel Macs.

<img src="docs/screenshot.png" alt="An app's windows listed beside its icon, each with its desktop" width="700">

## Install

1. Download `Rondelle.zip` from the [latest release](https://github.com/stargif/rondelle/releases/latest), unzip it and move Rondelle to Applications.
2. Open it. Rondelle isn't notarized by Apple yet, so macOS will block it the first time: click Done, then go to System Settings → Privacy & Security, scroll down and click **Open Anyway**. You only do this once.
3. Shake the mouse.

Or build it yourself (needs Xcode 15 or later):

```bash
git clone https://github.com/stargif/rondelle.git
cd rondelle
./scripts/build-app.sh
open build/Rondelle.app
```

## Use

| To | Do this |
|---|---|
| Open Rondelle | Shake the mouse, or press ⌃⌥H |
| Open an app | Click its icon, or press 1–9 |
| Open an app in one motion | Hold ⌃⌥H, flick toward it, let go |
| Go to one of an app's windows | Rest on its icon, then click the window in the list |
| Open a file in an app | Drag the file, shake to open Rondelle, drop it on the app |
| Hide, quit, remove an app | Right-click (or Control-click) its icon |
| Close Rondelle | Click anywhere else, press Esc, or press the shortcut again |
| Change settings | Click the ◎ icon in the menu bar → Settings… |

Settings: the apps in your ring (add, remove, reorder, or go back to your Dock apps), whether to also show running apps, the keyboard shortcut, shake on/off, the window list, haptics, and launch at login.

## Develop

```bash
swift build                                   # debug build
./scripts/build-app.sh                        # build/Rondelle.app (universal, ad-hoc signed)
swift test                                    # run the tests (a ring may flash on screen)
build/Rondelle.app/Contents/MacOS/Rondelle --snapshot ring.png   # render the ring to an image (add --flick or --windows)
RONDELLE_DEBUG=1 build/Rondelle.app/Contents/MacOS/Rondelle          # log show/hide events
open build/Rondelle.app --args --settings                     # open straight into Settings
```

| File | What it does |
|---|---|
| `AppProvider.swift` | Which apps the ring shows; pin and unpin |
| `SettingsView.swift` | The Settings window |
| `RingView.swift` | The ring layout and SwiftUI views |
| `RingController.swift` | The overlay panel, hover, clicks, keys, right-click menu, file drops |
| `AppWindows.swift` | Finds an app's windows on every desktop and jumps to one |
| `WindowCard.swift` | The window list beside an icon |
| `Haptics.swift` | Trackpad feedback |
| `Flick.swift` | Tells a tap from a hold-and-flick |
| `HotKey.swift` | Global shortcut, press and release (Carbon hot keys) |
| `ShakeDetector.swift` | Mouse-shake gesture (also while dragging files) |
| `AppDelegate.swift` | Menu bar icon and settings |

### About the window list

macOS has no public API that lists windows on other desktops. Rondelle counts them with undocumented window server functions (as yabai and AltTab do), looked up at run time: if a future macOS drops them, the counts disappear and everything else keeps working. This also means Rondelle can't be in the Mac App Store. Jumping uses the app's own Window menu through Accessibility, so apps that don't list their windows there only show a count. When several of an app's windows are on hidden desktops, Rondelle can't always tell which is on which, and says "Other desktop"; the jump still goes to the right one. Minimized windows aren't counted without the permission.

Builds made with `build-app.sh` are ad-hoc signed, so macOS treats each build as a new app and asks for Accessibility again.

## License

MIT

---

## 中文说明

**晃一下鼠标，直达任何桌面上的任何窗口。**

晃一晃鼠标，应用就在光标周围围成一圈。停在一个应用上，能看到它在所有桌面上开着的每个窗口，点一下直接过去。免费、开源。

- **直达任意桌面的窗口**：鼠标停在应用上，就能看到它开了哪些窗口、在不在眼前，点一下直接跳过去。
- **拖文件进圆环**：拖着文件晃一晃鼠标，把文件丢到圆环里的哪个应用上，就用哪个应用打开。
- **晃动呼出**：在任何地方左右快速晃几下鼠标。也可以按 ⌃⌥H，或换成 ⌃\`、⇧⌘Space、⌃⌥Space。
- **轮盘手势**：按住快捷键，鼠标朝某个应用的方向一甩，松手就打开，不用点击。移回圆环中间再松手就是取消。
- **触动反馈**：在应用之间移动时，触控板会震一下，强弱可调，也可以关掉（需要力度触控板）。
- **自定义圆环**：默认是程序坞里的应用，可以在设置里添加、移除、拖动排序，也可以右键图标直接移除。还可以同时显示正在运行的应用（图标下有小圆点）。
- **右键菜单**：右键（或按住 Control 点击）图标，可以隐藏、退出应用，在访达中显示，或固定到圆环。
- **键盘操作**：按 1～9 打开对应应用，按 Esc 关闭。
- **轻量、不联网**：原生 Swift 菜单栏应用，不用注册账号，不联网。只有一个可选权限：“辅助功能”，仅用来显示窗口标题和跳到指定窗口，不给也不影响其他功能。

**安装**：在[最新版本](https://github.com/stargif/rondelle/releases/latest)里下载 `Rondelle.zip`，解压后拖进“应用程序”，打开。应用还没有经过苹果公证，第一次会被系统拦住：先点“完成”，再到“系统设置 → 隐私与安全性”，往下找到并点“仍要打开”。只需要这一次。

支持 macOS 13 及以上，Apple 芯片和 Intel 芯片的 Mac 都能用。设置在菜单栏 ◎ 图标 → 设置… 里。
