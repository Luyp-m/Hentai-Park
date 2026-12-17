# 项目总控任务记录

## 2026-12-15 · dev 网站统计目录

基线 d1d5a48，代码 e71d3e0。查看[逐项验收矩阵及构建、设备记录](website-statistics-handoff.md)、[架构与权限评估](website-statistics-audit.md)和[导入契约](website-statistics-contract.md)。

| 任务 | 状态 | 交付与待办 |
|---|---|---|
| SW01、SW03–04、SW06–10、SW13–14 | PASS | 独立分区、解析、存储、绑定、查询、隐私门槛、测试及双构建 |
| SW02 | BLOCKED | Similarweb 成人分类接口授权、展示和历史缓存权未证实 |
| SW05 | PARTIAL | 授权文件与 HTTPS 通道已用隔离数据验证，缺真实持权通用数据源 |
| SW11–12、SW15–16 | PARTIAL | 原生展示与回归已验证部分路径，Release 已安装启动，真机交互与真实账号流程未签收 |

统计分区默认成人，其他行业独立切换，不预置榜单或使用过滤名单。下载 U04 继续 BLOCKED。

## 2026-12-15 · dev 下载模块

当前状态为**待真机后台验收**。以[验收矩阵](download-acceptance.md)和[工程报告](download-review.md)为准。未发现已有独立总控文件，本页从此次交付开始记录。

| 任务 | 状态 | 交付范围 |
|---|---|---|
| V01 同步与审查 | PASS | a92ab7c 至 fe2b636 的 35 个提交，10 个文件 |
| V02 构建 | PASS | arm64 Rust、UniFFI、ParkCore XCTest、iOS Debug 与 Release |
| V03 回归 | PASS | 21 项 Rust、4 项 XCTest、本机 TLS、SQLite、存储与 Swift 隔离夹具 |
| V04 风险处理 | PASS | 下载错误、重试事务、取消、断点、隐私、预检边界和绑定已处理，实机系统调度另计 |
| V05 交付 | BLOCKED | 修复 6659109 已同步，Release 覆盖安装并启动，U04 等待系统后台过期证据 |

下一次更新需填写 U04 的系统版本、时间、过期回调及恢复结果。未达到实机签收条件前保留 BLOCKED。跨设备个人备份继续暂缓。

## iOS 个人定制增量计划

基线 ae82f76，检查点 checkpoint/ios-before-home-ae82f76。US01–08 P0 IN_PROGRESS → IR01–10 P0 PENDING → WR01–12 P1 PENDING → HR01–12 P1 PENDING。IR06 / U04 BLOCKED。禁止自动合入 dev。

## 2026-12-16 · 个人排行与首页

以[逐项验收矩阵](ios-regression-matrix.md)取代本轮起始计划状态。42 项中 PASS 9、PARTIAL 30、BLOCKED 3。集成分支 fbd7cff，功能分支实现 9d55945，未合入 dev。IR06 / U04 保持 BLOCKED。

- [上游审计](upstream-integration-audit.md)及[覆盖审计](website-coverage-audit.md)
- [排行口径](website-ranking-plan.md)、[首页改造](home-redesign-plan.md)及[交互规范](ios-interaction-guidelines.md)

## 第二轮更新 · 0.17.2 (94)

第二轮以[验收矩阵](ios-round2-acceptance.md)为准。R01 PASS，R02–R13 PARTIAL。核心测试 58 Rust、15 JS、19 XCTest 通过。独立包 0.17.2 (94) 已覆盖安装。保留 dev、main 和 U04 BLOCKED。

## 第三轮 · 0.17.2 (95)

dev 为主力分支，独立包 95 覆盖 94，真机启动受锁屏限制。正式包 90 保留。U04 BLOCKED。 见[第三轮验收](ios-round3-acceptance.md)。

## 第四轮 4A · 2026-12-17

[调研与任务入口](round4/README.md) 已提交复核，4B–4H 共 24 项尚未开发。Build 95 启动、U04、正式覆盖、真实导航与性能验收继续保留。

## 第四轮 4B · 2026-12-17

[导航验收与人工清单](round4/4b-navigation-acceptance.md) · [26 项依赖矩阵](round4/11-development-roadmap.md)。B01 规则 PASS，B02、B03 已实现，端到端验收 PARTIAL，B04 PARTIAL。Rust 58、JS 15、XCTest 30 通过。独立 Release 96 覆盖 95，真机启动并确认进程。正式包 90 未动。U04 仍 BLOCKED。H02 仅前置 H03B，4C 等待本人及总控复核。

## 2026-12-17 · 4B.1 Apple 界面与导航

[交付及本人操作清单](round4/4b1-acceptance.md) · [B101–B115 逐项矩阵](round4/4b1-regression-matrix.md)。B101、B102、B106 在定义范围 PASS，其他 12 项 PARTIAL。独立 0.17.2 (97) 从 96 覆盖安装并启动，正式 0.16.1 (90) 未改。V17 在本次三维审查中补验通过。SK20 首份样本，待累计。保留 B02–B04 PARTIAL、U04 BLOCKED。停在 4B.1 等待本人及总控复核，未启动 4C。
