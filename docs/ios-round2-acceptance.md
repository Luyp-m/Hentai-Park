# 第二轮验收

结论为暂缓合入 dev。以 96984b1 为基线，功能提交截至 01c72139。旧验收不回写。SHA 取远端，源码分别在 clients/apple/App、clients/apple/Sources/ParkCore、native/park-storage/src/downloads 和 native/park-ffi/src/source_service。

| 编号 | 优先级 | 状态 | 旧任务 | 核实与修改 | 文件 | 证据及缺口 | SHA |
| --- | --- | --- | --- | --- | --- | --- | --- |
| R01 | P0 | PASS | US01–08、IR09 | 基线干净，上游 24 提交暂缓 | ios-round2-plan.md | 已核分支和旧矩阵 | 3779a6c2 |
| R02 | P0 | PARTIAL | IR01–03、IR06 | 发现回调重取令牌、旧目录可复用，传递原始 UUID 和任务代次 | Downloads.swift、DownloadQueue.swift、queue.rs、downloads.rs | Swift 和 Rust 同 ID 重建通过，后台过期与真实文件竞态未全测 | d37f3ec7、e19ad79d |
| R03 | P0 | PARTIAL | IR02、IR07、WR11 | 原共享布尔受末次更新影响，改为窗口版本和全局隐私闸门 | ParkApp.swift、PersonalSites.swift | 乱序窗口测试通过，锁屏与多窗实机待验 | d37f3ec7、01c72139 |
| R04 | P0 | PARTIAL | HR09 | 全隐藏与不可匹配可由配置构造，拆分状态、保留回退入口 | HomePolicy.swift、ParkApp.swift | 状态测试通过，未复现本人历史网络现场 | 8483cc9e |
| R05 | P0 | PARTIAL | HR01–03、HR05、HR07 | 原二级编辑即时写入，改统一草稿和保存失败补偿 | ParkApp.swift、ParkStyle.swift | 模拟器首次缺栏已修复，跨库非原子 | 8483cc9e、01c72139 |
| R06 | P1 | PARTIAL | HR04、HR06、HR10 | 缺常用网站，新增近 30 天原生榜栏目 | ParkApp.swift | 编译，未完整支持逐栏样式和刷新频率 | 8483cc9e |
| R07 | P0 | PARTIAL | WR05–07 | 截断和时钟混用可复现，拆分日桶和时间字段 | PersonalSites.swift、MovieReader.swift、SourceDirectory.swift | 95 秒跨日及去重测试通过，强退尾段可能丢失 | b3c391dc、01c72139 |
| R08 | P1 | PARTIAL | WR08–10 | 热度仅看时间，改活动强度和时间衰减 | PersonalSites.swift、ChartPage.swift | 热度、能力和并列测试通过，部分能力为推断 | b3c391dc、01c72139 |
| R09 | P1 | PARTIAL | WR01–02 | 核对现有主机排重和原生键，未新增别名 | SourceDirectory.swift、IsolatedSitePage.swift | 未自动访问网站，历史身份继承仍缺 | 96984b1 |
| R10 | P1 | PARTIAL | HR08、IR08、WR03–04 | 个人榜榜型和周期按场景保持，隐私限制清临时态 | ChartPage.swift | 编译，其他页面锚点仍需实测 | 01c72139 |
| R11 | P1 | PARTIAL | IR04–05、WR12 | 旧样本稀疏，新增十万及三十六万五千行，文件保护和忙等待 | RoundTwoTests.swift、PersonalSites.swift | 读写并发及旧库通过，设备峰值未测 | b3c391dc |
| R12 | P1 | PARTIAL | HR11、HR12 | 编辑器缺栏目已复现并修正，四列与大字双列 | ParkApp.swift、ParkStyle.swift | 六张模拟器演示截图，非完整业务验收 | 01c72139 |
| R13 | P0 | PARTIAL | US08、IR05–10、HR12 | 工作区回归、双配置和独立包 | tools/build_apple_core.py、ParkCoreTests | 见下文，未获得 U04 | 01c72139 |

## 旧任务消化

上一轮 9 项 PASS 保留在原范围。30 项 PARTIAL 不因编译或单元测试自动升级。

- US03、US04、US07 仍缺翻译服务故障注入、真实旧用户引导及个人包升级。
- IR01、IR02、IR03 增加可重放竞态测试。IR05 更新同标识覆盖证据，IR07、IR08 仍缺系统隐私和业务手势。
- WR01、WR02 仅静态覆盖。WR03、WR04 保留双榜路由。WR06、WR07、WR08、WR09、WR10、WR11、WR12 分别增加计时、成功事件保护、热度、行布局、日历对比、窗口隔离和稠密压力证据。
- HR02、HR03、HR04、HR05、HR06、HR07 合并入口与草稿。HR08、HR09 增加部分保持和状态恢复。HR10 复用本机访问，HR11 有局部截图。
- IR06 / U04 仍 BLOCKED，缺系统回调。IR10 仍 BLOCKED，缺独立复核和本人确认。HR12 仍 BLOCKED，缺本人设备交互。

## 验证范围

Rust workspace --locked --no-fail-fast 共 58 项、JS 目录测试 15 项、ParkCore XCTest 19 项通过。85 个插件离线发布清单检查通过，八语言 2404 主应用键、2137 Web 键。Rust arm64 iPhone、模拟器和 Mac 的 UniFFI Swift 输出一致。沿用临时生成工程和独立签名配置，仅将本地生成 Build 号从 93 调为 94。headermap 警告仍存在。

## 真机最小清单

1. 独立包检查旧收藏、历史、下载及偏好。冷启动、断网和切 Tab 后观察首页。编辑、取消、保存、重启，验证范围和来源。
2. 访问两个演示站点并进入详情、播放器和网页。切后台、无痕、锁屏并返回，核对排行、常用网站、侧滑、列表位置和大字。
3. 对合法测试媒体执行断网、批量暂停恢复、重试时删除重建，核对新任务状态和离线文件。等待系统真实后台过期时记录版本、时刻、回调及恢复结果。

## 设备记录

Debug 和 Release 的 iOS 设备构建、codesign --verify --deep --strict、内置 ParkSources 目录比对通过。iPhone 17 Pro Max 旧 com.epoint.hentaipark.integration 0.17.2 (93) 直接覆盖至 (94)，20:08:28 启动，12 秒后按新安装路径命中一个进程。原 com.epoint.hentaipark 0.16.1 (90) 前后均在。未卸载、未读取或清理真实业务记录。容器内部数据是否完整仍待本人核查。

详见[下载](download-race-audit.md)、[首页](home-loading-audit.md)、[排行](personal-ranking-audit.md)及[交互](ios-ui-audit.md)。
