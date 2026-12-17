# 4B.1 Apple 视觉与交互规范

适用于 [Apple App](../../clients/apple/App) 的 SwiftUI 页面。优先沿用系统栏、List 与 Form。先核对页面容器已经提供的边距，再加局部间距。迁移状态按[问题台账](4b1-ui-audit.md)跟踪。

## 间距与密度

[ParkDesignSystem](../../clients/apple/App/ParkDesignSystem.swift) 统一 ParkGap 的 4、8、12、16、24、32 pt。图标到文字 4–6，同组 8，并列操作 8–12，标题到搜索 12，搜索到快捷区 16，卡片内 12–16，页边 16–20，段间 20–24，大区块 24–32。系统列表保留系统分隔与安全区。连续面板、正文媒体、分栏边界允许零间距。正文用 body，分区 headline，操作 subheadline.semibold，说明 footnote 或 caption，数值用等宽数字。使用系统主次色、强调色与 ParkRadii，避免固定字号、卡片重复嵌套和通栏渐变。

在“我的 → 应用设置 → 外观 → 信息密度”选择，选“标准”恢复。独立键 `park.appearance.density.v1`，未知值回标准，无数据库迁移。ParkMetrics 从 @AppStorage 直接更新，紧凑在 xxLarge 及以上回标准，保留宽松选择。

|档位|控件距|内边距|分区距|最低行高|
|---|---|---|---|---|
|宽松|12|16|32|56|
|标准|8|12|24|48|
|紧凑|6|10|20|44|

只对使用这些量的布局生效。覆盖 ParkLink、DiscoveryActions、ParkWorkCard、ParkActionStyle、ParkFilterStrip、parkList 及其业务页面，包括五根、目录、收藏工具、历史和榜单。iOS 17+ 调列表分区间距，旧版保留原生分区。未接入的独立卡片、表单、全屏媒体、网页正文和系统菜单不整体缩放。macOS 保留原列表。不要把密度当作字号比例。

## 操作与状态

|语义|组件与约定|
|---|---|
|主操作|导航保存、继续用 ParkActionStyle.primary，系统前景色实底搭配反色文字，深浅主题切换，避开自定义浅强调色导致的低对比|
|次操作|搜索、筛选、重试用 secondary，强调色浅底。宽度不足时优先把次级选项放进 Menu 或 Sheet|
|轻量|quiet、ParkLink、系统返回和取消。行内图标与方向提示不重复朗读|
|图标|刷新、视图切换保留系统符号和语义名称，核心交互目标至少 44 × 44 pt。iOS 15 使用原生可用符号或系统文字|
|状态|Picker、Toggle、ParkFilterPill，显示当前值或选中标记，禁用与按压分别反馈|
|危险|Button(role: .destructive)、确认对话框及 destructive 配色。草稿恢复默认必须保存才落盘|

[ParkStyle](../../clients/apple/App/ParkStyle.swift) 保留 ParkHeader、ParkDrill、ParkSearchField、parkPanel。首载采用已有骨架或 ParkLoading(fullPage: true)，局部或分页在有效行全宽居中。ParkPlaceholder 保留读屏标签，尊重减少动态效果。下拉用 ParkPull 将原生动画与本次任务关联，离开时释放等待者。相同查询刷新保留行，切换查询需隔离，失败用 ParkEmpty / ParkEmptyState 或行内重试。权限、无痕、不可用与真正空结果使用各自文案。数值进度、按钮内忙态和播放器缓冲保留上下文位置。

## 迁移边界

快捷区由 ShortcutLayout 根据数量与容量选择列数，手选 2–5 列优先，极窄屏允许进一步降列。旧配置无法区分手选与历史默认 4，保留已有数字和顺序。自动模式同时写 automatic 和兼容列值 4，旧版本能读。无痕替代入口和不支持的根只作运行时投影。原始 RootLayout、历史、下载、插件、作品和备份格式均保持。回退 UI 时保留本地偏好，先退出媒体并保存阅读进度。
