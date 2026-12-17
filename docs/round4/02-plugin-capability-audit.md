# 插件审计

【已离线测试确认】assets/sources/index.json 共 102 条，逐项在 Node 隔离上下文执行本仓库运行时及脚本注册，按属性描述符提取函数体，避免调用依赖配置的 getter。核对 key、版本、manifest 和源码。tools/publish_sources.mjs 校验输出常规 85 项，另有反搜 8、资料 9。tools/build_apple_core.py 的 source_resources 读取完整索引，旧构建目录 103 个 JS 含 polyfill。没有执行任何联网方法。
【已源码确认】运行时 park_runtime.js:767、833、1182、1217、1235 为 manifest、能力、注册、查询与调用边界。常规频道有 feed 83、search 74、detail 82，视频或音频接口 48，图文或文字章节接口 22。专用频道另有 ranking 7。fanbox、telegram 仅见 comments，myfans 有列表搜索但未见普通详情。优先澄清特殊入口，不能按缺少列表认定插件损坏。

[逐项矩阵](plugin-capability-matrix.csv) 的 SUPPORTED 仅指对应 JS 方法有实现线索且运行时未关闭，检查函数长度大于 35、排除明显直接抛错桩，不能保证分支可达或返回有效。PARTIAL 表示方法较短、声明或字段信号、宿主可承接但未端到端证明。UNSUPPORTED 表示未暴露指定接口，NOT_APPLICABLE 表示该类型不适用，UNKNOWN 为证据不足。作者、标签、分页、封面和确认按源码关键词初筛，可能包含辅助函数和注释。声明域只证明权限范围。下载仍需实际资源、授权和格式，收藏历史还需宿主接入。测试文件命中只检索 Tests、native、tools 内含 test 文件名的字符串，不等同覆盖。
【尚待确认】OFFLINE_TESTED 只覆盖注册与清单。函数线索为 SOURCE_CONFIRMED，业务可用性均 NOT_VERIFIED，无 ONLINE_VERIFIED 或 DEVICE_VERIFIED。未逐个执行解析响应、登录、下载、订阅。常规 L0 两项为低信息占位，甚至网页可用性也未证实，L1 一项，L2 十二项，L3 七十项均为接口上限估计。无充分证据给 L4，专用项独立评估。下一步每站用获许可脱敏 fixture 断言非空、分页终止、失效和权限拒绝。
