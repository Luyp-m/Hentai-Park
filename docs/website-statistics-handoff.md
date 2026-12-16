# 网站统计目录验收与交接

日期 2026-12-15，分支 dev，前置 d1d5a48479d6d72ed332d70b803fd4ca458ba598。实现提交 [e71d3e0](https://github.com/Luyp-m/Hentai-Park/commit/e71d3e01cad937dd6424828486fa3302ef6776bf)。详见[架构与授权审计](website-statistics-audit.md)、[输入契约](website-statistics-contract.md)和[任务总控](TASKS.md)。

## SW01–SW16

以下路径缩写对应本页文件清单。PASS 只覆盖所列证据。PARTIAL 表示已有验证及明确缺口，BLOCKED 表示缺少前置条件。没有把演示数据认作生产统计。

| 编号 | 状态 | 内容与文件 | 验证方式 | 本次证据 | 遗留 |
|---|---|---|---|---|---|
| SW01 | PASS | 基线与插件审计，A、J | 同步并重新运行旧测试，查阅协议、目录和数据库 | 工作区原先干净，312277a 快进至 d1d5a48，10/10 | 无 |
| SW02 | BLOCKED | Similarweb，A | 核查官方接口和使用条款 | 尚无成人分类权限、授权样本和缓存许可 | 需提供方确认，未联网抓榜 |
| SW03 | PASS | 独立实体与分区，C、R、S | 跨版本、跨分区反例 | v1/v2 混用拒绝，独立偏好及清空测试通过 | 分类真实含义由提供方负责 |
| SW04 | PASS | DirectoryProvider 字段和规则，C、J、R | 并列、冲突、未知字段、日期与整数边界 | Node 和 Rust 正反例通过 | 仅适用约定结构 |
| SW05 | PARTIAL | 授权文件与 HTTPS 通用适配器，R、S | 文件读入，本机 TLS 服务返回通用 science 数据 | 两种格式成功，12 次请求结果符合预期 | 未提供有展示和长期缓存许可的真实行业端点 |
| SW06 | PASS | JSON 和 HTML 解析，R、J | 畸形表格、注入标签、空行集、异常域名和大小限制 | Node 15/15，Rust scopes_format_and_limits 通过 | 不接受任意网页 |
| SW07 | PASS | 独立 SQLite，R | 临时支持目录建库、重开、清空一个分区 | 另一分区和历史月份可读，核心 schema 无差异 | 无自动清理历史修订 |
| SW08 | PASS | 事务与容错，R | 重复、同月修订、触发器中途报错、网络失败 | 错误后仍为两版两行，指针保留成功值，重复标记 unchanged | 断电损坏未模拟 |
| SW09 | PASS | UniFFI 与 ParkCore，R、S、T | 重生成，逐文件比对，调用三个新增方法 | 三个 arm64 目标绑定一致，最大安全整数和负变化往返正确 | 未构建 Intel |
| SW10 | PASS | 查询、分页和偏好，R、S、T | 101 行跨页、默认最新、指定月份、会话关闭重开 | 首页 100 条，次页原始排名 303，恢复已选地区与月份 | 不跨设备同步 |
| SW11 | PARTIAL | 原生入口与分区，U、L | 真机目标编译、模拟器页面检查 | 空状态默认成人，重启恢复美国筛选和 4 条记录，其他行业独立显示 2 条 | 真机导航、分区切换及辅助功能待验 |
| SW12 | PARTIAL | 更新、过期、离线与异常，U、S、T | 过期判定、离线查询、解析失败、取消、超时 | 旧快照可用，失败结果可读，测试见下 | 真机文件选择、失败反馈及手动刷新待验 |
| SW13 | PASS | 插件标记与隐私，D、S、T | 旧清单、禁用、子域、相似域、无痕、年龄门槛 | 精确匹配与子域通过，未确认或无痕不建库 | 清单域名不证明站点归属 |
| SW14 | PASS | 测试、绑定与构建，R、J、S、T、U、L | 工作区、SwiftPM、真机目标双构建、签名及资源对比 | 15 JS、26 Rust、8 XCTest 全通过，双构建通过 | 原有 headermap 警告 |
| SW15 | PARTIAL | 既有功能回归，D、T、U | 真实内置清单及偏好回归、隔离 WebKit 和 Swift 夹具、下载测试 | 搜索、作品榜、账号能力、Cookie、下载本地回归通过 | 外部登录与站点端到端未测，下载 U04 继续 BLOCKED |
| SW16 | PARTIAL | 安装及验收，U、H | 设备覆盖安装、启动、进程查询 | iPhone 17 Pro Max 启动通过 | 操作验收清单待完成 |

## 构建与测试记录

- Node 22.13，执行 `node --test tools/website-statistics/validate.test.mjs`。修改前 10 项，修改后 15 项，均零失败、零跳过。
- Rust 1.100.1，执行 `cargo test --workspace --locked --no-fail-fast`。26 通过，0 失败，0 忽略。含统计专项 5 项与下载相关 21 项。
- 在忽略目录搭建本机 CONNECT 代理和 TLS 演示服务，使用隔离的信任根和临时支持目录，未改系统证书或生产传输策略。两个 JSON 请求及一个 HTML 请求成功。302 未跟随、403 拒绝、错误 MIME、空响应、格式变更、断开连接、超限、进行中取消与 15 秒超时均命中预期结果。逐次检查旧域名和来源仍可查，服务端断言无 Cookie 或 Authorization。首次复用夹具残留视频分片计数断言，改为校验上述 12 次实际请求后重跑通过。
- Xcode 26.2、Swift 6.2.3，使用 [Apple 构建脚本](../tools/build_apple_core.py)的隔离暂存流程，分别构建 arm64 iOS 真机、模拟器、macOS 切片，执行 park-bindgen 后比对 Swift、头文件和 modulemap。未覆盖工作区生成物。SwiftPM 在含 Generated/ParkSources 的暂存包运行 `swift test`，8 项 XCTest 零失败。额外在隔离包加入 WebKit 测试时 9 项零失败，未重复累计。
- Xcode HentaiPark scheme，generic/platform=iOS，Debug 与 Release 分别构建并执行 codesign 深度严格校验、资源目录逐文件比对。两者均通过，Xcode 提示原工程传统 headermap 警告。Release IPA 归档完整性检查通过。设备构建使用原本地签名配置。临时夹具、证书、绑定、签名配置、日志、截图和安装包均不提交。
- 回归覆盖内置插件发现、搜索和账号能力标记、作品榜选择保存、域名匹配。临时 WebKit 用户分区写入演示 Cookie，第一分区一条、第二分区零条，测试后清除。另运行搜索别名、书签去敏、双搜索响应解析、1 万标题排序、24 小时有效期、820 章数组合和下载统计。八语言 2308 个键一致。无真实账号登录、付费访问或依赖外部数据的测试。

## 设备与人工验收

- 真机为已配对 iPhone 17 Pro Max，系统 27.2.1。使用 devicectl 覆盖安装签名 Release，启动成功，12 秒后查到应用进程。未卸载、未重置数据库、未写入演示快照。未取得真机界面点击或录屏证据。
- iPhone 17 Pro 模拟器，iOS 26.3.1，arm64。首次通用模拟器构建额外请求 x86_64，改用已生成的 arm64 目标后通过。隔离测试包在暂存目录替换启动入口，直接挂载产品页面。冷启动验证默认成人空态和未授权按钮禁用。通过实际 ParkCore 文件 API 导入分区样本、保存 US，再终止进程并启动。恢复检查通过，页面显示美国成人漫画和视频各两条、原始排名 3 和 9、上升 2 和下降 1，另一个分区只出现两条科学数据。截图仅存于本机忽略目录。未通过点击正式导航进入，不能替代手机操作验收。
- 真机剩余操作仅使用有展示和保存权限的快照。进入「排行榜 → 网站统计」确认默认成人分区，核对无痕模式隐藏入口。分别导入两种分区的授权文件，检查跨区拒绝、并列和变化、已装站点标记。选地区与月份后退出重开并断网查看。用获准地址刷新，取消一次并确认旧数据保留。切换分区和关闭面板，检查返回及排版。不要清除已有个人快照。若真实数据授权未落实，先用契约里的通用演示文件验证文件选择流程。
- 下载 [U04](download-acceptance.md) 仍为 BLOCKED。安装、进程存活和本次统计测试都不提供后台过期回调证据。

## 变更文件

| 缩写 | 路径 |
|---|---|
| R | `native/park-ffi/src/source_service.rs`、`native/park-ffi/src/source_service/website_statistics.rs` |
| D | `native/park-ffi/src/source_service/discovery.rs`、`clients/apple/Sources/ParkCore/SourceLibrary.swift` |
| S | `clients/apple/Sources/ParkCore/WebsiteStatistics.swift` |
| T | `clients/apple/Tests/ParkCoreTests/WebsiteStatisticsTests.swift` |
| U | `clients/apple/App/ChartPage.swift` |
| J | `tools/website-statistics/validate.mjs`、`tools/website-statistics/validate.test.mjs` |
| L | `assets/i18n/` 下 ar、en、es、ja、ko、ru、zh-Hans、zh-Hant 共 8 个 JSON |
| A | `docs/website-statistics-audit.md` |
| C | `docs/website-statistics-contract.md` |
| H | `docs/website-statistics-handoff.md`、`docs/TASKS.md` |

代码与测试合为一次提交，随后单独提交本页及配套文档。复核时可运行 `git log --oneline d1d5a48..HEAD -- docs/website-statistics-handoff.md native/park-ffi/src/source_service/website_statistics.rs`。

## 2026-12-16 产品调整

SW02 在线获取方向 ARCHIVED。保留 SW01–16 的旧数据、解析、事务、筛选及测试，旧入口移至网站排行的数据管理。外部快照不参与[个人排行](website-ranking-plan.md)，不自动导入或删除既有记录。个人统计独立关闭与清空。
