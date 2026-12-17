# 第三轮验收 · 2026-12-17

基线 95f7a967，代码截至 fb2ce2a6。dev 独立版 0.17.2 (95) 已覆盖安装，正式版暂不切换。当前进度为 1 PASS、14 PARTIAL。状态覆盖整个任务，局部通过与阻塞分别记录。参见[计划](ios-round3-plan.md)、[升级边界](ios-upgrade-readiness.md)、[导航](ios-navigation-state-audit.md)、[设置](ios-settings-audit.md)、[性能](ios-performance-audit.md)。

|任务|优先级|状态|旧项|原因和处理|文件|证据和未闭环事项|远端 SHA|
|---|---|---|---|---|---|---|---|
|T01|P0|PASS|R01、IR10|复核 42 项和 R01–13，更新合入事实，保留原证据|ios-round3-plan.md、ios-regression-matrix.md|核对分支，未合入新上游|7f92a45c|
|T02|P0|PARTIAL|US04、IR04–07|旧夹具只开一次，增加恢复后重开及异常库字节校验|LegacyUpgradeTests.swift|两次重开、错密、损坏和新版本拒开通过，未验证真实掉电和空间耗尽|08cf76fe、63d79f50|
|T03|P0|PARTIAL|R04–06、HR01–10|原常用只按次数，增加综合、最近和置顶。隐私未知也过滤继续看，补标题长按|HomePolicy.swift、ParkApp.swift|演示会话执行 save 后重启读到模式 2。正式点击、逐栏刷新和全字段撤销待验|08cf76fe、63d79f50|
|T04|P0|PARTIAL|R10、HR09|返回无差别拉库，改按路由刷新并隔离代次，目录、历史和搜索用业务键|ParkApp.swift、SourceDirectory.swift、HistoryShelf.swift、AggregateSearchPage.swift|模拟器切换与设置往返，长列表精确位置及多分页待验|df6e4275、63d79f50|
|T05|P1|PARTIAL|R10|输入中的词改变已提交结果排序，改用 term，抑制在途重复提交|AggregateSearchPage.swift|演示插件返回两条，慢站竞争和条件切换待验|df6e4275|
|T06|P1|PARTIAL|WR09–10|原生目录不查域名，增加主页 host 和同主机浏览器收藏识别，隐藏无痕收藏|SourceDirectory.swift|目录、管理和大字截图，浏览器到原生统计继承未做|df6e4275、fb2ce2a6|
|T07|P1|PARTIAL|R07–08、WR05–11|置顶与排名分开，重算键纳入开关和自定义站点|ChartPage.swift、PersonalSites.swift|原名次、权重、跨日测试通过，作品榜仅空态，真实翻页待验|08cf76fe、df6e4275|
|T08|P1|PARTIAL|R10、HR11|收藏低频工具常驻，折叠并补全选，历史加返回键|FavoriteShelf.swift、HistoryShelf.swift|模拟器空收藏、批选和演示历史，批量撤销、稍后看跨页同步待验|df6e4275、63d79f50|
|T09|P0|PARTIAL|R02、IR01–03、IR06|过期回调可取消新 worker，按代次拦截。折叠筛选，支持取消全选|DownloadQueue.swift、ParkStyle.swift|令牌、重试、传输和路径测试通过，U04 BLOCKED|cb2f6e79、63d79f50|
|T10|P1|PARTIAL|R07、IR08|播放器存在时误计暂停，改订阅播放状态|MovieReader.swift|本地视频组件有画面，系统控制栏、画中画、音频中断和阅读位置待实机|cb2f6e79|
|T11|P1|PARTIAL|IR08|关闭标签跳末尾，改选相邻项并释放关闭页引用|IsolatedSitePage.swift|无效域名失败页，进程终止、四标签回收与手势待验|cb2f6e79|
|T12|P1|PARTIAL|R12|我的诊断置顶且设置搜索嵌套错误，分组、共享编辑器并拆分匹配|ParkApp.swift|模拟器 20–23，未逐项触发所有偏好和危险操作|8e817814|
|T13|P1|PARTIAL|HR11、R12|大字图标裁切与标签换行，按字号缩放及图标化|ParkStyle.swift、SourceDirectory.swift|05、20 大字复拍，VoiceOver 和小屏待验|8e817814、fb2ce2a6|
|T14|P0|PARTIAL|R11|减少重复刷新、回收关闭页，复用压力测试|ParkApp.swift、IsolatedSitePage.swift、RoundTwoTests.swift|20 个 RSS 样本与两组数据库测试，未证实能耗改善|cb2f6e79、63d79f50|
|T15|P0|PARTIAL|R13、HR12|重建三切片、双配置签名，安装独立包|LegacyUpgradeTests.swift、临时构建目录|安装后清单 95 和 90，启动被锁屏阻止|fb2ce2a6|

## 回归证据

- Rust workspace 首轮与编译并发时密集 HTML 超时，57 通过、1 失败。原超时不变，cargo test --workspace --locked --no-fail-fast -- --test-threads=1 复跑 58/58，未修改 Rust。保留高负载下抖动风险。
- node --test tools/website-statistics/validate.test.mjs 15/15。离线发布脚本校验 85 项，主应用 2404、Web 2137 个键及占位符一致。没有线上插件授权或账号验证。
- ParkCore XCTest 22/22，原 19 增加置顶顺序、隐私首页、两类异常库共三项，并扩展旧库测试。下载覆盖 128 个令牌失效、容量和路径、手动导出、退避取消、Range 与响应类型。隐私覆盖窗口乱序、去重和清空。首页故障为状态输入，不是端到端断网。
- 真机、模拟器、macOS arm64 的 UniFFI 生成目录 diff 一致，Swift 包使用同一绑定。Debug 与 Release 设备构建、codesign --verify --deep --strict、内置资源目录比对均通过。构建号只覆盖临时 BuildVersion.xcconfig，仓库公共版本未改。后续包需显式递增。
- 证据保留在忽略目录 test/r3-*.log，截图索引 test/r3-shots/index.md，压缩包 test/r3-screenshots.zip。40 张包含年龄页、演示保存后、24 个编号及 14 张主题和大字补图。18 仅播放器画面。模拟器正式入口停在年龄确认，演示包使用独立标识、临时本地插件和模型。不得将其当作用户授权或生产业务路径全部通过。
- 真机 17 Pro Max 已从 com.epoint.hentaipark.integration 94 不卸载升级至 95。两次启动返回 Locked，未检查其数据。正式 com.epoint.hentaipark 保持 0.16.1 (90)。

## 最小人工验收

1. 解锁打开独立包，核对测试数据、首页保存重启和无痕切换。使用演示或有权访问的内容检查长列表进入详情、侧滑、跨 Tab、收藏和历史。
2. 验证媒体控制栏、暂停、旋转、画中画、耳机断开、阅读进度、浏览器多标签和返回。检查小屏或大字、VoiceOver。
3. 合法测试下载验证暂停、重启、手动重试和离线导出。若系统真实触发后台过期，在同进程我的诊断中查看次数并核对队列。没有回调证据继续 BLOCKED。
4. 确认备份边界及恢复方案后，另行决定是否授权正式覆盖。
