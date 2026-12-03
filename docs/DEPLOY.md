# 部署（v2 · 进程外只读）

> 两条部署路线，都由同一份 `espd.conf` 驱动：
> 刷模块（`service.d → supervisor → espd + scoverlay-watch`），
> 或临时 root 下一键 `sh ~/espd-all.sh`（见 [`scoverlay/`](../scoverlay/README.md)）。

只有一条部署路线：模块 + espd 守护 + ScOverlay。**不需要 Zygisk / gadget / 重启 zygote**。

## 一、构建

```powershell
# 一键：espd + scoverlay.dex + 模块 zip
$env:ANDROID_HOME='D:\iOS_Dev_Workspace\SDKs\android-sdk'
powershell -ExecutionPolicy Bypass -File build.ps1

# 或分步
powershell -ExecutionPolicy Bypass -File tools\espd\build.ps1      # → tools\espd\dist\espd-arm64
powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1       # → scoverlay\dist\scoverlay.dex
powershell -ExecutionPolicy Bypass -File module\build-module.ps1   # → dist\esp_local-module.zip (~44KB)
```

build 脚本已内置校验：zip 里必须含 `module.prop`、`service.d/97_espd.sh`、
`bin/espd-arm64`、`bin/espd-supervisor.sh`、`bin/espd.conf`、`bin/scoverlay.dex`、`bin/scoverlay-watch.sh`，
且不含 `97_esp_module.sh` / `libhw.so.gz` / `libhw.config` 之类旧架构残留。

## 二、刷入

```powershell
$adb='D:\iOS_Dev_Workspace\SDKs\android-sdk\platform-tools\adb.exe'
& $adb push dist\esp_local-module.zip /data/local/tmp/
& $adb shell 'su -c "ksud module install /data/local/tmp/esp_local-module.zip"'
# Magisk: magisk --install-module ... ；APatch: 同名或管理器里刷
```

刷入后**正常重启一次手机**（KernelSU 模块 service.d 只有开机才跑）。此后：开机 → 自动起 supervisor → espd 等游戏 pid → 开游戏即画线。不再有「每次 reboot 注入丢失」。

> 不想重启就想先验证？可以不刷模块，直接手动把 `espd-arm64` + `espd.conf` push 到设备跑 `probe`/`scan`（见第四节）。

## 三、开机后的设备侧形态

```
/data/adb/modules/esp_local/
  module.prop
  service.d/97_espd.sh          开机入口
  bin/espd-arm64                只读 daemon（NDK 交叉编译）
  bin/espd-supervisor.sh        守护外壳
  bin/scoverlay-watch.sh        悬浮窗按需生命周期
  bin/scoverlay.dex             悬浮窗本体（SurfaceControl，无 APK）
  bin/espd.conf                 配置模板

/data/local/tmp/.esp/
  espd.conf                     首次从模块拷贝，升级不覆盖
  espd.log                      日志（256KB 轮转）
  status.json                   每 30 帧原子写的状态
  espd.lock                     单实例锁
  scoverlay-watch.pid           悬浮窗看护进程
```

服务进程：`espd-arm64`（常驻 daemon）、`espd-supervisor.sh`（shell 守护）、
`app_process64 com.esp.ScOverlay`（仅游戏运行期间存在），均运行在 `u:r:ksu:s0`。

## 四、无游戏也能跑的诊断（关键：用脚本文件，不内联 su）

> 内联 `su -c '...'` 会掉到 `u:r:shell:s0`，读不到 `/data/adb`、也读不到其他 app 的 maps。所有 root 操作都必须走脚本文件。

在 PC 上写 `check.sh`：

```sh
#!/system/bin/sh
BIN=/data/adb/modules/esp_local/bin/espd-arm64
echo "ctx=$(cat /proc/self/attr/current)"
$BIN selftest
$BIN probe --pkg com.corlos17.game --dir /data/local/tmp/.esp   # 游戏没开会报 not running，正常
cat /data/local/tmp/.esp/status.json
```

```
adb push check.sh /data/local/tmp/check.sh
adb shell 'su -c "sh /data/local/tmp/check.sh"'
```

期望：`selftest: ok`；probe 的 `elf_ok=1`、`tracerpid=0`、`domain=u:r:ksu:s0`。这一步证明进程外只读链路成立，与账号能否进游戏无关。

## 五、进对局后的校准

账号能进游戏后：

```sh
# 写 verify.sh（同样 su -c "sh verify.sh"）
BIN=/data/adb/modules/esp_local/bin/espd-arm64
$BIN scan PVPStatis KH
$BIN scan Transform UnityEngine
$BIN scan Camera UnityEngine
cat /data/local/tmp/.esp/status.json      # cam=1 pvp=1 表示解析成功
```

- `scan` 输出各字段名 + offset，核对与 `docs/OFFSETS.md` 一致
- 状态里 `cam=1 pvp=1` 且悬浮窗出线 → 校准完成
- 线位置不对：改 `/data/local/tmp/.esp/espd.conf` 的 `fov/near/far`，`kill $(pidof espd-arm64)` 让 supervisor 自动重启即可生效

## 六、排错

| 现象 | 原因 | 处理 |
|---|---|---|
| 开机后没有 espd 进程 | service.d 没跑 / 域不对 | 看 `/data/local/tmp/.esp/espd.log` 有没有 `=== supervisor start`；域必须是 ksu |
| 日志里 `ctx=u:r:shell:s0` | 用错了内联 su 或管理器限制 | 改用脚本文件；确认 KernelSU 的 shell root 授权 |
| `probe` 报 `not running` | 游戏没开 | 正常，开游戏再跑 |
| `probe` 的 `elf_ok=0` | il2cpp 基址算错 / maps 没读到 | 确认 `--so libil2cpp.so`，日志看 maps 条数 |
| `scan` 报「字符串未找到」 | 游戏更新改了类名 | 用新类名重扫，改 `espd.conf` 的 `*_class` |
| `scan` 报「没有字段」 | 字段名改了 | 改 `espd.conf` 的 `field_*` |
| 状态 `pvp=0` | 不在对局 / PVPStatis 未解析 | 进 PVP 对局；看日志的 `PVPStatis 解析失败` |
| 状态 `cam=0` | Camera 解析失败 | 看日志；核对 `camera_ns/class` |
| 悬浮窗不出线但状态正常 | UDP 没人收 / overlay 没起 | `ps -A -o ARGS \| grep ScOverlay`；确认 `espd.conf` 的 `port=` |
| `errors` 持续涨 | UDP 发送失败 | 确认 ScOverlay 在 `127.0.0.1:<port>` 上收包（`/proc/net/udp` 查端口） |

## 七、卸载

```sh
kill $(cat /data/local/tmp/.esp/supervisor.pid) 2>/dev/null
kill $(pidof espd-arm64) 2>/dev/null
# 管理器里停用/删除 esp_local 模块；或：
rm -rf /data/adb/modules/esp_local
rm -rf /data/local/tmp/.esp
```
