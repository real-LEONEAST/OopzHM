# 线 3 接线方案与真机双端接续验证清单

本分支（`real-LEONEAST/track3-hm-continuation`）已在不修改 `NativeVoice.ets`、`ChatMessageRow.ets`、`README.md`、`docs/`、`.github/`、`tools/p2-self-test.mjs` 的前提下，交付了跨设备通话接续基础设施与鸿蒙原生差异化模块。

## 已交付模块

| 文件 | 作用 |
| --- | --- |
| `entry/src/main/ets/common/CallContinuation.ets` | 安全接续载荷（`ContinuationPayload`，含 `handoffId` 防重放）、严格白名单校验、TTL（60s）与敏感字段拦截、Schema 版本（`1`）与应用 `versionCode`（`>= 600`）分离校验、源端/目标端 `CallContinuationCoordinator` |
| `entry/src/main/module.json5` | 在 `EntryAbility` 声明 `"continuable": true`（已按 SDK 26 `module.json` schema 核验） |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 接入同步 `onContinue`（`AGREE`/`REJECT`/`MISMATCH`）、`onCreate`/`onNewWant` 识别 `LaunchReason.CONTINUATION`、热启动安全 `onWindowStageRestore`（避免重复 `loadContent` 销毁当前页）、最小 `AppStorage` 快照键初始化与 `onDestroy` 清理 `CallLiveView` |
| `entry/src/main/ets/voice/CallLiveView.ets` | `@kit.LiveViewKit` 安全兼容封装（SysCap + `liveViewManager` 存在性 + `isLiveViewEnabled()` + 开关退避恢复 + 并发代数保护） |
| `entry/src/main/ets/voice/VoiceAudioPrefs.ets` | PTT（按键说话：PC 键盘键位 + 移动端长按模式）与 ANS/AEC/AGC 档位持久化、串行防竞态 `load()`/`save()` 及 RTC 参数映射（未核实的私有 `setParameters` 键暂不默认下发） |
| `entry/src/main/ets/desktop/WindowPrefs.ets` | PC/2in1 窗口尺寸与坐标记忆、limits 消毒、多屏副屏负坐标支持与 `preferences` 实例缓存 |
| `entry/src/main/ets/common/DropImageHelper.ets` | PC 拖拽图片 UTD 子类型（`belongsTo`）、URI/MIME/扩展名一致性、大小/数量/去重校验过滤 |
| `tools/hm-continuation-self-test.mjs` | 独立 Node 自检测试（支持 `DEVECO_SDK_HOME` 与 npm `typescript` 回退） |

## 后续 `NativeVoice.ets` / `VoiceSessionController.ets` 最小接线（仅数行）

1. **登录就绪、登出清理 & 接续恢复进房（`NativeVoice.ets`）**

```ts
import { CallContinuationCoordinator, syncActiveContinuationContext } from '../common/CallContinuation';

// aboutToAppear / 初始化完成后注册恢复回调
CallContinuationCoordinator.get().setRestoreHandler((payload) => {
  // 切换至目标 areaId / textChannelId；若 payload.inCall 为 true 则进入语音频道并继承 muted/speakerMuted
  this.restoreFromContinuation(payload);
});

// 登录态确认（且 AppStorage 'oopzAccountUid' 已写入非空值）后触发待恢复接续
CallContinuationCoordinator.get().setLoggedIn(true);

// 退出登录时必须显式通知协调器（同时清空 'oopzAccountUid'）
CallContinuationCoordinator.get().setLoggedIn(false);
```

2. **发布当前活跃上下文与通话状态（`NativeVoice.ets` 或 `VoiceSessionController.ets`）**

```ts
syncActiveContinuationContext(
  areaId, channelId, channelName, textChannelId, inCall, muted, speakerMuted
);
```

> 说明：通话中（`inCall === true`）`captureSnapshot()` 会优先读取 `oopzCallAreaId` / `oopzCallChannelId` / `oopzCallChannelName`，防止通话期间浏览其他域文字频道时抓错上下文；未进房时优先读取 `oopzActive*` 键。

3. **实况窗联动（`VoiceSessionController.ets`）**

```ts
import { CallLiveView } from './CallLiveView';

// connected:
CallLiveView.get().start(call.channel.name, this.muted).catch(() => {});
// toggleMicrophone / 说话人变化:
CallLiveView.get().update(call.channel.name, this.muted, speakingName).catch(() => {});
// finishLeave:
CallLiveView.get().stop().catch(() => {});
```

> 实况窗在缺少 AGC 权益（`1003500005`）时静默降级；在系统开关关闭（`1003500004` / `isLiveViewEnabled() === false`）时做 30s 退避，用户重新开启后可自动恢复。

4. **PC 窗口尺寸记忆（`EntryAbility.ets` 或 PC 设置入口）**

```ts
const windowPrefs = new WindowPrefsManager();
windowPrefs.bind(this.context);
await windowPrefs.applyToWindow(mainWindow, { screenWidth: 1920, screenHeight: 1080 });
// 退出或尺寸变化防抖保存:
await windowPrefs.saveFromWindow(mainWindow, { screenWidth: 1920, screenHeight: 1080 });
```

5. **PC 聊天区拖拽传图（`ChatTimeline.ets` / `NativeVoice.ets`）**

```ts
.allowDrop([uniformTypeDescriptor.UniformDataType.IMAGE, uniformTypeDescriptor.UniformDataType.FILE])
.onDrop((event: DragEvent) => {
  const result = filterDroppedImages(extractDroppedImageCandidates(event));
  if (result.accepted.length > 0) {
    // 复用 ChatImagePicker 的预处理与发送链路
    this.handleDroppedImageUri(result.accepted[0].uri);
  }
})
```

6. **语音进阶配置（`VoiceAudioPrefs.ets`）**

```ts
const audioPrefs = VoiceAudioPrefs.get();
audioPrefs.bind(this.context);
await audioPrefs.load();
const params = audioPrefs.getRtcParams();
// @shengwang/rtc-voice@4.4.2 的 .d.ets 仅暴露 setParameters(string)，未公开 ANS/AEC/AGC 键常量；
// sdkParameters 默认为空数组，待核实对应 SDK 参数键后再按需下发。
```

## 关于 API 13+ 源端退房策略与限制

经核查本机 SDK（`$DEVECO_SDK_HOME/default/openharmony/ets/api`）：
- `UIAbility.onContinue(wantParam)` 在 API 18 之前仅支持同步返回 `AbilityConstant.OnContinueResult`；系统传入的 `wantParam['version']` 为目标端应用的 `versionCode`（当前为 `600`），而非载荷内部的 Schema 版本（`1`）。
- `continueManager.on('prepareContinue', ...)` 起始于 `@since 18`，仅返回快速启动预处理结果，无通用源端 `onContinueState` 最终成功/失败回调。
- `wantConstant.Params.SUPPORT_CONTINUE_SOURCE_EXIT_KEY` 默认为 `true`：系统仅在接续成功后自动退出源端 `UIAbility`（触发 `onDestroy()` -> `VoiceSessionController.destroy()` -> 退房），接续失败时不会退出源端。
- **已知限制**：当目标端尚未登录 Oopz 时，由于源端 `onContinue` 无法获知目标端业务登录态，`SUPPORT_CONTINUE_SOURCE_EXIT_KEY = true` 仍可能在目标端拉起后提前退出源端，待用户在目标端完成登录（60s 内）后再自动恢复入房。
- 本实现**绝不在 `onContinue()` 内直接调用 `leave()`**：
  - `inCall === true` 时写入 `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = true`。
  - `inCall === false`（仅浏览频道）时写入 `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = false`。
  - 同时提供 `confirmSourceHandoff()` / `cancelSourceHandoff()` 供后续接入服务端交接 ACK。
- 本实现同时写入 `SUPPORT_CONTINUE_PAGE_STACK_KEY = false`；冷启动时 `onWindowStageRestore` 委托 `onWindowStageCreate` 重新挂载 `pages/NativeVoice`，热启动且页面已加载时仅刷新安全区，避免重复 `loadContent` 销毁当前页。

## 真机双端接续验证清单（PC `2in1` ↔ 手机）

### 前置条件检查
- [ ] 两台真机（PC `2in1` 与手机）登录**同一华为账号**。
- [ ] 两台设备均开启 **Wi-Fi**、**蓝牙** 和系统设置中的 **接续（应用接续）** 开关，并处于同一局域网/近场范围。
- [ ] 两台设备安装**相同 `bundleName`、相同调试签名证书**构建的 `default` debug 签名 HAP。
- [ ] **关键核查**：确认目标手机 UDID 已包含在当前调试签名 `.p7b` profile 中；若不在，需在 AGC 更新调试 profile 并重新签名安装后再测。
- [ ] 两台设备均已登录同一 Oopz 账号（**注意：接续 `wantParam` 严禁携带 JWT/privateKey/deviceId/手机号/密码**，目标端依赖本地已登录会话或等待登录后恢复）。

### 验证用例
- [ ] **PC → 手机（通话中接续）**：PC（`2in1`）进入语音频道并闭麦 -> 在手机任务栏/Dock 看到接续图标并点击 -> 手机打开并自动恢复到同一 `areaId`/`channelId` 且保持闭麦状态 -> PC 端在接续成功后安全退出并释放麦克风（无双麦回声）。
- [ ] **手机 → PC（通话中接续）**：手机进入语音频道 -> 在 PC Dock 栏点击接续图标 -> PC 恢复到同一频道且继承静音状态 -> 手机端安全退出。
- [ ] **热启动重复 `onNewWant`**：目标端已在前台运行时触发接续 -> 页面不被重复 `loadContent` 销毁，相同 `handoffId` 60s 内不重复进房。
- [ ] **未登录目标端接续**：退出目标端 Oopz 登录 -> 发起接续 -> 目标端停留在登录页不崩溃 -> 60s 内完成登录 -> 自动消费 pending 并进入目标频道（验证上述源端退出提示）。
- [ ] **TTL 过期丢弃**：接续到达后超过 60s 再登录 -> pending 自动丢弃，不误进旧频道。
- [ ] **接续失败保护**：断网或中断接续 -> 源端通话不断线、麦克风状态不变。
- [ ] **仅浏览频道接续**：未进房时发起接续 -> `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = false`，源端窗口保持打开，目标端打开相同频道。
- [ ] **日志安全抽查**：通过 `hilog` 确认接续 `wantParam` 与日志中无任何凭据字段。
