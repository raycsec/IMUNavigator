# 427 行程记录：已提交的数据、恢复入口与边界

**如何恢复。** 系统或进程意外退出后，重新打开应用并进入「历史」（或下拉刷新）。SQLite 可以直接读取已提交块；如果进程死在未提交事务中并留下热回滚日志，只对该应用规范命名的原档在非活动状态下用不允许创建的读写连接触发 SQLite 自身回滚，然后照常只读预览。不手动删除回滚日志。对本版 JSON，历史页在后台检查同一行程的不可变 JSON 检查点，按块顺序、校验值、UUID 和原始点 ID 检查，然后生成普通 `.json`。没有真实停止标记就保留空结束时间，在详情显示实际原始点数。不自动重启传感器、不接续被杀前的坐标系、不补画缺失路径。

- 开始时排队写入空行程头，第一个接受记录的点立即安排一次提交。其后每 256 个接受记录的点、或约 3 秒安排一次；稀疏点没有后续回调时也设定定时器。这里只记录用户采样策略选中的点，并不是每个传感器输入。
- 离开活动状态、进入后台、开始停止时的地图保存和等待计步补记前，均提前提交已接受的批次。正常停止后再写最终里程和结束时间。批次落盘在串行队列上进行，排队或调用 flush 不等于已经落盘。
- JSON 先在同一 Documents 目录的 `.tripjournal` 下写临时数据，文件同步后以不覆盖的硬链接发布不可变块。CRC-32 用于检测意外字节损坏，不是防篡改认证。正常停止或重开「历史」时逐块封装旧版可读取的 JSON。最终文件也只在完整写出后发布。这个步骤暂时需要**接近另一份 JSON** 的剩余空间；空间不足时保留检查点，释放空间后刷新「历史」重试。SQLite 仍保存 LZFSE 块，用数据库事务提交，在已保留的目标文件中写明确行号。
- 应用通常只用自己的 Documents。进程内按行程 UUID 排除正在写入或收尾的记录，不依赖同一目录的不同路径拼写；另一 UUID 可同时恢复。如果外部复制了同 UUID 的行程，其恢复会保守地等当前持有者释放，再刷新历史。并非任意进程同时写同一档案的跨进程锁。
- 首次磁盘错误会报告给记录界面，停止继续采集。未确认写入的批次暂存在内存，显式 flush / 停止可从原位置重试；关闭有一次额外的有界重试。不会在已有最终文件后悄悄追加或用新文件覆盖它，不会因重复关闭再计一遍已经提交的点。
- 不完整的旧版 `.json.partial` 没有可信末尾里程或结束时间：可在「历史」中导出原文件，不编造数值；已完整封尾、身份匹配且不超过预览上限的旧部分文件可原地读取。旧 JSON、旧 SQLite 和 32 MiB 大单档仅导出策略不因本改动迁移、改写或删除。
- 本流程不申请权限、不改变系统文件保护/备份设置，不增加原始点云、相机像素、蓝牙、定位、加速度字段。普通文件和恢复目录属于同一应用沙盒；导出前仍应检查自己选择记录的敏感数据。若检查点损坏、缺少中间块、目标已被无关文件占用，不把它冒充完整记录；保留原文件并提示。可先备份应用 Documents（含同名 `.tripjournal`），不要覆盖已有行程。

**不能保证的部分。** 进程在下一批真正提交前被杀、系统挂起不给运行时间、保护数据暂不可访问、I/O 错误/空间耗尽、外部修改或删除，以及硬件断电/文件系统损坏，都可能使部分或全部数据不可恢复。文件同步不等于独立的断电备份。系统未交付的传感器数据也不存在于档案中；运动输入队列在过载时可能丢样本。没有从零样本重建路线、没有原始相机/IMU 全量永久保存、没有物理设备锁屏或意外断电的实测保证。

## 可复现核验

项目根目录运行 `bash Tools/archive_recovery_check.sh`（可指定 `SWIFTC=/absolute/path/to/swiftc`）。Linux Swift 6.1.3 执行生产 SessionWriter 的 JSON 队列、真实模型、文件系统、同步、CRC、硬链接和历史恢复代码。脚本只补 Linux 缺少的数学函数与 Documents 路径；不模拟 Apple 压缩库。Linux 有系统 SQLite 运行库时，另用真实数据库制造热回滚日志并确认只读打开失败，再调用生产恢复入口核对原已提交行、未提交变更和日志清理；没有开发头文件时仅声明调用所需的系统 C ABI。用独立子进程写入已提交点和未提交点后直接退出，不调用关闭或析构；另一进程测试可见的精确边界、元数据、截断、重排/缺块、字节损坏、并发/重复恢复、已有文件、失败重试、关闭幂等和稀疏提交。

macOS 的同一脚本另跑真实 SQLite/LZFSE 往返、5000 原始采样点、真实锁竞争、失败恢复与已有文件保全。`testHistoryReadsCommittedTripAfterProcessTermination` 是 iOS 模拟器 UI 验收：合成运动经现有引擎进入写入器，等到批次确实提交后终止应用；新进程打开真正的历史列表、找到同 UUID 的文件并核对未结束状态、原始点数和距离。脚本源码或 Linux 通过不代表原生构建、模拟器或真机通过。

**Device acceptance (still required).** Use a disposable, locally backed-up trip. Exercise both formats; change foreground/background and lock/unlock with both recording settings. Separately terminate the app after a checkpoint, open History again and inspect/export samples, discontinuities, consent-gated fields and end marker. Review real errors after temporary protection/disk pressure clears. Never perform destructive power-loss experiments on the only copy of personal records.
