# 4.2.5 (425) · 原生行程画中画 / Native trip picture in picture

## 如何打开
在「设置 → 显示与实时活动」或「导航 → 更多」点「行程视频画中画」。播放器显示当前已经记录的个人路线和同一场景的可用点云。点「进入系统画中画」发起 **AVKit 系统窗口**请求，在切换 App 后显示，不是应用内浮层。「行程小窗」仍指应用内概览；历史详情中的「历史回放」仍指单独生成的有限视频。三者不会被标成同一种能力。

**English.** From Settings → Display & Live Activities, or the navigation menu, choose **Trip Video PiP**. Preview the actual route, then tap **Start system PiP**. AVKit, not an in-app overlay, manages this window. The existing inline overview and finite historical movie are separate.

## 数据的含义
- 系统播放器只订阅已有行程产生的显示数据。不会要求启动相机、运动、位置或音频采集，不附加 VoIP 或多任务摄像头权限。
- 只在几何数据或可见状态变化时生成显示帧；根据真实 PiP 尺寸选择 320、480 或 640 像素宽的 16:9 视频和相应点数预算。显示时间来自观测，不用重复的帧制造新观测。
- 行程仍依法取得新路线样本时，画中画才能显示更新。ARKit 在后台或相机不可用时可能中断；最后点云可显示为**已暂停**，没有新点时不会伪造。锁屏和用户强制退出不是跨 App 画中画。
- 点击系统关闭或返回，或开始历史播放，会释放该播放器的媒体资源。普通记录和 Live Activity 独立运作。设备不支持、系统拒绝、无数据时提供清晰状态；无机会不会将请求显示成已开始。
- 小窗底部采用导航界面同一时刻的实际来源与模型采纳回执；模型仅推理但未被已验证融合逻辑采纳时，显示旁路，不夸大为有效修正。未改变模型、标定、融合策略或阈值。
- 系统画中画本身不能保证授予 LiDAR 访问。该界面没有实现通话，不会将导航标为 VoIP 或视频通话，也不以循环媒体、静音音轨获取后台时间。

**English.** This is a user-started visual media surface, not a background sensor mechanism. It renders route changes and previously observed points, with the observation time and capture state. The recording and Live Activity are independent. On interruption, the last cloud is not reported as new. No microphone, synthetic audio, CallKit/VoIP, camera entitlement or keepalive was added.

## 验证与边界
- 标准 Core Video / Core Media 像素回归核对真实路线、点云、画面变化、暂停说明、缩放预算和空输入拒绝。
- 原生界面从显示设置打开播放器，验证非空预览及送入 AVSampleBufferDisplayLayer 的真实帧，检查系统支持/启动回调，独立记录实际结果。不把模拟器未允许 PiP 当成真机成功。
- 安装包有普通 ZIP 和 STORE 两个未签版本；STORE 打包器规范化中央目录 mtime-only 时间戳，避免生成声明多于已有字段的本地记录。原包内的可执行、模型、资源内容及 Unix 权限不变。
- 真实 iPhone 仍需验证其他 App 上方窗口、外部点击关闭/恢复、不同系统下实际回调、点云中断、温升及电池使用。

[Apple: Picture in Picture sample buffer content](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller/contentsource-swift.class/init%28samplebufferdisplaylayer%3Aplaybackdelegate%3A%29) · [Apple: ARSession interruptions](https://developer.apple.com/documentation/arkit/arsessionobserver/sessionwasinterrupted%28_%3A%29)

## 统一三维场景 / One spatial view

全量窗口仍按设置秒数工作；已经自然过期的显示点以**当前行程内存**中的有界稀疏摘要展示。新旧点共享同一场景坐标并抑制重复，换场/重置后清空；没有保存的旧原始点不会被补造，也不把 ARWorldMap 文件大小当作 LiDAR 点云容量。设置在一行说明实际范围和当前组成。近处与远处按窗口像素预算选择，视口之外不绘制。行程记录/历史文件不会因为渲染简化而被删除。

三维自由观察：一指平移、双指旋转、捏合缩放。拖动退出跟随；定位图标恢复跟随已有路径末点，取景图标恢复全景。它们不改变实际位置或路线。

The full window and the on-trip compact display history share one view. The renderer culls outside the viewport and selects visible levels of detail against the pixel budget. This is transient visualization, not a new archive or a positioning algorithm.

## 自动回溯显示 / Recorded checkpoint readout

已有终点或单个途中场景可直接进入自动回溯；多处候选仍需选择实际对应的保存场景，不推测当前位置。当原匹配逻辑提供可信、同一行程的结果时，若地图带原始 sample ID，按存档 ID 显示该途中定位点的真实 1 起算编号。旧地图没有编号就不显示编号。低置信或过期显示“未找到”，不因为能找到文件而吸附到路径。距离/方向来自既有已经接受的结果，不宣称新增了无卫星条件下的位置识别能力。可停止当前回溯并在历史里手动选点。


### 实际验收记录（2027-01-01，UTC+8）

- [前一候选 43dfc42](https://github.com/raycsec/IMUNavigator/actions/runs/52998078035)：Apple iPhoneOS Release、真实 CoreMedia 帧像素测试、统一 3D 场景呈现、途中样本编号/归档、模型与系统模拟器门通过。iPhone 17 Pro / iOS 26.2 (x86_64) 的 12 项界面测试中 11 通过；唯一失败为旧的滑块压力交互。新 PiP 界面实际渲染了路线并诚实报告该模拟器不支持系统 PiP，不能证明物理 iPhone 跨 App 启动。
- 同一 Intel 宿主：24 对 × 13 窗口的实际模型输出最大差 0。这不是 A19/ANE 或实机精度证据。合成 131,072 点场景，近景显示 5,476 点、远景 144 点、离屏 0，近只访问 16,384 个；80 个视口 CPU 准备 70.46 ms，选中位置 87,616 B（源数据 2,097,152 B），非 GPU 帧时间。
- [发行源码 ff1216f](https://github.com/raycsec/IMUNavigator/commit/ff1216f558ef024d90f18c965161d6ce26b07acf)：用真正的 UIKit 滑块保护触摸期间的草稿并在结束时提交；关闭视频面板时不订阅高频界面更新。相同 12 项门均保留。[正式 CI 两次执行](https://github.com/raycsec/IMUNavigator/actions/runs/53007097240) 均收到 GitHub 的托管 runner 失联注释，未完成本次最终交互及封包验证。这两次 GitHub Actions 没有产物；以下是同一产品提交随后通过的独立验收。

### 425 Beta 1：发行与校验

[GitHub 预发布 v4.2.5-b425-beta.1](https://github.com/raycsec/IMUNavigator/releases/tag/v4.2.5-b425-beta.1) 收录了[同一产品提交](https://github.com/raycsec/IMUNavigator/tree/ff1216f558ef024d90f18c965161d6ce26b07acf)的两个未签名 arm64 IPA。[CircleCI #3](https://app.circleci.com/pipelines/circleci/LxowmHyvxiZso9zzH6uLiE/c459ed6f-f12f-4178-b8f8-2c7d6f20b04c/3/details?workflowId=e57a2a7c-3aab-4451-b8e2-d827a9abc0cc&job=eca410d7-b257-452c-a72d-1fac55be9f49) 使用 Xcode 26.4.1（17E202）和 iPhoneOS SDK 26.4，完成全部 9 项检查，含设备构建、模拟器测试与封包。iPhone 17 Pro 模拟器实际运行 iOS 26.4.1（23E254a）；12 个指定 XCTest 全部通过，0 失败、0 跳过，产出 23 张截图。24 对 Core ML 对照共 312 个窗口，测得输出的最大绝对差为 0；这是 Mac 虚拟机上的一致性检查，不是实机 ANE 性能或定位精度测试。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| [IMUNavigator_Unsigned.ipa](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/IMUNavigator_Unsigned.ipa) | 25,502,284 | `f79be93125843d2f8ab8899a8e4a2c8e05585a634ff4c8cfee375dbc3b70d6c1` |
| [IMUNavigator_Feather_STORE.ipa](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/IMUNavigator_Feather_STORE.ipa) | 37,262,377 | `fa5ed2880b9e0a2e11cb1cf1b6a061ef18276b30eeac878669123e0a2384f719` |

可在下载目录用 `shasum -a 256 -c SHA256SUMS.txt` 核对[发行校验清单](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/SHA256SUMS.txt)。两种打包方式逐项核对了全部 47 个条目的内容、顺序与权限，主 App 与 Live Activity 扩展均未签名。真机安装、跨 App 小窗、后台调度、传感器采集与功耗仍需实机验证。
