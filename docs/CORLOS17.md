# corlos17 适配指南（kihan-esp → corlos17）

> [!NOTE]
> 本文提到的「悬浮窗 APK（esp.apk / Setup.smali）」属**旧方案**。当前方案已改用 [`scoverlay/`](../scoverlay/README.md)（无 APK），
> 悬浮窗侧不再有 `Setup.smali` 包名硬编码问题；只需按本文确定游戏包名并填入 `espd.conf` 的 `pkg=` 即可。

本仓库是 `kihan-esp`（火影 `com.tencent.KiHan`）的 **corlos17 适配版**。
架构不变：**进程外只读** ESP，root 守护 `espd` 用 `process_vm_readv` 读内存、
按 il2cpp 类名/字段名运行时自解析（不硬编码偏移）、UDP 发悬浮窗画。

## 与原版的关键差异（已改好的部分）

| 项 | 原版 | 本适配版 |
|---|---|---|
| 游戏包名 | 硬编码 `com.tencent.KiHan` | 统一由 `/data/local/tmp/.esp/espd.conf` 的 `pkg=` 读取 |
| daemon 读 pkg | 只认命令行 `--pkg` | 命令行未指定时从 conf 读（已改 `main.c`） |
| supervisor / desk-watch / boot | 各脚本硬编码包名 | 全部改为从 conf 读取 `pkg=` / `overlay_pkg=` |
| 默认包名 | `com.tencent.KiHan` | `com.corlos17.game`（占位，需按真机改） |
| 类命名空间 | `KH` | 默认 `Assembly-CSharp`（corlos17 常见，需真机确认） |

悬浮窗 APK（`com.sys.deskhelper`）与 UDP 协议（`127.0.0.1:29000`，`FRAME/U/A/END` 帧）
**完全不变**，无需重编译悬浮窗即可画线。

> 说明：悬浮窗 APK 内「部署状态」页（`Setup.smali`）原先显示游戏 pid 时硬编码了火影包名，
> 源码里已改为从 `espd.conf` 的 `pkg=` 动态读取。若你直接用 Releases 的预编译 `esp.apk`
> （未重编译），核心画线**不受影响**，只是该状态页显示的 pid 会匹配不到新包名——
> 真正确认游戏是否在跑请看 `adb shell pidof <你的包名>`，或跑 `tools/probe-corlos17.sh`。
> 需要重编译 APK 让状态页也适配时：装 apktool 3.x 后执行 `overlay\build.ps1`。

## 你需要做的（真机校准）

没有 corlos17 真机样本时，类名/包名无法离线确定。按下面 3 步在真机上跑一次即可。

### 第 1 步：确定 corlos17 真实包名

在手机上打开 corlos17，然后：

```powershell
# Windows
adb shell "dumpsys activity activities | grep mResumedActivity"
adb shell "pm list packages -3"
```

找到形如 `com.xxx.corlos17` / `com.xxx.c17` 的包名。若一时无法确定，也可直接跑
第 2 步的探测脚本，它会列出候选第三方包。

### 第 2 步：跑自动探测脚本

```powershell
adb push tools\probe-corlos17.sh /data/local/tmp/
adb shell 'su -c "sh /data/local/tmp/probe-corlos17.sh"'
adb pull /data/local/tmp/.esp/corlos17-probe.txt
```

脚本会：
1. 列出候选包名，对已运行的目标做 `espd probe`（确认 maps/il2cpp/TracerPid=0）
2. 对一批常见 PVP/玩家状态类做 `espd scan`，打印字段名 + 偏移
3. 对 Unity 标准类 `Camera` / `Transform` 做 scan（一般固定，不用改）

### 第 3 步：填 espd.conf

编辑 `/data/local/tmp/.esp/espd.conf`（或模块里的 `module/bin/espd.conf`）：

```ini
pkg=<第 1 步找到的真实包名>          # 必须改，否则 daemon 找不到进程
pvp_ns=<第 2 步命中的命名空间>        # 如 Assembly-CSharp / KH / Game
pvp_class=<第 2 步命中的类名>         # 如 PlayerState / PVPStatis
pvp_static_field=<静态实例字段名>     # 持有我方/敌方 actor 的静态字段
field_my_actor=<我方 actor 字段名>
field_enemy_actor=<敌方 actor 字段名>
```

`camera_ns/camera_class`、`field_*`（Transform 的 m_LocalPosition 等）通常保持默认即可。

### 第 4 步：重启并验证

```powershell
# 刷入模块后（或临时 root 手动跑）
adb push module\bin\espd_boot.sh /data/local/tmp/
adb shell 'su -c "sh /data/local/tmp/espd_boot.sh"'

# 进游戏对局，等 ~5 秒后看状态
adb shell 'su -c "cat /data/local/tmp/.esp/status.json"'
```

`status.json` 里关键字段：
- `pvp:1` → 目标类解析成功
- `cam:1` → 相机解析成功
- `errors` 不持续增长 → UDP 正常

若 `pvp:0`：类名/字段名没填对，回到第 2、3 步重新 scan 核对。

## 投影校准（线位置不对时）

`espd.conf` 的 `fov` / `near` / `far` 需按 corlos17 相机实测。默认 `fov=60`。
若线整体偏移，先确认游戏相机 FOV，再改 `fov=` 重启。
`screen_w/h=0` 表示运行时从 `/sys` 读，读不到兜底 `1080x2400`。

## 构建（如需重编译 daemon）

环境：Windows + Android NDK 28.2（clang 19），零下载。

```powershell
$env:ANDROID_HOME='D:\iOS_Dev_Workspace\SDKs\android-sdk'
powershell -ExecutionPolicy Bypass -File tools\espd\build.ps1      # 编出 espd-arm64/arm
powershell -ExecutionPolicy Bypass -File module\build-module.ps1  # 打模块 zip
```

模块 zip 在 `dist\esp_local-module.zip`，刷入：

```powershell
adb push dist\esp_local-module.zip /data/local/tmp/
adb shell 'su -c "ksud module install /data/local/tmp/esp_local-module.zip"'
```

## 已知限制

- 未拿到 corlos17 真机前，`pkg` / `pvp_*` 是占位/推测值，必须按上面步骤真机校准。
- 若 corlos17 不是 Unity il2cpp（而是 UE / Unity mono / 自研引擎），本方案不适用，
  需要换对应引擎的内存解析方案。
- `espd scan` 依赖目标进程已加载 `libil2cpp.so`（进游戏后、非闪屏阶段）。
