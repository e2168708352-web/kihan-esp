# legacy — 已归档的历史方案

本目录存放**不再维护**的实现，仅作历史参考。当前方案见仓库根 `scoverlay/`。

## overlay/ — 旧 APK 悬浮窗

`com.sys.deskhelper` / `com.lcs.esp.OverlayService`：前台 Service + `View`，
从 UDP `127.0.0.1:29000` 收帧，在 `Canvas` 上画线。

**为什么归档**：

| 项 | 问题 |
|---|---|
| 载体 | 安装的 APK，可被 `pm list packages` 枚举 |
| 包名 | `com.sys.deskhelper`，不在任何白名单 |
| 签名 | debug 签名，等于自报身份 |
| 权限 | 声明 `SYSTEM_ALERT_WINDOW`，可查 |
| 图层名 | `esp_overlay`，`dumpsys SurfaceFlinger \| grep esp` 直接命中 |

原始评估见 [`docs/HARDENING.md`](../../docs/HARDENING.md) 第四节「残留 1：悬浮窗」，
替代方案见 [`scoverlay/README.md`](../../scoverlay/README.md)（评分 3/10 → 9/10）。

## 当前方案不依赖本目录

`scoverlay/scripts/espd-all.sh` 只会在启动时**主动停掉**残留的旧 APK 悬浮窗
（`am stopservice` / `pkill deskhelper`），不会安装或使用它。

## 内容

```
overlay/
├── smali/com/lcs/esp/     反编译+改写后的 smali 源码
├── assets/                legacy 专用资源（libhw.config、watch.sh）
├── AndroidManifest.xml
├── build.ps1              apktool 重打包脚本（需要基线 APK）
└── apktool.yml
```

> `esp.js` 现在**只保留仓库根的一份**（`esp/esp.js`）。本目录曾有 28KB 完全相同的副本，
> 两份一起改才不出错、改一份不报错，是纯粹的漂移风险；`build.ps1` 已改为从 `esp/esp.js` 取。
> 构建需要从 Releases 下载旧 `esp.apk` 作为基线（含 androidx 依赖），仓库不存二进制。
>
> 模块打包（`module/build-module.ps1`）只在 `legacy/overlay/dist/esp.apk` 存在时才把它放进 zip，
> 且 supervisor 仅在缺 `scoverlay.dex` 时才会回退到它。
