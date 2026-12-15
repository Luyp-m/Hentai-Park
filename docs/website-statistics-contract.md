# DirectoryProvider 数据契约

适用于有权获取、展示并在本机保留历史版本的统计快照。无预置在线服务或示例榜单。应用在排行榜的「网站统计」面板内提供本地文件导入和手动 HTTPS 刷新。无痕模式下入口不可用。

## 输入与分区

| 字段 | 接受范围 |
|---|---|
| schemaVersion | 整数 1 对应其他行业，整数 2 对应成人。必须与打开的分区一致 |
| provider | 1–64 个小写 ASCII 字母、数字、下划线或连字符 |
| category | v1 仅 science、education、reference。v2 仅 adult、adult_video、adult_comics、adult_audio、adult_fiction |
| region | global 或两个大写 ASCII 字母，建议使用 ISO 3166-1 二字母代码，不校验地区是否已分配 |
| period | 公历 YYYY-MM，年份 0001–9999，月份 01–12 |
| rows | 1–10000 行，去重前计数 |
| rank | 1–9007199254740991 的十进制整数，保留并列与跳号 |
| domain | ASCII DNS 主机，至少两段，去掉一个末尾点并转小写后总长不超过 253，各段 1–63，末段至少两个字母 |
| change | 可省略，整数绝对值不超过 9007199254740991。正数上升，负数下降，0 持平，不允许 null |

下列演示数据仅供本地验证。保存为 UTF-8 JSON 后在「其他行业」勾选授权并导入。

```json
{"schemaVersion":1,"provider":"fixture","category":"science","region":"global","period":"2026-11","rows":[{"rank":7,"domain":"example.org","change":-3}]}
```

HTML 只解析以下结构的静态表格片段。属性顺序固定，第三列可省略，可重复 tr，禁止附加标签、脚本、链接、样式、实体和其他页面内容。

```html
<table data-version="1" data-provider="fixture" data-category="science" data-region="global" data-period="2026-11">
<tr><td>7</td><td>example.org</td><td>-3</td></tr>
</table>
```

第二版使用相同字段与行结构，版本和分类须同时更换。未知字段、混合分类、空快照、非法域名、IP、URL、凭据字段、local、localhost、internal 和 onion 后缀均拒绝。重复域名的排名和变化必须相同，否则整份拒绝。来源应生成唯一 JSON 键和十进制整数字面量。Node 的 JSON.parse 会归并重复键或将 1.0 转成 1，应用以 Rust 严格解码结果为准。

## 传输和权限

- 本地只读常规文件。HTTPS 模式由用户输入已授权的公开快照 URL，每次手动调用，长度上限 2048 字节。不接受用户名密码、查询参数、片段、内网地址和 Similarweb 主机。路径也不得夹带密钥。
- 使用现有网络策略，无 Cookie 和 Authorization，不跟随跳转，15 秒超时，要求 HTTP 200、UTF-8、application/json 或 text/html 与正文对应。两种入口均限 4 MiB。未授权、取消、格式变化、错误响应、写入失败均不以空列表覆盖旧数据。
- 地址和授权勾选只保留在内存。来源标签在网络模式加上 @主机名，文件模式保留 provider。相同主机和 provider 的不同路径须由提供方使用不同的 provider 以避免合并。
- UI 只展示快照及可匹配插件标记。栏位内容由提供方负责，未执行内容审查或站点可达性检查。

## 调用和验证

[离线工具](../tools/website-statistics/validate.mjs)提供 validateSnapshot 和 parseDirectory。默认处理 v1，显式传入 `{adult:true}` 才能读取 v2。在仓库根目录运行 `node --test tools/website-statistics/validate.test.mjs`。

[ParkCore](../clients/apple/Sources/ParkCore/WebsiteStatistics.swift)将 StatisticsInput.file 或 remote 映射至 syncWebsiteStatistics。websiteStatistics 的 filters 省略时读取已保存偏好，空字段表示不限，月份留空时按每个来源、分类、地区取最新月份。返回 filters、options、rows、more、last。每行含来源和维度、原始排名、变化及更新时间。clearWebsiteStatistics 仅清除当前分区。[存储设计](website-statistics-audit.md)说明原子写入与留存规则。
