# IMUNavigator 4.2.4 (424) 个人 iPhone 行程功能与验收

基线是 [4.2.3 (423) 已交付的实际提交](https://github.com/raycsec/IMUNavigator/commit/a5ca706f5daa359063fa73762ea23f4b4097ebca)。保留主应用和实时活动扩展包名，不改 423、主分支或发布标签。本轮界面服务于本人 iPhone 步行、乘车记录及个人历史回放。

| 用户操作 | 设计及验收条件 |
|---|---|
| 打开、关闭迷你路线/点云窗 | 应用内真正的原生可见小窗，数据不足/摄像采样中断要标明；关闭不擅自结束行程、不虚构后台授权。 |
| 系统画中画与灵动岛 | 系统 PiP 是用户主动播放的有限个人路线回放媒体，而非跨App实时相机或检测界面。App内实时预览、历史回放、系统实时活动三者语义独立。不用假视频、静音音轨或死循环保活。设备/系统不提供时可回到应用内查看。 |
| 后台模型 | 仅系统已经允许执行、用户已请求的记录与有用数据范围内运行。CPU、允许ANE、真实签名授权、实际推理、被采用、被拒绝、暂停是不同概念。iOS 27 新的后台推理授权不由普通设置按钮生成。 |
| 历史任意已记录点 | 用户选定目的地点不是定位成功的证据；没有有效当前位置或相应已有可信匹配就显示未定位，不画假方向。只有受支持的已保存场景才具备重新匹配的前提。 |
| 记录与清理 | 有界保存既有手机路线/必要所在点与 Apple 场景资料，减少重复，显示未覆盖处、允许分项删除；不无限录制或保存原始相机/深度帧。 |
| 真实权限管理 | 原生、按当前应用实际用途分类。区分未询问/已允许/受限/拒绝/不支持/无法查询；只在用户明确点击可请求项时用 Apple Prompt，拒绝后引导系统设置并在回前台更新。媒体功能、灵动岛、后台运行、签名能力不伪装为隐私授权。 |
| 表示与测试 | 避免旧读数在生命周期切换后被刷新成实时值，显示负零和无效数字时不误导。只改善个人手机的状态呈现、数据保存与运行可靠性，不把普通惯导积分/滤波的误差问题伪装为已由 UI 修复。 |
| 构建/边界 | 保留 423 的七项 UI 回归，新增用户实际入口、正面与负面状态；先同提交在免费 Apple CI 编译与验证，再生成同内容的普通/STORE 未签 IPA。物理 A19、真机后台授予、PiP实际可用性与实景LiDAR/重定位需分列。 |

## Apple 公开能力说明

- [后台推理授权](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.inference)：iOS 27+；不仅在 continued task 里，任何后台 Neural Engine 访问都要对应 entitlement。它不赋予无限运行时间，配置允许使用的设备也不等于实际硬件执行证据。
- [ARKit 中断](https://developer.apple.com/documentation/arkit/arsessionobserver/sessionwasinterrupted%28_%3A%29)：后台、摄像头不可用等情况下可能停止帧与跟踪；不以后台播放代替 ARKit 权限或声称有新帧。
- [AVKit 标准播放器的 Picture in Picture](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-in-a-standard-player)：系统按设备/设置处理真实媒体的浮窗播放；不是托管任意 SwiftUI 控件的通用接口。
- [ActivityKit 实时活动](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)：系统控制显示场景、呈现方式和生命周期。即时信息与视频播放分别处理。
