# 下载模块工程审查与验证报告

2026-12-15 · dev · [24 项验收矩阵](download-acceptance.md) · [总控记录](TASKS.md)

**结论：有条件交付，尚未最终签收。** 23 项在下述测试边界内 PASS，U04 真机后台交接 BLOCKED。未用启动成功替代页面、播放、授权或后台验证。无已知失败测试待重跑。

## 基准及审查方法

- 修改前 `a92ab7cfa201b44caafc5c2022c1876d3d63eb25`，接管时 `fe2b6361aaab3d6f4cdb6e80a108144e7a552d97`。工作区原本干净，快进同步。比较 35 个提交的最终差异和调用链，10 个文件，433 行新增、42 行删除。没有对 35 个中间快照逐个编译。
- 修复提交 [6659109](https://github.com/Luyp-m/Hentai-Park/commit/6659109ed1ad627962c1f996e727586e4c960445)。24 个文件，443 行新增、45 行删除。远程文件树 `b912807903cee14955761f6c65b37930aa712edb` 与本机修复提交一致。原生 Git 缺少 HTTPS 认证，使用 GitHub 连接器和父提交校验，禁止强推。main 未变更。
- 覆盖入口、Swift actor、SwiftUI 队列、UniFFI、SQLite 事务、传输、HLS、后台调度及导出路径。沿用原生架构和登录隔离，不修改数据库结构、站点协议或用户书库，不引入运行依赖。只使用临时库、合成媒体和演示响应。

## 缺陷、影响及修复

| 编号 | 观察或复现 | 处理及证据 |
|---|---|---|
| D01 高 | 自动重试复用批量手动恢复。快照后暂停的状态 2 仍可被恢复 | 加入仅允许状态 4 的独立事务和绑定，继续排除删除中项目。仅清理事务返回的已改变项。Q01、Q03、Q06 |
| D02 高 | 直链、HLS、图片请求和插件获取视频线路时会丢掉网络或超时分类 | 明确传递 Network、Timeout、Cancelled、Storage，TLS 与策略拒绝不触发网络重试。Q04、Q08、F02 |
| D03 高 | 206 声明长度与范围不一致、错误日志或无效范围会污染后续恢复 | 校验区间、声明长度、实际字节、验证器及总长；拒绝带范围的 200 和空体，清除不匹配的断点。F01–F05 |
| D04 高 | 200 替换响应可能先清空有效旧文件，后发现是文档；读取日志没有实际大小上限 | 检查首段后再替换；旧日志失效、截断同步、新日志原子写入，成功后清理。日志读取上限 4096 字节。拒绝文档前缀、JSON 数组及无效片段。F03–F07 |
| D05 高 | UI 禁用格式不足以保护 FFI；相同名称的另一来源有机会替代原选择 | 入队和手动选线都校验，修复中的已完成章节允许手选；有来源标识的同集不再按唯一同名候选跨来源回退。保留同来源签名地址更新和历史无选择记录的兼容路径。P02、P03 |
| D06 中 | 失败历史只在请求结束刷新保护状态，切换无痕后可能继续展示旧信息；重试结果不区分实际变更 | 模式切换清空内存展示，持久化前检查状态及偏好。失败以外不展示错误，成功刷新清除旧值。保留原有哈希键及历史兼容性。U01、U03 |
| D07 中 | 存储检查到实际入队间目录可能失效，失败后界面仍提示可用 | 入队复查并映射 Storage，重新提供检查入口。选线返回时清除旧 grant 和展示结果。P01、P04 |
| D08 中 | 临时 Swift 包遗漏 Tests，9 个下载文案缺漏 | 构建脚本复制测试目录，补齐八语言。验证 XCTest 实际执行数及本地化键集 |
| D09 回归检查 | 取消不应触发永续调度、暂停或删除不应导致迟到写入 | 保留接管版本的本轮失败集合与取消路径，补双连接、重开数据库、文件锁及调度夹具。Q01–Q07 |
| D10 回归检查 | 旧记录、修复和手动导出边界 | 测试旧记录读取、取消、禁止覆盖、导出后原件完整及授权线路直接提交。U02、P03 |

### 并发与安全边界

- 状态 0 为排队，1 为活动，2 为暂停，3 为完成，4 为失败。待删除标记单独处理。槽位由文件锁约束，选择与所有权在写入时重验。测试覆盖确定性交错，不证明所有并发序列。
- Rust 章节级网络或超时最多尝试三次，等待 1、3 秒。启用“自动重试一次”后前台队列另有一次延迟 3 秒的失败任务恢复，提交前复读偏好和持久状态。HLS 单次读取有独立的有限重试。次数分层计数，不能把偏好描述为所有 HTTP 请求只重试一次。主动暂停不会自动恢复。
- 下载条件仅包含基础授权、可用选择及目的地。播放检查可选。远端长度、格式与响应在实际传输时校验。可用空间不预留。成功返回的未知长度响应只能依据协议结束及内容检查判断，不能证明媒体可全程解码。
- 下载只在应用内管理，手动导出到暂存目录。没有新增自动分享、自动登录、跨域权限或后台切线。用户主动重试或更换线路仍受站点授权限制。

## 构建和自动化证据

环境为 Apple Silicon、Xcode 26.2 (17C52)、iPhoneOS SDK 26.2、Swift 6.2.3、Rust 1.100.1。调用原工程 `tools/build_apple_core.py` 的 build 流程，在隔离工作区选用本机已安装的 aarch64-apple-ios 和 aarch64-apple-darwin 切片，使用项目已有资源构建环境。没有执行面向发布的全架构打包。模拟器、Intel Mac 和其他平台不在本次真机构建结果内。

| 项目 | 结果 | 证据 |
|---|---|---|
| Rust 工作区 | PASS | `cargo test --workspace --locked --no-fail-fast`，接管时 13 项，最终 21 项，其中 FFI 7、media 10、storage 4，失败 0 |
| UniFFI | PASS | 两个目标分别编译 park-ffi 并由 park-bindgen 生成；生成目录逐文件相同。确认 Swift 的 downloadEligible(index: Int32) 返回 Bool，retryFailedDownloads 可链接 |
| ParkCore | PASS | 生成包执行 swift test，XCTest 的 DownloadDestinationTests 实际执行 4 项、失败 0。末尾 Swift Testing 另外报告 0 项 |
| Debug 和 Release | PASS | HentaiPark scheme，generic/platform=iOS，独立 DerivedData，两个配置均构建并通过 codesign 严格验证、ParkSources 资源对比。保留传统 headermap 警告 |
| 真机冒烟 | PASS | Release 压缩包完整性通过，配对 iPhone 17 Pro Max 覆盖安装、启动后 12 秒进程仍在。描述文件到期为北京时间 2026-12-19 14:51:54 |
| 存储 | PASS | 临时 24 MiB HFS+ 映像确实写满，容量报告 0，目的地函数拒绝。已卸载。只读目录、目录与文件冲突另有 XCTest |
| 传输 | PASS | 本地 HTTPS 模拟代理仅监听回环地址，使用临时 CA 和演示域名，未向站点下载。已知和未知长度、游戏二进制、WAV、异常文档、错误 206、断网、取消和分轨 HLS 的断言均通过 |
| 动态调度和偏好 | PASS | Swift 夹具抽取当前调度、重试和失败记录函数，替换外部依赖；独立偏好域，模拟取消、无痕切换、永久失败和关闭开关。另运行旧版 820 组统计、筛选、重试夹具 |
| 后台 | BLOCKED | 安装包有 processing 及任务标识。以系统对象替身测试过期、回前台、禁用、重复任务、释放后再启动均通过。缺 iOS 真机实际过期及交接证据 |

首次跨目标生成期间新增了 FFI 接口，第一轮两个目标的元数据不一致，被构建脚本拒绝。之后统一版本重新生成并比较，未关闭一致性检查。一次暂停测试的模拟服务误写了字面反斜线，响应校验按预期拒绝；修正夹具后原断言通过。

### 复验入口

1. 在已准备好开发依赖的 Mac 执行 `cargo test --workspace --locked --no-fail-fast`。正式的全切片流程见[开发说明](DEVELOPMENT.md)。通过生成的 Swift 包运行 `swift test --package-path <生成包目录>`。
2. Xcode 两个配置都用 HentaiPark scheme 和通用 iOS 设备。核对生成头、Swift、App 和资源来自同一个源码版本。签名使用个人本机配置。
3. 按仓库要求，独立夹具、证书、签名产物及原始日志仅在本机被忽略的 test 目录。当前机器的入口有 `test/vmock/server.py` 和同目录 Rust 客户端、`test/vmock.swift`、`test/vbg.swift`、`test/vdisk.swift`。远端可直接运行的是源码内 Rust 回归及 Swift 测试 Target。独立夹具依赖临时服务和本机工具，并非远端 CI 已执行的项目。
4. 模拟 HTTPS 响应的核心参数为 5200 字节对象，先发送 5000 字节后断开或取消，恢复请求应从 5000 开始，206 返回 5000–5199/5200。相同验证器应逐字节拼接，改变验证器或总长度必须拒绝。HLS 使用两个轨道，每轨两个合成 TS 片段，取消后重试，服务端对首片计数应为 1。

## 真机集中操作清单

仅用可合法下载的测试作品，不动已有下载和个人账号。记录系统版本、网络类型、时间、期望与实际结果，不传地址、Cookie、令牌或个人内容截图。

1. 在下载详情选可用线路，不按播放预检直接提交。确认出现存储提示，切换线路返回时旧结果消失，网页播放或不支持的线路不可入队。
2. 选两个测试下载，暂停一个。另一个中途切断网络再恢复，观察进度、失败原因和重试次数。重启后确认暂停项保持暂停。只删除测试任务，确认不会重新出现。
3. 在失败状态手动换线，成功后验证旧错误消失。尝试播放本地文件，手动导出一份，取消另一次分享。打开无痕后重试失败，关闭后检查未产生新的持久失败原因。
4. **U04 必测**。打开 Wi-Fi 后台选项，使用足够长的测试下载，另保留一个暂停样本。切后台、锁屏，待系统分配后台执行时间，观察运行、过期及回前台。正常切回不能替代过期事件。若需确定性复现，请在连接 Xcode 的调试版本中由开发者触发后台任务过期，并记录一次完成回调、持有者释放、前台只接管非暂停项的证据。未获系统调度或没有过期证据时保持 BLOCKED。
5. 测试结束关闭临时开启的选项。若有失败，按矩阵编号记录；不卸载应用，不清空个人书库。

## 剩余风险

真机 UI、弱网和后台调度仍需以上验证。合成媒体覆盖传输及文件管理，未对任意编码、授权过期或第三方服务给出保证。进程异常退出的断点测试不等价于设备物理掉电。未做数据库迁移、跨设备备份或长时间并发压力测试。本次不将后台系统唤醒描述为定时保证。

## 变更清单

### 接管前的 35 个提交（按时间顺序）

- `0c2c472` fix(ios): preserve enqueue error message in download sheet
- `50c4a18` fix(ios): distinguish playback preflight from offline download support
- `34426d5` fix(ios): distinguish unsupported downloads and clear stale recovery errors
- `4e62121` fix(privacy): refresh download failure persistence policy before recording
- `73a44dd` fix(ios): retain bounded download failure history when updating entries
- `1c81504` fix(ios): clear previous failure messages when resuming download tasks
- `6eb9a92` fix(queue): discard paused or removed tasks before dispatch
- `d64f461` fix(queue): discard pending automatic retries after manual queue actions
- `e9015f7` fix(queue): revalidate automatic retry eligibility after backoff
- `f4fad70` fix(queue): honor retry preference immediately before resuming tasks
- `1c935e4` fix(queue): avoid reporting cancelled transfers as download failures
- `1e10d6e` fix(ios): distinguish web-only playback and reset stale line checks
- `7ab45a0` fix(download): preserve queue state on explicit cancellation
- `46bf603` test(download): cover bounded retries and cancellation during backoff
- `ae4b39f` fix(media): validate HTTP content ranges and add regression tests
- `0f88db9` fix(queue): notify scheduler after removals and suppress cancelled failure reports
- `28ddd42` feat(media): expose structural offline format eligibility
- `fc4b5f5` feat(ios): show offline format eligibility separately from playback checks
- `cfdec53` feat(download): validate local destination before enqueue
- `f591507` fix(media): reject document responses before writing direct media files
- `0a619ae` fix(media): invalidate stale resume journal before restarting partial file
- `e4f1815` feat(download): expose independent local destination preflight
- `e6fe7c4` feat(ios): display independent local storage preflight result
- `d9caf2b` fix(ios): unify storage preflight states and retry controls
- `4091905` fix(queue): clear stale failure messages after automatic resume
- `14f931c` docs(download): record agreed behavior and regression acceptance matrix
- `158a7df` fix(queue): bound cancelled task scheduling within a worker pass
- `f26e534` fix(media): discard invalid document partials and test prefix detection
- `c33b9f3` test(queue): cover persisted batch transition eligibility
- `c6b034c` test(media): cover shared direct format eligibility policy
- `da68ec8` test(media): cover resume journal invalidation and failure handling
- `cf01ae0` refactor(download): make destination validation independently testable
- `6fc89fe` test(ios): add local destination preflight regression cases
- `51dd998` test(ios): register ParkCore regression test target
- `fe2b636` docs(download): finalize handoff scope and unresolved verification blockers

### 接管范围文件

- `clients/apple/App/DownloadQueue.swift`
- `clients/apple/App/SiteDownload.swift`
- `clients/apple/Package.swift`
- `clients/apple/Sources/ParkCore/Downloads.swift`
- `clients/apple/Tests/ParkCoreTests/DownloadDestinationTests.swift`
- `docs/download-acceptance.md`
- `native/park-ffi/src/source_service.rs`
- `native/park-ffi/src/source_service/downloads.rs`
- `native/park-media/src/download.rs`
- `native/park-storage/src/downloads/queue.rs`

### 修复提交文件

- `assets/i18n/ar.json`
- `assets/i18n/en.json`
- `assets/i18n/es.json`
- `assets/i18n/ja.json`
- `assets/i18n/ko.json`
- `assets/i18n/ru.json`
- `assets/i18n/zh-Hans.json`
- `assets/i18n/zh-Hant.json`
- `clients/apple/App/DownloadQueue.swift`
- `clients/apple/App/ParkApp.swift`
- `clients/apple/App/SiteDownload.swift`
- `clients/apple/Sources/ParkCore/Downloads.swift`
- `clients/apple/Tests/ParkCoreTests/DownloadDestinationTests.swift`
- `native/park-ffi/src/exports.rs`
- `native/park-ffi/src/offline.rs`
- `native/park-ffi/src/source_service.rs`
- `native/park-ffi/src/source_service/downloads.rs`
- `native/park-media/src/download.rs`
- `native/park-media/src/hls/fetch.rs`
- `native/park-media/src/lib.rs`
- `native/park-media/src/remote_image.rs`
- `native/park-storage/src/downloads.rs`
- `native/park-storage/src/downloads/queue.rs`
- `tools/build_apple_core.py`

本次验收文档另一次提交，覆盖 [download-acceptance.md](download-acceptance.md)、[TASKS.md](TASKS.md) 和本报告。
