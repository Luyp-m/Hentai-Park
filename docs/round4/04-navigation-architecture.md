# 导航注册与恢复

4A 基线用整数 group 控制四入口、订阅和详情。4B 的 ParkCore/RootNavigation.swift 注册 RootID、标题、图标、隐私策略与 RootLayout。ParkApp.swift 的 section、alternate 和 stack 按身份构建页面，侧栏、快捷入口、macOS 命令与订阅通知共用业务 ID。未新增 URL 或下载通知深链。

|ID 与标题|图标|目标与恢复|无痕|
|---|---|---|---|
|home 首页|house|原首页，栏目键|过滤个人栏|
|discover 发现|safari|新探索根，分区键|公共候选|
|library 资源库|books.vertical|原收藏，分类键|隐藏个人快捷项|
|downloads 下载|arrow.down.circle|队列，状态|不显示失败历史|
|me 我的|person.crop.circle|原设置入口|允许|
|search 搜索|magnifyingglass|聚合页，内存路径|不记词|
|sites 全部站点|globe|目录，站点键|沿用站点隐私规则|
|siteRank 网站排行|chart.bar|个人榜，周期|隐藏|
|charts 作品排行|list.number|ChartPage，榜键|允许|
|browser 浏览器|network|空白入口，不存 URL|临时分区|
|history 历史|clock|HistoryShelf|隐藏|
|later 稍后看|bookmark|LaterShelf|隐藏|

前五项为默认顺序。所有可见 ID 可指定为新窗口启动页。全局 park.roots.v1 只含版本、3–5 个不重复 ID 与启动 ID。读取损坏、未知版本、重复或失效配置时显示标准布局，不写回。编辑、取消、确认重置均在副本上执行，完成时保存并读回校验。失败保留草稿。全部功能目录独立于可见布局，顶部保留底部导航与应用设置。

窗口优先恢复 park.root.selection.v1。缺失才读取旧 park.section，0/1/2/3 对应 home/library/downloads/me，旧值保留。无有效选择时依次尝试允许的启动页和首个可用项。后台恢复沿用本窗口选择。重排保持业务 ID，删除入口清理其路由。无痕只在内存替换个人榜、历史和稍后看，退出时避免自动展示受限根。切换无痕清除路由、选中、历史弹窗、预览和筛选词。

每个 LibraryWindow 独立管理 routes 和 anchors，每根最多一个外层详情与阅读锚点，子页面继续使用原 ParkDrill 和局部状态。iOS 16+ 各根独立 NavigationStack，iOS 15 用堆栈式 NavigationView，宽屏保留侧栏、分段和双栏。切根时退出章节，隐藏入口通过目录临时栈打开，关闭后释放。搜索词、网址、阅读路径与滚动状态不进入布局配置，视图释放后不承诺精确恢复滚动位置。

订阅通知按窗口标识消费，检查活跃、成年确认、引导、锁、遮挡和无痕状态。资源库隐藏或已有详情时在临时弹窗打开，保留原选中页。其他情形切换到资源库。见[测试证据与限制](4b-navigation-acceptance.md)。
