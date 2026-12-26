# OopzHM

<img src="AppScope/resources/base/media/app_icon.png" alt="OopzHM 应用图标" width="96">

OopzHM 是 LEONEAST 基于 Oopz 网页版开发的第三方鸿蒙原生客户端，不是 Oopz 官方出品，与 Oopz、声网等不存在隶属、合作或背书关系。应用面向 HarmonyOS 手机、平板和鸿蒙电脑（2in1），使用 ArkTS 和 ArkUI 构建界面，通过声网鸿蒙 SDK 收发语音。

当前版本 `v0.6.0` · 包名 `com.leoneast.oopzhm` · 最低兼容 HarmonyOS 5.0.1（API 13）/ 目标 API 26

[下载](#下载) · [主要功能](#主要功能) · [界面预览](#界面预览) · [构建与运行](#构建与运行) · [反馈与声明](#反馈与声明)

## 主要功能

- **登录**：登录页支持官方扫码登录、短信验证码登录和手机号密码登录三种方式。
- **域与频道**：原生登录后浏览已加入的域、频道分组和语音频道成员。
- **文字聊天**：发送文字、表情和图片，引用回复任意成员的消息，识别并打开消息中的链接，查看频道未读提醒。草稿按频道隔离保存。手机窄屏点输入框左侧的「+」即可粘贴图片、选图或添加表情。
- **实时语音**：加入语音频道、开关麦克风、调节发送增益与成员播放音量。在支持的设备上可切换音频线路，并在后台或锁屏时保持通话。未设置通话模式时默认使用鸿蒙原生 VoIP。可在「我的」中切换模式，选择保存在本机，下次进入语音生效。原生 VoIP 初始化失败时仅本次通话回退到标准语音。
- **域管理**：按账号在域内的权限管理成员、频道和频道分组。

## 界面预览

语音频道在手机上使用独立通话页，鸿蒙电脑同时显示域、频道和成员。

![参照鸿蒙手机和电脑实机画面重绘的语音频道](docs/images/voice-preview.png)

手机与鸿蒙电脑的文字频道，包含消息、图片和通话状态。

![手机与鸿蒙电脑的文字频道界面示意](docs/images/chat-preview.png)

鸿蒙电脑可在当前窗口查看域管理，同时保留频道列表和通话控制。

![鸿蒙电脑域管理界面示意](docs/images/domain-management-preview.png)

语音频道图按本地运行截图重绘，所有插图均使用演示域、昵称、头像和消息。

## 下载

当前版本为 `v0.6.0`（`versionCode` `600`），应用包名为 `com.leoneast.oopzhm`，支持 `phone`、`tablet` 和 `2in1`。

| 渠道 | 入口 | 说明 |
| --- | --- | --- |
| HAP Store | [应用详情页](https://www.sydxky.cn/detail.php?id=1358) | 适合直接查看版本信息与获取安装包 |
| GitHub Releases | [Releases 页面](https://github.com/real-LEONEAST/OopzHM/releases) | 提供 `default` 产品的未签名 arm64 HAP（如 `OopzHM-v0.6.0-arm64-unsigned.hap`），安装前需使用适用于目标设备的签名 |
| 华为 AppGallery 邀请测试 | [邀请测试链接](https://appgallery.huawei.com/link/invite-test-wap?taskId=0e3e826e3a23af71e4bfa397812f032a) | `v0.6.0` 已提交审核，面向已登记的受邀测试者；审核与提审记录见[邀请测试准备](docs/INVITATION_TEST.md) |

注意事项：

- 从旧调试包 `dev.oopzwebtest.voice` 切换到正式包名 `com.leoneast.oopzhm` 后属于不同应用数据沙箱，旧会话和偏好不会迁移，需要重新登录。
- 公开包须按[打包与发布要求](docs/PACKAGING.md)携带已核验的客户端材料并完成产物断言；仓库内的占位文件仅用于编译检查。

## 鸿蒙原生能力

| 能力 | 应用内的使用场景 |
| --- | --- |
| ArkUI 与系统主题 | 手机使用逐页导航，鸿蒙电脑使用多栏布局。浅色和深色可跟随系统或手动选择，支持沉浸光感材质的设备可在弹层使用系统材质。 |
| 通话长时任务 | 通话时按系统规则申请后台任务，用于切到后台或锁屏后继续语音，可从系统任务通知结束通话。 |
| 系统音频设备选择 | 通过 AVSessionKit 和 AudioKit 接入系统音频设备选择，查看当前输入和输出。听筒、蓝牙、星闪及跨设备音频的可用性由系统和设备决定。 |
| 图片来源选择 | 文字频道可调用系统相册选图，电脑端还可从文件选择器选图，也可通过粘贴控件读取剪贴板图片。 |
| 智感握姿 | 支持握持感知的手机可根据左右手握持调整底部操作区。 |
| 鸿蒙电脑托盘 | 支持系统托盘的设备可把应用最小化到托盘，从托盘恢复窗口或控制通话。 |
| 本机会话存储 | 登录会话优先保存到系统 Asset Store，退出账号时清除会话。 |

工程声明最低兼容 HarmonyOS 5.0.1（API 13），目标 SDK 为 26.0.0（API 26）。各项系统能力的实际可用范围取决于设备形态、系统版本和权限授权。

## 构建与运行

1. 使用 DevEco Studio 打开仓库根目录（工程根与仓库根是同一层），安装 HarmonyOS SDK 26.0.0。
2. 按[首次检出说明](docs/BUILD.md#从-git-新检出后准备构建)从 `build-profile.template.json5` 和 `OopzKeyMaterial.ets.example` 准备本机配置，再同步依赖或运行 `ohpm install --all`。
3. 选择 `default` 产品并配置适用于目标设备的调试签名，运行到 arm64 真机。命令行构建与签名步骤见[真机安装说明](docs/BUILD.md#安装到真机)。

构建输出位于 `entry/build/default/outputs/default/`。准备打发布包时请先阅读[打包与发布要求](docs/PACKAGING.md)。

从旧目录结构（工程在 `harmonyos/` 子目录）迁移工作环境时，请在 DevEco Studio 中关闭旧窗口并重新打开仓库根目录，再重新准备本机配置。

## 反馈与声明

- **问题反馈与功能建议**：请通过 [GitHub Issues](https://github.com/real-LEONEAST/OopzHM/issues) 选择对应模板提交。反馈时请勿粘贴密码、验证码、token、Cookie、私钥或完整会话凭据。
- **隐私与协议**：应用内可在登录页和账号页查看[隐私政策](https://real-LEONEAST.github.io/OopzHM/legal/privacy.html)和[用户协议](https://real-LEONEAST.github.io/OopzHM/legal/user-agreement.html)，两页源码位于 [`docs/legal/`](docs/legal/)，由 GitHub Pages 从 `docs/` 发布。邀请测试版本同时使用华为 AppGallery 托管的隐私政策。
- **第三方声明与联系**：OopzHM 由 LEONEAST 独立开发，与 Oopz、声网无隶属、合作或背书关系。项目说明主页见 [OopzHM 主页](https://real-LEONEAST.github.io/OopzHM/)，账号与隐私相关事宜可联系 `xuyusennuaa@gmail.com`。

## 工程入口

| 路径 | 内容 |
| --- | --- |
| [AppScope](AppScope/) | 应用级配置与图标资源 |
| [entry/src/main/ets](entry/src/main/ets/) | ArkUI 页面、Oopz 会话和语音逻辑 |
| [tools](tools/) | Node 联调与逻辑自检工具 |
| [docs](docs/) | 构建说明、打包要求、邀请测试记录、法务页面与架构文档 |

开发分支、PR 和回归要求见[开发协作说明](AGENTS.md)。
