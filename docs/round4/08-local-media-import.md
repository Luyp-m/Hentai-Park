# 本地导入

【已源码确认】clients/apple/Park.xcconfig 最低 iOS 15。本机 UIKit 的 UIDocumentPickerViewController.h 标注 initForOpeningContentTypes:asCopy: 从 iOS 14 可用。DownloadQueue.swift:614 选择 ZIP/CBZ 后走 importComic，ReverseImagePage.swift:55 有安全范围访问先例。未发现可直接复用的通用目录索引。
【建议设计】SwiftUI fileImporter 多选文件，UIKit 选 UTType.folder 递归。取得安全范围后配对释放，文件协调读取，跳过符号链接、包、隐藏项，限制深度、总数和并发。引用模式保存受保护书签与资源标识，重启解析检测失效，过期重建或本人重新选取。iCloud 未下载、第三方离线、外盘拔出和移动分别提示等待、重试或重新定位，禁止据路径自动认领。
复制模式预估空间和保留余量，分块流入沙盒临时文件，校验长度与摘要，原子改名后登记。中断凭源大小和修改标识恢复，变化则重建，满盘暂停。压缩包限制展开体积、路径和压缩比，损坏隔离。索引保存 UUID、提供方、类型、大小、时间、摘要、可用状态，先粗筛再全量哈希。默认只移除索引，删除内部副本单独确认，外部原件不提供删除。

|格式|系统候选与工程边界|
|---|---|
|MP4、MOV、M4V|复用 AVPlayer，AVAsset 异步检查轨道、可播放性及实际解码，H.264、HEVC、音轨和设备能力分别验证|
|MKV、WebM|不承诺系统直放，容器解析或额外解码成本高，首版仅索引|
|MP3、M4A、AAC、FLAC、WAV|AVFoundation 候选，逐文件探测编码、封装和 DRM，复用音频控件，需本地适配|
|JPEG、PNG、HEIC、WebP|ImageIO 缩略解码探测，动态及多帧另测，限制总像素|
|图片文件夹、ZIP、CBZ|目录自然排序需新增，后两项复用漫画导入并补安全测试|
|PDF|PDFKit 分页或 Quick Look 预览，需新增密码和大页处理|
|TXT、EPUB|TXT 需编码与分章适配，EPUB 需安全解包、目录和净化，拒绝受保护文档|
|SRT、VTT、ASS|前两项需时间轴解析或系统可识别字幕轨，ASS 样式需要渲染器，暂缓|

【尚待确认】以上为技术分流，未做逐格式文件提供方实测。用 AVAssetImageGenerator 和元数据异步生成缩略图，受限缓存。ResourceProvider 统一 enumerate、stat、openRange、cancel 和授权失效，首版只有本地复制及引用，SMB、WebDAV、NAS、DLNA 仅留接口。参考 [Apple 目录权限](https://developer.apple.com/documentation/uikit/providing-access-to-directories) 和 [AVAsset 可播放性](https://developer.apple.com/documentation/avfoundation/avasset/isplayable)。
