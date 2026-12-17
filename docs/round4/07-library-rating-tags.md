# 资源库

【已源码确认】FavoriteShelf 的 ShelfOptions、ShelfControls 和分类管理继续读 works.favorite 与 work_categories。HistoryShelf、LaterShelf、章节进度、订阅入口和作者关注复用原流程。已完成按媒体读完语义派生，未知不可算未看。尚无统一私评分与智能合集持久层。
【建议设计】资源库入口支持统一或逐站，继续阅读、继续观看、稍后看、历史、作者与更新为投影视图，原收藏分类不强制变成合集。本地资源通过 08 关联。
- WorkRating(work,scope) 组合唯一，scope 非空主作标记或版本 UUID，校验版本归属。half INTEGER 可空且在 0–20，显示除以二，NULL 未评分，0 有效。清分保留私人评价与备注，另有删除记录。评分和收藏独立。按 scope、half、work 建索引，高分榜排除 NULL，同分按更新时间和 UUID。
- 保留原站、标签原 ID、原文和语言。标准标签按语义域加稳定 ID，别名用语言和语义域限定，多义需确认。PersonalTag 私有，关联表按作品和标签唯一，双向索引。系统标签由状态计算，屏蔽优先于别名和推荐。UI 显示本地化标准词，原文可查。
- UserCollection(UUID,名称,类型,封面引用,说明,条件版本)，CollectionItem(collection,work,sort) 前两项唯一，按集合和顺序索引。新建、重命名、批量增删和重排走事务。删合集只级联成员，保留作品文件。封面失效退占位。
- 智能合集保存白名单 JSON 条件树，评分区间、全部或任一标签、排除标签、站点、类型、收藏、下载、未看、完成、发布和最近访问时间。Rust 将其转成参数化 EXISTS、NOT EXISTS 和范围查询，未知字段停用规则。按版本失效缓存，动态分页不复制作品。
