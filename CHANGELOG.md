# 变更记录

格式：`版本 — 日期 — 主题`。只记影响行为或构建的改动。

## v2.1 — 2026-12-03 — 模块自启链路补齐 + 工程卫生

### 修复（会导致「刷完模块开游戏没线」）

- **supervisor 只管 daemon、不管悬浮窗**：`espd-supervisor.sh` 之前装的是 legacy APK
  （`pm install esp.apk` + `desk-watch.sh`），而当前方案是 ScOverlay。
  走 `service.d` 自启的设备只有 `espd` 在跑，没有任何东西画线，必须手工执行 `espd-all.sh`。
  现在 supervisor 直接托管 `scoverlay-watch.sh`，两条启动路径（自启 / 临时 root 脚本）行为一致。
- **`.ps1` 缺 UTF-8 BOM**：Windows PowerShell 5.1 对无 BOM 的 UTF-8 按 ANSI 解码，
  中文注释吃掉引号 → `ParserError`，`scoverlay\build.ps1` 在用户机器上**完全跑不起来**
  （README 里的构建命令就是它）。全部脚本已补 BOM，CI 增加强制检查。
- **模块打包强制要 `esp.apk`**：`build-module.ps1` 的基线路径还是 `overlay\dist\esp.apk`（仓库根不存在），
  没有 APK 就 `throw`，等于新方案打不出模块。改为打包 `scoverlay.dex`，APK 降级为可选 legacy
  （实际路径 `legacy/overlay/dist/esp.apk`）。
- **ScOverlay 端口硬编码 29000**：`espd.conf` 改 `port=` 后 daemon 发到新端口、overlay 还在听旧端口，
  表现为「无声画不出线」。现在 overlay 启动时从同一份 conf 读端口。
- **`wm size` 取错行**：输出同时有 `Physical size` / `Override size` 时以前取第一个匹配（Physical），
  用户改过分辨率会画歪。改为优先 Override。

### 优化

- ScOverlay：画笔（Paint / PorterDuffXfermode）与 `DatagramPacket` 改为复用，
  30fps 热路径不再每帧产生垃圾对象。
- `scoverlay-watch.sh`（新）：游戏在才建窗、退出即摘图层与 `app_process`，
  落实 `docs/HARDENING.md` 的「只在游戏前台建窗」压法（3→6 档）。
- 仓库去重：`legacy/overlay/assets/esp.js` 与 `esp/esp.js` 完全相同的 28KB 副本删除，
  legacy 构建改为引用唯一副本。
- 根目录新增 `build.ps1` 一键构建（espd + dex + 模块 zip，约 4s）。
- `.gitignore`：`scoverlay/build/` 未被忽略，修掉拼写错误的 `sclegacy/` 条目。

### CI

- 触发范围从 `main` 改为所有分支（此前 `c17merge` 这类工作分支完全不跑检查）。
- 新增 `native` job：`gcc` 主机编译 + `aarch64-linux-gnu-gcc` 交叉编译 + `espd selftest` + `gcc -fanalyzer`。
- 新增 shellcheck（error 级）、sh 脚本 CRLF 检查、ps1 BOM 检查。
- 新增「模块启动链路自洽」检查：supervisor 必须托管 scoverlay-watch、watch 必须起 ScOverlay、
  打包脚本必须含 dex —— 防止这次修的缺口静默回归。

## v2.0 — 2026-11 — 进程外只读架构

- 弃用 Frida gadget 注入，改为 `espd` 进程外 `process_vm_readv` 只读 + UDP 回环。
- 悬浮窗从 APK 换成 `scoverlay.dex`（`app_process` + SurfaceControl）。
- 包名/类名/字段名从 `espd.conf` 读，换游戏不用重编译。
