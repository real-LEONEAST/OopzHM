import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';
import { assertPageOrder, pageMethods, pageMethodSource } from './native-page-test.mjs';

const requireFromHere = createRequire(import.meta.url);
function loadTypeScript() {
  const sdk = process.env.DEVECO_SDK_HOME;
  if (sdk && existsSync(join(sdk, 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader',
    'node_modules', 'typescript', 'lib', 'typescript.js'))) {
    return requireFromHere(join(sdk, 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader',
      'node_modules', 'typescript', 'lib', 'typescript.js'));
  }
  try {
    return requireFromHere('typescript');
  } catch {
    assert.fail('请将 DEVECO_SDK_HOME 指向 DevEco Studio 的 sdk 目录，或在 tools 目录安装 typescript（npm install --prefix tools --no-save typescript）');
  }
}
const ts = loadTypeScript();
const sources = fileURLToPath(new URL('../entry/src/main/ets/', import.meta.url));

function runtime(mocks) {
  const cache = new Map();
  const context = createContext({
    console, setTimeout, clearTimeout, setInterval, clearInterval, Date,
    Observed: (model) => model,
    ...mocks
  });

  function load(name) {
    if (Object.hasOwn(mocks, name)) return mocks[name];
    if (cache.has(name)) return cache.get(name).exports;
    assert.ok(!name.startsWith('@'), `Missing mock for ${name}`);
    const file = join(sources, name + '.ets');
    const compiled = ts.transpileModule(readFileSync(file, 'utf8'), {
      fileName: name + '.ts', reportDiagnostics: true,
      compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS, experimentalDecorators: true }
    });
    assert.equal(compiled.diagnostics.length, 0, `TypeScript diagnostics for ${name}`);
    const module = { exports: {} };
    cache.set(name, module);
    const evaluate = new Script(`(function (require, module, exports) { ${compiled.outputText}\n})`, { filename: file });
    evaluate.runInContext(context)((importName) => load(importName.startsWith('.')
      ? normalize(join(dirname(name), importName)).replaceAll('\\', '/') : importName), module, module.exports);
    return module.exports;
  }
  return { load };
}

const preferencesMock = {
  preferences: { getPreferences: async () => ({
    get: async (_key, fallback) => fallback,
    put: async () => {}, delete: async () => {}, flush: async () => {}
  }) }
};
const { load } = runtime({
  '@kit.ArkData': preferencesMock,
  '@kit.AbilityKit': {},
  'oopz/OopzSession': {
    chatClientMessageKey: (message) => message.clientMessageId || '',
    toChatReference: () => undefined
  }
});
const U = load('store/UnreadPersistence');
const M = load('oopz/OopzMentions');
const S = load('oopz/MessageSearch');
const I = load('oopz/OopzInvite');
const D = load('oopz/OopzDiscovery');

async function testChatRobots() {
  const { OopzAreaAdmin, RoleCard, Lottery } = load('oopz/OopzAreaAdmin');
  const calls = [];
  let response;
  const admin = new OopzAreaAdmin({
    async signedRequestJson(path, method, body) {
      calls.push([method, path, body && JSON.parse(body)]);
      return response;
    }
  });
  const role = { roleID: 10382534, name: '组队', description: '', owned: false, sort: 97 };
  response = { status: true, data: { roles: [null, {}, role, role, { roleID: 5, name: '活动' }] } };
  const roles = await admin.getGrantableRoles('a&b');
  assert.deepEqual(Array.from(roles, r => [r.roleId, r.name]), [[10382534, '组队'], [5, '活动']]);
  assert.deepEqual(calls.pop(), ['GET', '/area/v3/role/canGiveList?area=a%26b', undefined]);
  response = { status: true, data: { roles: [] } };
  assert.equal((await admin.getGrantableRoles('a')).length, 0);
  for (const data of [null, {}, { roles: {} }, { roles: [null, 42, { roleID: 1, name: ' ' },
    ...['1', 0, -2, 1.2, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1].map(roleID => ({ ...role, roleID }))] }]) {
    response = { status: true, data };
    await assert.rejects(admin.getGrantableRoles('a'), /格式异常/);
  }
  response = { status: false, data: { roles: [role] }, message: '无权发放' };
  await assert.rejects(admin.getGrantableRoles('a'), /无权发放/);

  const send = payload => admin.sendChatRobot('a', 'c', payload);
  const full = '名'.repeat(20);
  const long = full + '字';
  const roleAck = { status: true, code: 'SCC.001.00030', error: null, data: null };
  const lotteryAck = { ...roleAck, code: 'SCC.007.00001' };
  response = roleAck;
  await send(new RoleCard(10382534, full));
  assert.deepEqual(calls.pop(), ['POST', '/area/v3/role/robotSendRole',
    { area: 'a', channel: 'c', role: 10382534, notice: full }]);
  await send(new RoleCard(1));
  assert.deepEqual(calls.pop()[2], { area: 'a', channel: 'c', role: 1 });
  for (const id of ['1', 0, -1, NaN, Infinity, 1.5]) assert.throws(() => new RoleCard(id));
  assert.throws(() => new RoleCard(1, long), /20/);
  await assert.rejects(admin.sendChatRobot(' ', 'c', new RoleCard(1)));
  await assert.rejects(admin.sendChatRobot('a', '', new RoleCard(1)));

  const future = new Date(Date.now() + 3600123);
  const lottery = new Lottery('奖"品', full, '3', future);
  response = lotteryAck;
  await send(lottery);
  const startTime = Math.floor(future.getTime() / 1000);
  assert.deepEqual(calls.pop(), ['POST', '/robot/v1/interactions', {
    type: 'LOTTERY_ROBOT', channel: 'c', area: 'a',
    data: JSON.stringify({ activityName: '奖"品', prize: full, qty: 3, startTime })
  }]);
  assert.ok(Number.isInteger(lottery.startTime) && lottery.startTime > Date.now() / 1000);
  for (const value of ['', ' ', long]) {
    assert.throws(() => new Lottery(value, full, '1', future));
    assert.throws(() => new Lottery(full, value, '1', future));
  }
  for (const value of ['', '0', '-1', '1e3', '1.2', '0x10', ' 1', '9007199254740992']) {
    assert.throws(() => new Lottery(full, full, value, future), /正整数/);
  }
  for (const date of [new Date(0), new Date(NaN), new Date()]) {
    assert.throws(() => new Lottery(full, full, '1', date), /晚于/);
  }
  for (response of [null, {}, { status: true }, { status: false, code: 'ERR' },
    { ...roleAck, error: '拒绝' }, { ...lotteryAck, status: false }]) {
    await assert.rejects(send(new RoleCard(1)));
    await assert.rejects(send(lottery));
  }
  response = lotteryAck;
  await assert.rejects(send(new RoleCard(1)));
  response = roleAck;
  await assert.rejects(send(lottery));
  console.log('Chat robots: grantable roles, signed request bodies, lottery seconds and acknowledgements passed');
}

async function testDiscovery() {
  const lobby = {
    areaId: 'a1', areaName: '组队', areaAvatar: 'https://cdn.example/a.png', areaDesc: '周末一起玩',
    code: 12345, online: 0, subscribe: 1200, tagGameName: '游戏'
  };
  const home = D.parseDiscoveryHome({ data: {
    lobby: { list: [null, 'bad', {}, lobby, lobby, { areaId: 3, areaName: 5, online: -1, subscribe: true }] },
    hotArea: { list: [{ ...lobby, areaId: 'hot', areaAvatar: 'file://private' }] },
    hotTagGameList: [null, { id: '0', name: '全部' }, { id: 8, name: '游戏', icon: 'javascript:void(0)' },
      { id: 8, name: '重复' }, { id: 9, name: {} }]
  } });
  assert.equal(home.lobby.length, 2);
  assert.equal(home.lobby[0].code, '12345');
  assert.equal(home.lobby[0].online, 0);
  assert.equal(home.lobby[0].subscribe, 1200);
  assert.equal(home.lobby[0].description, '周末一起玩');
  assert.equal(home.lobby[0].avatar, lobby.areaAvatar);
  assert.equal(home.lobby[1].name, '3');
  assert.equal(home.lobby[1].subscribe, undefined);
  assert.equal(home.lobby[1].online, undefined);
  assert.equal(home.hot[0].avatar, '');
  assert.equal(home.games.length, 1);
  assert.equal(home.games[0].id, '8');
  assert.equal(home.games[0].icon, '');
  assert.equal(D.parseDiscoveryHome({ data: { hotArea: { list: [] } } }).lobby.length, 0);
  assert.throws(() => D.parseDiscoveryHome({ data: 'bad' }));
  assert.throws(() => D.parseCrossAreas({ status: false, data: { areas: [] } }));
  assert.throws(() => D.parseCrossAreas({ data: { areas: {} } }));
  const search = D.parseCrossAreas({ data: { areas: [
    null, [], { id: {} }, { id: '../bad' }, { id: 'x'.repeat(129) }, { id: Number.MAX_SAFE_INTEGER + 1 },
    { id: 'new', name: '新域', code: '12345', banner: 'https://cdn.example/cover' },
    { id: 'new', name: '重复域' }, { id: 'minimal' }
  ] } });
  assert.equal(search.length, 2);
  assert.equal(search[0].banner, 'https://cdn.example/cover');
  assert.equal(search[0].avatar, '');
  assert.equal(search[0].online, undefined);
  assert.equal(search[1].name, 'minimal');
  for (const value of ['https://a.cn@evil.com', 'http://a.cn', 'https:///a.cn', 'https://a.cn\\test',
    'https://a.cn/image\n', 'data:image/png', 'https://a.cn/' + 'a'.repeat(2048), false, null]) {
    assert.equal(D.discoveryImage(value), '');
  }
  const subscriptions = [{ areaId: 'a1', code: '12345' }];
  assert.equal(D.joinedArea('a1', subscriptions), subscriptions[0]);
  assert.equal(D.joinedArea(search[0].areaId, subscriptions), undefined, 'matching code does not grant access');
  const found = D.parseFoundArea({ status: true, data: {
    id: 'a1', code: '', name: '新域', avatar: lobby.areaAvatar, banner: 'file://hidden'
  } });
  assert.equal(found.areaId, 'a1');
  assert.equal(found.code, '');
  assert.equal(found.avatar, lobby.areaAvatar);
  assert.equal(found.banner, '');
  for (const data of [true, null, 'true', [], {}, { id: '' }, { id: ' ' }, { id: 123 }, { id: '../bad' }]) {
    assert.throws(() => D.parseFoundArea({ status: true, data, code: '200' }), /未找到匹配/);
  }
  assert.throws(() => D.parseFoundArea({ status: false, data: { id: 'a1' } }));
  const ids = ['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8'];
  const counts = D.parseAreasMentionUnread({ data: {
    a1: 2, a2: -1, a3: '2', a4: false, a5: 0, a6: 1.2, a7: Infinity, a8: {}, stranger: 4
  } }, ids);
  assert.equal(counts.size, 1);
  assert.equal(counts.get('a1'), 2);
  for (const raw of [null, true, 'bad', {}, { data: [] }, { data: null }, { status: false, data: { a1: 3 } }]) {
    assert.equal(D.parseAreasMentionUnread(raw, ids).size, 0);
  }
}

class DelayedStorage {
  values = new Map();
  commits = 0;
  async read(key) { await new Promise((resolve) => setTimeout(resolve, 1)); return this.values.get(key); }
  async write(key, value) { await new Promise((resolve) => setTimeout(resolve, 1)); this.values.set(key, value); }
  async remove(key) { await new Promise((resolve) => setTimeout(resolve, 1)); this.values.delete(key); }
  async commit() { await new Promise((resolve) => setTimeout(resolve, 1)); this.commits++; }
}

async function testUnread() {
  const storage = new DelayedStorage();
  const persistence = new U.UnreadPersistence(storage);
  const concurrent = [
    persistence.recordUnread('person-a', 'channel-1', 'm-1', 1000),
    persistence.recordUnread('person-a', 'channel-1', 'm-2', 1001),
    persistence.markRead('person-a', 'channel-1', 1001, 'm-2')
  ];
  await Promise.all(concurrent);
  assert.equal((await persistence.get('person-a', 'channel-1')).unreadCount, 0);
  assert.equal((await persistence.list('person-b')).length, 0);
  assert.equal(await persistence.recordUnread('person-a', 'channel-1', 'm-2', 1001), false, 'read message replay is ignored');
  const before = storage.commits;
  assert.equal(await persistence.markRead('person-a', 'channel-1', 1001, 'm-2'), false);
  assert.equal(storage.commits, before, 'unchanged markRead does not flush');

  storage.values.set('person/person-a', JSON.stringify({ channels: [null, undefined, {
    channelId: 'kept', unreadCount: 1, lastReadTimestampMs: 0, lastReadMessageId: '',
    latestMessageTimestampMs: 1, latestMessageId: 'm', updatedAtMs: 1
  }] }));
  assert.equal((await persistence.list('person-a')).length, 1, 'null records do not erase account state');
  assert.equal((await persistence.list('x'.repeat(129))).length, 0, 'oversized account key is rejected');
  assert.equal((await persistence.list('\ud800')).length, 0, 'malformed UTF-16 account key is rejected');

  for (let index = 0; index < 256; index++) {
    await persistence.recordUnread('person-cap', 'channel-' + index, 'm-' + index, index);
  }
  await persistence.markRead('person-cap', 'channel-0', 0, 'm-0');
  await persistence.recordUnread('person-cap', 'channel-256', 'm-256', 256);
  const capped = await persistence.list('person-cap');
  assert.equal(capped.length, 256);
  assert.equal(capped.some((entry) => entry.channelId === 'channel-0'), false, 'read records are evicted first');
  await persistence.clearChannel('person-cap', 'channel-1');
  assert.equal(await persistence.get('person-cap', 'channel-1'), undefined);
  await persistence.clearPerson('person-cap');
  assert.equal((await persistence.list('person-cap')).length, 0);
}

function testMentions() {
  assert.equal(M.detectMentionTrigger('你好@alice', 8).query, 'alice');
  assert.equal(M.detectMentionTrigger('😀@alice', 8).query, 'alice');
  assert.equal(M.detectMentionTrigger('foo@alice', 9), undefined);
  assert.equal(M.detectMentionTrigger('say @ali', Number.NaN).query, 'ali');
  assert.equal(M.editedCursor('开头 结尾', '开头@ 结尾', 2), 3);
  assert.equal(M.editedCursor('开头 结尾', '开头@ 结尾', 3), 3, 'selection arrived before change');
  assert.equal(M.editedCursor('hello', 'h@o', 4), 2, 'selection replacement');
  assert.equal(M.editedCursor('😀@ali', '😀@al', 6), 5);
  const candidates = M.filterMentionCandidates([
    { uid: 'u-alice', name: 'Alice', remark: '管理员' },
    { uid: 'u-bob', name: 'Bob', pinyinInitials: 'bb' }
  ], 'ali', { canMentionAll: true });
  assert.equal(candidates.length, 1);
  const existing = { text: '@全体成员 @u-existing @ali', mentionList: ['u-existing'], isMentionAll: true };
  const ordinary = M.insertMention(existing, { ...candidates[0], uid: 'u-alice' }, existing.text.length);
  assert.equal(ordinary.isMentionAll, true);
  assert.equal(JSON.stringify(ordinary.mentionList), JSON.stringify(['u-existing', 'u-alice']));
  const allDraft = { text: '@u-existing @全体成', mentionList: ['u-existing'], isMentionAll: false };
  const all = M.insertMention(allDraft, { uid: '*', name: '全体成员', isAll: true }, allDraft.text.length);
  assert.equal(all.isMentionAll, true);
  assert.equal(JSON.stringify(all.mentionList), JSON.stringify(['u-existing']));
  assert.equal(M.insertMention({ text: '@bad ', mentionList: [], isMentionAll: false },
    { uid: 'bad uid', name: 'bad', isAll: false }).text, '@bad ');
  assert.equal(M.sanitizeMentionDraft({ text: '@全体成员123', mentionList: [], isMentionAll: true }).isMentionAll, false);
  assert.equal(M.splitMentionRuns('@全体成员123', [], true)[0].isMention, false);
  assert.equal(M.splitMentionRuns('@u-alice', ['u-alice'], false)[0].isMention, true);
  assert.equal(M.sanitizeMentionDraft({ text: '@u-alice', mentionList: ['u-alice'], isMentionAll: false }, Number.NaN).cursor, 8);
  assert.equal(M.insertMention({ text: '@ali rest', mentionList: [], isMentionAll: false }, candidates[0], 4).text, '@Alice rest');
  const everyone = M.filterMentionCandidates([], '', { canMentionAll: true })[0];
  assert.equal(M.filterMentionCandidates([], '', { canMentionAll: false }).length, 0);
  assert.equal(M.filterMentionCandidates([{ uid: '全体成员', name: '假全体' }, { uid: 'x', name: null },
    { uid: {}, name: 'bad' }, { uid: 'y', name: 'a'.repeat(129) }], '', { canMentionAll: false }).length, 0);
  assert.equal(M.pickMention(allDraft, everyone, allDraft.text.length, false, true), undefined);
  assert.equal(M.pickMention(allDraft, everyone, allDraft.text.length, true, false), undefined);
  assert.equal(M.pickMention(allDraft, everyone, allDraft.text.length, true, true).isMentionAll, true);
  const trigger = M.startMention('abcXYZ', 3);
  assert.equal(trigger.text, 'abc @ XYZ');
  const inserted = M.pickMention(trigger, candidates[0], trigger.cursor, false, false);
  assert.equal(inserted.text, 'abc @Alice XYZ');
  assert.equal(inserted.cursor, 10);
  assert.equal(M.sanitizeMentionDraft({ ...inserted, text: 'abc XYZ' }).mentionList.length, 0);
  const tooLong = { ...trigger, text: ' '.repeat(M.CHAT_INPUT_LIMIT - 1) + '@' };
  assert.equal(M.pickMention(tooLong, candidates[0], tooLong.text.length, false, false), undefined);
  const { chatTextRuns } = load('components/ChatMessageDataSource');
  const text = 'mail@host @u-alice \u{103200} @u-other @全体成员';
  const runs = chatTextRuns(text, ['u-alice'], true);
  assert.equal(runs.map((run) => run.text).join(''), text);
  assert.deepEqual(Array.from(runs.filter((run) => run.isMention), (run) => run.text), ['@u-alice', '@全体成员']);
  assert.equal(runs.filter((run) => run.oopzEmoji).length, 1);
  assert.equal(chatTextRuns('abc@host', [], false).length, 0);
  assert.equal(chatTextRuns('你好@u-alice ', [], false).some((run) => run.isMention), true);
  const { ChatMessageDataSource } = load('components/ChatMessageDataSource');
  const source = new ChatMessageDataSource();
  const context = { selfUid: 'me', findPerson: () => undefined, isRecalled: () => false };
  const message = { messageId: 'm', senderUid: 'u', content: '@one @two', attachments: [], timestampMs: 1 };
  assert.equal(source.update([{ ...message, mentionList: ['one'] }], context), false, 'mentions need no emoji font');
  const highlighted = () => source.getData(0).content.textRuns.find((run) => run.isMention).text;
  assert.equal(highlighted(), '@one');
  source.update([{ ...message, mentionList: ['two'] }], context);
  assert.equal(highlighted(), '@two', 'metadata refresh updates the same row');
}

function testWireMentions() {
  const members = M.parseMentionMembers({ status: true, data: {
    members: [null, true, {}, { uid: 1 }, { uid: 'All' }, { uid: 'bad uid' },
      { uid: 'u1', roleInfos: [{ roleID: 'r' }], highlights: [{ highlightString: '<b>A</b>' }] },
      { uid: 'u1' }, { uid: 'u2' }], total: 2, totalPage: 1
  } });
  assert.deepEqual([...members], ['u1', 'u2']);
  for (const raw of [null, {}, { data: true }, { data: { members: {} } }, { status: false, data: { members: [] } }]) {
    assert.throws(() => M.parseMentionMembers(raw));
  }
  const pick = (draft, uid, name) => {
    const text = draft.text + '@';
    return M.pickMention(M.editMentionDraft(draft, text, text.length), { uid, name, isAll: uid === '*' },
      text.length, true, true);
  };
  const encode = (draft) => M.encodeMentions(draft.text, draft);
  const ids = (draft) => Array.from(encode(draft).mentionList, ({ person }) => person);
  const empty = { text: '  ', mentionList: [], isMentionAll: false };
  const alice = pick(empty, 'u1', 'A Li');
  const both = pick(alice, 'u2', '小明');
  const draft = M.trimMentionDraft(pick(pick(both, 'u1', 'A Li'), '*', '全体成员'));
  assert.equal(draft.text, '@A Li @小明 @A Li @全体成员');
  assert.equal(encode(draft).content, '(met)u1(met) (met)u2(met) (met)u1(met) (met)All(met)');
  assert.deepEqual(ids(draft), ['u1', 'u2']);
  assert.equal(encode(draft).isMentionAll, true);
  const edited = M.editMentionDraft(draft, draft.text.replace('小明', '小王'), 9);
  assert.equal(encode(edited).content, '(met)u1(met) @小王 (met)u1(met) (met)All(met)');
  assert.deepEqual(ids(edited), ['u1']);
  const noAll = M.editMentionDraft(edited, edited.text.slice(0, -5), edited.text.length - 5);
  assert.equal(encode(noAll).isMentionAll, false);
  assert.deepEqual(ids(M.editMentionDraft(noAll, noAll.text.slice(6), 0)), ['u1']);
  const same = M.trimMentionDraft(pick(alice, 'u2', 'A Li'));
  assert.deepEqual(ids(M.editMentionDraft(same, '@A Li', 0)), ['u2']);
  assert.deepEqual(ids(M.editMentionDraft(same, '@A Li', 5)), ['u1']);
  assert.deepEqual(ids(M.editMentionDraft(same, '👋 ' + same.text, 3)), ['u1', 'u2']);
  assert.equal(encode({ ...empty, text: '@全体成员' }).isMentionAll, false);
  assert.throws(() => M.encodeMentions('(met)All(met)'));
  assert.equal(M.encodeMentions('other', draft).mentionList.length, 0);
  const { ChatDrafts, channelDraftKey } = load('common/ChatDrafts');
  const drafts = new ChatDrafts();
  const key = channelDraftKey('a1', 'c');
  drafts.saveDraft(key, draft);
  drafts.saveDraft(channelDraftKey('a10', 'c'), draft);
  assert.equal(encode(drafts.restoreDraft(key)).content, encode(draft).content);
  drafts.clearArea('a1');
  assert.equal(drafts.restore(key), '');
  assert.equal(drafts.size(), 1);
  const name = (uid) => uid === 'u1' ? 'A Li' : undefined;
  const wire = '(met)u1(met)\u{103200}(met)All(met) (met)nobody(met) https://example.com';
  const { chatTextRuns, ChatMessageDataSource, chatReferenceView } = load('components/ChatMessageDataSource');
  const runs = chatTextRuns(wire, [], false, name);
  assert.deepEqual(Array.from(runs.filter((r) => r.isMention), (r) => r.text), ['@A Li', '@全体成员', '@成员']);
  assert.equal(runs.filter((r) => r.oopzEmoji).length, 1);
  assert.equal(runs.map((r) => r.text).join(''), '@A Li\u{103200}@全体成员 @成员 https://example.com');
  for (const raw of ['(met)x(met)', '(met)(met)', '(met)bad uid(met)', '(met)tail']) {
    assert.doesNotMatch(M.readableMentions(raw), /\(met\)/);
  }
  const message = { messageId: 'wire', senderUid: 'other', timestampMs: 2, content: wire,
    mentionList: ['u1'], isMentionAll: true, attachments: [] };
  const context = { selfUid: 'u1', findPerson: () => undefined, isRecalled: () => false };
  const source = new ChatMessageDataSource();
  source.update([message], context);
  assert.match(source.getData(0).content.cleanText, /^@成员/);
  context.findPerson = (uid) => name(uid) ? { name: name(uid) } : undefined;
  source.update([message], context);
  assert.match(source.getData(0).content.cleanText, /^@A Li/);
  assert.doesNotMatch(chatReferenceView(message, false, context.findPerson).excerpt, /\(met\)/);
  assert.match(S.searchMessages([message], { keyword: 'A Li', onlyMentionMe: true }, 'u1', name)[0].content, /^@A Li/);
}

async function testSearch() {
  const messages = [
    { messageId: 'm1', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u1', content: '关于@全体成员的说明 @全体成员', timestampMs: 10, attachments: [], referenceMessageId: undefined },
    { messageId: 'm2', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2', content: 'foo@me', timestampMs: 20, attachments: [], referenceMessageId: undefined },
    { messageId: 'm3', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2', content: 'İmage', timestampMs: 30, attachments: [{ attachmentType: '', url: 'photo.PNG', fileKey: '', width: 1, height: 1, displayName: '' }], referenceMessageId: 'm1' },
    { messageId: 'm4', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2', content: 'pdf', timestampMs: 40, attachments: [{ attachmentType: '', url: 'x.pdf', fileKey: '', width: 1, height: 1, displayName: '' }], referenceMessageId: undefined }
  ];
  assert.equal(S.searchMessages(messages, { onlyMentionMe: true }, 'me').length, 1);
  assert.equal(S.searchMessages(messages, { onlyMentionMe: true }, 'me')[0].messageId, 'm1');
  const stickerMessages = messages.concat([
    { messageId: 'm5', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2',
      content: "![STICKER]('008')", timestampMs: 50, attachments: [], referenceMessageId: undefined },
    { messageId: 'm6', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2', content: '贴纸',
      timestampMs: 60, attachments: [{ attachmentType: 'CUSTOM_STICKER', url: 'https://cdn.example/s.webp',
        fileKey: '', width: 1, height: 1, displayName: '' }], referenceMessageId: undefined }
  ]);
  assert.equal(S.searchMessages(stickerMessages, { keyword: '表情' }, 'me')[0].content, '[表情]');
  assert.doesNotMatch(S.searchMessages(stickerMessages, { keyword: '表情' }, 'me')[0].content, /STICKER/);
  assert.equal(S.searchMessages(stickerMessages, { onlyImages: true }, 'me').some((item) => item.messageId === 'm6'), true);
  assert.equal(S.searchMessages(messages, { onlyImages: true }, 'me').length, 1);
  assert.equal(S.searchMessages(messages, { onlyImages: true }, 'me')[0].messageId, 'm3');
  assert.equal(S.searchMessages(messages, { onlyReferences: true }, 'me')[0].messageId, 'm3');
  const highlights = S.extractSearchHighlights('İmage', 'i');
  assert.equal(highlights.find((part) => part.matched).text, 'İ');
  assert.equal(highlights.every((part) => part.end <= 'İmage'.length), true);
  assert.equal(S.searchMessages(messages, { keyword: 'İ' }, 'me')[0].messageId, 'm3');
  await assert.rejects(() => new S.UnconfiguredServerSearchAdapter().search({ channelId: 'c', query: {} }));
}

function testInvites() {
  assert.equal(I.parseInvite('12345').invite.kind, 'code');
  assert.equal(I.parseInvite('AB_cd-12').invite.code, 'AB_cd-12');
  assert.equal(I.parseInvite('https://oopz.cn/i/AB12cd').invite.code, 'AB12cd');
  assert.equal(I.parseInvite('HTTPS://OOPZ.CN/i/AB12cd').invite.kind, 'url');
  for (const input of [
    '', 'a'.repeat(129), ' 12345', '12&code=abc', 'http://oopz.cn/i/AB12cd', 'oopz://oopz.cn/i/AB12cd',
    'https://evil.com@oopz.cn/i/AB12cd', 'https://oopz.cn@evil.com/i/AB12cd', 'https://oopz.cn:443/i/AB12cd',
    'https://evil.com\\foo.oopz.cn/i/AB12cd', 'https://oopz.cn\\@evil.net/i/AB12cd',
    'https://.oopz.cn/i/AB12cd', 'https://fake.oopz.cn/i/AB12cd', 'https://oopz.cn.evil.com/i/AB12cd',
    'https://oopz.cn/i/AB12cd\u0000', 'https://oopz.cn/i/AB12cd ', 'https://oopz.cn/i/AB12cd\n',
    'https://oopz.cn/i/AB12cd?code=evil', 'https://oopz.cn/i/AB12cd#test', 'https://oopz.cn/i/AB12c',
    'https://oopz.cn/i/AB12cdx', 'https://oopz.cn/i/%2F123', 'https://oopz.cn/invite/AB12cd'
  ]) assert.equal(I.parseInvite(input).invite, undefined, input);
}

await testUnread();
async function testDiscoveryNavigation() {
  const source = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  const entry = source.match(/private discoveryEntry\([\s\S]+?\n  \}/)?.[0];
  assert.match(entry, /sys\.symbol\.plus/);
  assert.match(entry, /accessibilityText\(.+发现或加入域/);
  assert.match(entry, /\.onClick\(\(\) => \{ this\.toggleDiscovery\(\); \}\)/);
  for (const rail of ['desktopDomainRail', 'mobileDomainRail']) {
    const body = pageMethodSource(source, rail);
    assert.equal(body.split('this.discoveryEntry()').length, 2, 'one plus button per rail');
    assert.match(body, /ForEach\(this\.areas,[\s\S]*?\}, \(area: OopzArea\) => [^\n]+\n\s*this\.discoveryEntry\(\)\s*\}/,
      rail + ' ends the area list with the discovery button');
    if (rail === 'mobileDomainRail') {
      assertPageOrder(body, 'this.discoveryEntry()', 'bottom: this.mobilePaneInset($$.pane, true) + 10',
        '.layoutWeight(1)');
    } else {
      assert.doesNotMatch(body, /contentBottom|BottomBarLayout/, 'desktop shell already owns the safe area');
    }
  }
  const mobile = pageMethodSource(source, 'mobileShell');
  assert.equal(mobile.split('this.mobileChannels({ pane: $$.pane })').length - 1, 2, 'single and split panes');
  const channels = pageMethodSource(source, 'mobileChannels');
  assertPageOrder(channels, 'this.mobileDomainRail({ pane: $$.pane })', 'Stack({ alignContent: Alignment.Bottom })',
    'this.mobileChannelBrowser({ pane: $$.pane })', 'this.layout.domainRailWidth === 0', 'this.discoveryEntry(true)',
    '.margin({ bottom: this.mobilePaneInset($$.pane, true) + COMPACT_DISCOVERY_GAP })', '.hitTestBehavior(HitTestMode.None)');
  assert.doesNotMatch(channels, /\.padding\(|BottomBarFade/, 'the fixed plus floats above a full-height browser');
  assertPageOrder(pageMethodSource(source, 'mobileChannelBrowser'), 'Scroll(this.channelScroller)', 'this.mobileChannelRow(',
    'bottom: this.mobilePaneInset($$.pane, true) + (this.layout.splitChannels && this.layout.domainRailWidth === 0 ?',
    'COMPACT_DISCOVERY_SIZE + 2 * COMPACT_DISCOVERY_GAP : 12)', ".height('100%')");
  const discovery = readFileSync(join(sources, 'components/DiscoveryPanel.ets'), 'utf8');
  assert.match(pageMethodSource(source, 'discoveryPanel'), /bottomInset: this\.mobilePaneInset\('discover'\)/);
  assertPageOrder(pageMethodSource(discovery, 'browse'), '.scrollable(ScrollDirection.Horizontal)', '.scrollBar(BarState.Off)',
    'Scroll() { Column', 'this.find()', 'this.resultsList()', 'bottom: this.bottomInset + AppSpacing.card',
    '.layoutWeight(1)', '.scrollBar(BarState.Off)');
  assertPageOrder(pageMethodSource(discovery, 'build'), 'this.browse()', 'if (this.preview)', 'DIALOG_SCRIM',
    'this.dismissPreview()', 'this.previewCard(');
  assertPageOrder(pageMethodSource(discovery, 'previewCard'), 'Scroll()', '加入该域', "maxHeight: '92%'",
    '.scrollBar(BarState.Off)', '.padding({ bottom: this.bottomInset })');
  assert.match(pageMethodSource(source, 'mobileDestination'), /if \(name === 'admin'\) \{\s*this\.adminPanel\(\)\s*\} else/);
  assert.match(pageMethodSource(source, 'adminPanel'), /bottom: this\.isPc \? 0 : this\.safeArea\.contentBottom/);
  const admin = readFileSync(join(sources, 'components/AreaAdminPanel.ets'), 'utf8');
  const members = readFileSync(join(sources, 'components/AreaMemberAdmin.ets'), 'utf8');
  for (const [panel, builder] of [[admin, 'structureList'], [admin, 'editorForm'], [members, 'memberBody'], [members, 'listBody']]) {
    const body = pageMethodSource(panel, builder);
    assert.match(body, /(?:Scroll|List)\([^]*\.layoutWeight\(1\)/);
    assert.doesNotMatch(body, /BottomBar|contentBottom/, 'admin viewport already excludes system controls');
  }
  const current = { areaId: 'current' }, fresh = { areaId: 'new' }, first = { areaId: 'first' };
  const account = {};
  for (const [isPc, splitChannels] of [[false, false], [false, true], [true, false], [true, true]]) {
    const paths = [];
    const entered = [];
    const page = pageMethods(ts, 'pages/NativeVoice', [
      'setMobilePane', 'syncMobileNavigation', 'openDiscovery', 'toggleDiscovery', 'closeDiscovery',
      'enterDiscoveredArea', 'backToParent', 'switchMobileTab'
    ], D);
    Object.assign(page, {
      activePage: true, isPc, layout: { splitChannels }, discoveryVisit: 0, desktopPane: 'room', navigationRevision: 0,
      mobilePane: 'room', selectedAreaId: current.areaId, selectedChannelId: 'chosen',
      areas: [first, current], rememberChannelPosition() {}, setAreaAdminOpen() {},
      dismissTopLayer: () => page.mobilePane === 'discover' && page.closeDiscovery(),
      mobilePaths: {
        getAllPathName: () => [...paths], clear: () => paths.splice(0),
        pushPath: ({ name }) => paths.push(name), popToIndex: (index) => paths.splice(index + 1)
      },
      store: {
        areas: [first, current], session: { getCred: () => account },
        enterArea: async (area) => {
          entered.push(area.areaId);
          page.store.areas.push(area);
          page.discoveryBack = () => false; // panel remount during a successful request
        }
      },
      selectArea: async (id) => {
        assert.equal(page.mobilePane, 'channels');
        assert.deepEqual(paths, []);
        page.selectedAreaId = id;
      }
    });
    page.toggleDiscovery();
    assert.equal(page.mobilePane, 'discover');
    if (!isPc && !splitChannels) assert.deepEqual(paths, ['discover']);
    page.toggleDiscovery();
    assert.equal(page.mobilePane, 'room');
    assert.equal(page.selectedAreaId, 'current');
    assert.equal(page.selectedChannelId, 'chosen');
    page.openDiscovery();
    await page.enterDiscoveredArea(fresh);
    assert.equal(page.selectedAreaId, 'new');
    assert.equal(page.backToParent(), false);
    assert.equal(page.mobilePane, 'channels');
    page.openDiscovery();
    await page.enterDiscoveredArea(current);
    assert.equal(page.selectedAreaId, 'current');
    assert.deepEqual(entered, ['new'], 'already subscribed areas never re-enter');
    page.areas = [];
    page.openDiscovery();
    assert.equal(page.closeDiscovery(), false);
    page.switchMobileTab('account');
    page.switchMobileTab('voice');
    assert.equal(page.mobilePane, 'discover');
    assert.deepEqual(paths, [], 'without subscriptions discovery is the root');
  }
  const panel = pageMethods(ts, 'components/DiscoveryPanel', ['edit', 'find', 'directLookupOnly', 'open', 'enter'],
    { ...D, ...I, clearTimeout });
  const lookups = [], searches = [], entries = [];
  Object.assign(panel, {
    current: () => true, revision: 0, input: '', schedule: () => searches.push(panel.input),
    store: { areas: [current], session: {
      findArea: async (value) => { lookups.push(value); return value.includes('/') ? fresh : current; }
    } },
    onEnter: async (area) => entries.push(area.areaId)
  });
  panel.edit('语音');
  panel.edit('123456');
  await panel.find();
  panel.edit('https://oopz.cn/i/Ab12Cd');
  await panel.find();
  assert.equal(panel.preview, fresh);
  await panel.enter(panel.preview);
  assert.deepEqual(searches, ['语音', '123456'], 'never keyword-search a pasted invite URL');
  assert.deepEqual(lookups, ['123456', 'https://oopz.cn/i/Ab12Cd']);
  assert.deepEqual(entries, ['current', 'new']);
}

function testPopupMaterials() {
  const page = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  assertPageOrder(pageMethodSource(page, 'areaTitle'), '.bindMenu(this.domainMenuOpen, this.domainMenu,',
    'nativeMenuOptions(this.isDark, () => { this.domainMenuOpen = false; }))');
  assertPageOrder(pageMethodSource(page, 'desktopChannelRow'), '.bindContextMenu(', 'this.channelContextMenu(ch)',
    'nativeMenuOptions(this.isDark, () => {', "if (this.channelMenuId === ch.channelId) this.channelMenuId = '';", '}))');
  const BlurStyle = { NONE: 0 }, Placement = { Top: 1 };
  const empty = { kind: 'empty' };
  const api26 = version => version === '26.0.0';
  const full = cap => cap === 'SystemCapability.ArkUI.ArkUI.Full';
  const throws = () => { throw Error('probe unavailable'); };
  const uiMaterial = { Material: { empty }, isImmersiveMaterialSupported: () => true };
  let reads = 0;
  const unavailable = { get Material() { reads++; return throws(); } };
  for (const [apiAvailable, canIUse, material, blur, expected] of [
    [api26, full, uiMaterial, true, empty],
    [api26, full, { ...uiMaterial, isImmersiveMaterialSupported: () => false }, true, empty],
    [api26, full, unavailable, true, undefined],
    [undefined, full, unavailable, true, undefined], [() => false, full, unavailable, true, undefined],
    [throws, full, unavailable, true, undefined], [api26, () => false, unavailable, false, undefined],
    [api26, throws, unavailable, false, undefined]
  ]) {
    reads = 0;
    const theme = runtime({
      '@kit.ArkUI': { uiMaterial: material }, '@kit.BasicServicesKit': { deviceInfo: { apiAvailable } },
      canIUse, BlurStyle
    }).load('common/Theme');
    assert.equal(theme.GLASS_CAPS.blur, blur);
    const supportsMaterial = apiAvailable === api26 && canIUse === full;
    assert.equal(theme.GLASS_CAPS.systemMaterial, supportsMaterial);
    const globals = { ...theme, BlurStyle, Placement };
    const picker = pageMethods(ts, 'components/ChatEmojiPicker', ['popupOptions'], globals);
    const voice = pageMethods(ts, 'components/VoiceCallControls', ['hintOptions'], globals);
    const applied = [];
    new theme.SolidControlModifier().applyNormalAttribute({ systemMaterial: value => applied.push(value) });
    assert.deepEqual(applied, supportsMaterial ? [expected] : [],
      'opt out of global material only on supported hosts');
    for (const dark of [false, true]) {
      const colors = theme.getTheme(dark);
      Object.assign(picker, { isDark: dark, isOpen: true });
      voice.isDark = dark;
      const emoji = picker.popupOptions();
      const hint = voice.hintOptions('输入设备');
      let closed = false;
      const menu = theme.nativeMenuOptions(dark, () => { closed = true; });
      const dialog = theme.nativeDialogOptions(dark, { title: '退出域' });
      const toast = theme.nativeToastOptions('提示', dark);
      for (const overlay of [emoji, hint, menu, dialog, toast]) {
        assert.equal(overlay.systemMaterial, expected);
        assert.equal(overlay.backgroundBlurStyle, BlurStyle.NONE);
        const color = overlay === emoji || overlay === hint ? overlay.popupColor : overlay.backgroundColor;
        assert.equal(color, colors.surfaceSolid);
      }
      assert.equal(toast.textColor, colors.text);
      menu.onDisappear();
      assert.equal(closed, true);
      emoji.onStateChange({ isVisible: false });
      assert.equal(picker.isOpen, false);
    }
    if (!supportsMaterial) assert.equal(reads, 0, 'legacy devices must never access Material.empty');
  }
  console.log('Materials: solid menus, emoji, hints, dialogs, toasts, controls and legacy fallback passed');
}

testPopupMaterials();
await testChatRobots();
await testDiscovery();
await testDiscoveryNavigation();
testMentions();
testWireMentions();
await testSearch();
testInvites();

const root = resolve(fileURLToPath(new URL('../', import.meta.url)));
for (const relative of [
  'entry/src/main/ets/store/UnreadPersistence.ets',
  'entry/src/main/ets/oopz/OopzMentions.ets',
  'entry/src/main/ets/oopz/MessageSearch.ets',
  'entry/src/main/ets/oopz/OopzInvite.ets'
]) assert.ok(existsSync(join(root, relative)), relative + ' exists');
const inviteSource = readFileSync(join(root, 'entry/src/main/ets/oopz/OopzInvite.ets'), 'utf8');
assert.doesNotMatch(inviteSource, /fetch\(|http\.request|\/api\//);
console.log('community modules: unread persistence, discovery, cross search, mention badges, mentions, search and invites passed');
