import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';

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
  assert.equal(M.insertMention({ text: '@ali rest', mentionList: [], isMentionAll: false }, candidates[0], 4).text, '@u-alice rest');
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
  assert.equal(S.searchMessages(messages, { onlyImages: true }, 'me').length, 1);
  assert.equal(S.searchMessages(messages, { onlyImages: true }, 'me')[0].messageId, 'm3');
  assert.equal(S.searchMessages(messages, { onlyReferences: true }, 'me')[0].messageId, 'm3');
  const highlights = S.extractSearchHighlights('İmage', 'i');
  assert.equal(highlights.find((part) => part.matched).text, 'İ');
  assert.equal(highlights.every((part) => part.end <= 'İmage'.length), true);
  assert.equal(S.searchMessages(messages, { keyword: 'İ' }, 'me')[0].messageId, 'm3');
  await assert.rejects(() => new S.UnconfiguredServerSearchAdapter().search({ channelId: 'c', query: {} }));
}

async function testInvites() {
  assert.equal(I.parseInvite('AB_cd-12').invite.code, 'AB_cd-12');
  assert.equal(I.parseInvite('https://oopz.cn/invite/AB12cd').invite.code, 'AB12cd');
  assert.equal(I.parseInvite('https://oopz.cn/i?code=QwEr12').invite.code, 'QwEr12');
  assert.equal(I.parseInvite('HTTPS://oopz.cn/invite/AB12cd').invite.code, 'AB12cd');
  for (const input of [
    'https://evil.com@oopz.cn/invite/AB12cd',
    'https://evil.com\\foo.oopz.cn/invite/AB12cd',
    'https://.oopz.cn/invite/AB12cd',
    'https://a..oopz.cn/invite/AB12cd',
    'https://oopz.cn/invite/AB12cd\u0000',
    'https://oopz.cn/invite/AB12cd '
  ]) assert.equal(I.parseInvite(input).invite, undefined);
  assert.equal(I.parseInvite('oopz://invite/AB12cd').invite, undefined, 'deep link without oopz.cn host is rejected');
  assert.equal(I.parseInvite('oopz://oopz.cn/invite/AB12cd').invite.code, 'AB12cd');
  assert.equal(I.parseInvite('https://oopz.cn:443/invite/AB12cd').invite.code, 'AB12cd');
  await assert.rejects(() => new I.UnconfiguredInviteJoinAdapter().join({ code: 'AB12' }));
}

await testUnread();
testMentions();
await testSearch();
await testInvites();

const root = resolve(fileURLToPath(new URL('../', import.meta.url)));
for (const relative of [
  'entry/src/main/ets/store/UnreadPersistence.ets',
  'entry/src/main/ets/oopz/OopzMentions.ets',
  'entry/src/main/ets/oopz/MessageSearch.ets',
  'entry/src/main/ets/oopz/OopzInvite.ets'
]) assert.ok(existsSync(join(root, relative)), relative + ' exists');
const inviteSource = readFileSync(join(root, 'entry/src/main/ets/oopz/OopzInvite.ets'), 'utf8');
assert.match(inviteSource, /尚未核实/);
assert.doesNotMatch(inviteSource, /fetch\(|http\.request|\/api\//);
console.log('community modules: unread persistence, mentions, search, invite parsing passed');
