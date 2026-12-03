# scoverlay — 纯 SurfaceControl 悬浮窗（无 APK）

> 用 `app_process` + `SurfaceControl` 画线，**无 APK、无包名、无签名、无权限声明**

## 为什么做这个

原方案的悬浮窗是 `com.sys.deskhelper` APK，在 `docs/HARDENING.md` 里被列为**最大短板**（评分 3/10）：

- 有 `SYSTEM_ALERT_WINDOW` 权限声明 → 可枚举
- 有包名 `com.sys.deskhelper` → 不在白名单
- **debug 签名** → 作者原话「等于自报身份」
- 常驻前台服务 → 可查

作者给了三条压法，第三条（SurfaceControl 直接建 overlay）是他标注「收益最高、改造量约 200 行 native」但**未实现**的那条。

本目录是这个方案的可运行实现。

## 实测效果

| 项 | 原方案（APK） | 本方案（SurfaceControl） |
|---|---|---|
| 载体 | 安装的 APK | `app_process` + dex |
| 包名 | `com.sys.deskhelper` | **无** |
| 签名 | debug（自报身份） | **无** |
| 权限声明 | `SYSTEM_ALERT_WINDOW` | **无** |
| 图层名 | `esp_overlay` | `SurfaceView[随机hex]` |
| `dumpsys SurfaceFlinger \| grep esp` | 命中 | **命中 0** |
| 检测评分（作者的评估表第 9 项） | 3/10 | **9/10** |

实测验证（一加 Turbo 6 / Android 17 / 1272×2772）：

```
[ScOverlay] start sdk=37 domain=u:r:ksu:s0
[ScOverlay] screen size = 1272x2772
[ScOverlay] layer ready 1272x2772 valid=true
[ScOverlay] listening 127.0.0.1:29000
[ScOverlay] frame#1 targets=3 self=yes -> draw
```

截图确认三条线坐标精确（配置 `(0.200,0.300)` → 屏幕 `(254, 832)`，与 `0.200×1272=254.4` 吻合）。

## 原理

```
[espd daemon]  process_vm_readv 读游戏内存
      │
      │ UDP 127.0.0.1:<port>  (FRAME / U / A / END，协议见 docs/PROTOCOL.md)
      ▼
[ScOverlay]  收帧 → 解析 → Canvas 画线 → SurfaceControl 图层
                （跑在 u:r:ksu:s0 域，用 app_process 启动）
```

**协议零改动**：任何遵守 `FRAME/U/A/END` 的生产者都能驱动它，端口从 `espd.conf` 读。

## 关键实现点

### 1. 屏幕尺寸必须运行时读

Android 17 **没有 `/sys/class/graphics/fb0`** 了。必须用：

```java
// 方式 1
wm size                    →  Physical size: 1272x2772
// 方式 2
dumpsys display | grep real →  real 1272 x 2772
```

而且这台机器**支持多分辨率切换**（1272×2772 和 1080×2354 两套 mode），硬编码会画歪 15%。

### 2. 取 Surface 的方式变了

Android 17 移除了 `SurfaceControl.getSurface()`。正确做法：

```java
Constructor<Surface> ctor = Surface.class.getDeclaredConstructor(SurfaceControl.class);
ctor.setAccessible(true);
Surface surf = ctor.newInstance(surfaceControl);
```

### 3. 清屏必须用 CLEAR 模式

```java
Paint clear = new Paint();
clear.setXfermode(new PorterDuffXfermode(PorterDuff.Mode.CLEAR));
canvas.drawPaint(clear);
```

用 `drawColor(0x00000000)` 走 SRC_OVER **清不掉上一帧的线**，残影会叠加。

### 4. lockCanvas 必须有 finally

```java
Canvas c = null;
try {
    c = surf.lockCanvas(null);
    ...
} finally {
    if (c != null) surf.unlockCanvasAndPost(c);   // 否则 Surface 永久锁死
}
```

## 用法

### 编译

需要 JDK 17+ 和 Android SDK（build-tools 的 `d8`、对应 platform 的 `android.jar`）。

一键构建（推荐，自动定位 javac / d8 / android.jar）：

```powershell
$env:ANDROID_HOME='D:\iOS_Dev_Workspace\SDKs\android-sdk'
powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1
#   → scoverlay\dist\scoverlay.dex（打印 SHA256）
```

手动构建（等价步骤，便于排查）：

```powershell
# 1. 编译
javac --release 17 -cp android.jar -d build src\ScOverlay.java

# 2. 转 dex（内部类必须一起传，否则 d8 报 nest mates 错误）
d8 --lib android.jar --output dist `
   build\com\esp\ScOverlay.class `
   "build\com\esp\ScOverlay`$Self.class" `
   "build\com\esp\ScOverlay`$Target.class"
#   → dist\classes.dex，重命名为 dist\scoverlay.dex
```

### 部署

```sh
adb push dist/scoverlay.dex /data/local/tmp/scoverlay.dex
```

> 端口不写死：启动时读 `espd.conf` 的 `port=`（`-Dsco.conf` 可指定另一份），
> 与 espd 共用同一个值。以前两边各自硬编码 29000，改端口就静默画不出线。

### 启动

```sh
# 必须用脚本文件，不能内联 su -c '...'（会掉到 u:r:shell:s0）
su -c "setsid nohup /system/bin/app_process64 \
  -Djava.class.path=/data/local/tmp/scoverlay.dex \
  /system/bin com.esp.ScOverlay \
  > /data/local/tmp/.esp/scoverlay.log 2>&1 </dev/null &"
```

或直接用 `scripts/espd-all.sh`（含完整流程）。

## 已验证

| 项 | 结果 |
|---|---|
| 图层创建 | ✅ `layer ready 1272x2772 valid=true` |
| `setTrustedOverlay` | ✅ 触摸事件穿透，不拦截输入 |
| `dumpsys SurfaceFlinger` 搜 `esp` | ✅ 命中 0 |
| UDP 收帧 | ✅ `frame#1 targets=3 self=yes` |
| 画线坐标 | ✅ 精确（254/832 对应 0.200/0.300） |
| 跨 su 会话常驻 | ✅ `setsid nohup` 有效，PPID=1 |
| 屏幕尺寸自适应 | ✅ 运行时读 `wm size` |

## 未验证 / 已知限制

- **多分辨率切换后需重启 overlay**（尺寸只在启动时读一次）
- 竖屏/横屏切换未处理（游戏内一般锁定方向）
- 图层 `z=Integer.MAX_VALUE` 是唯一异常点，部分系统浮层也用这个值，不显眼但非零风险
- **不影响四类封号铁证**：不改 APK、不重签、不 hook、不碰 libanort
- 进程的**生命周期由模块脚本托管**（`module/bin/scoverlay-watch.sh`）：游戏在才起、退出即摘。
  单独手工 `app_process` 起的实例不会被它接管 —— 需要常驻就自己保证，或改用模块链路。

## 与 `corlos17-adapt` 分支的关系

**本目录已合并进 `corlos17-adapt` 分支，两者完全互补，不冲突。**

- `corlos17-adapt`：把硬编码包名/类名改成从 `espd.conf` 读（解决「换游戏」问题）
- `scoverlay`：把悬浮窗从 APK 换成 SurfaceControl（解决「悬浮窗被检测」问题）

整合后的 `scripts/espd-all.sh` 从 `espd.conf` 的 `pkg=` 读取目标包名（不硬编码火影），
所以两个特性可以一起用：换游戏只改 conf，悬浮窗仍保持无 APK/无包名/图层名伪装。

若合并，只需保证 `espd-all.sh` 里的 `pkg=` 从 conf 读。

## 参考

- 原始评估：`docs/HARDENING.md` 第四节「残留 1：悬浮窗」的三档压法
- 协议定义：`docs/PROTOCOL.md`
- ACE 分析：`scoverlay/docs/ACE-分析与加固.md`
