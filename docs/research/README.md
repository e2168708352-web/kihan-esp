# 参考研究材料

本目录收录**外部公开项目的逆向分析笔记**，用于对照 ACE 反作弊的实现与检测逻辑，**不是本仓库原创内容**，版权归原作者。

> 笔记正文里的相对路径（`truevision/`、`kernel/`、`zygisk-esp/` 等）指**原项目**的目录结构，
> 不是本仓库的路径，点开自然 404。原文保留原样，方便对照上游。

本项目自身的研究结论在：

- [`scoverlay/docs/ACE-分析与加固.md`](../../scoverlay/docs/ACE-分析与加固.md) — 本项目对 ACE 四条封号铁证的分析与加固方案（一加 Turbo 6 / ColorOS 17 实测）
- [`docs/HARDENING.md`](../HARDENING.md) — 暴露面分析
- [`docs/SECURITY-ASSESSMENT.md`](../SECURITY-ASSESSMENT.md) — 逐项量化评估

---

## 外部参考清单

| 文件 | 原项目 | 目标 | 平台 | 用途 |
|---|---|---|---|---|
| `参考-tencent-ace-anogs.md` | tencent-ace-anogs-notes | AnoSDK / anogs（TSS） | iOS arm64 | 理解 libanogs 的构建方式与上报链路 |
| `参考-ff-ace-analysis.md` | ff-ace-anticheat-analysis（作者 Lixense / haithem08） | ACE 在 Free Fire 内的实现 | armeabi-v7a (OB54) | 对照 ACE 双库（anogs/anort）的分工 |
| `参考-hok-re-research.md` | TrueVision | 王者荣耀（sgame v11.3.1.x） | Android arm64 | 对照同类游戏的进程外读内存 + ESP 实现思路 |

> 来源为公开 GitHub 项目，此处仅作技术参照保留。若原作者要求移除，请联系 [@BS029632](https://t.me/BS029632)。

---

## 与本项目的关系

这三篇提供的是**同类对抗场景的对照视角**，用于验证本项目的几条判断：

1. ACE 的报告走游戏自己的 `tss_sdk_send_data_to_svr`，不是独立进程上报
2. `libanogs`（检测/采集）+ `libanort`（运行时/自毁）双库分工
3. 进程外只读（`process_vm_readv`，`TracerPid=0`）可避开 `.text` inline hook、so 注入这类客户端铁证

注意：这些结论来自**不同游戏、不同 ACE 版本**，不能直接套用。本项目的实测数据见 `scoverlay/docs/ACE-分析与加固.md`。
