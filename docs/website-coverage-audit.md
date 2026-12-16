# 站点覆盖审计

WR01 PARTIAL。50 个唯一域名按索引、脚本中声明的 HTTPS 主页主机逐项核对。仅脚本文本引用不构成身份，子域仅表示部分覆盖。未读取个人自定义站点或请求外网，运行时按保存的主机排重。插件功能和在线可用性未实测。逐域矩阵仅在本地 test/coverage.tsv，未保存第三方名次。

WR02 PARTIAL。10 个候选存在原生主页或子域关联，复用 catalog-dlsite, catalog-fanza, eporner, ixxx, missav, pornhub, shorties, spankbang, stripchat_asia, xhamster, xvideos。其余 40 个仅提供网页入口，状态未检查。入口使用 HTTPS、原站提示及既有隔离浏览器，不在启动时探测。
