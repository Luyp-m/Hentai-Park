# iOS 取证清单

只选涉及的路径。工程入口见[开发说明](../../../../docs/DEVELOPMENT.md)，测试优先复用 [ParkCoreTests](../../../../clients/apple/Tests/ParkCoreTests) 和对应 Rust 模块用例。

| 症状 | 可区分原因的观察 |
|---|---|
| 切根、返回、旋转后丢状态 | 沿 ParkApp → RootNavigation 核对窗口、业务键、状态所有者和视图重建。分别测试草稿取消、保存、冷启及隐私切换。 |
| 网页或播放器退出后仍活跃 | 对照 IsolatedSitePage、MovieReader 中 UIKit 控制器的创建、更新与 dismantle，查 Coordinator、代理、观察者、WKWebView 停载、会话隔离及 AVPlayer 停止。比较前后台和多窗路径。 |
| Swift 与 Rust 结果分歧 | 逐层对照 ParkCore → ProgressSession → 生成的 park_ffi.swift → native/park-ffi → 领域模块。查参数、空值、错误、取消、所有权、生成版本及目标架构。绑定生成见 [build_apple_core.py](../../../../tools/build_apple_core.py)。 |
| 网络与插件结果不一致 | 对照[协议](../../../../docs/SOURCE_API.md)、插件声明、QuickJS 调用和 park-net 的 TLS、域权限、重定向与 Cookie 分区。分别判定网络、解析和设备会话，不把 HTTP 成功当作业务成功。 |
| 暂停、重试或删除后错写 | 对照 Swift 尝试 UUID、Rust generation、worker 所有权和 SQLite 提交时序。按[竞态审计](../../../../docs/download-race-audit.md)区分同 ID 重建与旧回调，检查 MainActor、await 后重验及取消传播。 |
| 升级、恢复或重启丢数据 | 只用临时库，按[升级准备](../../../../docs/ios-upgrade-readiness.md)核对恢复锁、事务、版本探测、中断重开、重复迁移、回滚前后计数和关联。区分下载记录和文件实体，禁止删库重建。 |
| 卡顿或内存持续增长 | 按[性能审计](../../../../docs/ios-performance-audit.md)区分主线程、SQL、图片缓存、WebContent 和播放器持有。记录采样窗口、重复次数、峰值与退出后回落。短时 RSS 或模拟器数据不能证明真机泄漏。 |

## 真机取证示例

[U04 验收](../../../../docs/download-acceptance.md)要求真实系统过期。请本人在独立验收包记录系统版本、构建、起始计数和时间，用演示下载在允许的网络条件下切后台，等待自然调度。返回后核对系统诊断的停止计数变化、任务恢复、是否重复执行或丢进度。仅提供脱敏观察。计数在进程内维护，重启需另记。未观察到真实回调时保留阻塞，不能用人为缩短超时或夹具通过来签收。
