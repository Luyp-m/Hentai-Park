# 通用行业统计离线模块交接

## 验证记录
Node v22.16.0，隔离环境运行 node --test validate.test.mjs，10 PASS / 0 FAIL。
本地文件 Git blob hash 与 dev 一致：validate.mjs 5021c16657105ec89795de6cf2be62b06e665bc9；validate.test.mjs cd3ea6cb4e495aaf3e7a06a1bb92ef2420103ab7。
未运行完整 APP 构建，无真实网络接入测试。

## 存储评审建议
独立统计缓存，不修改核心库。快照键 provider/category/region/period，行键 snapshot/domain，原始 rank 不要求唯一。事务内写入完整快照，成功后切换当前版本；失败保留旧版本。用户偏好独立保存。现有实现仅为 JSON 校验器，不包含数据库或网络。
分类仅限 science/education/reference；域名语法校验不证明安全或授权。不得把过滤名单转为成人推荐目录。

## 本地验收
1. 拉取 dev 并执行 node --test tools/website-statistics/validate.test.mjs。
2. 审查独立缓存方案及现有插件契约兼容性；未批准前不修改核心协议。
3. 使用合成数据验证事务回滚、离线展示、筛选及偏好保存。
4. 对现有搜索、作品排行榜、下载执行回归。U04 继续保留 BLOCKED。
5. 真实通用统计接口须有明确授权及缓存许可；未满足则保持 BLOCKED，不宣称 Similarweb 插件已交付。

SW01 PASS；SW03–04 REVIEW；SW06 离线 JSON 10 PASS，整体 PARTIAL；SW02/05 BLOCKED；SW07–16 PENDING。
