# 网站统计目录审计与架构

2026-12-15，在 dev 的 d1d5a48479d6d72ed332d70b803fd4ca458ba598 上重新审计。旧交接仅覆盖离线校验，当前状态见[验收矩阵](website-statistics-handoff.md)，输入边界见[数据契约](website-statistics-contract.md)。

## 复用范围

- [插件协议](SOURCE_API.md)、[Web 契约](../clients/web/packages/source-contract/src/types.ts)、[Rust 插件目录](../native/park-runtime/src/catalog.rs)中的 rankings 类型包括 work、actress、seller、genre。网站没有作品 ID、详情和播放语义。保留 JS 清单能力、域名授权、版本和摘要校验、安装代次及更新路径，不向 rankings 注入新类型。
- [发现服务](../native/park-ffi/src/source_service/discovery.rs)从现有目录读取已安装插件，沿用运行时获取 Manifest，仅在内部发现 JSON 增加可选 websiteDomains。[InstalledSite](../clients/apple/Sources/ParkCore/SourceLibrary.swift)对旧记录默认空数组。仅对已启用且可用的域名做精确或带点子域匹配，不向插件传递统计记录。清单可能包含 CDN，匹配仅作提示。
- [排行榜](../clients/apple/App/ChartPage.swift)独立面板使用 ParkHeader、parkPanel、ParkFilterStrip、parkList 和八语言文案。默认成人分区，其他行业需切换，分区变化重建状态。无痕模式隐藏入口。[ParkCore](../clients/apple/Sources/ParkCore/WebsiteStatistics.swift)每次操作检查年龄确认和无痕偏好，调用用户确认后才会导入或联网。
- [统计服务](../native/park-ffi/src/source_service/website_statistics.rs)通过 UniFFI 扩展现有 ProgressStore。传输使用现有 SourceService 和 [park-net](../native/park-net/src/transport.rs)，复用代理、信任根、目标限制、无凭据 Media 会话和 Request 取消。仅解析固定数据结构，无新 JS 引擎、脚本执行、登录桥接、站点爬取和过滤名单导入。
- 统计接口返回有类型的 Swift 模型。Rust 通过 JSON 字符串传递分页结果，生成代码按现有构建流程保存在隔离构建目录。既有搜索、作品榜偏好和下载工作队列无写路径变更。

## 授权评估

[Similarweb Top Sites 官方接口](https://developers.similarweb.com/reference/top-sites-all-traffic)描述按分类、地区和月份查询的流量榜，访问需要 API 密钥及相应套餐。原始排名、站点及变化字段须以获准返回的样本校准，不能用分页下标推算。公开说明与[网站使用条款](https://www.similarweb.com/corp/legal/terms/)不足以证明本工程拥有成人分类读取、展示或持久缓存权。

SW02 保持 BLOCKED。缺少分类授权、可使用的样本和明确的本地历史留存及清除要求。未请求真实数据，通用入口拒绝 Similarweb 直连和带查询参数的地址。取得授权后再核查分类标识、地区、月度边界、字段单位、分页完整性、费用及留存期。若需私有密钥或限期删除，现有无凭据通道和手动清空策略不适用。禁止用未授权的镜像、Cookie 或页面抓取代替。

## 存储与一致性

[核心库](../native/park-storage/src/schema.sql)与既有迁移保持不动。统计库位于应用支持目录的 `website-statistics/directory.sqlite`，与 `park/` 并列，不加入原备份和恢复契约。Swift 设目录排除系统备份，iOS 设完整文件保护。SQLite 开启外键和 secure_delete，忙等待上限 3 秒。数据未额外加密，文件保护不构成设备失陷时的保密承诺。

| 表 | 键与职责 |
|---|---|
| provider | 分区、来源唯一，网络来源附加请求主机 |
| snapshot | 来源、分类、地区、月份、规范行 SHA-256 唯一，更新时间为最近成功同步的 Unix 秒 |
| website | 快照与规范域名联合主键，保存原始名次与可空变化，按排名和域名索引 |
| current | 每个来源、分类、地区、月份指向最后一次成功提交的版本 |
| sync | 各分区最近 100 次结果、快照 ID 和时间，不记录原文、URL、凭据或底层异常 |
| preference | 各分区独立筛选 JSON，首页显式筛选时保存 |

解析完成后开启 IMMEDIATE 事务，写入来源和去重快照、批量写行、切换指针并记录成功。相同内容只刷新同步时间。失败或提交前检查到取消时回滚，另尽力记录粗粒度错误。查询在一个事务内返回选项、原始排名、分页标记和最近同步状态。每页 100 条，可按月查历史。旧修订保留在库内，面板只展示每月当前版本。分区清空级联删除全部修订、同步记录和偏好。

## 已知边界

- 仅接受有权长期本地保存的快照。历史版本无自动过期删除，长期积累会增加占用。过期提示以统计月份早于上月或同步时间超过 45 天为准。
- 分类由授权提供方声明。结构校验无法判定域名实际内容、所有权、安全性或数据真伪。统计项不提供自动访问或资源推荐。
- 授权勾选和请求地址仅保留在当前面板，退出需重新提供。多页查询间另一个窗口若更新同一快照，需重新打开面板读取最新顺序。网络取消不撤销已经完成的提交。
