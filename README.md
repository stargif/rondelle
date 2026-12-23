# Rondelle

**Shake the mouse. Land on any window, on any desktop.**

Shake the mouse and your apps gather in a ring around the cursor. Rest on one to see every window it has open, on every desktop, then click to go straight there. Free and open source.

![Shaking the mouse opens the ring; hovering the browser lists its three windows; clicking one jumps to it on another desktop](docs/demo.gif)

[**Download**](https://github.com/stargif/rondelle/releases/latest) · [中文说明](#中文说明)

- **Every window, on every desktop**: hover an app to see its windows and where they are. Click one to go straight to it, even on another desktop.
- **Drop files on an app**: drag a file, shake the mouse, and drop it on any app in the ring to open it there.
- **Shake to open**: a quick left-right shake of the mouse brings Rondelle up anywhere. Or press ⌃⌥H, or any shortcut you record instead.
- **Or however you like** (off by default): the middle or a side mouse button, holding the left button, tapping a modifier key twice, tapping the trackpad with three or four fingers, a screen corner, or a game controller.
- **Stays out of the way**: set how much shaking it takes, and turn the mouse off in apps such as games.
- **Flick to open**: hold the shortcut, flick the mouse toward an app and let go. One motion, no click. Pause on the app and its windows appear: let go on one to go straight there. Move back to the middle to cancel.
- **Rest to open** (off by default): rest the mouse on a running app to open it without a click. With several windows, rest on the one you want.
- **Close windows from the list**: click the × beside a window. If the app asks something first, such as whether to save, you're taken to it.
- **Trackpad haptics**: a tap as you move from app to app, light, medium, strong or off (Force Touch trackpads).
- **Window previews**: see pictures of the windows, not just their titles. From the list you can also minimize, close or make a window full screen.
- **Your ring, your way**: starts with your Dock apps; add, remove and reorder apps in Settings, or right-click an icon to remove it. Running apps can be shown too, marked with a dot, in the outer ring so that yours keep their places.
- **More than apps**: folders that open inside the ring, websites, text snippets, shortcuts to press, system functions, Apple Shortcuts, shell commands, AppleScript, and several of these in a row.
- **Several rings**: scroll to change rings, open one inside another, give a ring its own shortcut, or have it come first in certain apps. Start from a template and share rings as files.
- **Type to search**: with the ring open, just type to find any app, including by pinyin.
- **Drop anything**: drag files, links or text into the ring. Convert and shrink pictures, merge and split PDFs, compress videos, remove a background, read text from a picture; the originals are never changed. Or park things on the **shelf** and take them along.
- **Windows elsewhere** (off by default): ⌥Tab (or ⌘Tab) between all windows and browser tabs, windows when resting on the Dock, a window list at the screen edge, swiping title bars to arrange windows, and saved window layouts.
- **Looks**: nine themes including Liquid Glass, or your own; size, spacing, names, sounds and reduced motion.
- **Claude** (off by default): fix, translate or rewrite the selected text, or describe a new slot in a sentence. Uses your own Anthropic API key.
- **Right-click an icon** to hide or quit that app, show it in Finder, or keep it in the ring.
- **Keyboard-friendly**: press 1–9 to open the matching app, or pick one with the arrow keys or Tab and press Return. Esc closes.
- **Light and private**: a native Swift app that sits in the menu bar. No account, no tracking. It goes online for two things only: the text you give Claude, once you turn that on, and cover pictures of what Spotify is playing, in the Now Playing card.

Permissions, all optional and asked for only when something needs them:

| Permission | For |
|---|---|
| Accessibility | Window titles, going to and arranging windows, pressing keys and pasting for you, mouse buttons and other ways to open the ring |
| Screen Recording | Window previews and screenshots. Previews stay in memory |
| Automation | Music and Spotify, browser tabs, dark mode, emptying the Trash, and your own scripts |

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
| Open Rondelle | Shake the mouse, press ⌃⌥H, or click the mouse button you chose in Settings |
| Open an app | Click its icon, press 1–9, or pick it with the arrow keys or Tab and press Return |
| Open an app in one motion | Hold ⌃⌥H, flick toward it, let go |
| Go to a window in one motion | Hold ⌃⌥H, flick toward its app, pause, move onto the window, let go |
| Go to one of an app's windows | Rest on its icon, then click the window in the list (scroll if there are more than 10) |
| Close a window | Rest on its app's icon, then click the × beside the window |
| Not open with the mouse in some app | With that app in front, click the ◎ icon in the menu bar → Don't Open with the Mouse in… |
| Open a file in an app | Drag the file, shake to open Rondelle, drop it on the app |
| Hide, quit, remove an app | Right-click (or Control-click) its icon |
| Minimize a window, make it full screen | Right-click it in the list |
| Find an app | Open Rondelle and type |
| Change rings | Scroll, or press ⌘← and ⌘→ |
| Leave a folder, a ring inside a ring, or a search | Press Esc or click the middle |
| Keep the ring open after choosing | Hold ⇧ while clicking |
| Close, minimize, hide or quit from the switcher | ⌥⌘W, ⌥⌘M, ⌥⌘H, ⌥⌘Q (just ⌘ when it was opened to stay) |
| Set the volume or brightness | Scroll over its icon |
| Close Rondelle | Click anywhere else, press Esc, or press the shortcut again |
| Change settings | Click the ◎ icon in the menu bar → Settings… |

Settings has six pages: Rings (what is in each ring), Opening (every way to open it, and apps where the mouse doesn't), Windows, Appearance, Claude, and General (haptics, sounds, launch at login, export and import, and keeping several Macs alike through a folder that iCloud Drive or Dropbox syncs).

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
| `AppWindows.swift` | Finds an app's windows on every desktop, jumps to one and closes one |
| `WindowCard.swift` | The window list beside an icon |
| `Haptics.swift` | Trackpad feedback |
| `Flick.swift` | Tells a tap from a hold-and-flick |
| `HotKey.swift` | Global shortcut, press and release (Carbon hot keys) |
| `ShakeDetector.swift` | Mouse-shake gesture (also while dragging files) |
| `MouseButtonTrigger.swift` | Opens the ring with the middle or a side button |
| `EventTapThread.swift` | Where keys and scrolling are looked at, apart from the main thread |
| `ControllerTrigger`, `HotCorners`, `LongPressTrigger`, `ModifierTap`, `TrackpadTap` | The other ways to open the ring |
| `Slots.swift`, `ActionRunner.swift` | What a place in the ring can do, and doing it |
| `Features.swift` | Connects the ring to everything else and follows the settings |
| `FileCommands.swift`, `Shelf.swift` | File tools and the shelf |
| `WindowPreviews.swift`, `Switcher.swift`, `WindowSidebar.swift`, `DockPreviews.swift` | Pictures of windows, and the places that show windows outside the ring |
| `WindowSnap.swift`, `WindowLayouts.swift`, `TitleBarGestures.swift` | Arranging windows |
| `ClaudeClient.swift` | Talks to the Claude API |
| `Appearance.swift`, `SettingsTransfer.swift` | Themes; export, import and sync |
| `AppDelegate.swift` | Menu bar icon and settings |

### About the window list

macOS has no public API that lists windows on other desktops. Rondelle counts them with undocumented window server functions (as yabai and AltTab do), looked up at run time: if a future macOS drops them, the counts disappear and everything else keeps working. This also means Rondelle can't be in the Mac App Store. Jumping goes straight to the window where possible, or else through the app's own Window menu; both need the Accessibility permission. When several of an app's windows are on hidden desktops, Rondelle can't always tell which is on which, and says "Other desktop"; the jump still goes to the right one. With the Screen Recording permission it can tell them apart by title, and show their pictures; several windows with the same title may still go without. Minimized windows aren't counted without the Accessibility permission.

The × shows only when Rondelle is certain which window an entry stands for: not for minimized windows, windows with the same title, or titles that differ too much from the menu's. Finding windows on other desktops to close them uses another undocumented function, looked up the same way.

Builds made with `build-app.sh` are ad-hoc signed, so macOS treats each build as a new app and asks for its permissions again.

## License

MIT

---

## 中文说明

**晃一下鼠标，直达任何桌面上的任何窗口。**

晃一晃鼠标，应用就在光标周围围成一圈。停在一个应用上，能看到它在所有桌面上开着的每个窗口，点一下直接过去。免费、开源。

- **直达任意桌面的窗口**：鼠标停在应用上，就能看到它开了哪些窗口、在不在眼前，点一下直接跳过去。
- **拖文件进圆环**：拖着文件晃一晃鼠标，把文件丢到圆环里的哪个应用上，就用哪个应用打开。
- **晃动呼出**：在任何地方左右快速晃几下鼠标。也可以按 ⌃⌥H，或自己录一个快捷键。
- **更多呼出方式**（默认关闭）：鼠标中键或侧键、长按左键、双击修饰键、三指或四指轻点触控板、屏幕角、游戏手柄。
- **不打扰**：晃动灵敏度可调；在游戏之类的应用里可以停用鼠标呼出。
- **轮盘手势**：按住快捷键，鼠标朝某个应用的方向一甩，松手就打开，不用点击。停一下，会列出它的窗口，移到其中一个上再松手，就直达那个窗口。移回圆环中间再松手就是取消。
- **停留打开**（默认关闭）：鼠标停在正在运行的应用上，不用点击就打开；有多个窗口时先列出来，停在哪个上就打开哪个。
- **在列表里关闭窗口**：点窗口右边的 ×。如果应用要先问你（比如是否保存），会带你过去。只有能确定是哪个窗口时才显示 ×。
- **触动反馈**：在应用之间移动时，触控板会震一下，强弱可调，也可以关掉（需要力度触控板）。
- **自定义圆环**：默认是程序坞里的应用，可以在设置里添加、移除、拖动排序，也可以右键图标直接移除。还可以同时显示正在运行的应用（图标下有小圆点），它们只出现在外圈，你的应用位置不变。
- **窗口预览**：直接看到窗口画面，不只是标题。还可以在列表里最小化、关闭或全屏。
- **不只是应用**：可以放文件夹（在圆环里展开）、网站、常用文字、按键、系统功能、快捷指令、终端命令、AppleScript，也可以把几个动作串起来。
- **多个圆环**：滚动切换，也可以一个套一个；每个圆环可以有自己的快捷键，或在指定应用里优先打开。自带模板，可以导出分享。
- **打字搜索**：打开圆环后直接打字就能找到任何应用，支持拼音。
- **拖什么都行**：文件、链接、文字都能拖进来。可以转换和压缩图片、合并拆分 PDF、压缩视频、去背景、识别图中文字，原文件不会被改动。也可以先放到**暂存架**上，换个地方再取。
- **圆环之外的窗口功能**（默认关闭）：用 ⌥Tab（或 ⌘Tab）切换所有窗口和浏览器标签页（按住时直接打字搜索，⌥⌘W/M/H/Q 关闭、最小化、隐藏、退出）、停在程序坞图标上看窗口、屏幕边缘的窗口列表、在标题栏上轻扫排列窗口、保存窗口布局。
- **外观**：九种主题（含液态玻璃），也可以自己做；大小、间距、名称、音效、减少动画都能调。
- **Claude**（默认关闭）：校对、翻译、改写选中的文字，或用一句话描述来生成新的槽位。使用你自己的 Anthropic API 密钥。
- **右键菜单**：右键（或按住 Control 点击）图标，可以隐藏、退出应用，在访达中显示，或固定到圆环。
- **键盘操作**：按 1～9 打开对应应用，或用方向键、Tab 选中后按回车打开，按 Esc 关闭。
- **轻量、保护隐私**：原生 Swift 菜单栏应用，不用注册账号，不做任何跟踪。只有两种情况会联网：你打开 Claude 功能后交给它的文字，以及“正在播放”卡片里 Spotify 的封面图。

权限都是可选的，用到时才会请求：**辅助功能**（窗口标题、跳转和排列窗口、替你按键和粘贴、部分呼出方式）、**屏幕录制**（窗口预览和截图，预览图只留在内存里）、**自动化**（音乐、浏览器标签页、深色模式、清倒废纸篓和你自己的脚本）。

**安装**：在[最新版本](https://github.com/stargif/rondelle/releases/latest)里下载 `Rondelle.zip`，解压后拖进“应用程序”，打开。应用还没有经过苹果公证，第一次会被系统拦住：先点“完成”，再到“系统设置 → 隐私与安全性”，往下找到并点“仍要打开”。只需要这一次。

支持 macOS 13 及以上，Apple 芯片和 Intel 芯片的 Mac 都能用。设置在菜单栏 ◎ 图标 → 设置… 里。
