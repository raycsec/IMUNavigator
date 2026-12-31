# iPhone 模型执行与签名证据（4.2.4）

本次只改两个既有 Core ML 模型的运行时、状态和诊断。不改权重、积分、定位或融合门槛，不增加权限或后台保活。

## 证据边界

* [Background Inference](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.inference) 从 iOS/iPadOS 27.0 起提供，默认为 NO。所有后台 ANE 访问（不止持续后台任务）均需相应实际签名授权。[cpuAndNeuralEngine](https://developer.apple.com/documentation/coreml/mlcomputeunits/cpuandneuralengine) 允许 Core ML 选择 CPU/ANE，不证明任何算子实际使用 ANE。
* [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)：描述文件的 allowlist 不是 app 的声明，重签后要重新核对。工程配置、Info.plist、持有证书或开关不代表获准。[SecTaskCopyValueForEntitlement](https://developer.apple.com/documentation/security/sectaskcopyvalueforentitlement(_:_:_:)) 未列普通 iOS 可用；不使用私有函数。
* [BGContinuedProcessingTask](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask) 是系统安排的可取消执行机会，不是无限运行权；[supportedResources](https://developer.apple.com/documentation/backgroundtasks/bgtaskscheduler/supportedresources) 的 GPU 选项不是 ANE 授权。实时活动和灵动岛不给模型额外 CPU 时间。
* 通用未签 IPA 没有已验证的签名授权。本版即便重新签名也不自动开放后台加速，不将自己无法可靠验证的条件做成开关。真机 ANE、耗电和系统调度仍须在设备验证。

## 实际行为

* 活跃前台沿用用户的 Core ML 计算单元设置。系统界面 temporarily inactive 时暂停：晚到回调作废，不因权限弹窗抢加载后台模型。
* 后台仅在用户打开后台记录及定位、确有定位授权、已有该次导航定位会话且系统交付工作时，才允许既有的有界 CPU 推理。授权撤回/没有合法机会则不再接收新推理；不为挂起的时间补造模型输出，温度严重则暂停。没有回调，不冒称知道系统挂起原因。
* 分别记录有效输出、合格候选和最终被采用的不同窗口，不把每个 IMU tick 当成一次采用。后台输出及采用与会话总量分开；按秒累积的真实采用时长保留。
* 已实际回退到 CPU 时，下一次需要 CPU 的合法后台请求可复用同一严格 CPU 模型、张量和 provider；不保留双份模型。允许更广计算单元的实例绝不用于仅允许 CPU 的请求。4.2.3 上一轮 A/B 的回退仍是回退；未测的性能不填数。

## 产物核查

在自己的 Mac 对解包后的 app 执行：

    python3 Tools/audit_phone_inference_signing.py /path/to/IMUNavigator.app --expect-default

结果区分签名存在及本机代码完整性、签名是否声明指定 key、可解码的嵌入 profile 是否列出 key 及其日期。本工具不签名、不联网、不输出设备标识或证书内容，不代替整个配置的有效性校验或 iOS 最终授权。签名可不含嵌入 profile，此时不猜测其 allowlist。实际运行使用哪种芯片与签名审计是两项证据。

Tests/Model.swift 保留两个真实 Core ML 工作负载、旧有后备、生命周期、热控和校准门。新增 CPU 模型加载次数、合法执行机会撤回与恢复、回执区分。签名报告纯逻辑自检：

    python3 -B Tools/audit_phone_inference_signing.py --self-test
