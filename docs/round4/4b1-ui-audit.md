# 4B.1 Apple UI 问题台账

2026-12-17，比较 16a700c3 和本轮代码。静态基线覆盖 App 下 40 个 Swift 文件，逐类搜索 ProgressView、refreshable、零间距、固定尺寸、负 padding、Button 与模态入口，记录在本地 test/b41-audit.tsv。各列分别命中 122、6、14、37、0、1032、176 次。首参数数字 frame 等模式不能捕获所有尺寸。连续的播放器、表单分隔、宽屏侧栏和行内任务进度有意保留。运行抽样另见[回归矩阵](4b1-regression-matrix.md)。

按同一页面和根因合并，32 项中 24 项在列明的验证范围解决，8 项仍有缺口。审查中间版本引入后修复的问题也计入。这里的 PASS 只覆盖本行判断，未扩大到整个页面。位置以 clients/apple/App 下 Swift 文件和符号定位，Core 指 Sources/ParkCore。数字为本地截图编号。P1 涉及状态或主要交互，P2 影响可用性，P3 为一致性。

|ID|页面和实际位置|问题|优先级|处理和修改文件|验证|状态|
|---|---|---|---|---|---|---|
|01|首页标题下搜索与快捷区|距离不足|P2|ParkApp、ParkStyle 的 ParkLink 及搜索行分层|01、27|PASS|
|02|首页快捷格|默认 4+1，9 项算法曾排成 5+4|P2|Core/RootNavigation 的 ShortcutLayout 平衡列数|2–10 项测试、01、02|PASS|
|03|首页编辑器|自动列可能覆盖旧手选，旧版无法读 0|P1|ParkApp、ShortcutLayout 保留旧列与顺序，编码兼容回退|旧配置和回写测试、03|PASS|
|04|发现根 section|多入口缺少一致间距|P3|ParkApp、ParkStyle 公共行及分区间隔|04|PASS|
|05|资源库收藏工具|搜索、视图、筛选形成 2+1|P2|FavoriteShelf 用图标视图切换和自适应操作|05、25|PASS|
|06|资源库空结果|空格网残留，搜索重复清除|P2|ParkApp、FavoriteShelf 区分无匹配与空收藏|05、22|PASS|
|07|下载容量行|刷新图标与忙态抢位|P2|DownloadQueue 保留等宽数字及单个状态，行高至少 44|06、代码|PASS|
|08|下载空态|对空集合出现批处理|P2|DownloadQueue 仅有作品时显示批处理组|06、分支检查|PASS|
|09|我的与外观设置|配置层级与固定间距|P3|ParkApp 分组，ParkMetrics 读本地三档偏好|07、30–32、密度测试|PASS|
|10|全部功能 directoryGroup|连续同色动作难区分|P2|ParkApp 按用途排列，弱化次入口|08|PASS|
|11|底部编辑器工具区|主次不清和对比度风险|P2|ParkStyle 的 RootLayoutEditor 区分取消、完成和重置|09、布局草稿测试|PASS|
|12|作品排行首屏|leading 下的 ProgressView 只占固有宽度|P1|ChartPage、ParkDesignSystem 的 ParkLoading 占满有效宽度|before 与 14|PASS|
|13|作品排行刷新|刷新清行及动画提前结束|P2|ChartPage 同查询仅成功后换行，ParkPull 按 revision 收尾|15、任务分支复核|PASS|
|14|作品排行切榜|保存失败重试丢失目标|P1|ChartPage 保存 failedBoard 并重试原选择|逐分支源码核对和编译，未注入写盘故障|PASS|
|15|网站排行 LocalSiteBoard|同条件连续失败丢有效快照|P1|ChartPage 区分查询身份、请求序号与重试次数|成功后两次失败路径走查、13|PASS|
|16|聚合搜索结果与筛选|加载偏左、操作行拥挤|P2|AggregateSearchPage 局部加载居中和筛选入口|10、11、代码|PASS|
|17|全部站点 SourceDirectory|刷新标志与任务脱节|P2|SourceDirectory 请求结束或离开才完成下拉，避免重复覆盖|16、revision 路径|PASS|
|18|站点内容 SourceResults|首载、分页指示边界不一|P2|SourceDirectory 统一有效宽度和状态占位|17、代码|PASS|
|19|作品详情 SiteDetails|重复收藏、下载入口|P2|SourceDirectory 保留 primaryActions 和原业务动作|18、平台分支核对|PASS|
|20|浏览历史 HistoryShelf|加载期间可误显空态|P2|HistoryShelf 分离加载、无结果及失败|19|PASS|
|21|稍后看 LaterShelf|弹窗标题距内容太近|P2|ParkStyle 的 ParkSheetTitle 增加纵向间隔|20、代码|PASS|
|22|订阅更新 SubscriptionPage|页面不在前台也可消费通知|P1|ParkApp、SubscriptionPage 增加可见性、子页及请求门槛|21、收件箱测试和分支核对|PASS|
|23|通用错误及占位|失败与空值混淆，骨架无读屏标签|P2|ParkStyle、ChartPage、ParkApp 分离失败和空态并补标签|22、23、无障碍属性核对|PASS|
|24|Tab 内二级导航 stack|高负载冷开时早期抓图仍是首页|P1|ParkApp 构建栈时显式读取每个根的目的地，复测延长观察窗口|10–12、14、18、19、21 重新启动定位|PASS|
|25|作者详情、关注及站点衍生页|长名称、标签、菜单密度|P2|SourceDirectory 仅复用通用行。待长文本和真实多作者抽测|静态|PARTIAL|
|26|漫画和小说章节|离页回写旧锚点或换章错写|P1|ParkApp、NovelReader 校验章节与用户移动。待真机跨章往返|ReaderVisit 测试|PARTIAL|
|27|播放器、内置浏览器|跨根盲目回放、大对象持有|P1|ParkApp 卸载媒体并核对章节后显式继续。MovieReader、IsolatedSitePage 沿用关闭逻辑。待画中画与登录页|生命周期检查及[性能](4b1-performance.md)|PARTIAL|
|28|下载详情、离线及文件失效|有任务行的进度和操作在大字下待测|P2|DownloadQueue 保留行内进度和导出。待含失败项、限容和失效文件|队列测试、静态|PARTIAL|
|29|网站统计、授权和过期|无授权样本未覆盖全部异常|P2|ChartPage 保持统计与个人榜隔离。待持权缓存和离线复核|stat、网站统计测试|PARTIAL|
|30|应用锁、Sheet、Dialog、Menu、Popover|模态遮挡、通知抢占与窗口归属|P1|ParkStyle 的 parkPanel 增加遮挡及可见性。系统面板、原生 sheet 和窗口仍需实测|路由单测、11、29|PARTIAL|
|31|设置子页、游戏、导出和备份|旧布局固定尺寸与局部加载仍存在|P3|ParkApp、GameResources 及公共行先迁移。独立 Form、系统选择器待分屏和大字|代码、编译|PARTIAL|
|32|全局无障碍及平台|大字可能导致末行单项，旧系统控件和对比度需复核|P2|ParkDesignSystem 保留字号与触达优先。待 iOS 15、旁白全文和横屏|24–28、rtl、contrast|PARTIAL|
