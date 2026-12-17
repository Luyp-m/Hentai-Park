# 4B.1 交付与真机验收

2026-12-17 · dev · 0.17.2 Build 97 独立验收。交付至本人体验及总控复核，尚无正式覆盖结论。B02–B04 保持 PARTIAL，U04 真实后台过期 BLOCKED。未进入 4C，无核心库迁移、业务主键修改、插件协议改动或新框架。

- [B101–B115 矩阵、根因及 V17](4b1-regression-matrix.md)
- [32 项 UI 问题，24 项已在限定范围内解决，8 项部分完成](4b1-ui-audit.md)
- [组件、密度、可逆配置](4b1-design-system.md)
- [性能原始条件、限制和结果](4b1-performance.md)

## Git 证据

主工程初始工作区干净。4B 基线 a28f60bd。Skills 提交 536aeb4d 起初只在本地。命令行缺少远程写入凭证，使用 GitHub 连接器按父提交和精确树逐个快进 dev，检查预期父 SHA，禁止强推。远端重新创建提交，保留本地原提交。下表左列是本机测试引用，右列是 dev 上相同内容的引用。文档提交用本文件的首次 git log 定位，避免自引用。未修改 main 或同步上游。

|本机|dev|范围|
|---|---|---|
|536aeb4d|16a700c3|工程技能|
|e58e7440|1d82c1a7|组件、度量和八语言|
|ac204a10|c9da465b|快捷入口、五根、编辑|
|59ed08c5|f95a400a|首载、刷新、空态及二级页面|
|153a96fe|8b3734ba|导航、通知、隐私|
|ccf804a1|7c5b99d7|布局、状态和锁回归|
|84b64340|3873acc0|三维审查后的针对性修正|
|028ef004|bfca00af|显式观察栈和解码封面清理|

相对 16a700c3 的文件清单如下，业务与测试 23 个文件，文档另计。

- assets/i18n 下 ar、en、es、ja、ko、ru、zh-Hans、zh-Hant 八份 JSON。
- clients/apple/App 下 AggregateSearchPage、ChartPage、DownloadQueue、FavoriteShelf、GameResources、HistoryShelf、NovelReader、ParkApp、ParkDesignSystem、ParkStyle、SourceDirectory、SubscriptionNotifications、SubscriptionPage 的 Swift 文件。
- clients/apple 下 Sources/ParkCore/RootNavigation.swift、Tests/ParkCoreTests/RootNavigationTests.swift。
- docs 下 TASKS.md、design/IOS.md，round4 下 README.md、11-development-roadmap.md、4b-navigation-acceptance.md 及本轮 5 份 4b1 文档。

## 工程验证

本轮实际执行结果。日志名相对 test/。末次代码修正仅涉及 App 视图和封面缓存，未改 Core、公用资源或 Rust。针对 App 重建和运行复测，未重复无关套件。

|项目|结果|证据及限制|
|---|---|---|
|Rust|PASS|cargo test --workspace --locked --no-fail-fast -- --test-threads=1，b41-r.log 共 58 通过。含队列限并发、失效派发与暂停删除、取消及重试、Range、存储升级与跨站隔离|
|JS|PASS|node --test tools/website-statistics/validate.test.mjs，b41-js.log 15 通过。仅本地契约，不含线上抓取|
|ParkCore|PASS|swift test，b41-sw.log 40 个 XCTest 通过。导航原 8 和新增 10，另含下载存储、个人站点、隐私、升级、加密备份和统计。九项排列的失败断言已修复并重跑|
|资源|PASS|node tools/check_localizations.mjs，应用 2415、Web 2137 项。publish_sources.mjs 离线清单 b41-index.json 共 85 个源。无站点变更或线上验证|
|UniFFI|PASS|tools/build_apple_core.py 的现有构建逻辑，临时目录仅生成 arm64 iOS、iOS 模拟器、macOS 三片。b41-native.log、b41-rebuild.log，三组 Swift、头文件及模块映射递归 diff 一致|
|iOS|PASS|b41-debug.log、b41-release.log。Xcode generic iOS、最低 15.0，独立签名配置，两包 codesign --verify --deep --strict 并将内置 ParkSources 与生成目录逐文件比较|
|macOS|PASS|b41-mac.log，generic macOS arm64 Debug 无签名编译。非安装或运行结论|
|真机安装启动|PASS|b41-install.log、b41-launch.log。iPhone 17 Pro Max，devicectl 安装前后同一 com.epoint.hentaipark.integration 从 96 到 97，启动后 12 秒进程存在。com.epoint.hentaipark 保持 0.16.1 (90)。未卸载、未读取个人库。升级数据完整性由本人验证|
|机器条件|BLOCKED|没有 iOS 15 运行时。实际 Face ID、系统录屏、锁屏、后台过期需本人或系统配合|

曾出现 CodeSign 内部错误和中间产物消失，构建数据库报 I/O 错误。原因未证实。临时目录重新编译全部架构并校验。再生成阶段默认构建号为 93，被安装前检查拦截。仅临时验收工程 BuildVersion.xcconfig 设为 97，重建并复核，正式版本配置不变。后续打包必须再次指定独立包和构建号。残留警告为传统 header map 和 macOS 的 NSFaceIDUsageDescription 空值，不代表已验证系统认证。

## Skills 与范围

当前会话原生项目目录为 Downloads 旧副本。直接读主工程 AGENTS.md 及 diagnosing-bugs、code-review、release-check 的 SKILL.md。落实复现与回测、三维只读复核及 Apple 适用的构建签名、资源、安装检查。非跨会话交接，未调用 handoff。未触发发布、打标签和其他平台分发。SK20 第一份样本及 V17 见矩阵。

## 截图交付

本机 test/b41-shots/index.md、test/b41-screenshots.zip。32 个场景、5 张附图和 7 张 96 对照图，另有索引。ZIP 校验通过，SHA-256 `0985973d66bcc6dbdda5d5c6a9b4aae597db57584ae65bf616701f21ea827e7c`。保留 test/b4-shots 原件。仅隔离模拟器运行截图，不含真机、真实点击或私有数据，未跟踪截图和日志。作品排行为本地注入，未证明真实插件能返回榜单。网站统计仅到权限提示。

## 本人操作清单

仅使用验收版 97。不要卸载任一版本。不要为验证而清空历史、重置账号或删除真实下载。

1. 对照原数据抽查书库、排序、历史、进度、站点登录、下载文件、备份设置。用可丢弃样本试手动导出和离线打开。观察升级后的原有列数，旧配置 4 列可改自动。
2. 外观下切三档并重启。编辑入口后先取消再保存，隐藏库、下载和我的，通过全部功能进入并还原。检查首页、键盘、侧滑、横屏、旁白、增大对比度和减少动态效果。
3. 从首页进入两榜、搜索、站点和详情。对已有数据下拉，中途切条件或返回。断网重试两次，确认同查询仍在、有错误且没有双重动画。检查搜索词、筛选、滚动和临时页连续跳转。
4. 漫画、小说换章，跨根后返回，再从历史进入，核对最新锚点。播放中切根核对暂停、继续、画中画和关闭。反复进出浏览器，核对站点会话隔离。下载中切页，检查暂停、取消和离线文件。
5. 订阅更新开启后，在编辑、历史、网站榜和导出弹窗期间分别点通知。撤销弹窗后只消费一次，库隐藏或已有详情时原页面保留。多窗和前后台连发，超过两分钟的旧通知不应跳转。
6. 网站榜作为启动项、三个个人入口、无痕编辑和强杀重开分别测试。退出后核对正常配置未被替代项覆盖。检查双窗口、Face ID 失败取消再解锁、锁屏、切换器、系统录屏和弹窗遮挡。勿保存带个人信息的录屏或日志。
7. U04 另用可弃用下载等待系统实际后台时间到期，再核对暂停、续传和任务一致性。没有系统到期证据时继续 BLOCKED。完成体验后交总控独立复核。
