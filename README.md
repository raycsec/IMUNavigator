# IMUNavigator · Raysec 4

iOS 26 导航实验项目。SwiftUI Liquid Glass、ARKit、Core Motion、Core Location、Metal、Core ML、ActivityKit。主应用标识为 `com.raysec.IMUNavigator`，扩展为 `com.raysec.IMUNavigator.INSLiveActivity`。

[架构、坐标约定与测试计划](docs/Architecture.md) · [MIT 许可](LICENSE)

## 使用

- **融合**　选择融合模式，点击开始。相机画面按相机内参投影视野内的轨迹，橙色标记指向可见的回溯目标。小窗显示全局三维轨迹。支持场景深度的机型会用高置信 LiDAR 深度做遮挡检测，并以高置信覆盖率调整视觉噪声。转动过快时暂停视觉更新。选择 3D 可旋转和缩放，2D 可看平面轨迹。左上角显示实际 IMU 到达频率，波形按钮打开诊断。
- **建点**　在纹理丰富、光线稳定的固定场景缓慢转身。进度满足后在右上菜单保存定位点。本机仅保留一个点，新点替换旧点。地图含环境空间特征，可从菜单清除。
- **接续**　回到同一地点开始融合记录，选择重扫并接续。成功后恢复保存时的坐标、累计距离与回溯预览，后续数据写入新记录。同一记录回前台优先尝试已保存的本次地图。识别超时保留惯导坐标，不宣称闭环。
- **回溯**　选择沿轨迹回溯，根据箭头和距离返回上一个轨迹节点。路径来自抽样点，不能判断障碍物或通行安全。
- **地铁与汽车**　自动判断失效时，在启动车辆前打开乘车模式。模式会抑制零速误判与车厢相对运动，停车后手动关闭。无卫星信号、无初始速度且匀速时，IMU 不能恢复真实车速。
- **调试**　设置 → 硬件加速 → Metal Performance HUD 控制系统性能叠层。相机和全屏三维视图按主图层切换。渲染统计另行开启。参见 [Apple HUD 配置](https://developer.apple.com/documentation/xcode/customizing-metal-performance-hud)。使用 Xcode 的 Raysec Metal HUD 共享方案启动可打开系统 Metal Performance HUD。

## 算法与限制

请求 200 Hz，以硬件回调的单调时钟积分。实际频率依设备和系统负载变化。界面约 10 Hz 刷新，预览目标 30 FPS。记录间隔设为零可记录每个运动采样点，静止段使用心跳。后台切换时提交当前数据块。锁屏与灵动岛显示里程、方向和状态，过期后隐藏旧速度和方向。超过 200 ms 的采样缺口会在下一条记录标明。后台依赖系统位置权限与调度，无法承诺锁屏或被挂起时持续采样。无相机时使用惯导、可用的定位速度及计步约束。

使用速度与偏置协方差、残差降权和连续静止检测。静止在线学习为可选功能，训练限制在本次记录。[TartanIMU](https://huggingface.co/Tartan-IMU/TartanIMU) 流式模型共享一维残差网络与双层 LSTM，分别输出人体和车辆速度。每秒推理一次，使用最近一秒的机体系窗口。车载分支仅在低速且有近期外部速度验证时参与。RoNIN ResNet1D 采用世界系角速度与含重力比力特征。先用可靠视觉速度拟合平面修正，再用后续样本验证，合格后仅在行走且缺少其他速度约束时短时辅助。设置 → 硬件加速可选 NPU + CPU、自动或 CPU。后台使用 CPU。两个模型在相近时刻都有合格预测时，比较近期对同一视觉参考的平面速度误差。至少八对观测后明显较差的一方退出融合，若两者均超限则都不用。调试面板按 TartanIMU / RoNIN 顺序显示各自验证窗口的 RMSE。调试页显示调度策略和端到端推理耗时，策略不代表实际芯片占用。内部不确定度仅供调试。模型来源与适配限制见架构文档和[权重许可](docs/TartanIMU.md)。

## 存储

SQLite 按序保存 LZFSE 压缩的会话块，最多每 256 点或约 3 秒提交。中断后可读取已提交块。历史页抽样预览，分享原文件可保留全部已提交点。兼容旧版单块 SQLite 和 JSON。JSON 流式写入并在正常停止时封尾，异常退出可能留下未完成文件。分享前核对定位和蓝牙数据。更换包名会创建独立沙盒，请先从旧版导出记录。

## 构建

用 Xcode 26 打开 IMUNavigator.xcodeproj，真机运行需配置自己的签名团队。GitHub Actions 的 Navigation verification 在推送后执行数值回放、SQLite/JSON 往返、设备编译和模拟器启动检查。手动运行时勾选 package 才会在验证后输出 raysec-unsigned。无签名 IPA 需要重新签名后才能在常规 iPhone 上安装。

本地 macOS 数值回放

```sh
swiftc -O IMUNavigator/Engine/Navigation.swift Tests/Replay.swift -o /tmp/replay
/tmp/replay
```

## 支持

保留原项目的[开发者赞赏入口](IMUNavigator/Assets.xcassets/SponsorCode.imageset/sponsor.jpg)。
