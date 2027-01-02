# 429 测试候选：从行程 PiP 到实际采集，哪些可以验证？

项目是导航，不是视频通话。沿用一个「后台自动画中画」开关；前台没有额外小窗，普通后台导航与实时活动不依赖摄像头。本节只描述源码，不代表实体 iPhone 已经实现跨 App 连续 RGB、LiDAR 或 SLAM。

- **前台视觉导航**仍由 ARKit 独占后置摄像头。RGB 来自实际 ARFrame；有硬件、已启用相应 frame semantics 且同一帧带 sceneDepth 才记为深度。只有真实通过已有融合/坐标检查的位姿才能标为已配准；未把没移动或相机画面正常等同于有世界位姿。
- **离开前台**：系统 PiP 的实际 willStart 和已经运行的视觉导航缺一不可。记录和摄像头授权有效、允许后台记录、ARKit 已暂停，并且 App 还处于前台/离开前台的过渡时，才轮到可选的单一 AVFoundation 会话。没有重新弹相机授权，也不暗中启动另一台相机、麦克风或远程通话。若真实回调到得太晚，则不在后台重新开相机。
- **系统资格**：Apple 文档列出特定台前调度 iPad、真正使用 VoIP 模式的应用或有效受限 entitlement；导航应用不为了摄像头添加虚假 VoIP 或申请视频通话通道。普通侧载 iPhone 很可能拒绝，即使有后置 LiDAR、打开相机权限或不提交审核，PiP 也不改变系统资格。成立与否根据真实会话的支持/启用状态、设备、格式和后续回调，不按机型猜测。
- **获准时实际得到的东西**：采用后置 LiDAR 设备，通过其 activeFormat 的 supportedDepthDataFormats 配对，AVCaptureDataOutputSynchronizer 同步实际视频/深度输出。拒绝掉帧、过期、未来、重复、不匹配、无有效标定/格式等观测。原始缓冲在回调中消费，不导出照片。报告采到的配对数、局部有效深度与距离摘要，不向导航融合、地图对齐、回溯或世界点云注入未经配准的点。该 AVFoundation 会话没有 ARKit 世界位姿。
- **关闭、系统暂停、失权、断流、恢复**：撤销当前会话的代号，拒绝迟到回调；原有行程和授权后台导航继续。串行释放协议确认设备输入已移除，再恢复前台 ARKit。不能中断、不能复现的设备结果不能当成成功；系统不调度时不伪造传感器数据。不会因一次失败反复抓取硬件。
- **查看证据**：设置的权限与系统能力页显示 RGB、深度、配准位姿各自是否新鲜。诊断日志中的时间以单调时钟秒为单位：AR 数据用 ARFrame 时间，AV 用换算到同一 host clock 的原始时间戳，不跨时钟拼接。捕获/释放、系统授予或拒绝、源与有效配对是不同事件。日志不包含原始 RGB/深度图。

## 验收步骤

1. 已注册的 LiDAR 设备中开启摄像头、后台记录和后台自动画中画，在相机或三维页面观察真实行程；检查前台没有第二个窗口。走动，观察 RGB/深度/配准位姿各自变化。
2. 从导航页转到另一个 App，保持至少 25 秒。观察真正的系统 PiP；检查路线、已留存点数、最后观测时间、暂停提示。锁屏、关小窗或从原 App 恢复再测。手势、跟随、航向、正常相机对焦及已绘制点云不能回归。
3. 导出**本次**本地诊断分片。运行 `python3 Tools/verify_rgbd_evidence.py declined <分片...>` 检查系统拒绝且没有伪造原生 RGB-D。对于真正允许的设备，运行 `python3 Tools/verify_rgbd_evidence.py background-pairs <分片...>`；必须至少两个在真实 background 阶段、不同时间的有效配对、确有 PiP 回调且确有相机释放。只看预览、绿点、SDK 标志或一帧不能通过。日志通过也不保证逐帧连续或任何世界定位精度。
4. 在无 LiDAR/拒绝相机/无相机导航/关闭后台或自动 PiP、仅地图、来电中断、快速多次 Home ↔ App 下重复。前台归来必须按原流程恢复 AR 及可信配准；不能用局部深度或旧截图冒充新地图。
5. Linux 的 Swift 6.2.3 确定性测试用于时间戳、排他交接、深度 stride/异常数值和迟到回调；真实 Apple 原生类型编译、模拟器 UI/真机跨 App 仍需另行验收。此版本不承诺永续后台或尚未取得的真机验证。

Apple：[相机会话多任务资格](https://developer.apple.com/documentation/avfoundation/avcapturesession/ismultitaskingcameraaccesssupported) · [配对采集 LiDAR 深度](https://developer.apple.com/documentation/avfoundation/capturing-depth-using-the-lidar-camera) · [ARFrame 同帧深度](https://developer.apple.com/documentation/arkit/arframe/scenedepth) · [视频通话场景专用的 PiP](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-for-video-calls)。
