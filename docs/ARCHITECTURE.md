# Oopz 鸿蒙端 · UI 与架构规划

## 一、总体架构（分层）

```
entry/src/main/ets/
├─ oopz/                协议与数据服务层（已完成）
│  ├─ OopzCrypto.ets       RSA-SHA256 签名 + RSA-OAEP 密码加密
│  ├─ Md5.ets              纯 ArkTS MD5
│  ├─ Inflate.ets          纯 ArkTS zlib（解 Agora AccessToken2）
│  ├─ OopzToken.ets        从 supplierSign 取 appId
│  ├─ OopzHttp.ets         @ohos.net.http 封装
│  ├─ OopzSession.ets      登录 / 域 / 频道 / 进房 / 保活 / 退房
│  ├─ OopzKeyMaterial.ets  由插件还原的签名私钥与密码公钥（生成物，勿手改）
│  └─ OopzCredStore.ets    Asset Store 加密存储 + preferences 回退
├─ voice/               音频与后台任务层
│  ├─ NativeRtcCall.ets    声网 RTC 封装
│  ├─ VoiceSessionController.ets 通话、保活、切房与退房编排
│  ├─ VoiceBackgroundTest.ets 长时任务 / AVSession
│  └─ NativeWebMicrophone.ets
├─ store/               状态与编排层
│  └─ AppStore.ets         会话、域/频道缓存、当前通话状态的单一来源
├─ common/              主题、常量、通用工具
│  ├─ Theme.ets
│  ├─ ChatDrafts.ets       按 channelId 隔离的内存聊天草稿
│  └─ LayoutBreakpoints.ets / WindowSafeArea.ets / WorkspaceShortcuts.ets
├─ components/          可复用 UI 组件
│  ├─ LoginForm.ets        扫码 / 短信验证码 / 密码三种原生登录方式
│  ├─ QrLoginPanel.ets     官方扫码登录
│  ├─ SmsLoginPanel.ets    短信验证码登录
│  ├─ ChatImagePicker.ets  相册 / 文件选图与剪贴板图片编码
│  ├─ ChatMessageRow.ets   消息气泡、链接识别、附件占位与消息操作菜单
│  └─ BottomBar.ets        底部「语音 / 我的」导航
└─ pages/               页面
   ├─ NativeVoice.ets      主页面（登录→选域→选频道→文字/语音）
   ├─ Login.ets            独立登录页（退出账号或需要重新登录时进入）
   ├─ Account.ets          「我的」页（账号 / 设备 / 清除登录 / 关于）
   └─ Index.ets            旧网页入口（仅实验室与兼容路径保留，不是主登录流程）
```

- **协议层** 只关心 Oopz 网关：签名、加解密、REST、令牌解析。
- **音频层** 只关心声网 RTC 与后台保活。
- **状态层** AppStore 统一持有 `OopzSession` / `OopzCredStore` / 域频道缓存 / 通话状态，页面只读状态+触发动作，避免每页各自 new 一套导致登出不同步。
- **表现层** 页面 + 组件 + 主题；登录态通过 AppStorage 与 AppStore 跨页共享。

## 二、路由与页面结构

| 页面 | 路由 | 内容 |
|---|---|---|
| 主页面 | pages/NativeVoice | 未登录=原生登录表单（扫码 / 短信验证码 / 密码）；已登录=域选择 + 频道列表 + 文字频道/语音频道；通话中=房间名/成员/码率/静音/退出 + 后台任务状态 |
| 独立登录页 | pages/Login | 原生登录页，支持官方扫码登录、短信验证码登录和手机号密码登录；登录或恢复会话后进入主页 |
| 我的 | pages/Account | 头像占位、UID、设备 ID、版本、清除本机会话、关于/协议入口 |
| 旧网页入口 | pages/Index | ArkWeb 官方网页入口，仅保留给 mate90Emulator 语音实验室和兼容路径使用，不再作为主登录流程 |

导航：主页内通过底部「语音 / 我的」切换或进入账号面板；退出登录会清除本机会话并返回 `pages/Login`。手机使用单栏 `Navigation`，平板/2in1 按断点启用双栏；页面保持挂载以便通话不中断。
登录与社交数据主要走原生接口；旧网页入口只在实验/兼容场景保留。

## 三、UI 设计规范

- `common/Theme.ets` 提供跟随主题的页面与浮层配色、封面上的文字与遮罩，以及恒暗媒体查看器配色。
- 圆角 12，卡片内边距 16，页面左右 20，控件间距 12/14。
- 状态用文字条统一展示（notice/错误/后台任务），避免弹窗打断通话。
- 底部导航在普通页面占用 62 vp。独立账号页显示迷你通话条时占用 110 vp。手机文字频道将导航高度释放给聊天。页面正文随剩余高度布局。
- `common/WindowSafeArea.ets` 由主窗口维护系统栏、导航指示条、挖孔、软键盘与 2in1 标题按钮的几何状态。ArkUI 负责系统栏与键盘避让，页面按需补齐左右挖孔并延展背景。自绘桌面标题栏及聊天覆盖层使用同一组三键坐标。
- `common/LayoutBreakpoints.ets` 从安全区的可用宽度、高度和设备类型解析布局。手机使用单栏 `Navigation`，平板在 640 vp 启用双栏，2in1 在 600 vp 显示频道栏，840 vp 起展开域轨。低于 360 vp 的桌面优先压缩控制条和封面高度。
- `common/WorkspaceShortcuts.ets` 处理物理键的组合和连发，页面根据焦点及浮层决定是否处理。通话快捷键与按钮共用 `VoiceSessionController`。

## 四、状态与关键流程

登录：登录页提供三种原生方式：
- 官方扫码登录：`QrLoginPanel` 通过 `OopzSession` 的扫码登录流程轮询并接受确认结果。
- 短信验证码登录：`SmsLoginPanel` 发送验证码并调用 `OopzSession.loginBySms()`。
- 手机号/密码登录：`OopzSession.login()`（RSA-OAEP 加密 + 客户端签名）。

三种方式成功后均得到 `device_id/person_uid/jwt_token/private_key` → `OopzCredStore.saveCred()`（Asset Store）→ 加载域。退出登录时清除会话与本机草稿缓存。
选房：`areas()` → `channels(areaId)` → `enter(areaId, channelId)` 返回 `{appId, channel(roomId), uid(pid), token(supplierSign)}` → 声网 `NativeRtcCall.start()`。
保活：20s 周期 `refresh()`（重新 enter 续期）→ `renewToken()`。
退房：`leave()` → DELETE removeFromChannel；释放 RTC 与长时任务。
后台：`VoiceBackgroundTest` 用 `audioPlayback,audioRecording` 模式申请长时任务（手机端验证锁屏/切后台音频不断）。

## 五、测试策略（按设备分工）

- **鸿蒙 PC（arm64）**：只验证「登录 → 读域 → 选频道 → 进房 → 前台双向语音」。已验证通过（peers=1、tx/rx 均有码率）。
- **手机（arm64）**：验证「切后台 / 熄屏锁屏 / 最小化后音频不断」。电脑上锁屏语义不同，不作为判据。
- 窗口、键鼠、主题和语音后台的回归步骤见 [多端回归验收矩阵](VERIFICATION_MATRIX.md)。

## 六、实施阶段

1. 阶段一：主题、AppStore 骨架、底部导航、「我的」页；语音页接入底部导航保持现有通话逻辑。（已完成）
2. 阶段二：登录页独立与扫码/短信/密码登录、域/频道列表组件化、文字聊天体验收口。（已完成）
3. 阶段三：设置/权限引导、错误码文案、日志与诊断页、手机端后台回归脚本。（持续完善）
