# 工程基线与遗留

【已源码确认】开发目录 工程/案例摸索/Hentai-Park，dev 和 origin/dev 在审计时同为 8260f726，工作区干净。main 46311865 未动。upstream/main 从 31de05da 到 ae0acc49 新增 9 提交、20 文件，较 origin/main 多 33 提交，含 Android 代理和 Windows 阅读下载变动，仅 fetch。首轮 da118ca4 加个人排行控制，二轮 01c72139 修计时与草稿，三轮 cb2f6e79、63d79f50、fb2ce2a6 修过期、无痕及大字，保留这些实现。

【已源码确认】以下 App 和 Core 分别指 clients/apple/App 和 clients/apple/Sources/ParkCore。
- ParkApp.swift 的 ProtectedWindow 先处理隐私、年龄、锁和场景，LibraryWindow 持有 LibraryModel、ShelfOptions 和预览，下载队列由 App 注入。SwiftUI 负责路由，IsolatedSitePage.swift 与 MovieReader.swift 封装 WKWebView 和 AVPlayerViewController。
- SourceDirectory → Core/SourceLibrary.swift sites、sitePage → ProgressSession → tools/build_apple_core.py 生成的 park_ffi.swift → native/park-ffi/src/source_service → park-runtime/src/catalog.rs、engine.rs → assets/runtime/park_runtime.js register 与 invoke。domain 负责业务类型、语言，net 的 policy、jar、session、transport 管权限、分区和传输，media 管媒体与范围请求。插件不得替代宿主的安全判定。
- ParkPreviewStore 图像预算 40 MiB、160 张，页缓存 24。HomeSiteGroups 使用站点筛选和预览，PersonalSites.swift 是独立统计，不能拿网站得分当作品兴趣。下载文件与图片、媒体缓存分别处理，DownloadQueue.swift 第 10 行起持有工作任务与后台 allowance，Core/Downloads.swift 及 Rust 持久化任务。
- 【已数据库结构确认】storage.rs open_existing 取得恢复锁，desktop.rs upgrade 后检查章节和历史字段，重放恢复日志并执行文件隐私迁移。见 05。

【已有历史证据】第三轮 Rust 57+1 超时后串行 58 通过、XCTest 22 通过。Build 95 覆盖独立包，正式包 90。未在 4A 查询手机。演示入口可保存模式，正式首启停在年龄页。原 42 项与 T01–15 继续以旧矩阵逐项为准。
【存在阻塞】Build 95 两次 Locked、U04 缺真实过期。正式覆盖必须另行授权并验证备份。后续先在空测试库演练长分页返回、隐私切换时音视频及网页释放、低空间、并行编译时 dense HTML 重复运行和真机 RSS/能耗。禁止用演示、模拟回调或放宽超时替代。
