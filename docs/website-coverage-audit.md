# 站点覆盖审计

WR01 PARTIAL。50 个唯一域名按索引、脚本中声明的 HTTPS 主页主机逐项核对。仅脚本文本引用不构成身份，子域仅表示部分覆盖。未读取个人自定义站点或请求外网，运行时按保存的主机排重。插件功能和在线可用性未实测。逐域矩阵仅在本地 test/coverage.tsv，未保存第三方名次。

WR02 PARTIAL。10 个候选存在原生主页或子域关联，复用 catalog-dlsite, catalog-fanza, eporner, ixxx, missav, pornhub, shorties, spankbang, stripchat_asia, xhamster, xvideos。其余 40 个仅提供网页入口，状态未检查。入口使用 HTTPS、原站提示及既有隔离浏览器，不在启动时探测。

## 9d55945 目录入口

首页 → 全部站点 → 仅网页浏览。搜索同时覆盖网页域名与原生站点。自定义相同主机按精确值排重。站点收藏复用 park.favoriteSites。网页键 web:host，自定义键 custom:host，原生键沿用插件 key。浏览器存储隔离仍使用原有入口标识。未把脚本中引用的第三方链接判定成镜像。

## 第二轮更新 · 0.17.2 (94)

第二轮继续沿用 10 个关联和 40 个网页候选，无新增全站探测。身份继承限制见[排行复核](personal-ranking-audit.md)。
