# DynamicEnabler v0.0.2

macOS 灵动岛（纯用户态实现，SIP 保持开启）修复版本。

## 本次更新

### 1. 充电 / 不充电状态准确显示

- 电源监听同时读取系统 IOPS 电源信息与 AppleSmartBattery 电池状态并交叉校验，新增每 1 秒定时轮询兜底，避免 IOKit 通知延迟或漏发导致状态滞后。
- 未接通电源时清除充电与充满标记；已充满时不再标记为正在充电；插电未充电时正确显示未充电。
- 充电面板与紧凑形态改为读取实时电池状态，不再展示过期的面板快照。
- 状态文案细化：正在充电、电池已充满 · 未充电、已接通电源 · 未充电、使用电池 · 未充电。
- 演示面板数据与真实电池状态隔离。

### 2. 投屏时亮度与音量保持不变，不自动调整

- 新增 AirPlay 投屏 / 屏幕镜像检测，投屏期间冻结亮度与音量自动同步。
- 亮度监听优先绑定内置显示屏，AirPlay 虚拟屏成为主屏时仍可准确读取内置屏亮度，不再重置为 50% / 不可用。
- AirPlay 成为默认输出设备时，不再使用其 0% / 静音状态覆盖本机音量；投屏期间忽略 AirPlay 音量变化，结束后恢复同步。
- 启动时若已处于投屏状态，则读取内置扬声器的本机音量作为初始值。

### 3. 诊断字段

- `state.json` 新增 `batteryPluggedIn`、`batteryCharged`、`projectionActive` 字段，便于排查状态。

## 验证结果

- 满电插电时：`batteryPluggedIn=true`、`batteryCharged=true`、`batteryCharging=false`，与 `pmset -g batt` 一致。
- AirPlay 投屏状态：`projectionActive=true`，亮度保持 `0.6189` 且可用；将 AirPlay 输出音量改到 50% 后，灵动岛仍保持原音量与静音状态，未自动调整。

## 安装说明

1. 下载 Release 附件 `DynamicEnabler-0.0.2.dmg`。
2. 打开 DMG，将 `DynamicEnabler.app` 拖入右侧 `Applications`（应用程序）文件夹。
3. 在“应用程序”中打开 `DynamicEnabler`。
4. 首次启动若缺少权限，按弹窗指引授予“辅助功能”和“完全磁盘访问权限”；授权后无需重启，几秒内自动生效。
5. 鼠标移到屏幕顶部刘海区域即可显示灵动岛，移开自动收起。

> 系统要求：macOS 14.0 及以上，Apple Silicon（arm64）Mac。
> 本安装包为本地临时签名（未做 Apple 公证），首次打开如被系统拦截，请右键应用选择“打开”。

## 安全说明

- 本软件完全无病毒，不含任何恶意代码。
- 采用纯用户态实现，不修改系统文件、不附加或改写任何系统进程。
- 不需要修改 SIP，SIP 保持开启即可正常使用。

## 校验信息

- 安装包：`DynamicEnabler-0.0.2.dmg`
- SHA-256：`dcfe631e519e19078b8a8be43ff3f95b5a84f408722571cc6ef7b1aedcbc4479`
