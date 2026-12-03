import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';

const sdk = process.env.DEVECO_SDK_HOME;
assert.ok(sdk, '请将 DEVECO_SDK_HOME 指向 DevEco Studio 的 sdk 目录');
const ts = createRequire(import.meta.url)(join(sdk, 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader',
  'node_modules', 'typescript', 'lib', 'typescript.js'));
const sources = fileURLToPath(new URL('../entry/src/main/ets/', import.meta.url));
const nothing = () => {};
const logger = { hilog: { debug: nothing, info: nothing, warn: nothing, error: nothing } };

function runtime(mocks, platform = {}) {
  const cache = new Map();
  const storage = new Map();
  const context = createContext({
    AppStorage: {
      get: (key) => storage.get(key), has: (key) => storage.has(key),
      setOrCreate: (key, value) => storage.set(key, value)
    },
    Observed: (model) => model,
    setTimeout, clearTimeout, setInterval, clearInterval,
    ...platform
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
  return { load, storage };
}

function deferred() {
  let resolve;
  const promise = new Promise((complete) => { resolve = complete; });
  return { promise, resolve };
}

const flush = () => new Promise((resolve) => setImmediate(resolve));

function clock() {
  let now = 0;
  let nextId = 0;
  const timers = new Map();
  const add = (callback, delay, repeat = 0) => {
    const id = ++nextId;
    timers.set(id, { time: now + delay, callback, repeat });
    return id;
  };
  const clear = (id) => { timers.delete(id); };
  return {
    platform: {
      setTimeout: add, clearTimeout: clear,
      setInterval: (callback, delay) => add(callback, delay, delay), clearInterval: clear,
      Date: class extends Date { static now() { return 100000 + now; } }
    },
    advance(milliseconds) {
      const end = now + milliseconds;
      while (timers.size > 0) {
        const [id, timer] = [...timers].sort((a, b) => a[1].time - b[1].time)[0];
        if (timer.time > end) break;
        now = timer.time;
        if (timer.repeat) timer.time += timer.repeat;
        else timers.delete(id);
        timer.callback();
      }
      now = end;
    }
  };
}

class MockSession {
  cred = { personUid: 'self' };
  getCred() { return this.cred; }
  clearCred() { this.cred = undefined; }
  async personInfos() { return []; }
  async channelMembers() { return new Map(); }
}

function storeMocks() {
  return {
    '@kit.AbilityKit': { abilityAccessCtrl: {
      GrantStatus: { PERMISSION_GRANTED: 0 },
      createAtManager: () => ({ requestPermissionsFromUser: async () => ({ authResults: [0] }) })
    } },
    '@kit.ArkTS': {}, '@kit.ArkData': { preferences: {
      getPreferences: async () => ({ get: async (_key, fallback) => fallback, has: async () => false })
    } },
    '@kit.BasicServicesKit': { deviceInfo: { deviceType: 'phone' } },
    '@kit.MultimodalAwarenessKit': {}, '@kit.PerformanceAnalysisKit': logger,
    'common/PlatformCompat': { supportsApi: () => false, supportsHarmonyVersion: () => false },
    'common/Theme': { resolveIsDark: (theme, systemDark) => theme === 'system' ? systemDark : theme === 'dark' },
    'oopz/OopzSession': { OopzSession: MockSession },
    'oopz/OopzCredStore': {},
    'oopz/OopzWs': { OopzWsClient: class { setCallbacks(callbacks) { this.callbacks = callbacks; } stop() {} } },
    'oopz/OopzAreaAdmin': { OopzAreaAdmin: class {} }
  };
}

async function testVoiceSession() {
  const time = clock();
  const trace = [];
  let rtcEvents;
  let onFocus;
  let micStarts = 0;
  class FakeRtc {
    static sdkVersion() { return 'test'; }
    async start(_context, room, events) {
      trace.push(`rtc:${room.channel}`);
      rtcEvents = events;
      events.connected();
      events.microphoneChanged(true, 0);
      return true;
    }
    setMicrophone(enabled) { if (enabled) micStarts++; return 0; }
    setRecordingVolume() { return 0; }
    renewToken(token) { trace.push(`token:${token}`); return 0; }
    async resumePlayback() {}
    async close() { trace.push('rtc:close'); }
  }

  const { load, storage } = runtime({
    ...storeMocks(),
    '@kit.BackgroundTasksKit': {},
    'common/BuildFlags': { IS_MATE90_EMULATOR: false },
    'desktop/PcTrayManager': { PcTrayManager: { get: () => ({ setCallActionHandler: nothing, updateTrayState: nothing }) } },
    'voice/NativeRtcCall': { NativeRtcCall: FakeRtc },
    'voice/VoiceAudioRoute': {
      VoiceAudioRoute: class {
        begin(_context, _changed, _mode, focus) { onFocus = focus; }
        async activateMixing() {}
        activate() {}
        refresh() {}
        updateMute() {}
        async close() { trace.push('route:close'); }
      }, VoiceRouteStatus: class {}, volumeLabel: () => ''
    },
    'voice/VoiceBackgroundTest': {
      VoiceTaskState: { RUNNING: 0, SUSPENDED: 1, ABSENT: 2 },
      VoiceBackgroundTest: class {
        running = false;
        isRunning() { return this.running; }
        async startCall(_context, _route, _capturing, current) {
          this.running = current();
          if (this.running) trace.push('task:start');
        }
        async stop() { this.running = false; trace.push('task:stop'); }
        async inspect() { return this.running ? 0 : 2; }
      }
    }
  }, time.platform);
  const store = load('store/AppStore').AppStore.get();
  const { CallState, VoiceSessionController } = load('voice/VoiceSessionController');
  const controller = VoiceSessionController.get();
  const context = {};
  const area = { areaId: 'area', name: '域', avatar: '' };
  const channel = (channelId) => ({ channelId, name: channelId, type: 'VOICE' });
  const room = (channel) => ({ appId: 'mock', channel, token: 'initial', uid: 1 });
  const delayedEnter = deferred();
  const delayedRenewal = deferred();
  const oldCred = store.session.getCred();
  const leaves = [];
  store.session.enter = async (_area, id) => {
    trace.push(`enter:${id}`);
    return id === 'late' ? delayedEnter.promise : room(id);
  };
  store.session.refresh = (_area, id) => { trace.push(`renew:${id}`); return delayedRenewal.promise; };
  store.session.leave = async (_area, id, cred) => { trace.push(`leave:${id}`); leaves.push(cred); };

  controller.attach(context);
  controller.setForeground(true);
  let state;
  const unsubscribe = controller.subscribe((snapshot) => { state = snapshot.state; });
  await flush();
  const late = controller.join(area, channel('late'));
  await flush();
  assert.equal(state, CallState.JOINING);
  assert.equal(trace.at(-1), 'enter:late');
  await controller.leave();
  assert.equal(state, CallState.IDLE);
  assert.ok(trace.includes('rtc:close') && trace.includes('route:close'));
  const next = controller.join(area, channel('one'));
  await flush();
  assert.ok(!trace.includes('enter:one'), 'new enter waits for old membership compensation');
  delayedEnter.resolve(room('late'));
  await late;
  await next;
  assert.ok(trace.indexOf('leave:late') < trace.indexOf('enter:one'));
  assert.ok(!trace.includes('rtc:late'), 'cancelled enter never opens RTC');
  assert.equal(state, CallState.CONNECTED);
  assert.equal(trace.filter((event) => event === 'task:start').length, 1);

  unsubscribe();
  assert.equal(storage.get('oopzInCall'), true, 'detaching the UI keeps the call');
  controller.subscribe((snapshot) => { state = snapshot.state; });
  onFocus('interrupted');
  assert.equal(storage.get('oopzCallInput'), '系统暂停');
  controller.toggleMicrophone();
  onFocus('resumed');
  await flush();
  assert.equal(micStarts, 0, 'focus recovery honors manual mute');
  controller.toggleMicrophone();
  assert.equal(micStarts, 1);

  time.advance(20000);
  await flush();
  rtcEvents.tokenExpiring();
  time.advance(65000);
  await flush();
  assert.equal(trace.filter((event) => event === 'renew:one').length, 1, 'timer and RTC share one renewal');
  const switching = controller.switchRoom(area, channel('two'));
  await flush();
  assert.equal(state, CallState.JOINING);
  assert.ok(!trace.includes('enter:two'), 'switch drains the in-flight enter-style renewal');
  delayedRenewal.resolve('stale');
  await switching;
  assert.ok(!trace.includes('token:stale'));
  assert.ok(trace.indexOf('renew:one') < trace.indexOf('leave:one'));
  assert.ok(trace.indexOf('leave:one') < trace.indexOf('enter:two'));
  assert.equal(state, CallState.CONNECTED);
  assert.equal(trace.filter((event) => event === 'task:stop').length, 1);

  const afterLogout = deferred();
  store.session.refresh = () => afterLogout.promise;
  rtcEvents.tokenExpiring();
  await flush();
  await store.logout();
  assert.equal(state, CallState.IDLE);
  assert.equal(store.session.getCred(), undefined);
  const destroying = controller.destroy(context);
  afterLogout.resolve('ignored');
  await destroying;
  assert.ok(!trace.includes('token:ignored'));
  assert.deepEqual(leaves, [oldCred, oldCred, oldCred], 'cleanup uses the credentials that joined each room');
  assert.equal(trace.filter((event) => event === 'leave:two').length, 1);
  assert.equal(trace.filter((event) => event === 'task:stop').length, 2);
  console.log('VoiceSessionController: late enter, single-flight renewal, switch/logout and background task cleanup passed');
}

async function testAppStore() {
  const { load } = runtime(storeMocks());
  const store = load('store/AppStore').AppStore.get();
  store.session.getChannelMessages = async () => [];
  const channel = { channelId: 'channel', type: 'VOICE' };
  const cases = [
    ['subscribeTheme', () => store.setThemeMode(undefined, 'light')],
    ['subscribePresence', () => store.loadAreaPresence('area', [channel], true)],
    ['subscribeChat', () => store.loadChannelMessages('area', 'channel')],
    ['subscribeAreaAdmin', () => store.ws.callbacks.onModerationChange({ areaId: 'area', kind: 'member' })]
  ];
  for (const [method, emit] of cases) {
    let first = 0;
    let second = 0;
    const unsubscribeFirst = store[method](() => { first++; });
    const unsubscribeSecond = store[method](() => { second++; });
    await emit();
    unsubscribeFirst();
    unsubscribeFirst();
    await emit();
    unsubscribeSecond();
    await emit();
    assert.deepEqual([first, second], [1, 2], method);
    let sameCallbackHits = 0;
    const onChange = () => { sameCallbackHits++; };
    const unsubscribeShared = store[method](onChange);
    const unsubscribeOther = store[method](onChange);
    unsubscribeShared();
    await emit();
    unsubscribeOther();
    assert.equal(sameCallbackHits, 1, method + ' isolates registrations sharing a callback');
  }
  console.log('AppStore: theme, presence, chat and admin subscriptions and isolated disposal passed');
}

function monitor() {
  const callbacks = new Map();
  return {
    callbacks,
    on(event, handler) { assert.ok(!callbacks.has(event)); callbacks.set(event, handler); },
    off(event, handler) {
      assert.ok(callbacks.has(event));
      if (handler) assert.equal(callbacks.get(event), handler);
      callbacks.delete(event);
    },
    emit(event, data) { callbacks.get(event)?.(data); }
  };
}

async function testVoiceRoute() {
  for (const api of [13, 20, 26]) {
    const manager = monitor();
    let active = false;
    let activations = 0;
    let deactivations = 0;
    manager.isAudioSessionActivated = () => active;
    manager.activateAudioSession = async () => { active = true; activations++; };
    manager.deactivateAudioSession = async () => { active = false; deactivations++; };
    manager.setAudioSessionScene = nothing;
    const streams = {
      ...monitor(), getCurrentAudioRendererInfoArraySync: () => [], getCurrentAudioCapturerInfoArraySync: () => []
    };
    const renderer = monitor();
    if (api < 18) delete renderer.off;
    const capturer = monitor();
    const audio = {
      getAudioManager: () => ({ getSessionManager: () => manager, getStreamManager: () => streams }),
      StreamUsage: { STREAM_USAGE_VOICE_COMMUNICATION: 1, STREAM_USAGE_VIDEO_COMMUNICATION: 2 },
      SourceType: { SOURCE_TYPE_VOICE_COMMUNICATION: 1, SOURCE_TYPE_MIC: 2 },
      AudioConcurrencyMode: { CONCURRENCY_MIX_WITH_OTHERS: 0 },
      AudioSessionScene: { AUDIO_SESSION_SCENE_MEDIA: 0 },
      InterruptType: { INTERRUPT_TYPE_BEGIN: 1, INTERRUPT_TYPE_END: 2 },
      InterruptHint: { INTERRUPT_HINT_PAUSE: 2, INTERRUPT_HINT_STOP: 3, INTERRUPT_HINT_RESUME: 1 },
      AudioSessionDeactivatedReason: { DEACTIVATED_TIMEOUT: 1 },
      AudioSessionStateChangeHint: { AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE: 1,
        AUDIO_SESSION_STATE_CHANGE_HINT_STOP: 2, AUDIO_SESSION_STATE_CHANGE_HINT_TIME_OUT_STOP: 3,
        AUDIO_SESSION_STATE_CHANGE_HINT_RESUME: 0 }
    };
    const { load } = runtime({
      '@kit.AudioKit': { audio }, '@kit.AVSessionKit': {}, '@kit.ImageKit': {}, '@kit.NetworkKit': {},
      '@kit.BasicServicesKit': { deviceInfo: { deviceType: 'phone' } }, '@kit.PerformanceAnalysisKit': logger,
      'common/PlatformCompat': { supportsApi: (since) => api >= since }
    });
    const route = new (load('voice/VoiceAudioRoute').VoiceAudioRoute)();
    const focus = [];
    route.begin({}, nothing, 'standard', (change) => focus.push(change));
    await route.activateMixing();
    route.observeCallStreams(renderer);
    route.observeCallStreams(renderer, capturer);
    assert.ok(manager.callbacks.has('audioSessionDeactivated'));
    assert.equal(manager.callbacks.has('audioSessionStateChanged'), api >= 20);
    assert.ok(renderer.callbacks.has('audioInterrupt') && capturer.callbacks.has('audioInterrupt'));
    capturer.emit('audioInterrupt', { eventType: 1, hintType: 2 });
    renderer.emit('audioInterrupt', { eventType: 2, hintType: 1 });
    active = false;
    manager.emit('audioSessionDeactivated', { reason: 1 });
    await route.activateMixing();
    if (api >= 20) manager.emit('audioSessionStateChanged', { stateChangeHint: 1 });
    assert.deepEqual(focus, api >= 20 ? ['interrupted', 'resumed', 'timed-out', 'interrupted'] :
      ['interrupted', 'resumed', 'timed-out']);
    await route.close();
    assert.deepEqual([active, activations, deactivations], [false, 2, 1]);
    assert.ok([manager, streams, capturer].every((source) => source.callbacks.size === 0));
    assert.equal(renderer.callbacks.size, api < 18 ? 1 : 0);
    renderer.emit('audioInterrupt', { eventType: 1, hintType: 2 });
    // Older renderers drop their native listener on stream release. A queued callback is ignored.
    assert.equal(focus.length, api >= 20 ? 4 : 3);
  }
  console.log('VoiceAudioRoute: focus/deactivation isolation, registration and disposal at API 13/20/26 passed');
}

async function testChatTimeline() {
  const protocol = runtime({
    '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  }).load('oopz/OopzSession');
  const { load, storage } = runtime({ ...storeMocks(), 'oopz/OopzSession': { ...protocol, OopzSession: MockSession } });
  const store = load('store/AppStore').AppStore.get();
  const channel = 'timeline';
  const { ChatMessageDataSource } = load('components/ChatMessageDataSource');
  const source = new ChatMessageDataSource();
  const events = [];
  const changes = {
    onDataAdd: (index) => events.push(`add:${index}:${source.getData(index).content.messageId}`),
    onDataChange: (index) => events.push(`change:${index}`),
    onDataDelete: (index) => events.push(`delete:${index}`),
    onDataReloaded: () => events.push('reload')
  };
  const items = () => store.messagesByChannel.get(channel) ?? [];
  const messageContext = {
    selfUid: 'self', findPerson: () => undefined, isRecalled: (messageId) => store.isChatMessageRecalled(channel, messageId)
  };
  const sync = () => source.update(items(), messageContext);
  source.registerDataChangeListener(changes);
  let fastAppends = 0;
  store.subscribeChat((_channel, _change, _id, appended) => {
    if (appended && items().length === source.totalCount() + 1 && source.append(appended, messageContext) !== undefined) {
      fastAppends++;
    } else {
      sync();
    }
  });

  const message = (messageId, timestampMs, fields = {}) => ({
    areaId: 'area', channelId: channel, messageId, clientMessageId: '', senderUid: 'self',
    content: messageId || String.fromCodePoint(0x103200), timestampMs, attachments: [], ...fields
  });
  let sendCalls = 0;
  const temporary = message('', 20, { clientMessageId: 'tmp' });
  store.session.sendChannelMessage = async () => { sendCalls++; return temporary; };
  await store.sendChannelMessage('area', channel, temporary.content, { clientMessageId: temporary.clientMessageId });
  assert.deepEqual(events.splice(0), ['add:0:']);
  const row = source.getData(0);
  const key = row.key;
  assert.equal(row.content.textRuns[0].oopzEmoji, true);

  const acknowledged = { ...temporary, messageId: 'server-id' };
  store.ws.callbacks.onChatMessage(acknowledged);
  await flush();
  assert.equal(source.getData(0), row, 'WS acknowledgement keeps the observed row');
  assert.equal(row.key, key);
  assert.equal(row.content.messageId, 'server-id');
  assert.deepEqual(events.splice(0), ['change:0']);
  assert.equal((await store.sendChannelMessage('area', channel, temporary.content, { clientMessageId: 'tmp' })).messageId,
    'server-id');
  assert.equal(sendCalls, 1, 'retry deduplicates an acknowledged client ID');

  // This is a metadata-only history copy. It must keep the client identity and emoji content.
  store.session.getChannelMessages = async () => [{ ...acknowledged, clientMessageId: '' }];
  await store.loadChannelMessages('area', channel);
  assert.equal(items().length, 1);
  assert.equal(store.getChatMessage(channel, 'server-id').clientMessageId, 'tmp');
  assert.equal(source.getData(0), row);
  store.setThemeMode(undefined, 'light');
  storage.set('oopzChatEmojiFontReady', true);
  sync();
  assert.equal(source.getData(0).key, key);
  assert.deepEqual(events.splice(0), []);
  const timeline = readFileSync(join(sources, 'components/ChatTimeline.ets'), 'utf8');
  assert.match(timeline, /\(message: ChatMessageItem\) => message\.key\)/);
  const rowSource = readFileSync(join(sources, 'components/ChatMessageRow.ets'), 'utf8');
  assert.match(rowSource, /@StorageProp\('oopzIsDark'\)/);
  assert.match(rowSource, /@StorageProp\('oopzChatEmojiFontReady'\)/);

  const history = deferred();
  store.session.getChannelMessages = () => history.promise;
  const refresh = store.loadChannelMessages('area', channel);
  const reply = message('reply', 30, { referenceMessageId: 'server-id', senderUid: 'other' });
  store.ws.callbacks.onChatMessage(reply);
  await flush();
  assert.deepEqual(events.splice(0), ['add:1:reply']);
  assert.equal(fastAppends, 2, 'new messages append without reconciling the entire timeline');
  const replyRow = source.getData(1);
  assert.equal(replyRow.content.reference.excerpt, '[表情]');
  history.resolve([message('older', 10), { ...acknowledged, clientMessageId: '' }]);
  await refresh;
  assert.deepEqual(events.splice(0), ['add:0:older']);
  assert.equal(source.indexOf(key), 1, 'prepending history retains the anchor key');
  assert.equal(source.getData(2), replyRow, 'concurrent message survives history refresh');

  store.ws.callbacks.onMessageRecall('area', channel, 'server-id');
  assert.equal(source.indexOf(key), -1);
  assert.equal(source.getData(1), replyRow);
  assert.equal(replyRow.content.reference.excerpt, '引用的消息已撤回');
  assert.deepEqual(events.splice(0), ['delete:1', 'change:1']);
  store.ws.callbacks.onChatMessage(acknowledged);
  await flush();
  assert.equal(source.indexOf(key), -1, 'late WS echo cannot resurrect a recalled message');
  assert.deepEqual(events.splice(0), []);
  source.reset();
  assert.deepEqual(events.splice(0), ['reload']);
  source.unregisterDataChangeListener(changes);
  sync();
  assert.deepEqual(events, []);
  console.log('ChatMessageDataSource: append/update/delete/reload, client-to-server key, theme/font, history and recall passed');
}

await testVoiceSession();
await testAppStore();
await testVoiceRoute();
await testChatTimeline();
