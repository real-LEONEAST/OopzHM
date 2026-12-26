# 线 2 社区模块接线方案

本文件对应 `track2-community` 基线 `9fe5305`。四个模块都是独立的纯逻辑入口，当前没有改动 `AppStore.ets`、`OopzSession.ets`、`NativeVoice.ets`、`ChatMessageRow.ets`、`README.md`、`docs/` 或 `.github/`。

## 已核实的现有接口

- `entry/src/main/ets/oopz/OopzSession.ets:106-110` 的 `OopzChatSendOptions` 目前只包含客户端消息 ID、引用和图片。
- 线 1 合入后的 `entry/src/main/ets/oopz/OopzSession.ets:1275-1306` 是发送 `message` 负载，其中 `isMentionAll`、`mentionList` 在 `1297-1298` 固定为 `false` 和空数组。社区模块没有修改这个行为。
- `entry/src/main/ets/store/AppStore.ets:651-666` 是页面发送消息的入口。接线时在调用前使用 `insertMention`/`sanitizeMentionDraft` 的返回值，把返回的文本传入现有发送方法，并由线 1 在共享接口变更中把 `mentionList`、`isMentionAll` 透传至 `SendMessagePayload`。
- `entry/src/main/ets/oopz/OopzAreaAdmin.ets:17` 已声明 `OopzPrivilege.MENTION_ALL`。页面筛选 `@全体成员` 时应以当前区域权限数据判断，不能只依据候选成员数量。
- `entry/src/main/ets/components/ChatMessageDataSource.ets:9-12` 的 `ChatTextRun` 只有 `text` 和 `oopzEmoji`。`splitMentionRuns` 返回带 mention 元数据的通用 run，页面可以按 run 生成 Span，同时保留现有 `ChatTextRun` 的 emoji 拆分流程。
- `entry/src/main/ets/store/AppStore.ets:702-708` 的未读状态目前只在内存中保存。`UnreadPersistence` 可在账号恢复成功后 `list(personUid)`，在收到消息后 `recordUnread`，进入频道后 `markRead`，退出账号时 `clearPerson`。

## 模块接线

### 未读持久化

```ts
const persistence = await UnreadPersistence.fromContext(this.context);
await persistence.recordUnread(personUid, channelId, messageId, timestampMs);
await persistence.markRead(personUid, channelId, lastReadTimestampMs, lastReadMessageId);
```

持久化键带有经过 `encodeURIComponent` 的 `personUid` 前缀，单账号最多保留 256 个频道。`MemoryUnreadStorage` 是不依赖设备的 mock 实现。重复的最新消息 ID 不会重复增加计数，清理账号会删除整条账号记录。

### @提及

1. 输入框变更时调用 `detectMentionTrigger(text, cursor)`。
2. 用 `filterMentionCandidates(members, trigger.query, { canMentionAll })` 展示候选。
3. 选中候选后用 `insertMention(draft, candidate, cursor)`，发送前再调用 `sanitizeMentionDraft`，避免删除文本后遗留无效 UID。
4. 发送负载采用返回的 `text`、`mentionList` 与 `isMentionAll`。本模块使用 `@uid` 和 `@全体成员` 作为规范化 token。当前仓库没有网页端抓包或协议文档证明其它文本编码，上线前需用官方网页端确认 token 是否与此约定一致。
5. 展示层使用 `splitMentionRuns(content, mentionList, isMentionAll)`。`isMention` 和 `mentionUid` 可用于高亮，普通文本仍可交给现有 `ChatTextRun` 渲染。

### 消息搜索

`searchMessages(messages, query, selfUid)` 对当前已加载消息返回 `messageId`、原列表中的 `scrollIndex`、发送者、时间和高亮片段。将 `scrollIndex` 传给 `ChatMessageDataSource` 的 `getData`/`indexOf` 适配滚动定位，定位后以 `messageId` 做稳定键。图片判定接线时应复用线 1 的 `isChatImage` 规则，包含空 URL、空类型时的图片扩展名和排除 PDF。`@我` 识别 `@uid` 与 `@全体成员`，边界逻辑复用 `OopzMentions`。

服务端搜索只保留 `ServerSearchAdapter` 数据契约。`UnconfiguredServerSearchAdapter` 会明确报错，仓库当前没有经过验证的搜索 URL，因此接线时禁止直接补写 endpoint。

### 域邀请

`parseInvite` 接受纯邀请码和 `oopz.cn` 子域下的 `/invite`、`/invitation`、`/join`、`/i` 路径，以及 `code`、`invite`、`inviteCode`、`invitationCode` 查询字段。输入长度、字符集、域名和控制字符均经过校验。`oopz://` 深链必须显式带 `oopz.cn` 或其子域 host，`oopz://invite/...` 这类无合法 host 的写法会拒绝。

仓库检索未发现 Oopz 域邀请/加入 API 或协议字段。`InviteJoinAdapter` 只定义 `{ code, areaId? }` 请求和结果契约，`UnconfiguredInviteJoinAdapter` 明确提示“域邀请加入接口尚未核实，请先完成官方协议抓包验证”，没有硬编码假 endpoint。完成官方抓包后再在独立适配器中实现，不要修改解析器的安全校验。

## 自检与边界

执行 `node tools/community-self-test.mjs`。脚本按 `tools/p2-self-test.mjs` 使用 `ts.transpileModule` 和 VM 载入四个 ArkTS 模块，不依赖 Node 原生类型剥离选项，覆盖账号隔离、并发写入、重复未读、256 频道上限、删除 mention 清理、全体成员权限、图片/引用/@我过滤、稳定消息 ID、无效域名和未配置加入适配器。
