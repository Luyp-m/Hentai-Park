# Download module acceptance

2026-12-15 · dev · 23 PASS / 0 FAIL / 1 BLOCKED / 0 N/A。U04 待真机后台过期验证，暂不签收。详见[工程报告](download-review.md)和[总控任务](TASKS.md)。

## Agreed behavior

- Automatic retry only for network failures and timeouts, bounded by existing retry policy and user preference.
- Preserve valid partial files; discard invalid resume state safely.
- Manual line selection; no automatic switching.
- Manage completed files in app; manual export only.
- Resume queued tasks after relaunch, never explicitly paused tasks.
- Local destination and format checks required; playback probe optional. Remote availability and unknown total size are not guaranteed.

## Local validation (Codex)

Use the dev branch. Inspect existing build scripts and regenerate UniFFI bindings for download_eligible before building Swift. Run Rust workspace tests and the Apple project's supported test/build commands. Do not assume generated bindings are already current.

Use authorized synthetic media fixtures and temporary directories. Record PASS/FAIL/BLOCKED with evidence.

| ID | Scenario | Expected |
|---|---|---|
| Q01 | Pause queued task before dispatch | No transfer starts |
| Q02 | Pause active task, then resume | No spurious failure; valid partial retained |
| Q03 | Delete during transfer or retry delay | No resurrection |
| Q04 | Network loss and reconnection | Queued task resumes; bounded retry |
| Q05 | Relaunch with queued and paused tasks | Only queued tasks resume |
| Q06 | Concurrent manual actions in two windows | Latest persisted state wins |
| Q07 | Cancellation returned without task cancellation | No infinite scheduler loop |
| Q08 | Permanent failure | No automatic retry |
| Q09 | Disable retry during backoff | No automatic resume |
| P01 | Invalid/unwritable/full destination | No enqueue; retry available |
| P02 | Unsupported format or web-only route | No offline submission |
| P03 | Supported format, playback probe not run | Submission permitted |
| P04 | Unknown remote size | No capacity guarantee displayed |
| F01 | Valid direct file, known and unknown length | Complete file only |
| F02 | Invalid content range, short or oversized body | No completed record |
| F03 | HTML/JSON/XML response | No completed record |
| F04 | Crash between journal invalidation and new journal | No stale validator reuse |
| F05 | Changed validator or length | Never append mismatched representation |
| F06 | HLS interrupted transfer and separate audio | Consistent local files and playlist |
| F07 | Invalid partial data | Safe cleanup without deleting valid partials |
| U01 | Failure, manual retry, successful completion | No stale error on active/completed item |
| U02 | Existing records and manual export | No regression |
| U03 | Incognito changes during transfer | No new persistent failure reason when disabled |
| U04 | Background expiration and foreground return | No stuck ownership or unintended restart |

## Verification results

PASS 限于本行所列证据，真实设备的补充步骤见工程报告。

| ID | 状态 | 证据与边界 |
|---|---|---|
| Q01 | PASS | SQLite 暂停后计划及写入被拒；Swift 调度夹具未派发暂停项。 |
| Q02 | PASS | 取消传输返回 Cancelled，保留 5000 字节，下一次 Range 续写 200 字节，逐字节比对成功。数据库暂停后拒绝迟到的失败和完成回调。 |
| Q03 | PASS | 两个 SQLite 连接模拟读取后删除、退避后重试、删除后提交完成。均未复活记录。 |
| Q04 | PASS | 本机 TLS 服务主动短发触发 Network；重连后 206 续传。Rust 在持续超时时恰好尝试 3 次。网络接口切换另列真机复核。 |
| Q05 | PASS | 关闭并重开 SQLite 连接，仅排队项有计划；Swift 调度夹具同时放入排队及暂停任务，仅调用前者。非手机进程强杀测试。 |
| Q06 | PASS | 两个连接交错提交，自动重试事务只更新仍失败的目标，不改已暂停及已删任务。未做多窗口长时压力测试。 |
| Q07 | PASS | Swift 夹具分别返回 CancellationError 和 SourceFailure.Cancelled，父任务仍活跃，每轮调用恰好一次且不发布失败。 |
| Q08 | PASS | Unsupported 在 Rust 仅尝试一次；Swift 不加入额外重试。登录、TLS、策略和取消映射有断言。 |
| Q09 | PASS | 抽取实际三秒退避逻辑，200 毫秒后关闭偏好，恢复写入次数为零。 |
| P01 | PASS | XCTest 覆盖现有目录、待创建目录、普通文件及子目录、只读目录和容量边界。独立 24 MiB HFS+ 映像写至 ENOSPC，实际容量 0，预检返回 Storage。重试按钮待真机操作。 |
| P02 | PASS | FFI 测试拒绝空原生线路、直播、越界索引及 html，空线路模拟仅网页播放。未执行第三方网页。 |
| P03 | PASS | FFI 用演示 mp4 线路直接提交，未创建播放会话，查询状态为 0。两端生成接口一致。 |
| P04 | PASS | 容量未知及仅余 1 字节通过基础检查，零和负数拒绝。八语言检查通过，提示保留实际所需空间未知语义。 |
| F01 | PASS | 本地 HTTPS 服务分别返回已知长度、关闭连接定界和完整 206。比对输出字节，另测 16044 字节合成 WAV。 |
| F02 | PASS | 非法区间、声明长度大于区间和被截断响应均未返回可提交文件。短响应映射 Network；FFI 仅在 save 成功后执行完成事务。 |
| F03 | PASS | 测试 MIME 与正文，HTML、JSON 数组、XML 及游戏 JSON 被拒，二进制游戏响应通过。 |
| F04 | PASS | 旧日志删除失败阻止重启。子进程在删除日志、写入新片段后退出 77，恢复时未发送 Range。验证逻辑崩溃窗口，不涵盖物理掉电。 |
| F05 | PASS | 改变 ETag 或总长的 206 均被拒，未拼接。收到伪装成 200 的 HTML 时旧有效片段及日志仍在。 |
| F06 | PASS | 双轨 HLS 首片后取消，再次下载仅请求首个视频片一次。校验主清单、两个子清单、结束标识及各两片本地文件。使用合成 TS 包，未验音画同步。 |
| F07 | PASS | 损坏前缀清理后可重新请求；有效断点没有被错误替换。没有扫描删除应用其他目录。 |
| U01 | PASS | Swift 隔离偏好夹具验证失败写入、恢复清理及历史读取。验证范围为数据状态，未逐屏做视觉断言。 |
| U02 | PASS | 临时库构造旧格式已完成单集，无新增字段；取消导出、正常导出、拒绝覆盖同名目标后原件字节一致。另跑下载统计及筛选回归。 |
| U03 | PASS | 隔离偏好域切换无痕，旧记录隐藏，新失败仅保留在内存，持久字典不变；切回恢复旧记录。非个人账号实测。 |
| U04 | BLOCKED | 调度器夹具通过过期、回前台、禁用、重复持有、释放后再启动；Rust 文件锁测试通过。真机尚未观察系统分配后台时间及过期回调，无法确认最终交接。 |
