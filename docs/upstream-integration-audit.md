# IOS06–IOS07 上游集成审计

2026-12-16 · [内部 PR #1](https://github.com/Luyp-m/Hentai-Park/pull/1) · 仅 integration/upstream-sync

**暂缓合入 dev。** 代码可供独立审查，真机业务流程与后台过期验收仍未闭环。未修改 main、dev 或上游仓库。

## 合并依据

- 第一父提交 `f337114bec4ccceef4a954e2499db3ac5c719702`，第二父提交 `9a4bc37551c4b20973a36b868ae9648a95ee74c0`，共同祖先 `2b402a1c9649acb170e8d0307a8a5487f73f9e9b`。分叉两侧分别有 56 和 106 个提交。
- 原开发目录保持原分支。独立工作树执行 `git merge --no-commit --no-ff 9a4bc37551c4b20973a36b868ae9648a95ee74c0`，逐文件处理 40 个冲突。相对第一父提交实际变更 582 个文件，PR 初始两端差异与合并结果的比较基准不同。
- 远端双父提交 `18440d8f042cc8fca57f737a98f767bceae0d746`。本地合并 4a51c77 经 GitHub API 写入，重新 fetch 后父提交顺序与树 `6f24475d91b894b69e7630feec160f730cbe82af` 均一致。完整变更清单用 `git diff --name-status f337114 18440d8`，个人差异用 `git diff --name-status 9a4bc37 18440d8`。

## 冲突清单

① 上游独有，② 个人独有，③ 重复实现，④ 接口或架构差异，⑤ 持久化兼容。多项可并存。

| 文件 | 类别与取舍 |
| --- | --- |
| `assets/i18n/ar.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/en.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/es.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/ja.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/ko.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/ru.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/zh-Hans.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/i18n/zh-Hant.json` | ③ 合并两边键集，同名键只保留一份，校验占位符。 |
| `assets/sources/index.json` | ①③ 与上游清单一致，匹配 JM 版本。 |
| `assets/sources/jm.js` | ①③ 使用上游 0.0.17 实现，避免维护重复解析逻辑。 |
| `clients/apple/App/AggregateSearchPage.swift` | ②④ 保留个人查询缓存、别名和导航，接入参考查询、建议和翻译，隐私模式限制建议。 |
| `clients/apple/App/ChartPage.swift` | ②③ 保留网站统计入口和安全原址跳转，接入上游过滤内容确认。 |
| `clients/apple/App/DownloadQueue.swift` | ②④ 保留暂停、取消、后台生命周期和有限重试，匹配新版网络错误。 |
| `clients/apple/App/FavoriteShelf.swift` | ③④ 在新版收藏数据流保留个人列表交互。 |
| `clients/apple/App/HistoryShelf.swift` | ③⑤ 沿用上游历史读取逻辑，兼容个人历史页面和隐私状态。 |
| `clients/apple/App/MovieReader.swift` | ③④ 合并沉浸播放、重试状态及音频控制，保留个人播放器交互。 |
| `clients/apple/App/NovelReader.swift` | ③④ 保留原生阅读导航，接入上游阅读组件变更。 |
| `clients/apple/App/ParkApp.swift` | ②④ 合并应用入口、导航、会话初始化与队列生命周期。 |
| `clients/apple/App/SiteConfirmation.swift` | ①④ 接入上游站点确认流程，共用明确返回字符串的 WebKit UA 读取。 |
| `clients/apple/App/SiteSettingsPage.swift` | ③④ 保留个人站点操作并适配上游设置接口。 |
| `clients/apple/App/SourceDirectory.swift` | ②④ 结合上游站点可用性和个人目录、原站访问入口。 |
| `clients/apple/App/SubscriptionPage.swift` | ③ 合并订阅页面布局与个人导航。 |
| `clients/apple/App/TavernLibraryPage.swift` | ③ 合并酒馆库页面及个人导航。 |
| `clients/apple/App/VoiceDirectoryPage.swift` | ③ 合并音声列表与个人导航。 |
| `clients/apple/Park.xcodeproj/project.pbxproj` | ④ 合并工程引用与编译输入，双配置验证链接。 |
| `clients/apple/Sources/ParkCore/AggregateSearch.swift` | ②④ 保留限定站点搜索，排除停用和不可用站点，沿用上游参考域名。 |
| `clients/apple/Sources/ParkCore/ProgressSession.swift` | ④⑤ 采用新版存储初始化与备份接口，保留下载和统计调用。 |
| `clients/apple/Sources/ParkCore/SourceLibrary.swift` | ②④ 合并站点元数据和新版库接口，保留域名关联。 |
| `clients/web/DEPLOYMENT.md` | ①③ 采用上游部署说明，与上游 Web 构建配套。 |
| `native/park-ffi/src/offline.rs` | ②④ 对接上游离线流程和个人下载资格、错误处理。 |
| `native/park-ffi/src/source_service.rs` | ②④ 在上游服务中保留独立统计模块和下载接口。 |
| `native/park-ffi/src/source_service/discovery.rs` | ②④ 在新版清单输出增加 homepage 和 websiteDomains。 |
| `native/park-ffi/src/source_service/downloads.rs` | ②④⑤ 保留任务状态检查、下载预检和失败分类，适配新版传输及测试密钥。 |
| `native/park-ffi/src/storage.rs` | ④⑤ 保留加密初始化和个人存储访问，隔离测试密钥。 |
| `native/park-media/src/download.rs` | ②③④ 合并上游传输改进与 Range、长度、断点和取消检查。 |
| `native/park-media/src/hls/fetch.rs` | ③④ 合并 HLS 获取和网络错误分类，保留浏览器会话隔离。 |
| `native/park-media/src/remote_image.rs` | ①④ 沿用上游远程图片处理和网络接口。 |
| `native/park-storage/src/downloads.rs` | ②⑤ 保留下载记录访问和新版存储接口，不改表结构。 |
| `native/park-storage/src/downloads/queue.rs` | ②⑤ 保留持久化状态保护和过期调度回归测试。 |
| `tools/generate_public_contract.mjs` | ①③ 对齐上游公开契约生成逻辑，逐字节核验两个 TS 输出。 |

## 非冲突区域与风险

- Downloads.swift 与队列、FFI 联查。保留基础预检、手动切线、失败隐私处理和导出。预检不能保证全量空间，远端响应在传输中校验。传输和任务层都有重试预算，实网总耗时仍需观察。
- 修复 AppleSourceBrowser 和 SiteConfirmation 获取 User-Agent 时可能选中 Void 重载的问题。通过明确回调读取字符串，编译通过，未验证真实站点登录。
- 核心 schema 仍为 v10，网站统计保留独立库和 UniFFI 接口。新版加密依赖密钥，旧客户端降级读取未验证。仅测试夹具使用测试密钥，修复 exports、downloads 和 website_statistics 等测试初始化失败，生产保持密钥要求。
- 吸收上游设计组件、站点启用状态和隐私机制。保留个人导航、搜索范围和下载操作。设计一致性、手势、视频全屏及用户数据升级仍需实机确认。

## 复测记录

| 项目 | 结果 | 证据与边界 |
| --- | --- | --- |
| Rust | PASS | 生成运行时 polyfills 后运行 cargo test --workspace --locked --no-fail-fast，55 通过，0 失败，0 忽略。覆盖队列陈旧调度、暂停删除、重试、Range、媒体资格、浏览器会话和跨域限制。 |
| JS 与插件 | PASS | node --test tools/website-statistics/validate.test.mjs 共 15 通过。publish_sources.mjs 离线生成 85 项，generate_public_contract.mjs 两份 TS 与仓库一致。未请求真实站点。 |
| 本地化 | PASS | node tools/check_localizations.mjs 检查八语言主应用 2383 键及 Web 2134 键。 |
| ParkCore | PASS | swift test 正式目标 8 项通过，下载目的地和网站统计各 4 项。macOS 与 iOS arm64 生成绑定一致。 |
| 升级与备份 | PASS | 临时 XCTest 按 f337114 schema 建库，演示收藏和历史可读，加密备份不含演示明文，错密码拒绝且设置未改变，正确密码恢复并保留收藏。含此夹具时 9 项通过。未接触用户库。 |
| 搜索 | PARTIAL | 从当前源码提取 QueryAlias 运行 5 条断言，覆盖多语言别名、去重、清除、编号及全角输入。未实测在线聚合结果。 |
| iOS Debug / Release | PASS | xcodebuild 通用 iOS 设备双配置，codesign --verify --deep --strict 和内置 ParkSources 目录比对通过。仍有传统 headermap 警告。 |
| 下载、播放、收藏、隐私和离线 | PARTIAL | 以上底层测试包括离线提交无需播放会话、HLS 会话关闭、HTML 响应拒绝及收藏恢复。未覆盖完整 UI 操作。 |
| iPhone 17 Pro Max | PASS | devicectl 安装并启动独立 Release 包 com.epoint.hentaipark.integration，12 秒后按安装路径确认进程存活，原包保留。仅覆盖安装和启动。 |
| 下载 U04 | BLOCKED | 未触发系统后台时间耗尽，不能据前后台切换判断通过。 |

## 合入前操作

1. 在独立验收版用演示数据检查站点停用、搜索、作品榜与网站统计、侧滑返回、收藏与重启。确认隐私模式下历史和失败文案不泄露内容。
2. 用有权访问的媒体检查播放、全屏返回、暂停续传、断网重试期间删除、切换线路、离线打开及手动导出。
3. 在长任务中等待真实后台过期，核对恢复后没有重复任务或自动恢复手动暂停项。独立安装不覆盖原包升级，另用可弃用的旧版数据副本验证签名、钥匙串和登录状态。
4. 由网页版 GPT 独立复核双父提交及上述风险，完成设备回归再决定是否合入 dev。临时夹具、签名配置和日志仅留在忽略目录。

## US01–08 增量

ae82f76 → 4631186 增量 13 提交、68 文件、11 重叠。远程合并 4c59144。原作者额外的 9dc14f5 仅处理 macOS 12 快捷键，未进入 origin/main。八语言和 source_service.rs 自动合并。ParkApp.swift 用分步内容承载原有三个隐私开关，保留个人会话、无痕和生命周期。downloads.rs 保留防火墙优先判定和 DNS 等细分，补齐 401、403、404，去掉重复超时分支，合并两组测试。保留上游翻译端点及超时实现，未做真实服务可用性测试。

IR01–03 发现失败记录跨 await 只复查业务 ID，重试在记录被拒后仍可能排队。为单次执行分配令牌，隐私切换与手动操作使令牌失效，记录和重试在主线程一次判断。二次处理不再调度重试。未验证所有并发交错。IR04 固化 f337114 SQL、收藏、进度、错误密码和恢复用例。未改核心表及签名配置。

## 回归更新

远端 fbd7cff 保留个人集成修复，功能分支 9d55945 重新生成绑定和构建，详见[验收记录](ios-regression-matrix.md)。旧版开发分支不变。

## 第二轮更新 · 0.17.2 (94)

本轮仅复核 4631186 到 31de05da 的 24 提交、69 文件，未引入新的上游代码。见[计划](ios-round2-plan.md)。
