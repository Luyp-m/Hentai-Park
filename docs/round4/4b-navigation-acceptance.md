# 4B 导航验收 · 2026-12-17

**结论**　可交独立复核，B04 仍为 PARTIAL。停止在 4B，未对正式包或核心数据库执行升级。U04 仍为 BLOCKED。

## 基准和范围

- dev 起点 e2fd1954981bdc43c9a909f1552255129c183237，初始工作区干净，本地 checkpoint/4b-e2fd1954。仅推送 origin/dev。回退评估以检查点和保留的旧窗口键为准，不要清空偏好或卸载。
- upstream/main ae0acc49471cf5b1147495440feb5ab773bb343e 相比 4A 无新增。共同祖先后上游有 33 条提交，Apple 路径只有 9dc14f58 触及 ParkApp 的 macOS 引导快捷键。与本轮兼容处理同一位置，后续同步应人工核对。没有上游 ParkStyle、导航、首页、发现、收藏或隐私增量。未合并上游。当前工作副本本地 main 为 5b382d35，origin/main 为 46311865，均未改动。
- [注册与恢复](04-navigation-architecture.md) · [阶段依赖](11-development-roadmap.md) · [后续约束](12-risk-and-decision-register.md)。代码按最终树联合验证，不把中间提交视为独立可安装版本。

|任务|状态|远端提交与文件|交付与边界|
|---|---|---|---|
|B01|PASS|a8d26f62 · clients/apple/Sources/ParkCore/RootNavigation.swift，assets/i18n 八语言 JSON|12 个 ID、旧键映射、布局编解码和隐私策略。仅指规则及单测|
|B02|PARTIAL|8a9259a9 · clients/apple/App 下 ParkApp、ParkStyle、FavoriteShelf、AggregateSearchPage、ChartPage、IsolatedSitePage|五根、每窗独立根路由、共享预览、隐藏目标临时展示完成。真实媒体、通知及多窗尚缺完整路径|
|B03|PARTIAL|157fc295 · ParkStyle、ParkApp|编辑、增删替换、拖动、启动页、取消、确认恢复及整体保存。已测模型、目录及编辑页，真人拖动、保存失败交互待验|
|B04|PARTIAL|610ff257 · ParkApp、ParkStyle、SiteDownload、SourceDirectory、RootNavigation，新增 Tests/ParkCoreTests/RootNavigationTests.swift|修正根分派条件、隐藏根二次弹窗宿主、遮挡与旧 SDK 兼容。双构建、安装、专项自动化通过，人工项目见下表|

文档改动包括本页、TASKS、round4 下 README、04、11、12 及 design/IOS。未增加第三方依赖、持久化业务字段或网络授权。

## 操作与复用

首页的编辑、排序、兴趣与个人块继续使用 HomeBlocks、HomePolicy。发现独立显示搜索、站点、作品榜、个人网站榜及 HomeSiteGroups。两页使用现有聚合搜索、站点和预览服务，同窗口 ParkPreviewStore 按键共用请求与缓存，隐私切换取消并清空。没有另建推荐流，探索增强归 4E。原收藏仍使用原键、分类、ShelfOptions 和 FavoriteShelf，资源库更多中的已关注作者复用搜索的关注入口，继续看复用历史，下载跳转既有队列。DownloadQueue 在 App 持有，切根不新建 worker。设置、备份、应用锁及诊断保留。

我的 → 应用设置分组 → 底部导航，或任一根的省略号 → 全部功能 → 底部导航。隐藏我的仍可直接打开应用设置或临时进入我的。可选首页、发现、资源库、下载、我的、搜索、全部站点、网站排行、作品排行、浏览器、浏览历史、稍后看。恢复默认确认后仍需完成保存。无痕不持久覆盖原布局。macOS 沿用原有平台能力，目录不提供 iOS 专有网站排行、浏览器。

## 22 项自动化覆盖

以下 PASS 的范围仅为列出的模型断言。窗口、通知、编辑手势等系统行为单独计入平台验收。测试位于 RootNavigationTests，表内函数均以 test 开头。

|编号|用例|函数或附加证据|状态|
|---|---|---|---|
|01|旧 0/1/2/3 → 首页/资源库/下载/我的|LegacyOnceAndUnknown，图 18|PASS|
|02|标准五键顺序|LegacyOnceAndUnknown，图 01|PASS|
|03|三项往返|CustomLengthsAndCorruption，图 08|PASS|
|04|四项往返|CustomLengthsAndCorruption，图 09|PASS|
|05|自定五项往返|CustomLengthsAndCorruption，图 10|PASS|
|06|重复项拒绝及禁止重复替换|CustomLengthsAndCorruption、DraftReplacementMovesStartupAndBounds|PASS|
|07|少于三、超过五、边界增删|同 06|PASS|
|08|未知 ID、缺失键|LegacyOnceAndUnknown、CustomLengthsAndCorruption|PASS|
|09|非法编码和未知版本回退|CustomLengthsAndCorruption|PASS|
|10|新版窗口值优先于旧值，重复解析|LegacyOnceAndUnknown|PASS|
|11|移除当前项回退到启动项|WindowReorderAndRemoval|PASS|
|12|隐藏我的仍列于两种模式的目录|WindowReorderAndRemoval，图 06、11 实际显示设置|PASS|
|13|失效启动项拒绝，移除启动项后重选|CustomLengthsAndCorruption、DraftReplacementMovesStartupAndBounds|PASS|
|14|重排保持业务 ID|WindowReorderAndRemoval|PASS|
|15|全受限入口临时补齐|PersonalOnlySubstitutionDoesNotPersist，图 14|PASS|
|16|退出后原配置不变|PersonalOnlySubstitutionDoesNotPersist|PASS|
|17|资源库隐藏或繁忙走临时订阅页|HiddenLibraryNotificationDoesNotChangeLayout|PASS|
|18|两个独立选择在布局变更时分别恢复|WindowReorderAndRemoval|PASS|
|19|草稿变动不写正式值，可丢弃|CancelSaveRelaunchReset|PASS|
|20|保存后重建 UserDefaults 读取，非法草稿不覆盖|CancelSaveRelaunchReset、DraftReplacementMovesStartupAndBounds|PASS|
|21|恢复标准仅更新导航，保留首页和旧键|CancelSaveRelaunchReset，图 13 为确认框|PASS|
|22|年龄、引导、锁、遮挡、无痕的 32 种通知组合|NotificationGate，图 00 为年龄门|PASS|

## 测试、构建与真机

以下文件位于本地忽略目录 test/。模拟器只使用临时数据，未向真实账号发起操作。

|验收|结果|证据及限制|
|---|---|---|
|Rust workspace|PASS|cargo test --workspace --locked --no-fail-fast -- --test-threads=1，b4-r-final.log 共 58 项，含 queue 批量、暂停删除后迟到派发及重试、worker 限额释放、媒体断点、取消、备份与隔离|
|JS 和静态资源|PASS|node --test tools/website-statistics/validate.test.mjs 共 15 项，b4-js.log。check_localizations.mjs 校验八语言主应用 2411 键、Web 2137 键。publish_sources.mjs 离线生成 85 个官方源，未实测线上插件|
|ParkCore|PASS|swift test，b4-sw.log 的 XCTest 汇总 30 项零失败，其中导航 8 项，其余 22 项含 HomeRecovery、PrivateHomePreservesOriginalOrder、隐私去重、跨窗顺序、迟到回调、下载存储预检与加密恢复|
|iOS|PASS|arm64 设备、模拟器、macOS 的 UniFFI 生成目录一致。最低目标 iOS 15.0，设备 Debug、Release 均通过 codesign --verify --deep --strict 和 ParkSources 逐文件比较，见 b4-debug.log、b4-release.log。临时构建配置 96，仓库未永久改动签名与版本|
|macOS|PARTIAL|generic macOS arm64，目标 12.0，Debug 无签名构建通过，b4-mac.log。修复默认快捷键、列表分隔线及胶囊边框可用性。仍有传统 headermap、macOS Face ID 描述警告，未运行桌面交互|
|独立真机包|PASS|iPhone 17 Pro Max，iOS 27.2.1，devicectl 安装前后 com.epoint.hentaipark.integration 0.17.2 从 95 到 96，无卸载。Release 启动 12 秒后按新安装路径匹配 1 个进程。b4-install.log 和 b4-launch.log。正式 com.epoint.hentaipark 始终为 0.16.1 (90)。未读取个人库验证数据内容|
|正常入口与界面|PARTIAL|未替换入口的模拟器 Debug 到首次年龄确认。iOS 26.3 隔离演示包使用本地样本、程序化配置和路由显示五根、目录、设置、无痕、深色、大字、iPad 分栏及发现 → 搜索 → 资源库 → 发现。不能证明授权后业务全流程|
|系统环境|BLOCKED|没有 iOS 15 运行时。iOS 15 路径只做源审和编译。真人 Face ID、锁屏及系统后台过期仍缺本人或系统证据|

截图见本地 test/b4-shots/index.md、test/b4-screenshots.zip，00 原入口、01–18 隔离演示、route 与 stress 两张补图。演示包与验收包隔离，没有把演示入口、个人截图、日志或签名配置提交到 Git。

## 性能与后续实测

iPhone 17 Pro Max 模拟器 26.3，Debug 每次终止进程，按 95、96 分组各启动四次，每组去掉首轮。以发出启动命令到截图主体匹配年龄页为近似上界，包含工具和截图轮询耗时。95 三次为 1.150、0.907、0.959 秒，96 为 0.930、0.944、0.891 秒。中位数 0.959 → 0.930 秒，启动后约 5 秒 RSS 中位数 237808 → 237520 KiB。样本少且存在缓存，不能宣称提速或外推到正式首页，见 b4-timings。

隔离演示单次脚本按资源库、下载、我的、首页循环六轮，穿插六次设置进退。b4-stress3 共 36 个约一秒间隔 RSS 样本，峰值 324912 KiB，末次 312960 KiB，最终画面回到首页。早期脚本随设置返回重复触发，已改为单次执行后重测。未测长时泄漏、实际站点请求总数、真实播放器与 WebView 常驻开销或帧率。

### 本人验收清单

1. 核对独立包 96 升级后原收藏、分类、首页块、下载记录、登录和当前窗口。确认首页详情、发现搜索结果详情、资源库分类作品、下载详情、我的二级设置各自返回，播放结束及侧滑后不串栈。
2. 拖动、增删、替换到三至五项，取消和保存各一次。隐藏我的，从全部功能打开应用锁及底部导航。用新窗口验证启动页，重排后验证原窗口选择。恢复默认先取消再确认保存，核对首页未重置。
3. 将个人排行、历史和稍后看设为入口，进出无痕，检查正常布局恢复且不自动打开敏感页、不补记。验证安全屏幕、录屏、后台遮挡、锁屏、认证失败及成功。
4. 隐藏资源库后从真实订阅通知进入并返回，测试锁定、未完成授权和多窗仅目标窗响应。补做横竖屏切换、iPad 分窗、VoiceOver、最低系统和 macOS 交互。
5. 下载中持续切换页面，验证没有重复 worker、意外取消或丢失状态。U04 需真实系统后台到期及恢复证据。正式覆盖及 4C 均等本人和总控复核。

## 4B.1 增量回归

保留本页 Build 96 历史证据及状态。Build 97 对切根释放、章节恢复、临时路径、通知门槛及私密状态的修改与测试另见[4B.1 回归矩阵](4b1-regression-matrix.md)。
