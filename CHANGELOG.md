# 变更记录

格式：`版本 — 日期 — 主题`。只记影响行为或构建的改动。

## v2.3 — 2026-12-03 — 精简：删除整条旧路线

### 删除（-749 行代码 / -160KB 资产）

- `legacy/` 整个目录：旧 APK 悬浮窗 smali（24 个文件 137KB）、`assets/`、`build.ps1`、`apktool.yml`、README。
  它从 v2.0 起就不再是部署路径，留着只是一份会被误用、需要单独维护的副本。
- `esp/esp.js`（28KB 参考实现）：依赖早已不存在的 qjs + Frida runtime，是死代码；
  协议语义由 `docs/PROTOCOL.md` 完整描述，实现已在 `tools/espd/` 与 `scoverlay/src/` 落地。
- `tools/inject/`、`tools/deploy.ps1`、`tools/update-esp-js.ps1`、`tools/fetch-gadget.ps1`：
  gadget 注入路线的一次性工具。
- `module/bin/desk-watch.sh`：旧 APK 前台服务的开关，随 APK 路线一起移除。
- `docs/LEGACY-gadget.md`、`docs/REPORT-DRAFTS.md`：旧架构归档 + 内部巡查草稿（内容过期，哈希早已对不上）。

### 随之收敛的代码路径

- supervisor：删掉「无 dex 就装 APK + 起 desk-watch」的兜底分支，现在缺 dex 只写一行 WARN
- espd_boot：删掉 APK 安装与 `appops set` 段；判 overlay 存活改为 cmdline 校验（原来 `pidof app_process64` 会命中系统进程）
- espd-all：删掉「停旧 APK 悬浮窗」步骤（5 步变 4 步）
- build-module：不再打包 APK；校验清单里把 `esp.apk` / `desk-watch` / `libhw.*` 列为**禁止出现**
- `.gitignore`：清掉 legacy / gadget / apktool 等 20 余行失效条目
- ScOverlay：删掉只赋值不用的 `SCls` 字段

### 文档

- README / SECURITY / MODULE / DEPLOY / HARDENING / CORLOS17 / OFFSETS / PROTOCOL /
  SECURITY-ASSESSMENT 全部去掉指向已删除文件的链接与段落；HARDENING 的「三条压法」改为均已落地的历史结论
- `docs/OFFSETS.md`「重新 dump」从 gadget REPL 脚本改为 `espd scan` 的实际用法

### CI

- 去掉 node/`esp.js` 检查；新增「已移除的 legacy 路线不得回归」断言
  （`desk-watch.sh` / `esp/` / `legacy/` / `inject` / 两份旧文档 / 被跟踪的 `libhw.*`、`esp.apk`）

### 发布

- 新增 `tools/release.ps1`：用 REST API 管理 Release 附件（`-List` / `-DeleteAsset` / `-Create -Upload`），
  不依赖 gh CLI，token 只从环境变量读
- 澄清一个此前没人管的断层：**仓库删了 APK，但 `v2.0.0` Release 里的 APK 附件还在**
  （GitHub 不随源码删除而清理）。README / SECURITY 现在明确写清「最新 Release 只有
  `espd-arm64` + `scoverlay.dex` + `esp_local-module.zip`」，并给出清理旧附件的命令

### 顺带修掉

- `udp.h` 用了 `size_t` 却没 include `<stddef.h>`（靠其他头间接引入，换编译器就会炸）

## v2.2 — 2026-12-03 — 全仓 bug 清扫

### 修复（静默失效类）

- **模块二进制没有执行位就整条链不启动**：`97_espd.sh` 的 `[ -x "$BIN" ] || exit 0` 与
  supervisor 的 `[ -x ] || FATAL` 都只判断、不补权限。zip 里文件权限不由 PowerShell 打包器保证，
  结果是「刷完模块开机什么都不发生，也没有任何日志」。现在两处都先 `chmod 755` 再判断，
  失败才退出并写一行日志。
- **`espd-all.sh` 用 `grep app_process64` 判悬浮窗存活**：系统自己的 app_process 进程也会命中，
  脚本于是认为 overlay 已经在跑，实际一次都没启动（UDP 端口永远没人听）。改为按 cmdline
  里的 `com.esp.ScOverlay` 精确判定。
- **`espd-all.sh` 变量 `PORT` 一处两用**：先当 adb-over-TCP 端口（5555），后面又被 UDP 端口覆盖，
  改端口时极易踩。拆成 `ADB_PORT` / `UDP_PORT`。
- **`ace-selfcheck.sh` 硬编码 `com.tencent.KiHan`**：换目标后所有检查都变成「游戏未安装，跳过」，
  自查永远全绿但什么都没查。改为从 `espd.conf` 读 `pkg=`。
- **`espd-all.sh` 只在设备缺文件时才 push**：本地重新编译后跑一键脚本会静默用设备上的旧二进制，
  表现为「修了 bug 但行为没变」。改为大小不一致就重推。
- **`espd-all.sh` 按进程名判 daemon 存活**：`espd-arm64 selftest/scan` 也会命中，于是 daemon 永远不启动。
  改为按 `ps -o ARGS` 里的 `espd-arm64 daemon` 精确匹配。
- **ScOverlay 断线残影**：只有 `targets` 非空才重绘，敌人消失后上一帧的线会一直挂在屏幕上，
  直到 5s 无包超时才隐藏。更糟的是 daemon 只要还在发 `FRAME/END`（解析不出 actor 时就是空帧），
  socket 永不超时，`hideLayer` 永不执行 → 旧线永久残留。现在收到 A 行就重绘，
  连续 500ms 没有 A 行就主动清屏。
- **`so=` / `pkg=` 写成空值**：`vm_module_base("")` 的后缀比较恒真，会把随便一个 so 当 il2cpp。
  空值回退默认。
- **`build_persp` 参数非法**（`fov=0`、`near>=far`、`aspect=0`）产生 NaN/inf，表现为线消失而非报错。入口夹取。
- **`project_selftest` 未检查 `project_point` 返回值**：数学上不会触发，但会读未初始化栈变量。补检查。
- **`read_file(cap=0)`**：`cap-1` 下溢成 `SIZE_MAX`，越界写。补防御。
- **`tools/espd/build.ps1` 按目录名字符串挑 NDK**：同时装了 `9.x` 和 `28.x` 时会选 `9.x`（字符串序）。
  改为按版本号数值排序，并校验目录名形态。
- **`scoverlay/build.ps1` 的 build-tools 版本解析**：目录名带 `-rc1` 之类时 `[version]` 直接抛异常，
  整个构建挂掉。改为过滤纯 `x.y.z` 并带回退。

### 优化

- `scan_fields` 不再每个字段重复读一次 `fields` 基址。
- `tools/espd/build.ps1 -WithTest`：编译 `espd-math-test-{arm64,arm}`，push 到设备跑，
  覆盖投影/四元数往返（以前 `test_math.c` 没有任何构建入口，等于死代码）。
- daemon 的 `status.json` 增加 `version` 字段，排障时能直接确认设备上跑的是哪一版。
- `espd-all.sh stop` 会先停 supervisor 与 scoverlay-watch，再停 daemon 与 overlay
  （只杀 daemon 会被 5s 内重新拉起）。

### CI

- `native` job 增加 `test_math` 的主机编译与执行。
- 新增回归断言：二进制必须被 chmod、overlay 判活必须看 cmdline、自查脚本不得硬编码包名、
  `ESPD_VERSION` 与 `module.prop` 版本必须一致。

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
