# MaterialViewer

[![License: MITNC-1.1](https://img.shields.io/badge/license-MITNC--1.1-blue.svg)](LICENSE)

A small, read-only media viewer for macOS. Open one file and it loads the whole folder.
轻量的 macOS 只读素材查看器。打开一张图，就把整个文件夹读进来。

Pure AppKit. No third-party dependencies. Binary ≈ 400 KB.
纯 AppKit 实现，无第三方依赖，可执行文件约 400 KB。

![grid](docs/screenshot-grid.jpg)
![viewer](docs/screenshot-viewer.jpg)
![video](docs/screenshot-video.jpg)

## Features / 功能

- Grid, single image and video in one sequence. 网格、大图、视频同处一个序列。
- Cursor-anchored zoom; two-finger scroll pans; pinch zooms; swipe switches images. 缩放锚点在光标下；双指平移；捏合缩放；横滑切图。
- Sliding-window loading: only visible items and one screen ahead are decoded. 滑动窗口调度：只解码可见区与预取区。
- Read-only. No import, no library, no writes to your files. 只读。不导入、不建库、不写回文件。
- Favorites are a path list, kept in `~/Library/Application Support/MaterialViewer/favorites.json`. Export copies files out; it never moves or overwrites. 收藏只记路径，名单存在应用支持目录。导出只复制，不移动、不覆盖。

## Controls / 操作

| Input / 操作 | Grid / 网格 | Viewer / 大图与视频 |
|---|---|---|
| `←` `→` | Move selection 移动选中 | Previous / next 上一张 / 下一张 |
| `↑` `↓` | Move between rows 跨行移动 | — |
| Double click 双击 | Open 进入大图 | Fit ↔ 100% 适应 ↔ 100% |
| `Space` 空格 | Open 进入大图 | Image: favorite ↔ unfavorite 图片：收藏 ↔ 取消；Video: play / pause 视频：播放 / 暂停 |
| Two-finger scroll 双指滚动 | Scroll grid 滚动网格 | Pan when zoomed 放大后平移 |
| Pinch 捏合 | — | Zoom at cursor 以光标为锚缩放 |
| Mouse wheel 滚轮 | Scroll grid 滚动网格 | Zoom at cursor 以光标为锚缩放 |
| `0` / `1` | — | Fit / actual pixels 适应窗口 / 实际像素 |
| `+` `-` | — | Step zoom 步进缩放 |
| `R` / `⇧R` | — | Rotate 90° clockwise / counter-clockwise 顺时针 / 逆时针旋转 90° |
| `F` | Full screen 全屏 | Full screen 全屏 |
| `Esc` | — | Back to grid 回网格 |
| `⌘O` | Open folder or file 打开文件夹或文件 | Same 同 |
| `⌘E` | Export favorites… 导出收藏… | Same 同 |

Also / 另外：`⌘` + two fingers zooms, `⌥` + wheel pans, swipe switches images in fit view.
`⌘` + 双指为缩放，`⌥` + 滚轮为平移，适应窗口时横向轻扫切图。

Rotation is view-only. It never writes the file, and it resets when you switch images or return to the grid. Zooming after a rotation keeps the anchor under the cursor.
旋转只作用于当前预览。不写原文件，切图或回网格后复位。旋转后再缩放仍以光标为锚点。

Two-finger panning has two modes, set in View menu: follow finger (swipe up-left, view goes upper-left) or follow image (content moves with your fingers, like Preview and touch screens). Default is follow image. Both modes ignore the system natural-scrolling setting.
双指平移有两种模式，在「显示」菜单里选：跟随手指（往左上滑看左上角）或跟随图像（图像跟手拖动，与预览和触摸屏一致）。默认跟随图像。两种模式都不受系统「自然滚动」开关影响。

## Download / 下载

Get `MaterialViewer-1.0-arm64.zip` from Releases, unzip, move `MaterialViewer.app` to `/Applications`.
从 Releases 下载 `MaterialViewer-1.0-arm64.zip`，解压后把 `MaterialViewer.app` 拖到 `/Applications`。

First launch is blocked by Gatekeeper (ad-hoc signature, not notarized): right-click the app → Open.
首次打开会被 Gatekeeper 拦截（ad-hoc 签名，未公证）：右键应用 → 打开 → 确认。

macOS does not let apps set the default handler themselves. To make it the default image viewer:
系统不允许程序自设默认打开方式。需要手动设置一次：

> Finder → select an image → right-click → Get Info → Open with → MaterialViewer → Change All
> Finder 选一张图 → 右键「显示简介」→「打开方式」→ MaterialViewer →「全部更改」

## Build / 构建

Requires macOS 26+ and Xcode Command Line Tools. Full Xcode is not needed.
需要 macOS 26 及以上版本与 Xcode Command Line Tools，不需要完整 Xcode。

```bash
bash Scripts/build_app.sh   # compile and assemble build/MaterialViewer.app
bash Scripts/install.sh     # copy to /Applications and register with LaunchServices
bash Scripts/make_icon.sh   # rebuild AppIcon.icns from Resources/icon-src
```

## Measured / 实测

SD card, 1520 items (1504 × 6000×4000 JPG + 16 MP4):
SD 卡，1520 项（1504 张 6000×4000 JPG + 16 个 MP4）：

- Folder open: scan 236 ms, grid in 251 ms; 48 visible thumbnails settled in 3.08 s.
  打开目录：扫描 236 ms，网格 251 ms；可见区 48 张缩略图 3.08 s 到位。
- Single photo: viewer in 41 ms, placeholder 395 ms, screen-sized image 607 ms.
  打开单张：41 ms 进大图，395 ms 占位，607 ms 整屏图。

## Limits / 已知限制

- Read-only: no rotate, no edit, no write-back. 只读：不旋转、不编辑、不写回。
- Screen-sized decode is capped at the display's physical pixel size (2048–4096 px on the long edge). Zooming past 100% interpolates instead of revealing original pixels.
  整屏解码长边上限为屏幕物理长边（2048–4096 px）。超过 100% 的放大是插值，不是原生像素。
- The grid creates one lightweight view per item. Above ~800 items it should move to `NSCollectionView`.
  网格每个条目一个轻量视图对象。超过 800 项时应改用 `NSCollectionView`。

## License / 许可

MIT + No Capture License (MITNC-1.1). See [LICENSE](LICENSE).
MIT + No Capture 许可（MITNC-1.1）。全文见 [LICENSE](LICENSE)。

MITNC is source-available, not an OSI open-source license. It grants MIT rights to everyone except AI labs that restrict public research while keeping internal models unrestricted, or that gate frontier models to invited partners. Commercial use, forks and resale are allowed for all non-excluded parties.
MITNC 是源码可用许可，不是 OSI 开源许可。除两类 AI 实验室外，所有人享有 MIT 权利。两类排除行为：公开限制研究而内部不限制；前沿模型只给受邀伙伴。非排除方可商用、fork、转售。

## Layout / 目录

`Sources/` AppKit views and services · `Resources/` Info.plist and icon · `Scripts/` build, install, icon · `docs/` screenshots
