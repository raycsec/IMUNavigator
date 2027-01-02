<img src="IMUNavigator/Assets.xcassets/RaysecBrand.imageset/Brand.png" alt="Raysec" width="80">

# IMUNavigator · Raysec 4.3.7 候选

iOS 26 导航实验项目。SwiftUI Liquid Glass、ARKit、Core Motion、Core Location、Metal、Core ML、ActivityKit。主应用标识为 `com.raysec.IMUNavigator`，扩展为 `com.raysec.IMUNavigator.INSLiveActivity`。

[4.2.4 手机系统能力与验收](docs/ConsumerPhone-424.zh-CN.md) · [4.2.3 手机端验收矩阵](docs/ConsumerPhone-Acceptance.zh-CN.md) · [架构、坐标约定与测试计划](docs/Architecture.md) · [MIT 许可](LICENSE)

桌面图标与关于页沿用 Raysec 自制标志。功能、状态、地图标记和实时活动使用原生 SF Symbols。模型、性能和诊断分别使用柱状图、闪电和文档符号。

## 4.3.7（437）· 场景记忆滑块

SLAM 环扫和三维点云的保留时长分别在抬指时提交；滚动取消时不保存中间值。沿用 436 的速度显示，不改轨迹、模型或画中画。[436 的失败、437 的修复与验证边界](docs/Memory-slider-437.md)。本地候选不代表已通过模拟器的 28 项验收。

## 4.3.6（436）· 速度状态与原因分开显示

首页速度栏重新显示「待测速」或「等待更新」。权限、读数过期和传感器说明显示在同一卡片内，不再覆盖状态；有可信读数时仍显示数值及参照。仅修正呈现，不更改系统授权、测量、地速归档或历史轨迹。[435 的失败、436 的回归检查与验收边界](docs/Phone-speed-436.md)。

## 4.3.5（435）· 当前深度、行程小窗与历史轨迹

- **LiDAR 预览**：前台获得真实、足够新的深度后即可绘制。不再等待导航覆盖率或稳定的世界追踪；未配准时只显示当前帧，不叠加或写入历史点云。[真机检查步骤](docs/Live-depth-435.md)
- **速度参考**：可信地速优先；没有地速时可显示相机相对当前场景的速度。车内手机相对车厢静止，不等于车速为零。无相机时仅在机身已标定、姿态连续且有足够有效变化时显示约 1 秒水平速度矢量变化量 |Δv|，不把它当作当前地速。读数有各自的有效期，不写成原始轨迹的地速。
- **历史坐标**：识别已保存的地图和唯一锚点后，历史轨迹及已保存的点云使用同一次平移/航向修正，不重复校正，也不改写原始记录。仅有视觉时给出局部坐标；有可信地理朝向时才标注北向。[历史坐标与限制](docs/B435-HISTORY-SCENE.zh-CN.md)
- **行程画中画**：行程板从 320×180 起步改为 1280×720 初始、最多 1920×1080；场景与文字按目标像素重画，不再放大低清缩略图。设置中的本机相机预览默认关闭；取得真实后台摄像资格、系统 PiP 和新鲜帧时才显示，失效清屏并回到行程。不增假 VoIP 或私有 API，系统播放控件由 iOS 决定。[画中画说明、限制与真机检查](docs/Trip-PiP-435.md)

[435 四项真机复验清单](docs/Phone-QA-435.zh-CN.md)

**English:** Build 435 distinguishes camera-local depth from map-aligned history, and relative motion from a trusted ground-speed reference. Deployment is gated on the same iOS suite (including all 28 UI cases). Simulator or synthetic checks do not prove live camera throughput, cross-app PiP operation or real-world localization accuracy.

## 4.3.4（434）· 修复 Apple 验收的两个编译阻断

[433 的 Apple 构建记录](https://github.com/raycsec/IMUNavigator/actions/runs/53294873106)：设备版和模拟器版编译、表示层与实时活动、路线与归档、模型与诊断、配对 Core ML 均通过。独立回放缺少 CoreGraphics 导入；界面测试附件用了新版 SDK 已移除的坐标格式化函数，**28 个界面用例实际运行了 0 个**。433 没有生成 IPA。

434 为独立回放显式导入 CoreGraphics，历史记录侧滑附件用 Swift 字符串记录实际起止坐标。手势、断言、28 个用例、逐文件核验、发布条件均不变；这些是测试编译修正，不是真机行为已通过的证明。

**English:** Build 433 did not reach any of its 28 native UI cases. Build 434 keeps the same interaction and release gates. An unsigned prerelease requires all gates to pass on this commit.

## 4.3.3（433）· 历史记录和画中画开关

[432 的 Apple 模拟器验收](https://github.com/raycsec/IMUNavigator/actions/runs/53285452873) 为 **25/28 通过，3 失败，0 跳过**。静止校准入口、大字号切到 3D、航向与统计不重叠均已通过。三项失败分别发生在重新打开已提交的记录、第一次侧滑显示行操作，以及重启后重新打开自动画中画设置；不是已经证实的记录丢失或物理设备画中画失败。

433 的历史记录主行用原生按钮打开选中的文件。导出、行内确认和辅助操作仍按各条记录隔离。原有 28 个测试和归档原件核对继续保留；本分支未通过自己的原生验收前不发布。

**English:** The interrupted-trip test must reopen the actual UUID from disk after termination. Recovery, row isolation and the PiP preference are separate checks; none establishes physical background capture. [Acceptance notes](docs/Native-acceptance-433.md).

## 4.3.2（432）· 校准入口、轨迹选择和画中画设置

无相机出发页保留「直接开始」和「先做静止校准」两条不同路径。静止校准改为整行原生按钮，行进中校准和自动画中画都由原生开关接收点击，设置仍写同一份偏好。导航中的每个视图模式都有独立的至少 44 × 44 点按钮和选中反馈；字号变大、同排容不下时，开始/停止按钮换行。

[431 的原生实测](https://github.com/raycsec/IMUNavigator/actions/runs/53269481155) 为 **25/28、3 失败、0 跳过**。历史删除的三个用例、Home 后回到行程、前后台点云恢复和实际三维相机手势通过；剩余失败是校准入口点击、大字号切换到三维、设置开关切换。前两项失败时界面尚未进入期望页面，不能据此声称内部算法或三维标题错误。432 保留同样的 28 个用例和严格发布门；当前是待验候选，不是新安装包。

**English:** The stationary calibration and track modes now have full native tap targets. Background PiP and moving-calibration preferences are bound to actual system switches. [Evidence and scope](docs/Native-acceptance-432.md). Simulator UI tests do not establish sustained camera, LiDAR, or PiP on a physical iPhone.

## 4.3.1（431）· 轨迹库、画中画与原生验证

「历史」仍然在行内确认删除，不会因为第一次完整左滑就删除文件。不方便滑动时可点行末的「…」显示操作。即便两条轨迹同名，搜索、滚动、换行或取消后重新确认也不会把旧按钮授权带给新的选择。详情和诊断中的独立危险操作仍需点居中系统弹窗确认。画中画继续使用单一系统设置；前台不增加小窗，不会因模拟器显示一个开关就把后台摄像或 LiDAR 记作实际发生。

[430 的 iOS 原生运行](https://github.com/raycsec/IMUNavigator/actions/runs/53262832509) 在 30 分钟步骤上限终止。控制台可核实 16 项通过、8 项失败：行内确认、取消、重启，以及切换目标后再滑动的两项通过；详情弹窗测试在进入详情前失败，没有验证到弹窗位置。其余 4 项无终态，其中 1 项已开始。没有可据以宣称全部成功的 XCResult。

[逐项原生验收记录](docs/Native-acceptance-431.md)。431 合入[画中画设置与真实系统转场](docs/Trip-PiP-settings-and-home.md)、[相机状态朗读与当前渲染器矩阵](docs/Orbit-and-camera-accessibility-430.md)修订。验收仍要求本提交的 28 项全部通过，零失败、零跳过；每个为测试创建的文件另按实际字节核对。CI 只使用一次有界的模拟器 UI 运行：实际测试最多 48 分钟，预留终止和导出证据的时间。中断时保留已观测到的用例与样本 SHA；这些诊断记录不替代 XCResult，也不允许发布。候选在新一轮 Apple 测试前尚非可安装预发布。

**English:** Inline confirmation and centered alerts are distinct. Partial simulator logs and fixture digests help diagnose failures, but an interrupted run cannot release an IPA. Physical-device PiP and background RGB-D still require authorized device testing.

## 4.3.0（430）· 轨迹库删除

[画中画设置、退后台与原生小窗的独立验收说明](docs/Trip-PiP-settings-and-home.md)。

在「历史」中左滑轨迹行只露出「导出」和「删除」，即使第一次滑到底也不会删除。点「删除」会在原行展开较长的「确认删除」按钮；点它才删除。已露出操作时，再做一次独立的完整左滑也可直接删除。取消、换行或离开页面会收起待确认状态，不会把之前的选择应用到另一条轨迹。

单行删除不弹窗。详情中的永久删除、移除地图或定位点、清除日志等仍需单独确认的操作使用居中、无箭头的原生警告框，保留取消。系统分享与权限界面仍由 iOS 管理。

候选验收在原 25 项基础上增加 3 项原生交互测试：点击行内确认与取消、切换目标后再次滑动，以及从详情页打开居中警告框并取消。检查总数、重启留存与幸存样本原字节，不只检查按钮是否出现。只有本提交完整编译、28 项全部通过且无跳过、两种未签名 IPA 校验通过后才生成预发布。此处是验收条件，不代表测试已在真机完成。

## 4.2.9（429）独立候选 · 行程画中画与真实图像、深度、位姿

[自动画中画、可选的 AVFoundation 同步采集和真机验收](docs/Camera-handoff-429.md)：原行程的记录和前台 ARKit 保留。系统允许才尝试继续图像/深度采集，侧载不改变资格。确有系统窗口和同步采样回调才记为获取；相机局部深度不等于后台 SLAM。未发布、未做真机跨 App 验收。[原行程小窗的实体 SceneKit 组件及后台轻量回退](docs/Trip-inset-429.md)。

[429 独立分支验收记录](https://github.com/raycsec/IMUNavigator/actions/workflows/build.yml?query=branch%3Afeature%2Fphone-navigation-b429)：必须通过回放、模型、签名策略审计、Apple 设备编译、模拟器检查及 **25 项界面测试（零失败、零跳过）**，才发布 `v4.2.9-b429-beta.1` 为预发布，不改变 Latest。预发布资产是普通未签名 IPA、内容相同的 Feather STORE 未签名 IPA 及 SHA-256，不包含证书。工作流绿灯不能替代实体 iPhone 上的跨 App 小窗或连续同步图像/深度测试。

## 4.2.8（428）· 途中校准、三维交互与自动画中画

- **途中启动：** 无相机导航可以跳过静止采样直接记录；行进中校准是独立选项。只有时间匹配且一致的地面观测才会校正水平偏差；没有参考时不会补造速度或航向。[校准方式与验收](docs/NoCameraMoving-428.zh-CN.md)
- **三维视图：** 航向与按钮各占一行，不因开关渲染统计而消失。可平移、旋转、缩放或重新跟随；手动查看不会改变已记录的坐标。网格间距、轨迹三角面与点云有不同含义。[手势与统计说明](#3d-viewport-interaction-428-candidate)
- **系统画中画：** “设置 → 显示与实时活动 → 后台自动画中画”是唯一开关。记录中从实时三维或相机导航画面切走时，由 iOS 决定是否弹出；前台没有额外小窗。地图、平面视图或系统不允许时，改用已授权的常规后台导航。历史行程仍可播放、导出，实时活动独立运行。下文 425 的手动入口仅指旧版。[支持范围与真机测试步骤](docs/System-PiP-428.md)

**English:** Start and calibrate in motion when trustworthy references exist. Inspect the 3D route without moving the recorded path; heading remains independent of statistics. One setting enables automatic system PiP from eligible visible navigation video, with no foreground miniature. Candidate status does not imply physical-device validation.

## 4.2.7（427）· 速度校准、双轨地图与记录恢复

**停车后不是单纯把数字改成 0。** 系统地速仅用原始观测时戳和速度精度，过期读数不再充当新观测。步行状态下可使用可靠的相机位移，并用同步高置信深度量程辅助校准；在没有地面参照的车厢里，相机和手机相对静止并不能证明车已停。无可信地速时显示不可用，归档区分缺测与 0；累计位置不确定度（米）在新行程重置，不因为停车抹掉整段历史。

- [车辆与步行速度验证](docs/Phone-speed-427.zh-CN.md)：同一组合成试验中，无绝对速度锚的 58 秒停车微偏输入让 426 记录了 7.071 m/s。427 不把这种漂移当作车速；有可信停车观测后校正实际滤波状态。20 分钟回放的 55,000 个有效 7 m/s 匀速车厢样本没有误判停车。以上不是实车性能保证。
- [地图双轨](docs/Map-layers-b427.md)：系统定位实线与融合估算虚线可同时看，各有端点、时效与质量；跟随其中一条不会用另一条冒充。两个来源按相同的坐标约定交给 MapKit，不硬加第二次中国底图偏移。未声称已经过大陆实地核验。
- [记录与恢复](docs/Archive-Recovery-427.md)：JSON 原子分块检查点；重新打开时恢复已持久提交的数据、不编造结束时刻；SQLite 恢复既有热日志。区分静默漏写、明确失败和从未落盘；无法保证系统未送达的传感器样本或断电前仅在内存里的样本。
- [车载相机取景](docs/camera-framing-validation.md)：预览、深度选区和局部点云统一方向，iPhone 支持左右横装。授权且设备允许时，停车用户可点选已有相机画面的自动对焦兴趣区；请求成功不代表镜头已合焦。地图跟随是另一项功能。

针对 [427 首轮 Apple 测试](https://github.com/raycsec/IMUNavigator/actions/runs/53239028271) 的两个失败，验收额外检查：从不同目录写法刷新「历史」时不能提前发布正在记录的行程；车载相机四向的真实 Metal 像素必须与点选的传感器区域一致，而不只核对坐标公式。

[第二轮 Apple 测试](https://github.com/raycsec/IMUNavigator/actions/runs/53240932657) 的轨迹/归档、模型、设备编译、模拟器通过，原生界面为 17/20。剩余三项是相机入口、行车测速和偏航滑杆。本轮候选保留原断言：模拟器从已载入的行程进入相机界面，不模拟对焦成功；测速用例通过系统权限弹窗授权后才接收模拟位置，未授权不得显示其速度；滑杆以同一手指在原生轨道上的实际释放位置提交。没有可信来源时，界面区分未获定位权限、定位记录关闭、等待观测和读数过期，不以 0 代替缺测。历史和统计在第二轮已通过，未为通过测试而放宽触控尺寸或修改记录内容。新候选仍须重新跑原生验收，不代表真机复测。

[总验收边界](docs/Phone-427-acceptance.zh-CN.md)。未签名预发布必须等待本候选的 Apple 编译与自动验收，不沿用 426 的结果。实体设备上的道路停车精度、设备镜头响应和强退行为须另外核验。

**English:** The map overlays original location fixes and fused estimates, with independent freshness and follow controls. Ground speed uses timestamped evidence; camera-relative stillness inside a moving vehicle is not a ground stop. Durable checkpoints recover committed trip samples without pretending unsaved data survived. Camera view alignment and optional focus requests do not guarantee optical sharpness.

## 4.2.6（426）· 三维视图与回溯候选

三维页始终显示当前视图实际载入的点数、轨迹网格三角面数。点数随缩放、视角和细节级别而变，并非原始扫描总数。航向与距起点在独立信息行，跟随、取景按钮留在场景内。「显示三维帧率」只控制 FPS 采样。新增原生 UI 用例从视图切换器进入，检查中英文实际数字、航向与按钮的可见边界、横屏与辅助功能字号。以下旧版本的测试结果不代表 426 通过原生编译或真机验收。

同一行程退后台时封存有界的点云显示摘要，回到前台、还无新帧时即可重绘，不把摘要当实时传感器输入或混合未经配准的相机段。历史视图只从本次行程已有且可证实坐标的本地地图读取稀疏特征；旧档只有轨迹时不虚构点云，也不额外持久化原始扫描数据。

历史自动回溯在已存且可核实的同档地图覆盖范围内尝试定位到途中原记录，并可沿无断档轨迹返回所选原始记录点。多个地图需要留在原地依次比较并复核；低置信、并行或重复路段、坐标断层、偏离当前路段、帧过期均不会强行给方向。公开构建不是无地图纯惯导绝对定位，不能承诺识别任意房间。[426 显示/恢复验收矩阵](docs/Orbit-426-verification.zh-CN.md) · [回溯边界及真机协议](docs/HistoryReturn-426-checklist.md)。

The 3D track always shows actual installed point and route mesh triangle counts. Switching off FPS no longer removes geometry counts. Camera controls and heading use independent layout space.

## 4.2.5（425）· 系统行程画中画与场景显示

[**4.2.5（425）Beta 1 预发布**](https://github.com/raycsec/IMUNavigator/releases/tag/v4.2.5-b425-beta.1) · [发行包对应的完整源码](https://github.com/raycsec/IMUNavigator/tree/ff1216f558ef024d90f18c965161d6ce26b07acf) · [开发分支](https://github.com/raycsec/IMUNavigator/tree/work/consumer-phone-425)

| 未签名 IPA / Unsigned IPA | 大小（字节） | 选择建议 |
| --- | ---: | --- |
| [普通压缩版](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/IMUNavigator_Unsigned.ipa) | 25,502,284 | 默认下载，文件较小 |
| [Feather STORE 版](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/IMUNavigator_Feather_STORE.ipa) | 37,262,377 | 给需要未压缩 ZIP 条目的导入器 |

两个包的 47 个条目内容、顺序与权限相同。安装前需自行合法签名；[SHA-256 校验文件](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.5-b425-beta.1/SHA256SUMS.txt)可用于核对下载。[CircleCI 第三次正式验收](https://app.circleci.com/pipelines/circleci/LxowmHyvxiZso9zzH6uLiE/c459ed6f-f12f-4178-b8f8-2c7d6f20b04c/3/details?workflowId=e57a2a7c-3aab-4451-b8e2-d827a9abc0cc&job=eca410d7-b257-452c-a72d-1fac55be9f49)通过全部 9 项检查，iPhone 17 Pro 模拟器（iOS 26.4.1）12 项界面测试全部通过，无失败、无跳过，并生成 23 张截图。尚未在实体 iPhone 上验证安装、跨 App 画中画、持续后台采集或 ANE 性能。

**Beta 1 is available.** Choose the compressed unsigned IPA for the smaller download or the STORE IPA for importers that require uncompressed entries. Both require signing for device installation. The 12 UI tests ran on a simulator, not a physical iPhone.

[本轮使用说明与系统边界 / System PiP guide](docs/ConsumerPhone-425.zh-CN.md) · [全部预发布 / Versioned pre-releases](https://github.com/raycsec/IMUNavigator/releases)

可从设置或导航菜单主动打开 **播放器式系统画中画**，与应用内概览和历史回放区分。只用已经取得的个人路线及场景点，点击关闭后释放媒体资源；系统暂停相机时显示暂停，不伪装后台采集。单一三维视图面向实际视口简化显示；未签安装包不新增摄像头或后台推理权限。

Native trip video PiP displays existing route and cloud updates; it does not grant background camera access. See the guide for supported and device-dependent behavior.

## 4.2.4（424）测试预发布 · Beta download

[GitHub 预发布 / Pre-release](https://github.com/raycsec/IMUNavigator/releases/tag/v4.2.4-b424-beta.1) · [本次验收构建 / Verified build](https://github.com/raycsec/IMUNavigator/actions/runs/52981856417) · [对应源码树 / Source tree](https://github.com/raycsec/IMUNavigator/tree/1862d30d0948b63f883b7a60e892bacf37cd3254)

| 资产 / Asset | 使用建议 / When to choose |
| --- | --- |
| [普通未签名 IPA · 25.40 MB](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.4-b424-beta.1/IMUNavigator_Unsigned.ipa) | 默认下载，ZIP 压缩 / Smaller download |
| [Feather STORE 未签名 IPA · 36.88 MB](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.4-b424-beta.1/IMUNavigator_Feather_STORE.ipa) | 适合 Feather 导入，不压缩 / Uncompressed ZIP for Feather |
| [SHA256SUMS.txt](https://github.com/raycsec/IMUNavigator/releases/download/v4.2.4-b424-beta.1/SHA256SUMS.txt) | 下载到同一目录，用 `shasum -a 256 -c SHA256SUMS.txt` 核对两个包 / Verify both downloads |

两个包的应用文件完全相同，都需要用自己的合法开发签名安装。该预发布绑定上述源码提交，不替代已有正式版。应用、实时活动扩展、Xcode 工程、测试、工具、模型与验收文档均随该源码树提供。

11 项 iOS 26.2 模拟器 UI 测试通过（0 失败、0 跳过），覆盖系统定位权限切换及返回刷新、历史选点、小窗开关与有限历史视频回放。跨 App 画中画仅播放历史视频，不会保持后台相机或 LiDAR 采集。未在真机验收安装、实际 ANE 使用、定位精度、后台持续记录或功耗。

Both files are unsigned and require an authorized development signature for device testing. The iOS simulator suite passed 11/11; physical-device installation, Neural Engine use, real-world accuracy and background power use are not validated. The picture-in-picture player displays previously recorded route video, not live background camera or LiDAR input.

## 记录与回溯

1. 在起点开始记录。需要跨次回溯时，使用视觉融合。地下停车场可从车位开始，步行到电梯口。
2. **立即返回** · 轻点顶部回转箭头，沿原轨迹回溯。再次轻点结束引导。界面给出下一段转向、剩余路径估计和目标高差。三维轨迹中的浅暖色圆环标出下一目标。
3. **稍后返回** · 在终点稍停，朝向有明显特征的固定场景。轻点“停止”会尝试自动保存本次终点地图。也可原地环扫，选择“保存终点并停止”确认建图。返回终点附近后进入“历史 → 选中记录 → 自动定位并回溯”，让相机看到原场景。地图锚点和连续位姿通过检查后自动恢复位置和方向。
4. **继续记录** · “定位点”菜单可保存中途位置，稍后使用“重扫并接续”。普通定位点可独立更新。终点地图按轨迹 UUID 保存在本机，最多 16 份、共 128 MiB，超出时优先清除旧图。旧版独立终点在历史页单列。
5. **无地图回溯** · 旧记录、无相机记录、建图失败或地图已被清理时，只能选择“手动对齐并回溯”。站在原终点，朝向返程第一段并确认对齐。用相对坐标估算，不能确认真实位置。路线过短、垂直起步或方向不明时不启动。

启用气压计后，持续的气压变化可辅助估算电梯高差。通风、压差和采样中断会影响判断。重复立柱、相似楼层、黑暗和移动物体可能妨碍配准。优先扫描有独特标记的固定场景。轨迹是历史路径参考，不能判断通行条件、障碍或楼层编号。

## 导航中切换

轻点导航页左上角的状态按钮，随时切换视觉融合和无相机导航。原记录、坐标、里程与回溯目标继续使用。相机恢复后需重新对齐。正在重扫时关掉相机，重定位会暂停，切回视觉融合可继续重扫。乘车时暂停步行回溯。

同一面板可切换后台记录、出行方式、支架、航向校正、零速修正和实时活动，也可进入融合、采样、显示与性能设置。切换计算后端会丢弃旧的在途推理并重新积累窗口。关闭 GNSS 辅助与记录后保留当前方向，不再融合或保存新定位。启用后台记录时系统仍可能使用位置服务。重新开启气压计从当前高度建立基准。文件格式下次记录生效，静止零偏校准需先结束记录。

## 语言和显示

导航首页可选模式、轨迹视图、出行方式和后台记录。开始后显示本次里程、速度与高度。界面采用深灰蓝底色，交互使用系统玻璃按钮、分段控件和列表。二维和三维轨迹均以蓝灰到浅蓝的明度变化表示高度，平路保持同色。

- 简体中文与 English 跟随 iOS。打开“设置 → App → IMUNavigator → 语言”，或从应用的“设置 → 关于与支持 → 应用语言”进入系统设置。系统根据[应用本地化资源和首选语言](https://developer.apple.com/library/archive/qa/qa1828/_index.html)选择语言。
- 在“设置 → 显示与实时活动 → 场景记忆”分别调节 SLAM 环扫与三维点云。默认各 20 秒，范围 10–120 秒。导航过程中也能从左上角进入。此设置控制应用保留的环扫方向、稀疏特征和环境点云。完整轨迹与已归档地图单独保留。
- 轨迹下方的“三维渲染统计”显示过去一秒的实际渲染帧数、轨迹三角面数和绘制的点数。轻点可展开。画面静止时可降至 0 FPS。
- 相机显示实景投影。LiDAR 机型可展开高置信点云，其他机型显示空间轨迹。二维视图支持旋转、缩放和双击复位，三维视图可绕轨迹旋转。轨迹库支持搜索、选点、回溯和导出。
- 开启 GNSS 记录后，至少四次高质量定位通过一致性检查才建立地理参照。仅绑定位置时，地图方向仍可能有误。基线足够长后标定方向。
- “显示与实时活动”管理深度、图表和灵动岛，“性能与渲染”管理 Core ML、[Metal Performance HUD](https://developer.apple.com/documentation/xcode/customizing-metal-performance-hud) 与渲染统计。

## 车辆与隧道

默认自动识别。应用结合系统运动分类、连续脚步、卫星速度与质量，在步行和乘车约束间切换。短暂停车或隧道失锁不会直接结束乘车。步行证据恢复后接续回溯。左上角“导航设置 → 出行方式”显示识别结果，误判时可为本次记录选择步行或乘车。结束记录后恢复自动。只有手机已牢固固定时才打开“融合与校正 → 车载支架”。持机转动默认不作为车辆转弯。进入隧道前需要有效速度与航向，失锁后依据最近观测限时推算，手持上限 60 秒，固定支架上限 120 秒。超时暂停推算，恢复时先检验多次定位的一致性。上述时限是工程保护值，并非精度保证。无速度参考时，匀速与静止可能无法区分。

## 算法与限制

请求 200 Hz，以硬件回调的单调时钟积分。实际频率依设备和系统负载变化。轨迹、读数、状态独立刷新，最高约 10、5、2.5 Hz，预览目标 30 FPS。记录间隔设为零可记录每个运动采样点，静止段使用心跳。后台切换时提交当前数据块。锁屏与灵动岛显示里程、方向和状态，过期后隐藏旧速度和方向。超过 200 ms 的采样缺口会在下一条记录标明。后台依赖系统位置权限与调度，无法承诺锁屏或被挂起时持续采样。无相机时使用惯导、可用的定位速度及计步约束。

使用速度与偏置协方差、残差降权和连续静止检测。静止在线学习为可选功能，训练限制在本次记录。[TartanIMU](https://huggingface.co/Tartan-IMU/TartanIMU) 流式模型共享一维残差网络与双层 LSTM，分别输出人体和车辆速度。每秒推理一次，使用最近一秒的机体系窗口。车载分支仅在低速且有近期外部速度验证时参与。RoNIN ResNet1D 采用世界系角速度与含重力比力特征。使用可靠的视觉或卫星速度拟合平面修正，后续留出的样本通过验证后，可信结果可调整视觉、步行计步和惯导的水平速度。每步只计算一次位移。设置 → 模型可查看本次每个模型的成功推理次数、速度、执行耗时、采用条件与实际参与融合的时长。前台打开模型页时，即使未开始记录也可用实时 IMU 做推理诊断。诊断窗口不用于校准或修正轨迹。静止关闭模型页后不持续推理，后台仅在有参考或有效校准时工作。设置 → 性能与渲染可选 NPU + CPU、自动或 CPU。后台使用 CPU。两路有效时按误差和时效加权。速度或方向冲突时拒绝混合。单路有效时允许单独辅助。调试面板按 TartanIMU / RoNIN 顺序显示各自验证窗口的 RMSE。调试页显示调度策略和端到端推理耗时，策略不代表实际芯片占用。内部不确定度仅供调试。模型来源与适配限制见架构文档和[权重许可](docs/TartanIMU.md)。

## 后台接续与诊断

开启后台记录时使用 Core Location 后台活动会话。切换时排空已到达的 IMU 样本并提交当前块。重新收到 IMU 后，如果相邻采样相隔至少 1 秒，按断档区间查询历史计步数据，同时重新建立实时计步基线。停止时最多等待 3 秒以完成在途补记。只把有效步行距离加到里程，不猜测缺失路径。乘车期间不补算步行。支持的设备可选 30 分钟系统加速度备份，即使应用结束系统也可能继续采集至该时限。可读样本只计算断档运动强度，不能恢复陀螺仪。

设置 → 诊断日志 → 导出最近一次记录的日志或导出全部保留日志。ZIP 内是按行编码的 JSON，记录采样时间、状态、误差、切换、设备热状态和模型信息。详细模式平时约 2 Hz，状态变化后约 10 Hz。默认保留 7 天，总量上限 24 MiB，可调整或清除。分享包包含时间、速度和方向，分享前请核对接收人。

## 存储

SQLite 按序保存 LZFSE 压缩的会话块，最多每 256 点或约 3 秒提交。中断后可读取已提交块。历史页抽样预览，分享原文件可保留全部已提交点。兼容旧版单块 SQLite 和 JSON。JSON 流式写入并在正常停止时封尾，异常退出可能留下未完成文件。单条超过 32 MiB 的 JSON 或旧版 SQLite 记录可导出查看。分享前核对定位和蓝牙数据。更换包名会创建独立沙盒，请先从旧版导出记录。

## 构建

用 Xcode 26 打开 IMUNavigator.xcodeproj，真机运行需配置自己的签名团队。GitHub Actions 的 Navigation verification 在推送后执行动态时差、静止校准、车载失锁、分层回溯和双语检查，另执行数值回放、SQLite/JSON 往返、设备编译和模拟器前后台切换检查（合成输入，验证同进程、航向、里程、断档与归档），并检查场景记忆过期、两模型速度校正、平面比例尺、冷启动三维轨迹的屏幕覆盖、Metal 点云渲染完成、SF Symbols 资源及滑块拖动持久化。模拟器产物附界面截图，其中实时活动图是共用组件预览。分支验证与手动运行会输出 raysec-unsigned。推送到 main 时，只有验证和无签名包检查全部通过，才会自动发布 GitHub Release（IPA 和 SHA-256）。无签名 IPA 需要重新签名后才能在常规 iPhone 上安装。

本地 macOS 数值回放

```sh
swiftc -O IMUNavigator/Engine/Navigation.swift Tests/Replay.swift -o /tmp/replay
/tmp/replay
```

## 支持

保留原项目的[开发者赞赏入口](IMUNavigator/Assets.xcassets/SponsorCode.imageset/sponsor.jpg)。

### 3D viewport interaction (428 candidate)

Heading/distance and camera controls occupy separate layout rows outside the SceneKit surface; the numerical heading remains present with performance metrics on or off (an unavailable heading is shown as “—”). Performance settings retain their previous defaults. Grid spacing in the statistics detail is the display reference-grid interval in metres, **not** reconstructed LiDAR triangles; the route-mesh triangle count and loaded point count retain their existing meanings.

Drag to translate the view in its camera plane; tap the gesture-mode button to orbit with one finger instead. Two-finger drag orbits, a two-finger twist rolls the view, and pinch dollies in/out. Direct manipulation exits Follow; Follow centres on the latest route point; Fit restores the full route view. Inspection is kept in the same world coordinates when live route bounds change. These are view operations only: they do not modify navigation, stored samples, or sensor alignment.
