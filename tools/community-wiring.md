# 社区模块接线与验证边界

社区接口以 2026-12-26 网页版实测为准。自动化自检使用本地样本和模拟请求，不会创建邀请、改变真实账号的订阅或发出消息。

## 已核实的现有接口

- `OopzSession` 沿用当前账号的签名请求。发现、域搜索、邀请、查找、加退域、提及候选和只读角标使用 `https://gateway.oopz.cn`。请求日志省略查询串。
- `GET /discovery/v3/home?needTop=1&areaCount=20&tagGameId=0` 返回 `data.lobby.list`、`data.hotArea.list` 和 `data.hotTagGameList`。分类使用返回的游戏 ID，全部使用 0。
- `POST /uni/search/v1/cross` 只发送裁去首尾空白的 `keyword` 与 `searchType: 0`。读取 `data.areas` 中的 `id/name/code/banner`，不要求头像、简介和统计字段存在。
- `POST /im/session/v1/areasMentionUnread` 只发送 `{ areas: [...] }`。订阅列表加载后异步读取一次，最多 100 个域，不轮询、不写已读。**返回结构仍需样本确认**，暂时只识别 `data` 中以请求域 ID 为键、值为正安全整数的计数。未知结构、失败、账号切换都不显示角标。
- `entry/src/main/ets/components/ChatMessageDataSource.ets` 已导出 `isChatImage(attachment)`，`MessageSearch` 直接复用该规则，不再复制图片扩展名判断。
- `entry/src/main/ets/store/AppStore.ets` 的未读状态在内存中保存；`UnreadPersistence` 已接入账号恢复、新消息、已读与退出登录流程。

## 已完成的接线

### 发现与搜索域

`NativeVoice` 在手机复用单栏 Navigation，宽屏在频道旁展示 `DiscoveryPanel`，无域轨的分栏窗口从标题栏进入。关键词限 64 字，输入防抖 320 毫秒。新请求、页面卸载和切换账号会使旧响应失效。图片只接受 HTTPS。

订阅匹配只比较 `areaId`。发现页和搜索结果中的陌生域先显示资料，可复制 ID，点击「加入该域」才提交。已加入的域可直接进入。域轨底部加号与发现页「通过域 ID 或邀请链接加入域」打开同一个查找表单。取消或改写输入会使旧响应失效。

### 邀请与加退域

1. 从当前域标题菜单选择「邀请其他人」，调用 `POST /uni/invite/v1/generate?area=<id>&channel=&talkRoomId=`，正文为 `{area, channel: "", talkRoomId: ""}`。校验 `data.url` 后弹窗展示并提供复制。普通成员和管理员使用相同流程，域限制由服务端判断。
2. `OopzInvite.parseInvite` 仅接受纯域 ID 或 `https://oopz.cn/i/<六位短码>`。拒绝用户信息、反斜杠、空白、控制字符、子域、端口、查询串和片段。只把提取的值交给 `GET /client/v1/area/v1/find?code=<值>&isInviteCode=<布尔值>`，纯域 ID 传 false，链接传 true。只有对象中的非空字符串 `data.id` 能作为入域目标，允许 `data.code` 为空。HTTP 200 且 `status: true, data: true` 仍按未找到处理。
3. 发现页进入和首次加入都调用 `POST /client/v1/area/v1/enter?area=<id>&recover=false`，正文为 `{area, recover: false}`。成功响应中的 `data.joined` 表示此前是否已加入，false 和 true 均成功。依次请求频道、`/area/v3/info`、`/area/v3/members` 与订阅列表，更新 WebSocket 订阅。订阅列表同步延迟时保留目标 ID，若域信息明确未订阅且列表也没有该域则提示用户。仍在原发现页时选中目标域和可用频道。
4. 从域标题菜单选择「退出域」，域主或该域通话中的用户会得到提示。二次确认后调用 `DELETE /client/v1/area/v1/quit?area=<id>`。仅在 `status` 和 `data` 都为 true 时移除域，清理草稿、频道、消息、成员和未读状态，切换到相邻域。退出最后一个域后显示发现页。旧会话与已退出域的延迟消息不会重建未读。新未读记录带域 ID，旧记录按已知频道 ID 清理。

### 未读持久化（已接入 AppStore）

`AppStore.bind` 初始化 `UnreadPersistence`。账号恢复、密码登录、短信登录、扫码登录和种子登录成功后，按 `personUid` 读取持久化未读状态并恢复频道未读标记；收到他人新消息时先写入内存未读再持久化；`markChatRead` 在记录已读时同步持久化最近消息时间戳与消息 ID；退出登录前清理当前 `personUid` 的持久化记录。`NativeVoice` 在会话恢复后同步未读频道列表。

持久化键带有经过 `encodeURIComponent` 的 `personUid` 前缀，单账号最多保留 256 个频道。`MemoryUnreadStorage` 是不依赖设备的 mock 实现。重复的最新消息 ID 不会重复增加计数，清理账号会删除整条账号记录。

### 消息搜索（已接入本地搜索）

`searchMessages(messages, query, selfUid)` 对当前已加载消息返回 `messageId`、原列表中的 `scrollIndex`、发送者、时间和高亮片段。`NativeVoice` 聊天页头部新增搜索入口，展开后只搜索当前频道已加载消息，结果点击后按 `messageId` 定位并在时间线中滚动到对应消息；不请求任何服务端搜索接口。

服务端搜索只保留 `ServerSearchAdapter` 数据契约。`UnconfiguredServerSearchAdapter` 会明确报错。

### @提及

1. 输入 @ 或点击手机「+」面板、宽屏标题栏的 @ 按钮，候选浮在时间线上。保留原输入行宽度和底部安全区。
2. `ChatMentionPicker` 先按已加载成员过滤，再防抖 280 毫秒请求 `GET /area/v3/search/mentionMembers?area=<id>&channel=<id>&keyword=<关键词>&page=1`。从 `data.members` 取 UID，复用 `ensurePersons` 和用户昵称缓存，按 UID 合并本地候选。旧查询结果与过期的资料请求会被丢弃。失败时保留本地结果和原有的分页加载。
3. 草稿保存可读的 `@显示名` 和对应的文字范围、UID。删改某个标签只撤销该处绑定，同名成员独立处理。正文限 4000 个 UTF-16 码元、100 个不同 UID。全体提及需二次确认，插入和发送前都刷新 `MENTION_ALL` 权限。手输普通文字不会创建绑定，直接输入保留标记会提示使用候选。
4. `POST /im/session/v2/sendGimMessage?a=<域>&c=<频道>` 使用 `(met)<uid>(met)`，每个不同 UID 对应一个 `{person, isBot: false, botType: "", offset: -1}`。全体使用 `(met)All(met)` 与 `isMentionAll: true`。沿用原有的回复、图片、客户端消息 ID 和重试逻辑。
5. 历史和实时消息共用 `parseChatMessageRaw`。正文高亮已解析的提及，引用、复制、搜索也显示可读文字。全体显示为 `@全体成员`，缺少资料的用户显示为 `@成员`。不根据正文写入服务端未读状态。

## 待官方网页端抓包验证项（验证前禁止发送）

- **服务端消息搜索**：搜索 URL、请求字段、游标/分页和返回结构均未验证。接入前不得编造 endpoint 或请求体，继续使用本地已加载消息搜索。
- **未读提及** 的响应结构仍待样本确认，维持现有只读容错逻辑。

## 自检与边界

执行 `node tools/community-self-test.mjs`、`node tools/p2-self-test.mjs` 和 `node tools/hm-continuation-self-test.mjs`。未设置 `DEVECO_SDK_HOME` 时脚本使用 `tools` 下安装的 TypeScript，CI 中由 `npm install --prefix tools --no-save --no-package-lock --ignore-scripts typescript@5.4.5` 提供。覆盖请求路径与正文、无效邀请、两种入域结果、退域清理、延迟响应、账号切换、只读角标、提及编解码、权限、表情混排、草稿隔离、图片与回复。

设备回归需检查手机键盘与底栏、640 vp 平板双栏、2in1 窗口切换、浅深色、邀请复制、陌生域加入、已加入域跳转、退出最后一个域、通话保护、成员权限变更、切频道草稿恢复，以及另一端收到的提及通知和历史消息。
