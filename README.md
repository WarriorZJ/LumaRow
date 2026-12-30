<div align="center">

<img src="Resources/AppIcon-1024.png" width="136" alt="LumaRow 图标">

# LumaRow

在 MacBook 的 Touch Bar 上切换应用、控制播放、看同步歌词和 Codex 额度。

**1.0** · macOS 13 或更新版本 · Apple 芯片 · 需要内建 Touch Bar

[下载 LumaRow 1.0 安装包](https://github.com/WarriorZJ/LumaRow/releases/download/v1.0/LumaRow-1.0.dmg) · [版本说明与校验文件](https://github.com/WarriorZJ/LumaRow/releases/tag/v1.0)

</div>

## 安装

1. 退出正在使用 Touch Bar 的旧版 DockBar。
2. 双击 `LumaRow-1.0.dmg`，把 LumaRow 拖进 Applications。
3. 从「应用程序」启动 LumaRow，点击菜单栏的 L 形图标直接打开设置。右键点按可隐藏或显示 Dock、打开设置或退出。
4. 需要恢复最小化窗口时，在「通用 → 系统」点击「检查切换权限」。只使用音乐、歌词或额度时，无需为此授权。

本地构建默认使用临时签名，未经过 Apple 公证。只运行来源可信的安装包。首次启动会在本机读取旧版 DockBar 的布局、音乐和额度偏好。新版本使用独立的应用标识 `io.lumarow.mac`，不会覆盖旧版应用。

### 窗口切换权限

在「系统设置 → 隐私与安全」中，按系统实际显示的入口操作。

- 有「系统与 App 保护覆盖」时，点「+」，在「最近请求」中选择 LumaRow。此权限允许控制整台 Mac 和所有 App，请仅在信任该应用时开启。
- 在提供「辅助功能」App 列表的系统上，打开 LumaRow 对应的开关。如果列表中没有它，点「+」添加 `/Applications/LumaRow.app`。

返回 LumaRow，再点「检查切换权限」核对结果。旧版的权限不会自动转移。

## 使用

| 位置 | 可以做什么 |
| --- | --- |
| 通用 | 切换固定应用和运行中的应用，选择是否显示系统控制条、音乐及 Codex 额度。 |
| 通用 → 在 Touch Bar 上显示 Dock | 关闭后立即收起 Dock 和菜单栏图标，暂停播放信息读取和额度轮询。重新开启后恢复之前的图标偏好。 |
| 通用 → 系统 → 菜单栏显示图标 | 默认开启。可在使用 Dock 时单独隐藏图标。图标隐藏后，从「应用程序」重新打开 LumaRow 即可进入设置。 |
| 通用 → 浏览器使用原生触控栏 | 进入 Safari、Chrome 等浏览器和系统默认浏览器时让出触控栏，切回 Finder、音乐等应用时恢复 LumaRow。系统指定的 F1–F12 优先。 |
| 布局 | 拖动色块调整顺序，拖动边缘调整宽度。可调整图标间距，开启歌词、播放亮屏和封面配色。 |
| 额度 | 查看用量、最近记录时间、重置时间，或手动刷新。 |

轻触应用图标切换应用，长按打开更多操作。轻触封面或歌名可切换播放状态。上一首、播放或暂停、下一首均有独立按键，具体支持情况取决于播放器。

### 播放和歌词

- 动态进度背景覆盖整个音乐区域。暂停时停止动画，缺少有效进度时隐藏进度背景。开启播放亮屏后，LumaRow 在播放期间恢复 Touch Bar 的正常亮度，暂停后交回系统控制。此功能不会阻止主屏休眠，可能增加耗电。
- 歌词在歌曲信息与播放按钮之间居中显示。每句按实际宽度从 14 pt 自动缩小到 10 pt，仍放不下才滚动。无法匹配时，歌曲信息自动占用空出来的空间。
- 歌词匹配默认关闭。开启后优先读取本机已有的歌词选择和 `~/Music/Lyrics` 中的 LRC 文件。未命中时会把歌名和歌手发送给 [LRCLIB](https://lrclib.net/)。另行开启「网易云音乐备用匹配」后，未匹配时也会向网易云音乐查询。播放器需要提供曲名和进度。

### Codex 额度

仅从本机 `~/.codex/sessions` 或 `CODEX_HOME` 指定位置读取最近的 Codex 限额快照。每 30 秒检查近期记录，每 5 分钟或手动刷新时重新扫描目录。重置后需要新的使用记录才能显示最新额度。无需配置 API 密钥。

## 本地构建

在 Apple 芯片 Mac 上准备 Xcode Command Line Tools，从项目根目录运行以下命令。

```bash
./scripts/test-widgets.sh
./scripts/build.sh dmg
open build/LumaRow.app
```

应用和安装包输出到 `build/`。项目使用部分 macOS 私有接口，系统更新后相关功能可能受影响。

## 项目来源

基于 [yanghuanrong/DockBar](https://github.com/yanghuanrong/DockBar) 开发。媒体适配组件来自 [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)。上游版本未附主项目的开源许可证，公开分发前请确认授权。详见 [来源和第三方许可](NOTICE.md)。
