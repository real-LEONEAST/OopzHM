# 线 3 接线方案与真机双端接续验证清单

本分支（`real-LEONEAST/track3-hm-continuation`）已在不修改 `NativeVoice.ets`、`ChatMessageRow.ets`、`README.md`、`docs/`、`.github/`、`tools/p2-self-test.mjs` 的前提下，交付了跨设备通话接续基础设施与鸿蒙原生差异化模块。

## 已交付模块

| 文件 | 作用 |
| --- | --- |
| `entry/src/main/ets/common/CallContinuation.ets` | 安全接续载荷（`ContinuationPayload`）、严格白名单校验、TTL（60s）与敏感字段拦截、源端/目标端 `CallContinuationCoordinator` |
| `entry/src/main/module.json5` | 在 `EntryAbility` 声明 `"continuable": true`（已按 SDK 26 `module.json` schema 核验） |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 接入 `onContinue`（同步返回 `AGREE`/`REJECT`/`MISMATCH`）、`onCreate`/`onNewWant` 识别 `LaunchReason.CONTINUATION`、`onWindowStageRestore`、最小 `AppStorage` 快照键初始化与 `onDestroy` 清理 `CallLiveView` |
| `entry/src/main/ets/voice/CallLiveView.ets` | `@kit.LiveViewKit` 安全兼容封装（SysCap + `isLiveViewEnabled()` + `try/catch` 优雅降级） |
| `entry/src/main/ets/voice/VoiceAudioPrefs.ets` | PTT（按键说话：PC 键盘键位 + 移动端长按模式）与 ANS/AEC/AGC 档位持久化及 RTC 参数映射 |
| `entry/src/main/ets/desktop/WindowPrefs.ets` | PC/2in1 窗口尺寸与坐标记忆及最小/最大/屏内边界夹紧 |
| `entry/src/main/ets/common/DropImageHelper.ets` | PC 拖拽图片 URI/MIME/扩展名/大小/数量校验过滤 |
| `tools/hm-continuation-self-test.mjs` | 独立 Node 自检测试 |

## 后续 `NativeVoice.ets` / `VoiceSessionController.ets` 最小接线（仅数行）

1. **登录就绪 & 接续恢复进房（`NativeVoice.ets`）**

```ts
import { CallContinuationCoordinator, syncActiveContinuationContext } from '../common/CallContinuation';

// aboutToAppear / 初始化完成后注册恢复回调
CallContinuationCoordinator.get().setRestoreHandler((payload) => {
  // 切换至目标 areaId / textChannelId；若 payload.inCall 为 true 则进入语音频道并继承 muted/speakerMuted
  this.restoreFromContinuation(payload);
});

// 登录态确认后触发待恢复接续（若未过期）
CallContinuationCoordinator.get().setLoggedIn(true);
```

2. **发布当前活跃上下文与通话状态（`NativeVoice.ets` 或 `VoiceSessionController.ets`）**

```ts
syncActiveContinuationContext(
  areaId, channelId, channelName, textChannelId, inCall, muted, speakerMuted
);
```

> 说明：`CallContinuationCoordinator.captureSnapshot()` 会优先读取 `oopzActiveAreaId` / `oopzActiveChannelId` / `oopzActiveChannelName` / `oopzActiveTextChannelId` / `oopzCallActive` / `oopzCallMuted` / `oopzCallSpeakerMuted`，也会自动回退读取 `AppStore` 现有的 `oopzCallAreaId` / `oopzCallChannelId` / `oopzCallChannelName` / `oopzInCall` / `oopzCallMuted`。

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

> 实况窗在未申请 AGC 权益或系统开关关闭时会在 `isLiveViewEnabled()` / 错误码 `1003500004` / `1003500005` 处静默降级，不会崩溃。生产包使用前需在 AGC 为 `event: 'TIMER'` 申请实况窗权益并替换对应图标资源。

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
// 进房后按需下发 params.sdkParameters（engine.setParameters(...)）
```

## 关于 API 13+ 源端退房策略（重要）

经核查本机 SDK（`D:\Program Files\HuaWei\DevEco Studio\sdk\default\openharmony\ets\api`）：
- `UIAbility.onContinue(wantParam)` 在 API 18 之前仅支持同步返回 `AbilityConstant.OnContinueResult`。
- `continueManager.on('prepareContinue', ...)` 起始于 `@since 18`，且仅返回快速启动预处理结果，并无通用的源端 `onContinueState` 最终成功/失败回调。
- `wantConstant.Params.SUPPORT_CONTINUE_SOURCE_EXIT_KEY` 默认为 `true`：系统仅在接续成功后自动退出源端 `UIAbility`（触发 `onDestroy()` -> `VoiceSessionController.destroy()` -> 退房），接续失败时不会退出源端。
- 因此本实现**绝不在 `onContinue()` 内直接调用 `leave()`**：
  - `inCall === true` 时写入 `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = true`（交给系统在接续成功后安全退出源端，失败不断麦）。
  - `inCall === false`（仅浏览频道）时写入 `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = false`。
  - 同时提供 `confirmSourceHandoff()` / `cancelSourceHandoff()` 供后续接入服务端交接 ACK 或系统确认回调。
- 本实现同时写入 `SUPPORT_CONTINUE_PAGE_STACK_KEY = false`，并在 `onWindowStageRestore` 委托 `onWindowStageCreate` 重新挂载 `pages/NativeVoice`，避免跨设备形态（PC ↔ 手机）迁移旧页面栈导致布局错乱。

## 真机双端接续验证清单（`MOR-M1` ↔ `SGT-AL10`）

### 前置条件检查
- [ ] 两台设备（`MOR-M1` 与 `SGT-AL10`）登录**同一华为账号**。
- [ ] 两台设备均开启 **Wi-Fi**、**蓝牙** 和系统设置中的 **接续（应用接续）** 开关，并处于同一局域网/近场范围。
- [ ] 两台设备安装**相同 `bundleName`、相同调试签名证书**构建的 `default` debug 签名 HAP。
- [ ] **关键核查**：确认 `SGT-AL10` 的 UDID 已包含在当前本机签名 profile（`default_OopzHM_...p7b`）中；若不在，需在 AGC 更新调试 profile 并重新签名安装后再测。
- [ ] 两台设备均已登录同一 Oopz 账号（**注意：接续 `wantParam` 严禁携带 JWT/privateKey/deviceId/手机号/密码**，目标端依赖本地已登录会话或等待登录后恢复）。

### 验证用例
- [ ] **PC → 手机（通话中接续）**：PC（`2in1`）进入语音频道并闭麦 -> 在手机任务栏/Dock 看到接续图标并点击 -> 手机打开并自动恢复到同一 `areaId`/`channelId` 且保持闭麦状态 -> PC 端在接续成功后安全退出并释放麦克风（无双麦回声）。
- [ ] **手机 → PC（通话中接续）**：手机进入语音频道 -> 在 PC Dock 栏点击接续图标 -> PC 恢复到同一频道且继承静音状态 -> 手机端安全退出。
- [ ] **未登录目标端接续**：退出目标端 Oopz 登录 -> 发起接续 -> 目标端停留在登录页不崩溃 -> 60s 内完成登录 -> 自动消费 pending 并进入目标频道。
- [ ] **TTL 过期丢弃**：接续到达后超过 60s 再登录 -> pending 自动丢弃，不误进旧频道。
- [ ] **接续失败保护**：断网或中断接续 -> 源端通话不断线、麦克风状态不变。
- [ ] **仅浏览频道接续**：未进房时发起接续 -> `SUPPORT_CONTINUE_SOURCE_EXIT_KEY = false`，源端窗口保持打开，目标端打开相同频道。
- [ ] **抓包/日志安全抽查**：通过 `hilog` 确认接续 `wantParam` 与日志中无 `jwtToken`、`privateKey`、`deviceId`、`phone`、`password`。
