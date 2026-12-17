# iOS 回归矩阵 · 2026-12-16

暂缓合入 dev。9 PASS、30 PARTIAL、3 BLOCKED。状态按整项证据评估，PARTIAL 的已实现范围和缺口分别列出。SHA 均为远端实现或核查基线。文件名按 clients/apple/App、Sources/ParkCore、Tests/ParkCoreTests 和 native/park-ffi/src/source_service 查找。HomeBlocks、HomeSiteGroups、HomeLayoutEditor 和 LibraryWindow 位于 ParkApp.swift。

| 编号 | 优先级 | 状态 | 文件或组件 | 已实现 | 测试与结果 | 遗留 | SHA |
| --- | --- | --- | --- | --- | --- | --- | --- |
| US01 | P0 | PASS | Git | 13 提交 68 文件 11 重叠 | rev-list、diff 与双父核对 | 无 | 4c59144 |
| US02 | P0 | PASS | downloads.rs、SiteConfirmation.swift、RuntimeDiagnostics.swift | 保留 HTTP 分类、验证、防火墙、取消及超时 | Rust 请求用例及 XCTest 七项映射 | 外部网络未测 | 52d1698 |
| US03 | P0 | PARTIAL | native/park-ffi/src/source_service/translation.rs | 吸收上游翻译实现 | 两个翻译测试、12 秒共享预算源码核对 | 限流、取消和端点故障未逐项注入 | 4c59144 |
| US04 | P0 | PARTIAL | ParkApp.swift | 年龄、隐私、兴趣三步及 onboarded 判断 | 源码与双构建 | 老用户引导及生物识别实机 | 4c59144 |
| US05 | P0 | PASS | assets/i18n | 合并八语言 | 2403 主程序键、2137 Web 键 | 长文案实机 | 91b36f5 |
| US06 | P0 | PASS | park-ffi、ParkCore | 重新生成 arm64 双端绑定 | diff 相同、双配置链接 | Intel 未测 | fbd7cff |
| US07 | P0 | PARTIAL | DownloadQueue.swift、ParkApp.swift | 签名、数据路径和插件协议沿用 | 队列与插件测试、独立包签名 | 个人原包未覆盖 | fbd7cff |
| US08 | P0 | PASS | tools、clients/apple | 自动化和双配置编译 | 58 Rust、15 JS、9 集成 XCTest，最终 13 | 真机另列 | fbd7cff |
| IR01 | P0 | PARTIAL | DownloadQueue.swift、downloads.rs | 传输层有界退避，队列二次处理不再次调度 | Rust 重试测试 | 跨进程总预算及后台切换 | fbd7cff |
| IR02 | P0 | PARTIAL | DownloadQueue.swift | 隐私变化清理令牌，异步返回后复核 | 源码和编译 | 快速往返无痕与失败同刻 | fbd7cff |
| IR03 | P0 | PARTIAL | Downloads.swift、DownloadQueue.swift | 开始传输发令牌，删除与手动操作使旧令牌失效 | Rust 删除及过期调度测试 | 同 ID 重建的端到端交错 | fbd7cff |
| IR04 | P0 | PASS | LegacyUpgradeTests.swift | 固定旧表夹具、收藏历史和加密备份恢复 | 错误密码拒绝和正确密码恢复均通过 | 不含真实账号 | fbd7cff |
| IR05 | P0 | PARTIAL | iOS 独立包 | 同标识重复安装 | devicectl 安装和启动 | 实际数据留存需用户核对 | 9d55945 |
| IR06 | P0 | BLOCKED | DownloadQueue.swift | 保留过期回调 | 无系统真实过期证据 | U04 | fbd7cff |
| IR07 | P0 | PARTIAL | ParkApp.swift、park-runtime | 保留隔离、锁屏、安全屏幕 | Rust 会话与跨域测试 | 真实账号及录屏 | fbd7cff |
| IR08 | P0 | PARTIAL | App | 新页面与旧导航并存 | 双构建和启动 | 手势及完整功能实机 | 9d55945 |
| IR09 | P0 | PASS | ios-regression-matrix.md | 保留项列于下表 | 按文件和测试核查 | 仅矩阵完成 | 9d55945 |
| IR10 | P0 | PARTIAL | TASKS.md | 原 9d55945 时未合入，现已合入 dev | 分支复核 | 独立审查及真机验收保留 | 95f7a967 |
| WR01 | P1 | PARTIAL | website-coverage-audit.md | 50 域静态核对 | 本地逐域矩阵、10 关联和 40 网页 | 完整能力、别名与可用性未实测 | ce26ed5 |
| WR02 | P1 | PARTIAL | SourceDirectory.swift、IsolatedSitePage.swift | 网页分区、搜索、同主机排重 | 编译、手查 URL 入口 | 独立启用状态及上次检测时间 | 9d55945 |
| WR03 | P1 | PARTIAL | ParkStyle.swift、ParkApp.swift | 首页独立网站排行 | 双构建 | 真机点击 | 7c176cd |
| WR04 | P1 | PARTIAL | ChartPage.swift | 作品排行保留旧榜单，外部快照移至数据管理 | 编译和旧快照测试 | 榜单跨页跳转 | 7c176cd |
| WR05 | P1 | PASS | PersonalSites.swift | 独立 SQLite、关闭与清空 | 夹具重开、清空和旧票据拒绝 | 未增加独立加密 | 52d1698 |
| WR06 | P1 | PARTIAL | ChartPage.swift、SourceDirectory.swift、IsolatedSitePage.swift | 前台可见页计时、单租约、30 秒批次 | 去重测试及源码核对 | 播放器详情、多窗口和切后台末段 | 9d55945 |
| WR07 | P1 | PARTIAL | Downloads.swift、HistoryActions.swift、SourceLibrary.swift | 成功事件按站点作品类型去重 | 重复事件和失败分支审计 | 批量、游戏和迁移路径 | 52d1698 |
| WR08 | P1 | PARTIAL | PersonalSites.swift | 五项加权、网页重分配 | 并列、空榜和浏览器权重测试 | 各原生插件能力差异 | 52d1698 |
| WR09 | P1 | PARTIAL | ChartPage.swift | 六指标、五周期、筛选、详情、置顶收藏隐藏 | 双构建与五周期测试 | 状态组合、实机大字和网页管理 | da118ca |
| WR10 | P1 | PARTIAL | PersonalSites.swift、ChartPage.swift | 上期同长度比较 | 前一日及全部范围测试 | 夏令时和趋势界面 | 52d1698 |
| WR11 | P1 | PARTIAL | ParkApp.swift、PersonalSites.swift | 隐私关闭入口、清空和令牌失效 | actor 隔离测试 | 已开弹层切换实机 | 52d1698 |
| WR12 | P1 | PARTIAL | PersonalSitesTests.swift | 1000 站点 100 天 | 五周期核对、文件 81920 字节 | 真机内存和长周期 | 52d1698 |
| HR01 | P1 | PASS | home-redesign-plan.md | 前后映射 | 对比首页原有控件 | 不含其他页面重构 | 91b36f5 |
| HR02 | P1 | PARTIAL | ParkApp.swift | 默认收起预览工具，标题编辑 | 双构建 | 分类中仍有二级编辑 | 91b36f5 |
| HR03 | P1 | PARTIAL | ParkStyle.swift | 快捷显隐、排序、每行数量 | Swift 编译 | 展示行数与更多入口 | 91b36f5 |
| HR04 | P1 | PARTIAL | ParkApp.swift | 默认快捷、续看、最近访问、稍后看、推荐 | 源码核对 | 常用站点独立栏目 | 91b36f5 |
| HR05 | P1 | PARTIAL | ParkApp.swift | 右上编辑、栏目管理 | 双构建 | 长按及工具合并 | 91b36f5 |
| HR06 | P1 | PARTIAL | HomeLayoutEditor | 宽度、数量、分类排序 | 源码核对 | 各栏目展示模式和刷新频率 | 91b36f5 |
| HR07 | P1 | PARTIAL | HomeBlocks | 草稿、取消、恢复确认、单步撤销 | 源码和编译 | 部分筛选即时保存，跨偏好无原子事务 | 91b36f5 |
| HR08 | P1 | PARTIAL | LibraryWindow | 沿用视图缓存和原生导航 | 编译 | 未证明所有返回路径保持位置 | 91b36f5 |
| HR09 | P1 | PARTIAL | HomeSiteGroups | 旧全隐藏兜底和空筛选提示 | 源码核对 | 真实离线、局部失败和空数据 | 91b36f5 |
| HR10 | P1 | PARTIAL | PersonalSites.swift | 本地指标查询接口和原有作者偏好 | 查询测试 | 尚未对接新推荐栏目 | 52d1698 |
| HR11 | P1 | PARTIAL | ParkStyle.swift | 系统字号和大字快捷网格 | 八语言校验 | 深色、小屏与辅助功能 | 91b36f5 |
| HR12 | P1 | BLOCKED | iOS 独立包 | 安装启动 | 无交互签收 | 本人真机操作 | 9d55945 |

## 构建与验证

- 从 ae82f76 建立本地检查点 checkpoint/ios-before-home-ae82f76。远端 ac6e848 建档，4c59144 合并 4631186，fbd7cff 为集成修复。功能分支 ce26ed5 网页候选、7c176cd 个人榜、da118ca 排行交互、91b36f5 首页、52d1698 压测及回调、9d55945 站点搜索和加载计时。用 git diff --name-status ae82f76 9d55945 查看完整变化。
- cargo test --workspace --locked --no-fail-fast 共 58 项，0 失败。node --test tools/website-statistics/validate.test.mjs 15 项通过。publish_sources.mjs 离线生成清单。node tools/check_localizations.mjs 通过。原生插件未在线探测。
- tools/build_apple_core.py 在临时工程限定 Apple Silicon macOS 与 iPhone arm64 切片，生成 UniFFI 后对比两个目录。swift test 正式目标 13 项通过，包括旧库、加密备份和排行测试。最后一次 1000 个合成站点写入耗时 0.436 秒，五组查询排序共 0.157 秒，81920 字节。仅作 Mac 本次观测。
- xcodebuild 通用 iOS 目标 Debug 和独立标识 Release 通过，codesign --verify --deep --strict 和包内 ParkSources 目录比对通过。仍有传统 headermap 警告。iPhone 17 Pro Max 的 com.epoint.hentaipark.integration 先安装集成基线，再以功能版覆盖。18:23:52 devicectl 启动 0.17.2 (93)，随后按安装目录查到进程。原包 0.16.1 (90) 保留。启动不能证明操作可用或旧数据完整。

## 个人功能复核

| 范围 | 已有证据 | 未验证 |
| --- | --- | --- |
| 下载 | Rust 重试、取消、Range 与队列，Swift 目的地测试 | 断网删除重建、后台过期、离线导出 |
| 备份、历史和收藏 | 旧表演示数据及错密码测试 | 本人登录态、真实升级和降级读取 |
| 搜索、作品榜、导航和播放 | 保留原路由和列表，双构建 | 播放器、侧滑、匹配、返回锚点 |
| 网站统计 | 原四项测试和数据库保留 | 高级入口操作 |
| 隐私、站点隔离 | Rust 会话测试、个人统计票据测试 | 真实登录、锁屏和窗口切换 |

## 真机签收

1. 仅使用 0.17.2 验收版，完成首次引导，冷启动、热启动及切前后台。检查应用锁、安全屏幕、封面模糊，确认原包无需重新登录。
2. 首页切换深色和大字体。调整快捷项、栏目顺序、隐藏、撤销、取消、保存及重置，重启检查。断网后进入首页，观察缓存、局部失败和恢复。
3. 全部站点搜索插件、网页和自定义站点，核对原址提示、隔离、跨标签切换。打开作品、播放、搜索和排行，逐个返回检查位置。
4. 用演示内容从零访问两个站点，停留超过 30 秒。核查六种榜和五个周期，收藏、删除再加入、下载完成、隐藏、恢复和置顶。无痕期间不出现网站排行。退出后检查没有补记。关闭采集后清空统计，核对其他业务数据。
5. 验证离线导出、失败手动切线、重试时暂停、删除并重建。长下载等待真实系统过期，记录系统版本、时间、回调、恢复及是否重复。未取得证据前 U04 继续 BLOCKED。
6. 用可弃用资料验证覆盖前后配置、统计、历史和收藏。个人原包不作为迁移试验对象。独立复核通过后由本人决定是否合入。

## 第二轮更新 · 0.17.2 (94)

[第二轮复核](ios-round2-acceptance.md)按原项保留证据，不将局部通过等同整项通过。

## 第三轮 · 0.17.2 (95)

IR10 的分支合入已在 95f7a967 完成。原 42 行为历史快照，分支合入不代表真机验收。IR06 与 U04 仍 BLOCKED。 见[第三轮验收](ios-round3-acceptance.md)。
