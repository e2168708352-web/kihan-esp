# 安全与分发声明

> 本文件说明本项目的**唯一官方分发入口**、官方构建校验信息、非官方渠道处理流程。
> 涉及法律声明、对外发函、删除仓库、更改许可证、合并代码的操作，均由人类最终确认。

---

## 1. 项目性质

- 本项目以 [MIT 许可证](LICENSE) 完全开源，允许自由使用、修改、分发与商用。
- 用于研究 Unity/il2cpp 运行时反射、跨进程只读内存访问与图形投影。
- **冒名官方分发**（以「官方 / 作者授权 / 官方打包」名义在非 Releases 渠道分发）不属于官方行为，作者不担保。

---

## 2. 唯一官方分发入口

**唯一官方入口：本仓库的 GitHub Releases 页面**

- Releases：<https://github.com/e2168708352-web/kihan-esp/releases>
- 仓库：<https://github.com/e2168708352-web/kihan-esp>
- 开发者：**kami反**
- 官方 Telegram：[@BS029632](https://t.me/BS029632)（二维码见仓库 `assets/telegram-qr.png` 与 README）

> 官方核对：只有上述 GitHub 仓库 / Releases 与 TG 账号 `@BS029632` 为官方。任何其他联系方式均非官方。

**任何非上述 Releases 页面的安装包均非官方**，作者不担保其完整性、安全性或用途，下载与使用风险自负。

### 官方不会做的事

- 官方**不会**索要账号密码、验证码或任何凭证。
- 官方**不会**要求关闭安全软件、杀毒软件或系统防护。
- 官方**不会**通过 QQ 群 / 微信群 / 网盘直发安装包。
- 官方**不会**授权任何第三方以"官方合作 / 官方汉化 / 官方打包"名义分发。

凡是声称"官方"并要求上述行为的渠道，均为冒名或非官方。

---

## 3. 官方构建校验信息

> **当前方案不依赖 APK**。悬浮窗由 `scoverlay.dex` + `app_process` + `SurfaceControl` 创建（无包名 / 无签名 / 无权限声明）。

### 当前方案产物

| 产物 | 说明 | 构建脚本 | 校验 |
|---|---|---|---|
| `espd-arm64` | root 常驻守护进程，只读内存 + 投影 | `tools/espd/build.ps1` | 构建后打印 SHA256 |
| `scoverlay.dex` | SurfaceControl 悬浮窗，`app_process` 载入 | `scoverlay/build.ps1` | 构建后打印 SHA256 |
| 模块 zip | 可选，刷机用 | `module/build-module.ps1` | — |

### 旧方案说明

历史 Release（`v2.0.0`）附带过一个 **APK 形态的悬浮窗**产物，属**已废弃的旧架构**：
源码、构建脚本、资产、gadget 注入工具均已从仓库整体删除，当前不再构建、不再支持。

该附件仍挂在旧 Release 上（GitHub 不会随源码删除而清理），维护者可用
`tools/release.ps1 -Tag v2.0.0 -DeleteAsset esp.apk` 移除。在移除之前请直接忽略它——
它对应的架构已经不存在，只下最新 Release 的 `espd-arm64` / `scoverlay.dex` / `esp_local-module.zip`。

### 当前 Release 应包含 / 不应包含

| 应包含 | 不应包含 |
|---|---|
| `espd-arm64`（守护进程） | 任何 `.apk`（旧架构已整体移除） |
| `scoverlay.dex`（悬浮窗） | `libhw.so` / `libhw.config`（Frida gadget 资产） |
| `esp_local-module.zip`（模块包，可选） | 任何第三方重打包产物 |

发布用 `tools/release.ps1`（需要 `GITHUB_TOKEN`）：`-List` 看现状、
`-Tag v2.0.0 -DeleteAsset esp.apk` 清掉历史附件、`-Tag <新版本> -Create -Upload` 发新包。

每个 Release 还必须写明：

1. 二进制 / dex 的 **SHA256**（`espd-arm64`、`scoverlay.dex`）
2. 对应的 **commit hash**
3. **构建环境**（NDK / JDK / build-tools 版本）
4. 可复现构建脚本入口（`tools/espd/build.ps1`、`scoverlay/build.ps1`、`module/build-module.ps1`）

---

## 4. 官方构建产物清单

主分支**只保留源码与可复现构建脚本**，不放预编译二进制。

- 预编译产物：仅从 [Releases](https://github.com/e2168708352-web/kihan-esp/releases) 获取
- **当前方案**：`espd-arm64` + `scoverlay.dex`（无 APK，无签名）
- `module/bin/espd-arm64`、`module/bin/scoverlay.dex`、`scoverlay/dist/` 均已在 `.gitignore` 中，不跟踪

构建脚本：

| 产物 | 脚本 | 状态 |
|---|---|---|
| `espd` 守护进程 | `tools/espd/build.ps1` | 当前 |
| `scoverlay.dex` 悬浮窗 | `scoverlay/build.ps1` | 当前（无 APK） |
| 模块 zip | `module/build-module.ps1` | 当前 |
| 一键全构建 | `build.ps1` | 当前 |

---

## 5. 访问范围与网络目标（最小权限声明）

守护进程 `espd` 坚持**最小权限、只读、无隐蔽网络上报**：

| 项 | 范围 |
|---|---|
| 权限 | root（KernelSU / Magisk / APatch 等），运行在 `u:r:ksu:s0` 域 |
| 内存访问 | 仅对目标游戏进程使用 `process_vm_readv` **只读**；不写目标内存、不 ptrace attach（`TracerPid=0`）、不做 inline hook |
| 文件访问 | 仅读写自身工作目录 `/data/local/tmp/.esp/`；**不写游戏目录一个字节** |
| 网络目标 | 仅 UDP `127.0.0.1:<port>`（本机回环，端口来自 `espd.conf`），发往悬浮窗；**无外网连接、无远程上报** |
| 动态加载 | 禁止动态加载不明 `dex` / `so`；禁止从远程拉取可执行文件 |

代码边界详见 `docs/HARDENING.md` 与 `docs/SECURITY-ASSESSMENT.md`。

---

## 6. 非官方渠道处理流程

发现疑似冒名 / 盈利 / 捆绑分发时：

1. **取证**：截图、记录 URL、文件 SHA256、发现时间；
2. **比对**：与 Releases 页面登记的 SHA256 / commit 对照，确认非官方；
3. **公告**：在本文件"非官方渠道公告"小节声明该渠道非官方；
4. **举报**：向 GitHub Support / 域名托管商 abuse / 应用商店提交，附上述证据与官方 Releases 链接；
5. **发送前**：**必须由人类确认**。不主动与冒名者交涉，不承诺法律行动。

### 非官方渠道公告

> 当前状态：**未发现可证实的冒名渠道**（2026-11-26 巡查）。如发现，按时间倒序在此追加。

（暂无记录）

---

## 7. issue / PR 分类规则

发现以下内容时，标记为 **"需人类审查"**，不自动合并：

- 包含可疑二进制（`.apk` / `.so` / `.dex` / 可执行文件）；
- 包含混淆代码、无法解释的编码字符串；
- 包含外链下载（网盘、短链、未知域名）；
- 声称"官方打包""付费版""增强版"的内容；
- 要求关闭安全软件、索要凭证的内容。

分类结果写入 issue 标签或评论，等待人类决定。

---

## 8. 停止维护 / 归档策略

- 收到人类"停止维护"指令时：**先将仓库设为 Archived**，发布停止维护公告（含官方构建哈希、非官方渠道风险提示），**不静默删除**。
- 删库前提醒人类：**已有 fork 和已下载文件无法收回**，删库只减少新冒名入口。
- 归档 / 删除动作需人类最终确认。
