# DynamicEnabler（不关闭 SIP 的灵动岛）

参考 [ljmng7/DynamicEnabler](https://github.com/ljmng7/DynamicEnabler) 的设计，在 **系统完整性保护（SIP）保持完全开启** 的前提下，为带刘海的 MacBook 提供 macOS 27 风格的灵动岛。

原项目通过 lldb 改写运行中的 `MenuBarAgent` 内存来激活系统隐藏的灵动岛，因此必须解除 SIP 的调试限制。本实现改用 **纯用户态方案**，不附加任何系统进程、不修改系统卷，也不要求 `csrutil enable --without debug` 或 `csrutil disable`。

## 实现思路

- **刘海几何**：与参考项目一致，从 `NSScreen.safeAreaInsets` 与左右辅助区域实时计算真实刘海尺寸（本机为 185 × 32 pt），屏幕分辨率变化、开关盖、切换主屏时自动重算。
- **三种形态**：
  - **精简形态**：小胶囊贴在刘海右侧；媒体暂停后进入该形态。
  - **紧凑形态**：黑色区域向刘海两侧延伸，左侧显示封面/图标，右侧显示动态波形、倒计时或电量。
  - **展开形态**：面板从屏幕顶部向下包裹刘海，内容避开实体刘海区域；左右两侧还有标题与关闭按钮。
- **三种布局**：贴合刘海（`notch`）、刘海下方（`below`）、经典位置（`classic`，非刘海屏或外接屏自动回退）。
- **实时活动**：
  - **正在播放**：通过系统自带的 Apple 签名 `/usr/bin/perl` 加载小桥接库来访问 MediaRemote，绕过 macOS 15.4+ 对普通应用的限制；可显示标题/歌手/封面/进度，进度会随音乐或视频播放平滑实时推进，并支持播放暂停、上一首、下一首、点击进度条跳转同步；播放歌曲时会自动匹配歌词并随播放进度同步高亮当前句与上下句。
  - **音量**：CoreAudio 监听默认输出设备，按音量键或系统音量变化时自动弹出紧凑 HUD；鼠标移入即可展开为可拖动滑块并支持静音。
  - **亮度**：监听并调节主显示器真实亮度，按亮度键或在系统里改变亮度时自动弹出 HUD；鼠标移入展开滑块，可直接拖动调节。
  - **电池/充电**：IOKit 监听真实电源事件，接通/断开电源、开始充电或充满时自动弹出电池状态，可展开查看真实电量与充电进度。
  - **计时器**：菜单或命令行开始倒计时，实时显示剩余时间，长按可暂停或取消，结束后自动展开提醒。
  - **系统状态**：支持专注模式提示、摄像头绿点与麦克风橙点隐私指示、AirPods 连接动画、低电量提醒、个人热点和录屏状态。录屏期间点击灵动岛可暂停/继续或停止录制；录屏状态优先于媒体显示，暂停时计时冻结并显示暂停图标。
  - **系统通知**：通过辅助功能直接读取系统通知横幅，新消息到达时与系统横幅同步（约 0.2 秒）展开面板显示应用图标、应用名、标题、副标题与正文；支持微信、钉钉、企业微信等应用，消息类应用即使正文无法解析也会显示“新消息”提示；约 2 秒后自动收起，鼠标悬停时保持显示，也可点击“知道了”、右上角 × 或面板外收起；多条通知按顺序排队显示。通知中心数据库作为回退与校验，数据库记录约晚 5 秒写入，到达后会自动去重，不会重复弹出。
  - **微信 / 钉钉通话**：来电时由灵动岛接管显示来电人、应用与通话类型，并隐藏/最小化原生来电弹窗；接通后显示通话时长与静音、扬声器、挂断操作。接听与挂断通过辅助功能命中测试和来电卡片真实按钮点击执行，并校验来电卡片消失后才更新状态，避免仅修改界面造成“假接听/假挂断”。
- **GitHub 自动更新**：启动约 4 秒后自动检查 KamenLiefu/DynamicEnabler 最新 Release，之后每 4 小时检查一次；发现高于当前版本的新版本会自动下载 DMG 到 ~/Downloads/。灵动岛概览面板右侧提供更新状态胶囊（发现新版、下载进度、安装、重试），菜单栏也提供“检查 GitHub 更新”入口；下载完成后点击即可打开安装包。
- **动态效果**：灵动岛背景带有流动的渐变光晕与呼吸光效，边缘有循环流动的高光描边；播放时显示律动波形与跳动的进度圆点，面板切换与歌词滚动均带柔和过渡；系统通知弹出时会以缩放回弹、顶部滑入淡入、图标弹跳和边缘光晕扩散的过渡动效出现。
- **后台与登录自启**：应用本身常驻监听媒体、音量、电源与屏幕变化，相当于参考项目中的 watcher；可写入 `~/Library/LaunchAgents/local.dynamic-island.autostart.plist` 实现登录自启。从 DMG 拖入“应用程序”文件夹后直接原位运行并自启；开发脚本启动时才复制到 `~/Library/Application Support/DynamicEnabler/`。
- **交互**：鼠标移到刘海/灵动岛区域就会自动显示（无需点击或双击）；悬停展开，鼠标移开自动收起，不需要辅助功能（Accessibility）权限。点击刘海或菜单栏图标仍可手动唤起。
- **系统通知权限**：实时通知需要给 DynamicEnabler 授予“辅助功能”权限来读取通知横幅；同时授予“完全磁盘访问权限”用于读取通知中心数据库（回退与去重校验，数据库位于 `~/Library/Group Containers/group.com.apple.usernoted/db2/db`）。这两项都是用户态授权，**不需要关闭 SIP**，授权后无需重启应用，几秒内自动生效。

## 安装 DMG（推荐）

本软件完全无病毒、纯用户态实现，不需要修改 SIP，SIP 保持开启即可使用。

1. 双击打开 `dist/DynamicEnabler-0.0.6.dmg`。
2. 将 `DynamicEnabler.app` 拖到右侧 `Applications`（应用程序）文件夹。
3. 在“应用程序”中打开 DynamicEnabler。首次打开时若缺少权限，应用会自动弹出授权提示，按指引授予“辅助功能”和“完全磁盘访问权限”即可；授权后无需重启，几秒内自动生效。

## 构建与使用

需要 macOS 14+、Xcode 或 Command Line Tools。工程目录下执行：

```bash
cd DynamicEnabler
bash package_dmg.sh                       # 构建并生成 dist/DynamicEnabler-0.0.6.dmg
```

```bash
cd DynamicEnabler
bash build.sh                              # 生成 build/DynamicEnabler.app
python3 enable_dynamic_island.py           # 交互菜单
python3 enable_dynamic_island.py --enable --autostart
python3 enable_dynamic_island.py --disable
python3 enable_dynamic_island.py --status
python3 enable_dynamic_island.py --open-notification-settings
```

### 开启系统通知读取

直接打开“应用程序”中的 DynamicEnabler 时，如果缺少权限会自动弹出授权提示；也可以点击菜单栏胶囊 → “权限授权：需要…” 重新打开提示。

1. 在提示中点击“打开辅助功能设置”，在“系统设置 → 隐私与安全性 → 辅助功能”中打开 DynamicEnabler 的开关（系统也会自动将其加入列表并弹出系统授权提示）。
2. 在提示中点击“打开完全磁盘访问权限”，在“系统设置 → 隐私与安全性 → 完全磁盘访问权限”中点击 **+**，添加 `/Applications/DynamicEnabler.app`，并打开右侧开关。
3. 两项权限就绪后，菜单会显示“权限授权：已全部授权”，新通知会与系统横幅同步弹出，弹窗显示约 2 秒后自动收起。

如果暂时未授权，菜单会提示缺少的权限（辅助功能 / 完全磁盘访问），弹窗也会引导授权，其余功能不受影响。开发模式下也可运行 `python3 enable_dynamic_island.py --open-notification-settings` 或 `--open-accessibility-settings`。

### 命令行参数

| 参数 | 作用 |
| --- | --- |
| `--enable` / `--disable` | 启动 / 停用（停用会退出应用并移除登录自启） |
| `--autostart` / `--no-autostart` | 开启 / 关闭登录自启 |
| `--layout notch\|below\|classic` | 布局：贴合刘海 / 刘海下方 / 经典位置 |
| `--displays main\|all\|secondary` | 显示屏幕：仅主屏 / 所有屏 / 仅副屏 |
| `--demo <类型>` | 调试用界面演示（一般无需使用） |
| `--timer <秒>` / `--stop-timer` | 开始 / 取消计时器 |
| `--brightness <0-100>` | 设置屏幕亮度（0-100） |
| `--summon` / `--collapse` | 显示灵动岛 / 收起 |
| `--quit` | 退出应用（保留登录自启设置） |
| `--status` | 查看运行状态、刘海尺寸、SIP、亮度与系统通知权限状态 |
| `--open-notification-settings` | 打开“完全磁盘访问权限”设置页面并显示已安装应用 |
| `--open-accessibility-settings` | 打开“辅助功能”设置页面并显示已安装应用 |
| `--geometry` | 打印几何与各布局窗口尺寸 |
| `--snapshot-all <目录>` | 生成各形态预览图（PNG） |

### 菜单栏

应用在菜单栏提供一个胶囊图标，包含：显示/收起、布局、显示屏幕、检查 GitHub 更新、登录时自动启动、权限授权入口（缺少权限时会提示并引导打开对应设置）以及 SIP 状态提示。悬停刘海区域会自动显示灵动岛，概览面板显示应用图标、标题、SIP 状态与更新状态胶囊。

## 文件结构

```
DynamicEnabler/
├── enable_dynamic_island.py      # 入口脚本（交互菜单 / 转发参数）
├── build.sh                      # 构建脚本
├── Info.plist
├── sources/
│   ├── main.swift                # 入口：GUI / 命令行 / 快照渲染
│   ├── AppDelegate.swift
│   ├── AppController.swift       # 轮询鼠标、菜单、命令处理
│   ├── IslandModel.swift         # 状态机与活动优先级
│   ├── Geometry.swift            # 刘海与各布局窗口几何
│   ├── IslandViews.swift         # SwiftUI 全部界面
│   ├── IslandWindowManager.swift # 透明浮层窗口
│   ├── MediaBridge.swift         # 媒体活动客户端
│   ├── MediaRemoteBridge.m       # MediaRemote 桥接库（由 perl 加载）
│   ├── mrbridge.pl               # Apple 签名 perl 入口
│   ├── VolumeMonitor.swift       # CoreAudio 音量监听
│   ├── PowerMonitor.swift        # IOKit 电源监听
│   ├── SystemMonitors.swift      # 系统状态监控：AirPods/麦克风/摄像头/专注/热点/录屏控制、通话接管与真实接听/挂断
│   ├── UpdateChecker.swift       # GitHub Release 更新检查、版本比较与 DMG 自动下载
│   ├── BrightnessMonitor.swift   # 主显示器亮度监听与调节
│   ├── NotificationMonitor.swift # 读取通知中心数据库并解析通知内容
│   ├── Diagnostics.swift         # 日志、状态文件、SIP 查询、登录自启
│   └── Snapshot.swift            # 界面预览图渲染
├── previews/                     # 各形态预览图
└── build/DynamicEnabler.app      # 构建产物
```

## 已知限制

- 媒体信息依赖系统 MediaRemote；若未来 macOS 进一步限制 Apple 签名进程的桥接访问，媒体活动可能失效，其余功能不受影响。
- 歌词通过网易云音乐公开搜索/歌词接口获取（需要联网）；匹配不到的冷门或纯音乐歌曲会显示“暂无歌词”。
- 界面中不再提供演示按钮或演示菜单；隔空投送仅在调试参数下可见，不会实际投递文件。
- 录屏控制会优先点击录制应用暴露的辅助功能暂停/继续/停止控件；系统自带截屏录屏找不到控件时使用系统录制进程信号兜底。不同第三方录制软件的控件暴露方式不同，若其界面不提供辅助功能控件，对应按钮可能无法控制该软件。
- 微信 / 钉钉通话接管依赖辅助功能命中测试与对方自绘来电卡片的窗口位置；若微信或钉钉版本更新改变了来电卡片结构，接听/挂断可能失效，此时会保留来电状态并记录“通话操作未生效”日志，不会显示假的已接听/已挂断。FaceTime 等系统通话暂未接入真实控制。
- GitHub 自动更新需要能访问 api.github.com 与 Release 下载地址；下载完成后不会静默替换正在运行的应用，而是提示点击打开 DMG 安装包，由用户拖入“应用程序”完成更新。
- 系统通知读取依赖“完全磁盘访问权限”，未授权时不会读取数据库，只在菜单和 `--status` 中提示；只显示应用启动之后新到达的通知（启动前历史通知不补弹），只读不改通知数据库。已使用固定的签名标识，正常重新编译安装后可保留授权；若旧条目失效，请在“完全磁盘访问权限”中移除旧条目后重新添加一次。
- 无刘海屏幕、外接屏或合盖时会按参考项目的设计自动回退到经典位置。
- 本实现不修改系统进程，不需要关闭 SIP；重启或退出应用后，重新运行 `--enable` 或依赖登录自启即可恢复。
