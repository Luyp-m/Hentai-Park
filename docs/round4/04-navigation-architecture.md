# 导航注册与恢复

【已源码确认】ParkApp.swift:514 group 是整型绑定，536 openNotification 处理订阅，709 compact 使用 iOS 16 NavigationStack 和 TabView，778 section 以数字分派。LibraryDestination、ParkDrill、parkPanel 和章节返回共用状态。ParkStyle.ShortcutLayout 只管首页。未在 clients/apple 找到 onOpenURL 或 CFBundleURLTypes 注册，未证实下载通知可深链，不能把订阅通知当下载通知。
【建议设计】抽取原 section 为命名根，旧数字 0/1/2/3 映射 home/library/downloads/me，禁止按新下标解释。窗口级注册表如下，标题复用本地化键，新键同步八语言。全部可隐藏替换，除受限页外均可启动。

|ID 与标题|图标|目标与恢复|无痕|
|---|---|---|---|
|home 首页|house|原首页，栏目键|过滤个人栏|
|discover 发现|safari|新探索根，分区键|公共候选|
|library 资源库|books.vertical|原收藏，分类键|遮盖敏感内容|
|downloads 下载|arrow.down.circle|队列，状态|不显示失败历史|
|me 我的|person|原设置入口|允许|
|search 搜索|magnifyingglass|聚合页，内存路径|不记词|
|sites 全部站点|globe|目录，站点键|隐藏收藏|
|siteRank 网站排行|chart.bar|个人榜，周期|隐藏|
|charts 作品排行|list.number|ChartPage，榜键|允许|
|browser 浏览器|network|空白入口，不存 URL|临时分区|
|history 历史|clock|HistoryShelf|隐藏|
|later 稍后看|bookmark|LaterShelf|隐藏|

按表前五项默认顺序。版本化 defaults 保存 3–5 个唯一 ID、启动 ID。非法配置保留旧值并显示默认，可恢复默认。按 ID 维持选中项，无效启动回退首个允许项，再回首页。隐私页临时替换为空缺公共项，不覆盖用户配置。每根工具栏固定全部功能和设置，隐藏我的也能改布局。
每场景各根保留有界路径和稳定锚点，重排不重建页面。iOS 15 复用 ParkDrill，iPad 和 macOS 保留侧栏与双栏。通知和后续 URL 先验证来源、年龄与锁，再按场景排队，隐藏目标走临时详情。播放全屏及 Sheet 先关闭再恢复来源栈。切隐私或锁定清理敏感路径与缓存，不序列化搜索词。
