# 统一作品与数据边界

【已数据库结构确认】native/park-storage/src/schema.sql 在内存执行得到 user_version 10。Core/Downloads.swift:39 LibraryWorkID 对应 source、work，作品以 source,id 为主键，历史每作一行，章节追加 chapter_id 并有 last_page、position、duration 及更新时间。work_categories 使用 source、work_id、category_id。下载以 uid 唯一，另存 source、json、dir。以下为逻辑关系，不保证全部声明外键。

```mermaid
erDiagram
 works ||--o{ chapters : contains
 works ||--o| history : latest
 works ||--o{ work_categories : assigned
 categories ||--o{ work_categories : groups
 works ||--o{ download_tasks : payload
 subscriptions ||--o{ subscription_seen : tracks
```

【已源码确认】Core/SourceLibrary.swift 的 SiteWork 有 workCode、authors、editions 和章节，搜索和榜单可能只有资料 ID。FavoriteShelf.swift 的 ParkPreviewStore 以数组键管理缓存。不能以封面、标题、下载目录或排行行号充当全局键。desktop.rs:59 对版本 7 事务探测升级，10 原样交接，未知拒开。restore_checkpoints 存恢复标识。

【建议设计】比较三个方案。

|维度|A 核心加表|B 独立完整库|C 原始记录加侧库索引|
|---|---|---|---|
|兼容、迁移、上游|核心版本耦合高|双份业务迁移|核心零改，侧库独立版本|
|查询与一致性|单库联查强事务|跨库去重与冲突|批量投影，允许短暂滞后|
|备份与恢复|需改核心契约|双真源恢复顺序复杂|只备份不可再生信息，重建投影|
|隐私与维护|统一锁，影响面大|重复权限逻辑|沿用锁和隐私票据，单独密钥范围|
|职责|Rust 迁移，Swift 展示|两套仓储|Rust 持有侧库，Swift 只读分页和命令|

推荐 C。原作、进度、下载、收藏仍由核心负责，身份与人工决定必须持久化，不可当缓存删除。

```mermaid
erDiagram
 UnifiedWork ||--o{ WorkEdition : versions
 WorkEdition ||--o{ WorkSource : maps
 UnifiedWork ||--o{ WorkAlias : names
 UnifiedWork ||--o{ WorkCreator : credits
 UnifiedWork ||--o{ WorkRating : rates
 UserCollection ||--o{ CollectionItem : holds
 UnifiedWork ||--o{ CollectionItem : member
 UnifiedWork ||--o{ WorkPreference : selects
```

- UnifiedWork(UUID PK,kind,title,revision)，WorkEdition(id PK,work FK,language,cut)，WorkSource(site,item PK 组合,edition FK,state)，建 edition 反查索引。多版本插件在 item 下另设变体映射，禁止覆盖旧键。
- WorkAlias(work,locale,normalized) 组合唯一，WorkCreator(work,creator,role) 组合唯一。WorkMatchRecord 以规范排序的两来源键唯一，保存理由、证据版本、确认或拒绝、修正时间。WorkPreference 按作品和用途唯一，指向有效来源。RecommendationProfile 独立版本化配置。评分标签合集见 07。
- 侧库启用外键，迁移先检查空间、版本、完整性，在临时目录事务建表，稳定键分页回填，保存游标与来源版本，重复执行用 UPSERT。读回校验后原子切换。核心变更不假设跨库事务，增量对账加启动全量差异修补，删除留墓碑。损坏、满盘或版本超前则关闭投影，退回站点视图，保留旧副本。
- 加密备份增加可选版本化分区，纳入 UUID 映射、人工决定、评分备注、标签合集和偏好，排除缓存、原文件、书签权限与 Cookie。恢复先校验密码、摘要和基库身份，再临时导入，对孤立来源挂起待认领，成功后切换。旧备份缺段不清空已有侧库。旧客户端仅承诺读原核心，不能恢复新字段。解除关联拆出新 UUID，原评价留原作，版本评价随版本，合集变动预览确认。删除个人扩展需单独确认。
【已离线测试确认】内存 SQLite 简化 mapping、score 测试拒绝重复来源、越界分和孤立评分，删除回滚保留映射。未运行实际迁移、备份扩展或掉电测试。
