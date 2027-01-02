# 427 民用手机导航验收

本分支以 426 提交 `c1faed6698771b85ceac601ba8d4fdf4f92c6b13` 为基线，未修改其预发布标签。下面是本次修复必须区分的情形，不是已完成真机验收的承诺。

| 入口 | 正例 | 必须拒绝的反例 |
| --- | --- | --- |
| 地图 | 系统原始记录和融合路线同时呈现、独立图例/当前状态、同一地图坐标约定 | 一条轨迹冒充两条、把停留/漏采段连成穿越线、将旧样本当当前位置、重复转换中国底图 |
| 车载地速 | 乘车途中启动后可用的高可信 GNSS 地速；停车时地面观测支持零速，矫正积累漂移；前台静止步行场景的可靠视觉/深度支持可辅助 | 7 m/s 匀速车厢即使相机和手机均相对静止也不能据此判地速 0；无可观测地速不能盲目保持/伪造；过期/重复/异常观测不能刷新有效期 |
| 读数 | 状态、来源、时间统一；新行程从自己的零状态开始，活动/界面/归档不矛盾 | 不把未知速度写成 0，不把“停车后的真实速度”与“整条路径的位置不确定度”混为一谈；不抹掉已有历史 |
| 行程持久化 | 已接受样本在约定检查点落盘，后台/重新打开可恢复；对失败、损坏和未完成有明确状态 | 不扩展私有点云留存，不隐藏写入错误，不声称 iOS 未交付/被强退前仍在内存中的数据都能恢复 |
| 车载相机/取景 | 各朝向保持画面、可视叠加与实际采样区一致；地图跟随与相机光学分开验证 | 不声称 ARKit 提供系统未支持的任意点锁焦；车厢内相对静止物不决定车辆地速 |

真实行驶应由乘客操作。便携合成重放、原生模拟器界面、iPhoneOS 编译和实体 iPhone实测分别记录。不得用其中一项代替其他项。

### Apple API 的数据含义

Core Location 的 [speedAccuracy](https://developer.apple.com/documentation/corelocation/cllocation/speedaccuracy) 是速度误差（m/s），负值代表该速度无效，不等于坐标的水平误差。ARKit [世界跟踪](https://developer.apple.com/documentation/arkit/arworldtrackingconfiguration) 是相对周围实物的位置；[场景深度](https://developer.apple.com/documentation/arkit/arframe/scenedepth) 提供的是相机到物体的距离与其可信度，并非车辆相对地面速度。因此，车厢内部静止图像/可靠近距深度本身不能证明车辆已停。

Apple 的 [ARConfiguration.configurableCaptureDeviceForPrimaryCamera](https://developer.apple.com/documentation/arkit/arconfiguration/configurablecapturedeviceforprimarycamera) 在支持机型上暴露当前 AR 采集设备，但可能为 nil；[focusPointOfInterest](https://developer.apple.com/documentation/avfoundation/avcapturedevice/focuspointofinterest) 还有具体的能力与模式要求。获得设备、发出兴趣点请求、光学镜头实际合焦三者不是同一件事。

### 本候选已执行的离线对照（不是实车实测）

- 同一生产速度估计逻辑、同一输入：无地速锚时注入 0.122 m/s² 微偏 58 秒；426 报 7.071 m/s，新版不会把这一积累量写成实际车速，首个可信停车观测即可校准。20 分钟 / 50 Hz 回放中，7 m/s 匀速 55,000 个有效样本均未误报停车；在已经有锚而后失锁的另一情形，两版都在卫星回归的第 3 条可信停车输入（约 2 秒）后确认停止。内部惯推在真正失去参照时仍可能漂移，不承诺在盲区得出真实地速。
- 只有最初一次指东的速度矢量、随后连续 69 个仅有大小的 7 m/s 样本：实际累计可观测无向路程，但不刷新正东方向；在没有独立方位依据时，车载方位不显示、地图不追随假定方向。仅手动步行设置、安静 IMU 和固定车厢画面不会对外报告地面停车。
- 生产 JSON Writer 在距离完全不变的 33 个真实输入时刻记录并重开，7 个必要的状态跃迁是：未知、7、未知、0、1.2、0、未知，没有把上一次 7 或 0 留作最后状态。历史预览保留有界的原始变更点，不把抽稀展示误称为全量原始档。
- 分进程模拟异常终止：准确恢复最后检查点的 6 个已提交点，不恢复第 7 个纯内存点。还验证截断、缺块、内容不匹配、同名与并发、重试、稀疏计时落盘及 SQLite 热日志恢复。Linux 运行了真实 Foundation 文件 I/O / SQLite 回滚，不能替代 Apple 的 LZFSE 或 iCloud/数据保护实测。
- 另外验证双路坐标与时钟纪元、两种横屏和两种竖向的几何变换、非法/过期兴趣点、自动对焦请求/撤销、采样时效和实时活动的同值续期。未通过 Linux 声称 MapKit / ARKit / Metal / ActivityKit 已在真机运行。20 项原生 UI 入口编入本版 CI；最终结果以同 SHA 的 Apple 工作流为准。
