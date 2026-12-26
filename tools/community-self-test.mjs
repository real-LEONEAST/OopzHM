import assert from 'node:assert/strict';
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const root = resolve(fileURLToPath(new URL('../', import.meta.url)));
const sourceRoot = join(root, 'entry', 'src', 'main', 'ets');
const tempRoot = join(root, 'tools', '.community-self-test-tmp');

function transformed(sourcePath, name) {
  const source = readFileSync(sourcePath, 'utf8');
  let output = source.replace(/^import\s+[^;]+;\s*$/gmu, '');
  if (name === 'UnreadPersistence') {
    output = "const preferences = { getPreferences: async () => { throw new Error('native preferences unavailable in self-test'); } };\n" + output;
  }
  const target = join(tempRoot, name + '.ts');
  writeFileSync(target, output);
  return pathToFileURL(target).href;
}

function runModuleTests() {
  rmSync(tempRoot, { recursive: true, force: true });
  mkdirSync(tempRoot, { recursive: true });
  const unread = transformed(join(sourceRoot, 'store', 'UnreadPersistence.ets'), 'UnreadPersistence');
  const mentions = transformed(join(sourceRoot, 'oopz', 'OopzMentions.ets'), 'OopzMentions');
  const search = transformed(join(sourceRoot, 'oopz', 'MessageSearch.ets'), 'MessageSearch');
  const invite = transformed(join(sourceRoot, 'oopz', 'OopzInvite.ets'), 'OopzInvite');
  const runner = join(tempRoot, 'runner.mjs');
  writeFileSync(runner, `
    import assert from 'node:assert/strict';
    import * as U from ${JSON.stringify(unread)};
    import * as M from ${JSON.stringify(mentions)};
    import * as S from ${JSON.stringify(search)};
    import * as I from ${JSON.stringify(invite)};

    const storage = new U.MemoryUnreadStorage();
    const persistence = new U.UnreadPersistence(storage);
    assert.equal(await persistence.recordUnread('person-a', 'channel-1', 'm-1', 1000), true);
    assert.equal(await persistence.recordUnread('person-a', 'channel-1', 'm-1', 1000), false);
    assert.equal((await persistence.get('person-a', 'channel-1')).unreadCount, 1);
    assert.equal((await persistence.list('person-b')).length, 0);
    await persistence.markRead('person-a', 'channel-1', 2000, 'm-1');
    assert.equal((await persistence.get('person-a', 'channel-1')).unreadCount, 0);
    for (let index = 0; index < 270; index++) await persistence.recordUnread('person-a', 'channel-' + index, 'm-' + index, index);
    assert.equal((await persistence.list('person-a')).length, 256);
    await persistence.clearPerson('person-a');
    assert.equal((await persistence.list('person-a')).length, 0);

    const trigger = M.detectMentionTrigger('say @ali', 8);
    assert.equal(trigger.query, 'ali');
    const candidates = M.filterMentionCandidates([
      { uid: 'u-alice', name: 'Alice', remark: '管理员' },
      { uid: 'u-bob', name: 'Bob', pinyinInitials: 'bb' }
    ], 'ali', { canMentionAll: true });
    assert.equal(candidates.length, 1);
    const draft = M.insertMention({ text: 'say @ali', mentionList: [], isMentionAll: false }, candidates[0], 8);
    assert.equal(draft.text, 'say @u-alice ');
    assert.deepEqual(draft.mentionList, ['u-alice']);
    assert.equal(M.sanitizeMentionDraft({ ...draft, text: 'say ' }).mentionList.length, 0);
    assert.equal(M.splitMentionRuns('@u-alice hi', ['u-alice'], false)[0].isMention, true);
    assert.equal(M.filterMentionCandidates([], '', { canMentionAll: true })[0].isAll, true);

    const messages = [
      { messageId: 'm1', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u1', content: 'hello @me', timestampMs: 10, attachments: [], referenceMessageId: undefined },
      { messageId: 'm2', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u2', content: 'photo', timestampMs: 20, attachments: [{ attachmentType: 'IMAGE', url: 'x', fileKey: '', width: 1, height: 1, displayName: '' }], referenceMessageId: 'm1' }
    ];
    assert.equal(S.searchMessages(messages, { keyword: 'HEL' }, 'me')[0].messageId, 'm1');
    assert.equal(S.searchMessages(messages, { onlyImages: true }, 'me')[0].messageId, 'm2');
    assert.equal(S.searchMessages(messages, { onlyReferences: true }, 'me')[0].messageId, 'm2');
    assert.equal(S.searchMessages(messages, { onlyMentionMe: true }, 'me')[0].messageId, 'm1');
    assert.equal(S.extractSearchHighlights('abcABC', 'ab').some((part) => part.matched), true);
    await assert.rejects(() => new S.UnconfiguredServerSearchAdapter().search({ channelId: 'c', query: {} }));

    assert.equal(I.parseInvite('AB_cd-12').invite.code, 'AB_cd-12');
    assert.equal(I.parseInvite('https://oopz.cn/invite/AB12cd').invite.code, 'AB12cd');
    assert.equal(I.parseInvite('https://oopz.cn/i?code=QwEr12').invite.code, 'QwEr12');
    assert.equal(I.parseInvite('https://evil.example/invite/AB12cd').failure.code, 'unsupported_host');
    assert.equal(I.parseInvite('a\\n\\u0000').invite, undefined);
    await assert.rejects(() => new I.UnconfiguredInviteJoinAdapter().join({ code: 'AB12' }));
    console.log('community modules: unread persistence, mentions, search, invite parsing passed');
  `);
  const result = spawnSync(process.execPath, ['--experimental-strip-types', runner], { encoding: 'utf8' });
  try {
    assert.equal(result.status, 0, result.stderr || result.stdout);
  } finally {
    rmSync(tempRoot, { recursive: true, force: true });
  }
  process.stdout.write(result.stdout);
}

for (const relative of [
  'entry/src/main/ets/store/UnreadPersistence.ets',
  'entry/src/main/ets/oopz/OopzMentions.ets',
  'entry/src/main/ets/oopz/MessageSearch.ets',
  'entry/src/main/ets/oopz/OopzInvite.ets'
]) assert.ok(existsSync(join(root, relative)), relative + ' exists');
const inviteSource = readFileSync(join(sourceRoot, 'oopz', 'OopzInvite.ets'), 'utf8');
assert.match(inviteSource, /尚未核实/);
assert.doesNotMatch(inviteSource, /fetch\(|http\.request|\/api\//);
runModuleTests();
