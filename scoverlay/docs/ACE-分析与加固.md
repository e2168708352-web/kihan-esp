# 腾讯 ACE 反作弊技术分析与临时 Root 环境评估

> 一加 Turbo 6（PLU110 / ColorOS 17 / 内核 6.6.118）实测记录
> 分析日期：2026-12-01

## 文档定位

本文基于公开的 ACE 逆向研究文档 + 本机实测，评估：

1. 腾讯 ACE 的真实检测架构（不是"检测到 root 就封"）
2. 当前临时 root 方案踩中了哪些、避开了哪些
3. 还能加固什么、哪些无解

**不包含**：游戏二进制、绕过工具、任何可运行的外挂代码。

---

## 一、ACE 的真实架构

来源：[Lixense/ff-ace-anticheat-analysis](https://github.com/Lixense/ff-ace-anticheat-analysis)（字节级逆向，37★）、
[divarvian/honor-of-kings-RE-research](https://github.com/divarvian/honor-of-kings-RE-research)（王者荣耀，同腾讯系）

### 1.1 两个库 + 一个服务端

ACE **不是单一 SDK**，是三个部分互相保护的栈：

| 组件 | 大小 | 职责 |
|---|---|---|
| `libanogs.so` | ~4 MB | 对外引擎。导出 21 个 `AnoSDK*` API，持有字符串表，构造检测报告 |
| `libanort.so` | ~1.4 MB | 守护者。114 个原始 ARM SVC 系统调用，自校验 `.text`，独立扫描器+上传器，任何篡改即自杀 |
| 服务端 | — | 关联缺失/畸形报告，**封账号而非封进程** |

### 1.2 报告走游戏自己的通道

```
判定不走 ACE 自己的 socket
→ 走游戏自身的网络回调 tss_sdk_send_data_to_svr
→ 腾讯服务端对缺失报告做关联
→ 封号在服务端发生
```

**结论：屏蔽 `anticheatexpert.com` 之类的域名毫无意义。** 报告一直在走游戏服务器的连接。

### 1.3 为什么说它"kernel-adjacent"

两个原因：

1. **SVC 层绕过**：ARM 模式 SVC 银行位于 libc **之下**，任何对 `open`/`read`/`mmap`/`connect` 的 PLT 或 inline hook 都会被绕过
2. **自校验极紧**：`libanort.so` 的 `.text` 改一个字节就触发 `kill(getpid(), 9)`（校验 VM 在 `sub_E24BC`，561 个调用点，自毁在 `sub_ED584`）

---

## 二、四类封号铁证（按证据强度排序）

这是本文最重要的部分。ACE 抓的是**四类硬证据**，不是"root"本身。

### 铁证 1：APK 文件哈希被改

```
libanogs sub_231B44 (0x231B44)  ← 从 sub_23267C 调度
libanort sub_5B87C  (0x5B87C)   ← fopen + fread + checksum
两者都通过 sub_35CF60 重新打开磁盘文件
```

**运行时内存补丁无法伪造这个哈希。** 服务器拿客户端上报的哈希比对官方已知良好值。

实测封禁速度：**改过 APK 哈希，登录后约 10 秒内封号**。

### 铁证 2：重签名证书非官方

```
libanogs → 从同一条 APK CRC 路径计算 cert_md5
libanort sub_851D8 → 原生解析 v2 APK Signing Block（"APK Sig Block 42"）
```

**关键点：`libanort` 直接读磁盘文件，在 Java `PackageManager` 层之下。**

所以 `LSPatch --sigbypass 2` 无效——它只骗过 Java 视图，原生解析照样看到 `CN=Debug`。

### 铁证 3：`.text` 段有 inline hook

```
libanogs sub_17A590  → memcmp 实时页面 vs 磁盘文件（sub_34EE46 字节级，零容忍）
libanogs sub_2E7DF0  → mprotect r-xp 页面为 RWX 然后 CRC
libanort sub_F368E   → 遍历 ELF 段头，md5 + crc32 校验 .text
```

**任何 Dobby 风格的 inline hook 都会改变目标函数前几个字节**，这正是这些扫描器要找的。

### 铁证 4：`libanort` 自毁

561 个调用点喂给 `sub_E24BC` 的校验 VM，常数不匹配就 `kill(getpid(), 9)`。

**无法静态 patch（一改就触发 VM），也无法运行时 patch（立即触发）。**

### 补充：不能直接跳过 ACE

```
AnoSDKInit (0xE6E04) 建立 init_info 结构
sub_DBC9C 验证（size / game_id）
出错 → 0xDC146 处 worker SIGKILL
```

把 `AnoSDKInit` 整个 NOP 掉（"直接跳过反作弊"的流行想法）会让游戏**卡在资源下载**——因为游戏启动链依赖 ACE 接好的上报回调。

---

## 三、本机实测：踩中了几条

### 3.1 四类铁证对照

| # | 铁证 | 本机状态 | 结论 |
|---|---|---|---|
| 1 | APK 哈希被改 | 官方渠道安装，未改 | ✅ **安全** |
| 2 | 重签名证书 | 未重签 | ✅ **安全** |
| 3 | `.text` inline hook | 零注入，不碰游戏模块 | ✅ **安全** |
| 4 | `libanort` 自毁 | 未触碰 | ✅ **安全** |

**四条全避开。**

### 3.2 原理上为什么安全

当前方案用 `process_vm_readv` 从**进程外**读内存：

- 游戏进程 `maps` 里没有任何外来 `.so`
- 没有外来线程
- 没有 inline hook（`.text` 一字未改）
- `TracerPid = 0`（不做 ptrace attach）
- 不写游戏目录任何文件

实测证据：

```
espd probe --pkg com.tencent.mm
{
  "maps": 6593,
  "elf_ok": 1,          ← 成功读取并解析
  "tracerpid": 0,       ← 目标进程无感知
  "domain": "u:r:ksu:s0"
}
```

---

## 四、root 检测的真实定位

**重要修正**：ACE 不是"发现 root 就封"。

### 4.1 root 在 ACE 体系里的位置

ACE 的 `notes/04_detection_targets.md` 确实包含 root 检测（cert / apk hash / **root**），
但 root 是**软信号**，进入综合评分，不是独立铁证。

**四类铁证里没有 root。** root 只是让前三条**成为可能**的手段：
- 有 root 才能改 APK → 触发铁证 1
- 有 root 才能重签 → 触发铁证 2
- 有 root 才能 hook → 触发铁证 3

**如果不改 APK、不重签、不 hook，光是"有 root"本身不会直接封号。**

### 4.2 本机 root 暴露面实测

以 `shell(2000)` 身份（接近普通 app 可见范围）：

| 项 | 实测结果 | 风险 |
|---|---|---|
| `/proc/modules` | `kernelsu 180224 5 - Live`，0444 全局可读 | ⚠️ 中 |
| `/system/bin/su` | 存在，4990848 字节 | ⚠️ 中 |
| `/data/adb` | `Permission denied`（SELinux 挡住） | ✅ 低 |
| `ro.build.tags` | `release-keys` | ✅ 干净 |
| `ro.debuggable` | `0` | ✅ 干净 |
| `ro.secure` | `1` | ✅ 干净 |
| `SELinux` | `Enforcing` | ✅ 干净 |
| `mountinfo` | 无模块挂载条目 | ✅ 干净 |
| `/proc/kallsyms` | 非 root 不可读 | ✅ 干净 |

**2 个软信号 vs 7 个干净项。**

### 4.3 另一个已避开的坑：zygisk 痕迹

`honor-of-kings-RE-research` 明确指出：

> ACE 闪退根因是读 `/proc/maps` 暴露 **zygisk 痕迹**（不是读得多）
> → fake maps + 500 次读零崩溃

本机实测 ZygiskNext **装不上**（`zygiskd daemon` 无法在 su 会话外常驻，注入失败），
**反向成了好事**——没有 zygisk 痕迹可暴露。

---

## 五、当前方案的技术架构

### 5.1 三层结构

```
┌─────────────────────────────────────────────┐
│ 游戏进程 com.tencent.KiHan                   │
│   完全干净：无外来 so / 无外来线程 / 无文件写  │
└──────────────┬──────────────────────────────┘
               │ process_vm_readv（只读，不 ptrace）
┌──────────────▼──────────────────────────────┐
│ espd-arm64  daemon（root，u:r:ksu:s0）        │
│   · 自解析 il2cpp（按类名/字段名，不硬编码）    │
│   · 读世界坐标 → 投影 → UDP 127.0.0.1:29000   │
└──────────────┬──────────────────────────────┘
               │ UDP（本机回环）
┌──────────────▼──────────────────────────────┐
│ ScOverlay（app_process + SurfaceControl）    │
│   · 无 APK / 无包名 / 无权限声明              │
│   · 图层名随机化 SurfaceView[hex]            │
└─────────────────────────────────────────────┘
```

### 5.2 相对旧方案的改进

| 项 | 旧方案（APK 悬浮窗，已移除） | 现方案（ScOverlay） |
|---|---|---|
| 载体 | 安装的 APK | app_process + dex |
| 包名 | `com.sys.deskhelper`（可枚举） | **无** |
| 签名 | debug 签名（自报身份） | **无** |
| 权限声明 | `SYSTEM_ALERT_WINDOW`（可查） | **无** |
| 图层名 | `esp_overlay`（搜 esp 命中） | `SurfaceView[随机hex]`（**命中 0**） |
| 悬浮窗单项评分 | 3/10 | **9/10** |

> **口径说明**：上表 9/10 是**「悬浮窗暴露面」单项分**，不是整体隐蔽性。
> 整体分数见 5.4 的加权表（当前 **7.0/10**），两者不矛盾，此前文档未区分清楚。

实测验证：

```
dumpsys SurfaceFlinger --list | grep -ci esp  →  0
图层实际名: SurfaceView[206810da77]
（与旁边抖音的 SurfaceView[com.ss.android.ugc.aweme/...] 格式一致）
```

### 5.3 已知无效的伪装

**进程名伪装无效**（实测）：

```
真 traced_probes:  uid=9999   domain=u:r:traced_probes:s0
我的伪装:          uid=0      domain=u:r:ksu:s0          ← 一眼看穿
```

`domain` 由 SELinux 强制，root 进程必然是 `u:r:ksu:s0`。改名字只解决"名字可疑"，
解决不了 `uid` 和 `domain`。**已放弃**。

### 5.4 整体隐蔽性加权（口径统一）

上表 9/10 只代表悬浮窗一项。整体按权重拆开：

| 维度 | 权重 | 得分 | 依据 |
|---|---|---|---|
| 游戏进程洁净度（无 so/线程/hook） | 30% | 10/10 | 零注入，`maps` 无外来条目 |
| APK 完整性（哈希/签名） | 20% | 10/10 | 官方渠道，未改包 |
| `libanort` 未被触碰 | 15% | 10/10 | 不读写 ACE 库 |
| 悬浮窗暴露面 | 10% | 9/10 | ScOverlay，图层名随机化；`z=MAX_VALUE` 略异常 |
| root 暴露面 | 15% | 5/10 | `/proc/modules` 有 kernelsu、`/system/bin/su` 存在（无解） |
| 服务端行为模型 | 10% | 2/10 | 完全被动，仅靠操作层缓解（无解） |
| **加权合计** | 100% | **7.0/10** | — |

> 结论：**客户端四项满分，扣分全在 root 暴露面与服务端**。
> 「四类铁证全避开」= 客户端的四个检查项通过，**不等于整体安全**。


---

## 六、不可消除的风险

### 6.1 服务端行为模型（最高优先级）

文档原话：

> 客户端零痕迹 ≠ 数据正常。透视类风险的大头往往不是客户端特征，
> 而是**你看到的和你的操作不匹配**——反应速度、预判路径、胜率曲线。

**这是技术无解的。**

降低办法只有操作层：
- 用独立测试账号，不和主账号混用
- 只画线、不改操作（不自动瞄准、不预判）
- 低分段起步
- 不把信息用在非人类反应上

### 6.2 报告完整性

文档承认这是盲区：

> 我不知道 "hash-of-nothing"（报告被抑制）是否也在某个窗口内封号，
> 或者服务端对缺失报告真的是 fail-open。

**结论：假设服务端对缺失报告也会判，不做报告层面的对抗。**

### 6.3 图层 z 序异常（ScOverlay 引入，可控）

ScOverlay 用 `Transaction.setLayer(sc, Integer.MAX_VALUE)` 把图层压到最上层。

**这是当前方案唯一的非常规特征**：正常应用不会用 `Integer.MAX_VALUE` 做 z 序，
系统设置、弹窗一般用有限层级。如果 ACE 或系统侧枚举图层 z 值并做异常判定，这一项会突出。

能做的：

- 改成「比游戏窗口高一级」的有限值，而非理论最大值（需要读取游戏窗口当前 z）
- 但 `app_process` 拿不到 `WindowManager.LayoutParams` 的层级调度权，只能靠 Transaction 硬设

**当前判断：风险等级中低**。ACE 的公开文档里没有发现图层 z 值检测；
但这是「不自然」的痕迹，不属于「正常应用行为」，因此不列入 P1 已加固项。

### 6.4 `/proc/modules`

临时 root（late-load）的必然产物，无法消除：

- `ksud unload` → **实测内核崩溃，设备重启**
- SUSFS → 需要内核补丁，必须解 BL

---

## 七、加固清单（按收益排序）

### P0：绝对不做

- ❌ **改 APK**（重打包 / smali 注入 / 换库）→ 触发铁证 1+2
- ❌ **重签名** → 触发铁证 2
- ❌ **inline hook 游戏任何模块** → 触发铁证 3
- ❌ **碰 `libanort` / `libanogs`** → 触发铁证 4

### P1：保持现状（已做到）

- ✅ 官方渠道安装游戏
- ✅ 零注入（`process_vm_readv` 外部读）
- ✅ 不写游戏目录
- ✅ `TracerPid = 0`
- ✅ 无 zygisk 痕迹

### P2：可优化（已做）

- ✅ 悬浮窗改为 SurfaceControl（无 APK/包名/权限）
- ✅ 图层名随机化
- ✅ 关闭旧 APK 悬浮窗

### P3：无解

- ❌ `/proc/modules` 里的 `kernelsu`
- ❌ `/system/bin/su` 存在
- ❌ 服务端行为模型

---

## 八、每次使用前的自查表

```sh
# 1. 确认游戏是官方包（不能改过）
adb shell pm path com.tencent.KiHan
# 应该指向 /data/app/... 且未被修改

# 2. 确认没有 inline hook 痕迹（游戏进程里 Cyp 无外来 so）
adb shell "su -c 'grep -cE \"frida|gum-js|xposed|lspatch\" /proc/\$(pidof com.tencent.KiHan)/maps'"
# 应该是 0

# 3. 确认 TracerPid = 0
adb shell "su -c 'grep TracerPid /proc/\$(pidof com.tencent.KiHan)/status'"
# 应该是 TracerPid: 0

# 4. 确认游戏目录没被写
adb shell "su -c 'ls -la /data/data/com.tencent.KiHan/files/ | grep -E \"\.dh|\.esp\"'"
# 应该为空

# 5. 确认图层名不可识别
adb shell "dumpsys SurfaceFlinger --list | grep -ci esp"
# 应该是 0
```

---

## 九、参考来源

| 来源 | 内容 |
|---|---|
| [Lixense/ff-ace-anticheat-analysis](https://github.com/Lixense/ff-ace-anticheat-analysis) | ACE 四类铁证的字节级实证（Free Fire / armeabi-v7a） |
| [divarvian/honor-of-kings-RE-research](https://github.com/divarvian/honor-of-kings-RE-research) | 王者荣耀逆向，zygisk 痕迹导致崩溃的实证 |
| [shiedless/tencent-ace-anogs-notes](https://github.com/shiedless/tencent-ace-anogs-notes) | iOS 侧 ACE 构建方式 |
| [e2168708352-web/kihan-esp](https://github.com/e2168708352-web/kihan-esp) | 进程外只读 ESP 的实现与自评估 |
| [msantiagodev/ACE-ANTICHEAT](https://github.com/msantiagodev/ACE-ANTICHEAT) | arm64 / UE4 参考笔记 |

---

## 十、一句话总结

**ACE 抓的是"你动了游戏"，不是"你有 root"。**

当前方案四类封号铁证全避开（客户端四项 10/10），但**整体隐蔽性 7.0/10**——
扣分来自 root 暴露面（5/10）与服务端行为模型（2/10），这两项技术上无解。

**最该做的事不是继续加固客户端，而是用独立小号、只画线不改操作。**
