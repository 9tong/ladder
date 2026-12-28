<div align="center">

<img src="docs/icon.png" width="128" alt="Ladder 图标">

# Ladder

三指上下轻扫，在常用的 App 之间切换。

[English](README.md) · 简体中文

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/demo-dark.svg">
  <img src="docs/demo-light.svg" width="800" alt="操作示意：三指向上轻扫，当前 App 向上滑走，下一个 App 从下方滑入；向下轻扫回到上一个">
</picture>

</div>

把常用的 App 放进一个分组，它们就像上下排成了一列。三指向上轻扫，当前 App 整个向上滑走，下一个从下方跟着滑进来；向下轻扫，回到上一个。

- **跟手**：画面随手指移动，松手后顺势滑到位，中途可以随时改变方向。
- **两种效果**：“逐个切换”一次一个，画面微微后退再落位；“连续滚动”把 App 上下接成一页长页面，用力一扫可以滑过好几个，停靠时带一点阻尼。在设置的“手势”里选。
- **铺满屏幕**：普通窗口自动铺满，全屏 App 保持全屏，两种之间也是同样的上下滑动。
- **分组**：每个分组最多 8 个 App，可以建多个。最前面是哪个 App，就在它所在的分组里切换。
- **多块屏幕**：在哪块屏幕上轻扫，下一个 App 就出现在哪块屏幕。

需要 macOS 14 或更高版本；Liquid Glass 外观需要 macOS 26 或更高版本。界面支持简体中文和英文，跟随系统语言。

## 安装

从 [Releases](https://github.com/9tong/ladder/releases/latest) 下载最新的 `Ladder-x.y.z.zip`（仅支持 Apple 芯片），解压后把 Ladder 拖进“应用程序”文件夹。

App 没有经过 Apple 公证，第一次打开会被 macOS 拦下。如果你信任它，到“系统设置”>“隐私与安全性”，往下找到并点“仍要打开”。也可以自己编译，需要 Xcode 26 或更高版本：

```bash
./scripts/build.sh --install && open /Applications/Ladder.app
```

首次打开按提示开启两项权限：

- **辅助功能**（必须）：唤起并摆放 App 窗口、识别三指拖移。
- **录屏与系统录音**（建议）：滑动时显示窗口画面，画面只留在内存。不开启时用图标卡片代替。开启后要重启 Ladder。

签名使用登录钥匙串里的自签名证书「Ladder Local Signing」，更新后授权可以保留。没有这张证书的电脑会退回临时签名，每次重新编译都要重新授权；也可以用 `SIGN_ID=…` 指定其他证书。

## 使用

| 操作 | 方式 |
| --- | --- |
| 切换 | 三指快速向上或向下轻扫，或 ⌃⌥⌘↑ / ⌃⌥⌘↓ |
| 打开分组 | 指针停在屏幕侧边中部，或 ⌃⌥⌘L |
| 添加 | 点分组上的 +；也可以从访达把 App 拖上去 |
| 移除 | 悬停图标点 ×，或把图标拖出分组；5 秒内可撤销 |
| 排序 | 上下拖动图标 |

**按 App 选分组**：最前面的 App 在哪个分组里，滑动就在那组里切换；它不在任何分组里时，滑动没有反应，手势留给系统。

- 一个 App 只能在一个分组里。添加已经在别处的 app，会把它搬过来。
- 分组只跟 App 有关，和显示器、macOS 桌面都无关。在哪块屏幕上轻扫，下一个 App 就出现在哪块屏幕；窗口原本在另一块屏幕时会搬过来。
- 全屏 App 在另一块屏幕时也会搬过来并保持全屏。系统要求先退出再重新进入全屏，所以这一次会慢几秒。
- 新建、改名、删除都在设置的“分组”里；侧边只显示当前 App 所在的那组。

**设置**：再次打开 Ladder、右键点按侧边的分组，或用菜单栏图标。分为“分组”“手势”“权限”三页。

**和系统「三指拖移」共存**：放下三指竖滑是切换，起步慢一点也行；先停约 0.3 秒再移动，或横向移动，仍然是拖移。搁在触控板上的手掌和拇指不算手指。

普通窗口加入分组后会铺满屏幕可用区域，全屏 App 保持全屏；移除时还原（仅限 Ladder 本次运行期间）。

## 已知限制

- 触控板读取依赖系统私有框架，不能上架 App Store，系统大版本更新后可能要适配。
- 系统不允许把其他 App 的窗口搬到同一屏幕的另一个桌面。app 的窗口只在别的桌面时，滑到它会切到那个桌面。

## 开发

- `Sources/LadderCore`：手势识别、弹簧、格子列表，纯逻辑，`swift test` 覆盖。
- `Sources/Ladder`：触控板、窗口控制、画面捕获、动画层和界面。
- `build/Ladder.app/Contents/MacOS/Ladder --bench`：模拟连续滑动并统计帧间隔，不碰其他 app。加上 `--scroll` 测“连续滚动”。
- 设置“权限”页的“流畅度检查”会自动切换几次，逐帧检查屏幕有没有闪烁，只把数值写进日志，不保存画面。
- `open -n -W build/Ladder.app --args --bench --shots 目录 [--dark]`：把各个界面存成图片，只含 Ladder 自己的窗口。
- 图标是 `Resources/AppIcon.icon`，用 Icon Composer 打开编辑；菜单栏图形在 `Glyph.swift`。
- 界面文字的中文写在代码里，英文在 `Resources/en.lproj/Localizable.strings`。
- 诊断日志：`/usr/bin/log show --last 5m --predicate 'subsystem == "local.ladder.app"'`。
