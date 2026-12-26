# 社区模块接线与验证边界

发现、搜索域和未读提及的请求以 2026-12-26 网页版核实结果为准。自动化自检只用本地样本和模拟请求。

## 已核实的现有接口

- `OopzSession` 沿用当前账号的签名请求，以下三个接口明确使用 `https://gateway.oopz.cn`。
- `GET /discovery/v3/home?needTop=1&areaCount=20&tagGameId=0` 返回 `data.lobby.list`、`data.hotArea.list` 和 `data.hotTagGameList`。分类使用返回的游戏 ID，全部使用 0。
- `POST /uni/search/v1/cross` 只发送裁去首尾空白的 `keyword` 与 `searchType: 0`。读取 `data.areas` 中的 `id/name/code/banner`，不要求头像、简介和统计字段存在。
- `POST /im/session/v1/areasMentionUnread` 只发送 `{ areas: [...] }`。订阅列表加载后异步读取一次，最多 100 个域，不轮询、不写已读。**返回结构仍需样本确认**，暂时只识别 `data` 中以请求域 ID 为键、值为正安全整数的计数。未知结构、失败、账号切换都不显示角标。
- `entry/src/main/ets/components/ChatMessageDataSource.ets` 已导出 `isChatImage(attachment)`，`MessageSearch` 直接复用该规则，不再复制图片扩展名判断。
- `entry/src/main/ets/store/AppStore.ets` 的未读状态在内存中保存；`UnreadPersistence` 已接入账号恢复、新消息、已读与退出登录流程。
- `entry/src/main/ets/oopz/OopzInvite.ets` 的邀请解析不依赖服务端接口；加入适配器只保留契约，不包含 URL。

## 已完成的接线

### 发现与搜索域

`NativeVoice` 在手机复用单栏 Navigation，宽屏在频道旁展示 `DiscoveryPanel`，无域轨的分栏窗口从标题栏进入。关键词限 64 字，输入防抖 320 毫秒。新请求、页面卸载和切换账号会使旧响应失效。图片只接受 HTTPS。

只用当前账号订阅的 `areaId` 判断是否可进入，域号相同不代表已加入。陌生域仅显示已有资料和复制 ID 操作。`AreaJoinAdapter` 是首次加入的扩展点，未配置实现只报错。禁止用已加入域的进入操作尝试首次加入。

### 未读持久化（已接入 AppStore）

`AppStore.bind` 初始化 `UnreadPersistence`。账号恢复、密码登录、短信登录、扫码登录和种子登录成功后，按 `personUid` 读取持久化未读状态并恢复频道未读标记；收到他人新消息时先写入内存未读再持久化；`markChatRead` 在记录已读时同步持久化最近消息时间戳与消息 ID；退出登录前清理当前 `personUid` 的持久化记录。`NativeVoice` 在会话恢复后同步未读频道列表。

持久化键带有经过 `encodeURIComponent` 的 `personUid` 前缀，单账号最多保留 256 个频道。`MemoryUnreadStorage` 是不依赖设备的 mock 实现。重复的最新消息 ID 不会重复增加计数，清理账号会删除整条账号记录。

### 消息搜索（已接入本地搜索）

`searchMessages(messages, query, selfUid)` 对当前已加载消息返回 `messageId`、原列表中的 `scrollIndex`、发送者、时间和高亮片段。`NativeVoice` 聊天页头部新增搜索入口，展开后只搜索当前频道已加载消息，结果点击后按 `messageId` 定位并在时间线中滚动到对应消息；不请求任何服务端搜索接口。

服务端搜索只保留 `ServerSearchAdapter` 数据契约。`UnconfiguredServerSearchAdapter` 会明确报错。

### @提及（界面与本地高亮）

1. 输入 @ 或点击手机「+」面板、宽屏标题栏的 @ 按钮，候选浮在时间线上。保留原输入行宽度和底部安全区。
2. `ChatMentionPicker` 复用当前域频道成员与个人资料缓存，按需从 `/area/v3/members` 每页加载 50 人，再用 `ensurePersons` 补资料。最多查前 1000 人，按已加载成员本地过滤。全体成员需要 `MENTION_ALL`，二次确认时刷新权限，失败拒绝插入。
3. `pickMention` 在光标位置插入普通文本 `@uid` 或 `@全体成员`。正文限 4000 个 UTF-16 码元，最多记录 100 个 UID。草稿按域与频道隔离，编辑和发送时清理已删除的提及，退出登录清空。
4. `ChatMessageDataSource` 用 `splitMentionRuns` 拆分提及与表情，`ChatMessageRow` 使用主题强调色加粗显示。没有可用元数据时按文本边界高亮，避免误判邮件地址。高亮不代表已发通知，也不生成角标。

### 域邀请（保持纯逻辑导出，未接服务端加入接口）

`parseInvite` 接受纯邀请码和 `oopz.cn` 子域下的 `/invite`、`/invitation`、`/join`、`/i` 路径，以及 `code`、`invite`、`inviteCode`、`invitationCode` 查询字段。输入长度、字符集、域名和控制字符均经过校验。`oopz://` 深链必须显式带 `oopz.cn` 或其子域 host，`oopz://invite/...` 这类无合法 host 的写法会拒绝。

`InviteJoinAdapter` 只定义 `{ code, areaId? }` 请求和结果契约，`UnconfiguredInviteJoinAdapter` 明确提示“域邀请加入接口尚未核实，请先完成官方协议抓包验证”，没有硬编码假 endpoint。

## 待官方网页端抓包验证项（验证前禁止发送）

- **服务端消息搜索**：搜索 URL、请求字段、游标/分页和返回结构均未验证。接入前不得编造 endpoint 或请求体，继续使用本地已加载消息搜索。
- **@提及发送** 已确认 `/im/session/v2/sendGimMessage` 的 `mentionList` 和 `isMentionAll` 字段名。待抓真实发送包确认列表元素结构、文本编码和全体成员权限语义。`OopzChatSendOptions.mentions` 只提供本地显示信息，`VERIFIED_MENTION_PAYLOAD` 保持关闭，线上始终发送空数组和 false。核实后须按真实格式调整序列化及自检。
- **成员搜索与邀请** `/search/mentionMembers`、`/uni/invite/v1/details`、`/uni/invite/v1/generate` 的参数和首次入域接口仍待核实。当前没有发起这些请求。

## 自检与边界

执行 `node tools/community-self-test.mjs`、`node tools/p2-self-test.mjs` 和 `node tools/hm-continuation-self-test.mjs`。未设置 `DEVECO_SDK_HOME` 时脚本使用 `tools` 下安装的 TypeScript，CI 中由 `npm install --prefix tools --no-save --no-package-lock --ignore-scripts typescript@5.4.5` 提供。覆盖接口路径与请求体、异常数据降级、域预览边界、账号切换、只读角标、提及权限与插入、表情混排、草稿隔离和发送开关。

设备回归需检查手机键盘与底栏、640 vp 平板双栏、2in1 窗口切换、浅深色、搜索切换与返回、复制 ID、已加入域跳转、成员权限变更及切频道草稿恢复。
