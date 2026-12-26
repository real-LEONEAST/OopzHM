# 线 2 社区模块接线方案

本文件对应 `track2-community` 分支（已同步 `origin/main` 合并线 1 与线 3 后的基线）。四个模块已通过自检，并完成了当前可核实的接线范围。

## 已核实的现有接口

- `entry/src/main/ets/oopz/OopzSession.ets` 的 `OopzChatSendOptions` 目前只包含客户端消息 ID、引用和图片。
- 线 1 合入后的发送 `message` 负载中，`isMentionAll`、`mentionList` 仍固定为 `false` 和空数组。社区模块没有修改这个行为。
- `entry/src/main/ets/components/ChatMessageDataSource.ets` 已导出 `isChatImage(attachment)`，`MessageSearch` 直接复用该规则，不再复制图片扩展名判断。
- `entry/src/main/ets/store/AppStore.ets` 的未读状态在内存中保存；`UnreadPersistence` 已接入账号恢复、新消息、已读与退出登录流程。
- `entry/src/main/ets/oopz/OopzInvite.ets` 的邀请解析不依赖服务端接口；加入适配器只保留契约，不包含 URL。

## 已完成的接线

### 未读持久化（已接入 AppStore）

`AppStore.bind` 初始化 `UnreadPersistence`。账号恢复、密码登录、短信登录、扫码登录和种子登录成功后，按 `personUid` 读取持久化未读状态并恢复频道未读标记；收到他人新消息时先写入内存未读再持久化；`markChatRead` 在记录已读时同步持久化最近消息时间戳与消息 ID；退出登录前清理当前 `personUid` 的持久化记录。`NativeVoice` 在会话恢复后同步未读频道列表。

持久化键带有经过 `encodeURIComponent` 的 `personUid` 前缀，单账号最多保留 256 个频道。`MemoryUnreadStorage` 是不依赖设备的 mock 实现。重复的最新消息 ID 不会重复增加计数，清理账号会删除整条账号记录。

### 消息搜索（已接入本地搜索）

`searchMessages(messages, query, selfUid)` 对当前已加载消息返回 `messageId`、原列表中的 `scrollIndex`、发送者、时间和高亮片段。`NativeVoice` 聊天页头部新增搜索入口，展开后只搜索当前频道已加载消息，结果点击后按 `messageId` 定位并在时间线中滚动到对应消息；不请求任何服务端搜索接口。

服务端搜索只保留 `ServerSearchAdapter` 数据契约。`UnconfiguredServerSearchAdapter` 会明确报错。

### @提及（保持纯逻辑导出，未接服务端 payload）

1. 输入框变更时调用 `detectMentionTrigger(text, cursor)`。
2. 用 `filterMentionCandidates(members, trigger.query, { canMentionAll })` 展示候选。
3. 选中候选后用 `insertMention(draft, candidate, cursor)`，发送前再调用 `sanitizeMentionDraft`，避免删除文本后遗留无效 UID。
4. 展示层使用 `splitMentionRuns(content, mentionList, isMentionAll)`。`isMention` 和 `mentionUid` 可用于高亮，普通文本仍可交给现有 `ChatTextRun` 渲染。

### 域邀请（保持纯逻辑导出，未接服务端加入接口）

`parseInvite` 接受纯邀请码和 `oopz.cn` 子域下的 `/invite`、`/invitation`、`/join`、`/i` 路径，以及 `code`、`invite`、`inviteCode`、`invitationCode` 查询字段。输入长度、字符集、域名和控制字符均经过校验。`oopz://` 深链必须显式带 `oopz.cn` 或其子域 host，`oopz://invite/...` 这类无合法 host 的写法会拒绝。

`InviteJoinAdapter` 只定义 `{ code, areaId? }` 请求和结果契约，`UnconfiguredInviteJoinAdapter` 明确提示“域邀请加入接口尚未核实，请先完成官方协议抓包验证”，没有硬编码假 endpoint。

## 待官方网页端抓包验证项（验证前禁止发送）

- **服务端消息搜索**：搜索 URL、请求字段、游标/分页和返回结构均未验证。接入前不得编造 endpoint 或请求体，继续使用本地已加载消息搜索。
- **@提及服务端编码**：网页端发送消息时 `mentionList`、`isMentionAll` 的真实字段名、`@uid`/`@全体成员` 的文本编码和权限校验尚未抓包确认。确认前不要把 `OopzMentions` 的输出写入 `SendMessagePayload`，也不要修改现有发送负载。
- **域邀请/加入接口**：仓库检索未发现 Oopz 域邀请或加入 API 或协议字段。完成官方抓包后，在独立适配器中实现 `InviteJoinAdapter`，不要修改解析器的安全校验。

## 自检与边界

执行 `node tools/community-self-test.mjs`；未设置 `DEVECO_SDK_HOME` 时脚本会回退到 `tools` 下安装的 `typescript`，CI 中由 `npm install --prefix tools --no-save --no-package-lock --ignore-scripts typescript@5.4.5` 提供。脚本按 `tools/p2-self-test.mjs` 使用 `ts.transpileModule` 和 VM 载入模块，覆盖账号隔离、并发写入、重复未读、256 频道上限、删除 mention 清理、全体成员权限、图片/引用/@我过滤、稳定消息 ID、无效域名和未配置加入适配器。
