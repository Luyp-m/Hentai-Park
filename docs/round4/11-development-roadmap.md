# 依赖与实施

【建议设计】A10 表示方案复核批准。4B 已实现发现入口和现有榜单目录，见[验收](4b-navigation-acceptance.md)。4E 填充探索流。4C 等待独立复核及授权，4G 无需等待推荐，H01 可提前，缺许可时 H02 单独阻塞，不阻塞其他模块测试。文件列为主要触点，接口均为计划边界。P0 为各阶段准入条件。

|编号|目标及具体功能|优先级|依赖|文件或模块|数据|接口|复用|风险|复杂度|验收|回退|
|---|---|---|---|---|---|---|---|---|---|---|---|
|B01|导航注册及四键迁移|P0|A10|RootNavigation.swift、ParkApp.swift|defaults|RootID|section 分派|下标错配|L|旧四入口逐个映射正确|旧根|
|B02|五根与各窗口路由|P0|B01|ParkApp.swift|无|Route|ParkDrill|锁屏穿透|XL|五根切换及通知返回不串窗|旧根|
|B03|自定义与隐藏回退|P1|B02|ParkStyle.swift|defaults|RootLayout|草稿|设置失联|M|3–5 项重排且能恢复默认|清布局覆盖|
|B04|平台和隐私回归|P0|B03|ParkApp.swift|无|Scene|ProtectedWindow|后台泄露|L|iOS15 与新版、宽屏和锁屏通过|关闭动态导航|
|C01|侧库建库与恢复锁|P0|A10|park-storage|侧库|openIndex|recovery|满盘|XL|异常关闭重开不改核心|停侧库|
|C02|增量投影与分页|P0|C01|park-ffi|映射|listWorks|ProgressSession|漂移|L|重复建索引无重复行|逐站查询|
|C03|候选确认和拒配|P0|C02|park-domain|关系|match|SiteWork|误合|L|同名冲突不合并且拆分可恢复|禁自动关联|
|C04|选源及进度预览|P1|C03|SourceDirectory.swift|偏好|resolve|ChapterKey|串进度|L|异版不继承且失败手选|原站打开|
|C05|扩展加密备份恢复|P0|C03|park-storage|侧库|snapshot|现有备份|丢失人工决定|XL|错密无写入且新旧往返|禁写保留副本|
|D01|双视图与个人入口|P0|B04 C02|FavoriteShelf.swift|映射|listWorks|ShelfOptions|重复显示|L|切视图原收藏不变|旧收藏|
|D02|评分备注与高分榜|P1|D01 C05|park-ffi|评分|rate|详情|空值混淆|M|未评、零分、半分与清除独立|隐藏评分|
|D03|原文标签别名及屏蔽|P0|D01 C05|park-domain|标签|tagPolicy|SiteWork.tags|同名误配|L|跨语言歧义不自动归一|保留屏蔽停映射|
|D04|手工与智能合集|P1|D02 D03|FavoriteShelf.swift|合集|collections|分类组件|误删|L|删合集保留成员原件且查询随评分变化|只读合集|
|E01|共享搜索请求和分页|P0|C02|AggregateSearch.swift|索引|search|六路调度|旧响应|L|慢站不阻塞且取消不回写|旧搜索|
|E02|多来源结果与筛选|P1|E01 C04 D03|AggregateSearchPage.swift|只读|group|grouped|误折叠|L|只折叠已确认关系并恢复锚点|分站模式|
|E03|独立发现与共用预览|P1|B04 E01 D03|ParkApp.swift|无|feed|HomeSiteGroups|重复请求|L|同请求一份且网页不探测|旧快捷入口|
|F01|配比与多样性|P1|E03 D02|park-domain|策略|mix|PersonalSites|偏置|L|全零冷启断网不泄露屏蔽项|公共时间流|
|F02|反馈与可解释配置|P1|F01 C05|ParkApp.swift|反馈|feedback|偏好表单|隐私写入|L|撤销重置和无痕零写入|停个性化|
|G01|文件选择与范围授权|P0|C01|DownloadQueue.swift|书签|ResourceProvider|fileImporter|越权|L|失效重新选择不删除原件|停止引用|
|G02|分块导入与去重|P0|G01 C02|park-storage|资源|importJob|importComic|中断残留|XL|空间不足和重开无重复|暂停扫描|
|G03|播放阅读及缩略图|P1|G02 C04 D01|MovieReader.swift|资源|openRange|AVPlayer|格式错误|XL|样本损坏可退出且释放权限|只读索引|
|H01|许可与离线样本|P0|A10|assets/sources|无|manifest|publish_sources|权限不明|M|每候选有许可或明确阻塞|保留网页|
|H02|获准单站试点|P1|H01 C03|assets/sources|关系|现有协议|park_runtime|站点漂移|L|权限、分页、拒绝和撤销通过|禁用单站|
|H03A|核心产品全量回归|P0|D04 E02 F02 G03|ParkCoreTests|临时库|全链|旧矩阵|真机条件|XL|双构建、隐私与数据恢复通过|回退各自开关|
|H03B|新增插件专项回归|P1|H02|assets/sources|获准样本|插件协议|单站验证|许可与样本|L|逐站回归，缺许可或样本仅阻塞本项|禁用新增站|
|H03C|正式版本升级准备及本人验收|P0|H03A|Apple|加密备份|升级|独立验收包|覆盖风险|L|还原演练、本人确认及正式包单独授权|暂停升级|

## 4B.1 交付门槛

4B 之后增加 15 个专项子任务，按 B101 审计 → B102 规范 → B103–B109 核心迁移 → B110–B112 状态与安全 → B113–B115 兼容、性能和审查推进。状态以[专项矩阵](4b1-regression-matrix.md)为准。尚需[本人操作及总控复核](4b1-acceptance.md)。不改变 B02–B04、U04 或 4C 的准入条件。
