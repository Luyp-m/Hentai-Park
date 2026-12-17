# 第四轮调研与实施

【已源码确认】基准 8260f726。01–09 对应 A01–A09，10–12 对应 A10。4A 已复核。基于 e2fd1954 开展的 4B 见[导航验收](4b-navigation-acceptance.md)。4C 尚未启动。

- [01 工程基线与遗留](01-engineering-baseline.md)
- [02 插件审计](02-plugin-capability-audit.md)
- [03 候选站点](03-site-expansion-audit.md)
- [04 导航注册与恢复](04-navigation-architecture.md)
- [05 统一作品与数据边界](05-unified-work-architecture.md)
- [06 多来源关联与选择](06-multi-source-design.md)
- [07 资源库](07-library-rating-tags.md)
- [08 本地导入](08-local-media-import.md)
- [09 搜索、发现与本地推荐](09-search-discovery-recommendation.md)
- [10 总体方案](10-architecture-proposal.md)
- [11 依赖与实施](11-development-roadmap.md)
- [12 风险与决策](12-risk-and-decision-register.md)

【已离线测试确认】[102 项能力矩阵](plugin-capability-matrix.csv)。本地 test/a4.cjs 提取注册函数，test/a4-coverage.tsv 为不公开的无序域名复核表。网站统计 JS 15 项通过。4A 没有执行线上验证、安装或正式迁移。

## 复核顺序

【建议设计】先审 04 的导航降级与隐藏入口，再审 05 的数据边界。按任务编号核对 26 个唯一节点，依赖均指向已列出的前置任务。

4B 4 项、4C 5 项、4D 4 项、4E 3 项、4F 2 项、4G 3 项、4H 5 项。

【尚待确认】矩阵为接口初筛，专用频道不按常规等级扣分。下载、收藏、历史、作者等跨层能力仍需单站样本验证。已确认主页主机不能替代域名归属和许可审查。

## 4B.1 专项

[交付记录](4b1-acceptance.md)汇总[问题台账](4b1-ui-audit.md)、[组件规范](4b1-design-system.md)、[回归矩阵](4b1-regression-matrix.md)与[性能证据](4b1-performance.md)。15 个子任务独立计数，不改变原 26 个顶层节点。
