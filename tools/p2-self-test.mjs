import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';
import { deflateRawSync, deflateSync } from 'node:zlib';
import { assertPageOrder, pageMethods, pageMethodSource, testBottomBarViews } from './native-page-test.mjs';

const sdk = process.env.DEVECO_SDK_HOME;
const requireFromHere = createRequire(import.meta.url);
function loadTypeScript() {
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
  async getChannelReactions() { return new Map(); }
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

async function testPrivacyPolicy() {
  const { load } = runtime({});
  const policy = load('common/PrivacyPolicy');
  assert.equal(policy.OPERATOR_NAME, 'LEONEAST');
  assert.equal(policy.CONTACT_EMAIL, 'xuyusennuaa@gmail.com');
  assert.equal(policy.PRIVACY_POLICY_URL, 'https://real-LEONEAST.github.io/OopzHM/legal/privacy.html');
  assert.equal(policy.USER_AGREEMENT_URL, 'https://real-LEONEAST.github.io/OopzHM/legal/user-agreement.html');
  assert.equal('privacyConsentRequired' in policy, false, 'first-launch consent gate is removed');

  const root = fileURLToPath(new URL('../', import.meta.url));
  const privacy = readFileSync(join(root, 'docs/legal/privacy.html'), 'utf8');
  const agreement = readFileSync(join(root, 'docs/legal/user-agreement.html'), 'utf8');
  const css = readFileSync(join(root, 'docs/legal/style.css'), 'utf8');
  for (const document of [privacy, agreement]) {
    assert.match(document, /<meta name="viewport"/);
    assert.match(document, /LEONEAST/);
    assert.match(document, /xuyusennuaa@gmail\.com/);
    assert.match(document, /2026-12-15/);
    assert.doesNotMatch(document, /<script/i, 'legal pages must not load scripts');
    assert.doesNotMatch(document, /https?:\/\/[^"]+\.(?:js|css|woff2?)/i, 'no external runtime assets');
  }
  assert.match(privacy, /href="user-agreement\.html"/);
  assert.match(agreement, /href="privacy\.html"/);
  assert.match(privacy, /ohos\.permission\.MICROPHONE/);
  assert.match(privacy, /KEEP_BACKGROUND_RUNNING/);
  assert.match(privacy, /DETECT_GESTURE/);
  assert.match(privacy, /INTERNET/);
  assert.ok(css.length > 0);

  const ability = readFileSync(join(sources, 'entryability/EntryAbility.ets'), 'utf8');
  assert.doesNotMatch(ability, /PrivacyConsent|loadPrivacyConsent|oopzPrivacyConsent/);
  const abilityLoad = ability.slice(ability.indexOf('private async loadWindowContent'));
  assert.match(abilityLoad, /await windowStage\.loadContent\(this\.page\)/);
  assert.ok(abilityLoad.indexOf('await store.loadUiPrefs(this.context)') < abilityLoad.indexOf('await windowStage.loadContent(this.page)'),
    'local preferences load before the native page');
  assert.equal(existsSync(join(sources, 'pages/PrivacyConsent.ets')), false, 'first-launch consent page is removed');
  assert.equal(existsSync(join(sources, 'common/PrivacyConsentStore.ets')), false, 'local consent storage is removed');
  const pages = JSON.parse(readFileSync(join(root, 'entry/src/main/resources/base/profile/main_pages.json'), 'utf8'));
  assert.ok(!pages.src.includes('pages/PrivacyConsent'));
  assert.ok(pages.src.includes('pages/NativeVoice'));
  const native = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  assert.doesNotMatch(native, /oopzPrivacyConsentRequired|pages\/PrivacyConsent/);
  const login = readFileSync(join(sources, 'components/LoginForm.ets'), 'utf8');
  const account = readFileSync(join(sources, 'components/AccountPanel.ets'), 'utf8');
  assert.match(login, /PRIVACY_POLICY_URL/);
  assert.match(login, /USER_AGREEMENT_URL/);
  assert.match(account, /PRIVACY_POLICY_URL/);
  assert.match(account, /USER_AGREEMENT_URL/);

  const calls = { on: 0, off: 0 };
  const motionMock = {
    HoldingHandStatus: { UNKNOWN_STATUS: 0, LEFT_HAND_HELD: 1, RIGHT_HAND_HELD: 2 },
    on: () => { calls.on++; }, off: () => { calls.off++; }
  };
  const mocks = storeMocks();
  mocks['@kit.MultimodalAwarenessKit'] = { motion: motionMock };
  mocks['common/PlatformCompat'] = { supportsApi: (_version, capability) => capability === 'SystemCapability.MultimodalAwareness.Motion' };
  const { load: loadStore } = runtime(mocks);
  const store = loadStore('store/AppStore').AppStore.get();
  store.setForeground(true);
  assert.equal(calls.on, 1, 'foreground enables grip observation without a consent gate');
  store.setGripEnabled(undefined, true);
  assert.equal(calls.on, 1);
  store.setGripEnabled(undefined, false);
  assert.equal(calls.off, 1, 'disabling grip releases the subscription');
  store.setGripEnabled(undefined, true);
  assert.equal(calls.on, 2);
  store.setForeground(false);
  assert.equal(calls.off, 2, 'background releases the subscription');
  store.setForeground(true);
  assert.equal(calls.on, 3);
  console.log('Privacy policy: in-app legal links, static legal pages, removed first-launch consent gate and grip observation passed');
}

async function testGlassPreferences() {
  const saved = new Map([['immersiveLight', false]]);
  const reads = [], writes = [];
  const blocked = deferred();
  const mocks = storeMocks();
  mocks['@kit.ArkData'].preferences.getPreferences = async (_context, name) => ({
    get: async (key, fallback) => {
      reads.push([name, key, fallback]);
      return saved.get(key) ?? fallback;
    },
    has: async key => saved.has(key),
    delete: async key => saved.delete(key),
    put: async (key, value) => {
      writes.push([name, key, value]);
      saved.set(key, value);
    },
    flush: async () => {
      if (writes.length === 1) await blocked.promise;
    }
  });
  const launch = async expected => {
    const { load, storage } = runtime(mocks);
    const store = load('store/AppStore').AppStore.get();
    assert.equal(storage.get('oopzGlassEnabled'), true);
    await Promise.all([store.loadUiPrefs({}), store.loadUiPrefs({})]);
    assert.equal(storage.get('oopzGlassEnabled'), expected);
    assert.deepEqual(reads.splice(0).filter(([, key]) => ['glassEnabled', 'immersiveLight'].includes(key)),
      [['oopz_ui_prefs', 'glassEnabled', true]]);
    assert.equal(saved.has('immersiveLight'), false);
    return { store, storage };
  };
  const { store, storage } = await launch(true);
  assert.equal(saved.has('glassEnabled'), false, 'opening settings does not persist a default');
  const pending = [];
  for (const enabled of [false, true, false]) {
    pending.push(store.setGlassEnabled({}, enabled));
    assert.equal(storage.get('oopzGlassEnabled'), enabled, 'UI changes synchronously');
  }
  await flush();
  assert.deepEqual(writes, [['oopz_ui_prefs', 'glassEnabled', false]], 'the next put must wait for flush');
  blocked.resolve();
  await Promise.all(pending);
  assert.deepEqual(writes, [false, true, false].map(enabled => ['oopz_ui_prefs', 'glassEnabled', enabled]));
  saved.set('immersiveLight', true);
  const second = await launch(false);
  await second.store.setGlassEnabled({}, true);
  await launch(true);
  saved.set('glassEnabled', 'bad');
  await launch(true);
  console.log('Glass preference: defaults, legacy cleanup, rapid changes, serialized flushes and restarts passed');
}

async function testVoiceModePreferences() {
  const saved = new Map();
  const mocks = storeMocks();
  mocks['@kit.ArkData'].preferences.getPreferences = async () => ({
    get: async (key, fallback) => saved.get(key) ?? fallback,
    has: async (key) => saved.has(key),
    put: async (key, value) => saved.set(key, value),
    flush: async () => {}
  });
  const launch = async (expected) => {
    const { load, storage } = runtime(mocks);
    const store = load('store/AppStore').AppStore.get();
    assert.equal(storage.get('oopzVoiceMode'), 'native-voip');
    await store.loadUiPrefs({});
    assert.equal(storage.get('oopzVoiceMode'), expected);
    return store;
  };
  const first = await launch('native-voip');
  assert.equal(saved.has('voiceMode'), false, 'opening the app never persists an implicit choice');
  await first.setVoiceMode({}, 'standard');
  assert.equal(saved.get('voiceMode'), 'standard');
  const second = await launch('standard');
  await second.setVoiceMode({}, 'native-voip');
  assert.equal(saved.get('voiceMode'), 'native-voip');
  await launch('native-voip');
  saved.set('voiceMode', 'invalid');
  await launch('native-voip');
  console.log('VoiceMode: native default and explicit preferences across restarts passed');
}

async function testRtcOwnershipEvents() {
  const trace = [];
  const time = clock();
  let callback;
  let handler;
  const constants = {
    ConnectionState: { CONNECTED: 3, RECONNECTING: 4, FAILED: 5 },
    ConnectionChangedReason: { BANNED_BY_SERVER: 3, REJECTED_BY_SERVER: 10, SAME_UID_LOGIN: 19 },
    ErrorCode: { ERR_JOIN_CHANNEL_REJECTED: 17, ERR_ALREADY_IN_USE: 19 },
    LogLevel: {}, AudioProfileType: {}, AudioScenarioType: {}, ChannelProfile: {}, ClientRole: {}
  };
  const engine = {
    enableAudio: () => 0, enableAudioVolumeIndication: nothing, setAudioProfile: nothing,
    setAudioScenario: nothing, adjustRecordingSignalVolume: nothing, joinChannelWithOptions: () => 0,
    leaveChannel: () => trace.push('standard:leave')
  };
  const sdk = {
    Constants: constants, ChannelMediaOptions: class {}, LogConfig: class {},
    RtcEngineConfig: class { constructor(_context, _app, events) { handler = events; } },
    RtcEngine: { create: () => engine, destroy: async () => trace.push('standard:destroy') }
  };
  const bridge = {
    join: (...args) => { callback = args.at(-1); return [0, 0, 0, 0, 0, 0]; },
    stats: () => [2, 0, 0, 0, 0, 0, 0],
    close: () => trace.push('native:leave')
  };
  const { load } = runtime({
    '@kit.AbilityKit': {}, '@kit.BasicServicesKit': {}, '@kit.CoreFileKit': {},
    '@kit.AudioKit': { audio: { AudioSamplingRate: {}, AudioChannel: {}, AudioSampleFormat: {}, AudioEncodingType: {} } },
    '@kit.PerformanceAnalysisKit': logger, '@shengwang/rtc-voice': sdk,
    'store/AppStore': {}, 'liboopz_voip_trial.so': { default: bridge }
  }, time.platform);
  const events = {
    microphoneChanged: nothing, peerCountChanged: nothing, audioStats: nothing,
    connected: () => trace.push('connected'), reconnecting: reason => trace.push('reconnecting:' + reason),
    connectionFailed: reason => trace.push('failed:' + reason), error: code => trace.push('error:' + code),
    joinRejected: () => trace.push('busy')
  };
  const trial = new (load('voice/CppVoipTrial').CppVoipTrial)({}, events, 100);
  trial.openSystemAudio = async () => {};
  await trial.start({}, true);
  callback([4, 3, 1]);
  callback([4, 4, 19]);
  callback([5, 123]);
  assert.deepEqual(trace, ['connected', 'failed:19', 'error:123'], 'no dependency on the two-second poll');
  const nativeClose = trial.close();
  assert.equal(trace.at(-1), 'native:leave');
  callback([4, 4, 2]);
  await nativeClose;
  assert.equal(trace.at(-1), 'native:leave');
  trace.length = 0;
  const rtc = new (load('voice/NativeRtcCall').NativeRtcCall)();
  await rtc.start({}, {}, events, true, 100, 'standard');
  handler.onConnectionStateChanged(4, 2);
  handler.onConnectionStateChanged(4, 19);
  handler.onConnectionStateChanged(4, 3);
  const closing = rtc.close();
  handler.onRejoinChannelSuccess();
  assert.deepEqual(trace, ['reconnecting:2', 'failed:19', 'failed:3', 'standard:leave', 'standard:destroy']);
  await closing;
  engine.joinChannelWithOptions = () => -17;
  assert.equal(await rtc.start({}, {}, events, true, 100, 'standard'), false);
  assert.equal(trace.at(-1), 'busy');
  await rtc.close();
}

async function testVoiceSession() {
  const time = clock();
  const trace = [];
  let rtcEvents;
  let onFocus;
  let micStarts = 0;
  let permission = 0;
  const mocks = storeMocks();
  mocks['@kit.AbilityKit'].abilityAccessCtrl.createAtManager = () => ({
    requestPermissionsFromUser: async () => ({ authResults: [permission] })
  });
  class FakeRtc {
    static sdkVersion() { return 'test'; }
    async start(_context, room, events, _live, _gain, mode) {
      trace.push(`rtc:${room.channel}`);
      trace.push(`mode:${mode}`);
      if (room.channel === 'one' && mode === 'native-voip') return false;
      rtcEvents = events;
      if (room.channel === 'handoff') {
        assert.ok(room.muted && room.speakerMuted, 'mute before the first RTC frame');
        return true;
      }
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
    ...mocks,
    '@kit.BackgroundTasksKit': {},
    'common/BuildFlags': { IS_MATE90_EMULATOR: false },
    'desktop/PcTrayManager': { PcTrayManager: { get: () => ({ setCallActionHandler: nothing, updateTrayState: nothing }) } },
    'voice/CallLiveView': { CallLiveView: { get: () => ({ start: async () => false, update: async () => false, stop: async () => false }) } },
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
  let notice;
  const unsubscribe = controller.subscribe((snapshot) => { state = snapshot.state; notice = snapshot.notice; });
  assert.equal(await controller.readyForContinuation(), true);
  const handoff = { timestamp: 100000, muted: true, speakerMuted: true };
  const target = channel('handoff');
  const beginHandoff = async () => {
    const before = trace.length;
    await controller.join(area, target, { ...handoff, timestamp: time.platform.Date.now() });
    assert.equal(state, CallState.JOINING);
    time.advance(899);
    await flush();
    assert.equal(trace.length, before, 'target must wait before registering with Oopz');
    time.advance(1);
    await flush();
  };
  store.membersByChannel.set('handoff', [{ uid: 'self' }, { uid: 'peer' }]);
  store.session.channelMembers = async () => new Map(store.membersByChannel);
  const visible = () => [...store.visibleVoiceMembers('handoff', storage.get('oopzInCall'))].map((m) => m.uid);
  assert.deepEqual(visible(), ['peer'], 'presence from another device is not a local call');
  assert.equal(store.membersByChannel.get('handoff').length, 2);
  permission = -1;
  await controller.join(area, target, handoff);
  assert.equal(state, CallState.IDLE);
  assert.equal(storage.get('oopzInCall'), false);
  assert.match(notice, /麦克风权限/);
  assert.ok(!trace.includes('enter:handoff'));
  permission = 0;
  await controller.join(area, target, { ...handoff, timestamp: 1 });
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /过期/);
  assert.ok(!trace.includes('enter:handoff'));
  await controller.join(area, target, { ...handoff, timestamp: 40100 });
  time.advance(900);
  await flush();
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /过期/);
  assert.ok(!trace.includes('enter:handoff'), 'TTL also applies after the target settle delay');
  await beginHandoff();
  rtcEvents.reconnecting(2);
  rtcEvents.peerCountChanged(1);
  assert.equal(state, CallState.JOINING);
  assert.equal(storage.get('oopzInCall'), false);
  assert.equal(storage.get('oopzCallChannelId'), '');
  assert.deepEqual(visible(), ['peer']);
  rtcEvents.connectionFailed(8);
  await flush();
  assert.equal(state, CallState.IDLE);
  assert.equal(storage.get('oopzInCall'), false);
  assert.match(notice, /过期/);
  rtcEvents.connected();
  assert.equal(state, CallState.IDLE, 'late success must not resurrect a failed attempt');
  trace.length = 0;
  await beginHandoff();
  const rejected = rtcEvents;
  rejected.connectionFailed(10);
  await flush();
  rejected.connected();
  rejected.tokenExpiring();
  time.advance(599);
  await flush();
  assert.equal(state, CallState.JOINING);
  assert.equal(storage.get('oopzInCall'), false);
  assert.equal(trace.filter(item => item === 'rtc:handoff').length, 1);
  time.advance(1);
  await flush();
  assert.notEqual(rtcEvents, rejected);
  rtcEvents.error(17);
  await flush();
  time.advance(1400);
  await flush();
  rtcEvents.connectionFailed(10);
  await flush();
  time.advance(60000);
  await flush();
  assert.equal(trace.filter(item => item === 'rtc:handoff').length, 3);
  assert.equal(trace.filter(item => item === 'enter:handoff').length, 1);
  assert.ok(!trace.includes('renew:handoff'));
  assert.equal(state, CallState.IDLE);
  assert.equal(storage.get('oopzInCall'), false);
  assert.match(notice, /冲突/);
  const normalEnter = store.session.enter;
  let busy = 0;
  store.session.enter = async (...args) => {
    if (++busy === 1) throw new Error('HTTP 409');
    return normalEnter(...args);
  };
  await beginHandoff();
  assert.equal(busy, 1);
  time.advance(600);
  await flush();
  assert.equal(busy, 2);
  store.session.enter = normalEnter;
  rtcEvents.connected();
  assert.equal(state, CallState.CONNECTED);
  assert.equal(storage.get('oopzInCall'), true);
  assert.equal(storage.get('oopzCallMuted'), true);
  assert.equal(storage.get('oopzCallSpeakerMuted'), true);
  assert.deepEqual(visible(), ['self', 'peer']);
  rtcEvents.connectionFailed(19);
  rtcEvents.reconnecting(2);
  rtcEvents.connected();
  rtcEvents.tokenExpiring();
  await flush();
  time.advance(60000);
  await flush();
  assert.match(notice, /通话已切换至其他设备/);
  assert.ok(!trace.includes('renew:handoff'));
  assert.equal(state, CallState.IDLE);
  assert.equal(storage.get('oopzInCall'), false);
  assert.deepEqual(visible(), ['peer']);
  assert.ok(!trace.includes('leave:handoff'), 'never delete account membership owned by the other device');

  await beginHandoff();
  rtcEvents.connectionFailed(10);
  await flush();
  store.ws.callbacks.onAccountReplaced();
  await flush();
  const afterKick = trace.length;
  time.advance(60000);
  await flush();
  assert.equal(trace.length, afterKick, 'signalling takeover cancels queued RTC retry');
  assert.equal(state, CallState.IDLE);
  await beginHandoff();
  time.advance(20000);
  await flush();
  rtcEvents.connected();
  assert.equal(state, CallState.IDLE, 'no success callback within deadline');
  assert.match(notice, /超时/);

  trace.length = 0;
  const pendingRenew = deferred();
  const normalRenew = store.session.refresh;
  store.session.refresh = () => { trace.push('pending'); return pendingRenew.promise; };
  await controller.join(area, channel('source'));
  const sourceEvents = rtcEvents;
  sourceEvents.tokenExpiring();
  await flush();
  assert.ok(trace.includes('pending'));
  const releasing = controller.handOff();
  assert.equal(state, CallState.HANDING_OFF);
  assert.equal(storage.get('oopzInCall'), false);
  assert.ok(trace.includes('rtc:close') && trace.includes('route:close'), 'leave starts synchronously');
  sourceEvents.tokenExpiring();
  sourceEvents.reconnecting(2);
  sourceEvents.connected();
  onFocus('resumed');
  await controller.switchRoom(area, channel('blocked'));
  time.advance(2000);
  await flush();
  assert.equal(state, CallState.HANDING_OFF, 'wait for dispatched enter-style renewal');
  assert.ok(trace.includes('task:stop'));
  pendingRenew.resolve('late');
  assert.equal(await releasing, true);
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /通话已流转至其他设备/);
  sourceEvents.connected();
  sourceEvents.tokenExpiring();
  time.advance(60000);
  await flush();
  assert.equal(trace.filter(item => item === 'pending').length, 1);
  assert.ok(!trace.some(item => ['token:late', 'leave:source', 'enter:blocked'].includes(item)));
  const stuck = deferred();
  store.session.refresh = () => stuck.promise;
  await controller.join(area, channel('slow'));
  rtcEvents.tokenExpiring();
  await flush();
  const timeout = controller.handOff();
  await flush();
  time.advance(2500);
  assert.equal(await timeout, false, 'a stalled renewal cannot authorize a target join');
  await flush();
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /接续未完成/);
  stuck.resolve('after-timeout');
  await flush();
  assert.ok(!trace.includes('token:after-timeout'));
  store.session.refresh = normalRenew;
  await beginHandoff();
  assert.ok(trace.indexOf('task:stop') < trace.indexOf('enter:handoff'));
  rtcEvents.connectionFailed(10);
  await flush();
  time.advance(600);
  await flush();
  rtcEvents.connected();
  assert.equal(state, CallState.CONNECTED, 'RTC rejection followed by success');
  const selfLeft = (id, uid) => store.ws.callbacks.onVoicePresence({
    areaId: 'area', channelId: id, persons: [uid], entered: false
  });
  selfLeft('other', 'self');
  selfLeft('handoff', 'peer');
  assert.equal(state, CallState.CONNECTED);
  selfLeft('handoff', 'self');
  await flush();
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /移出/);
  for (const stop of [
    events => events.error(123),
    events => events.connectionFailed(3),
    events => { events.reconnecting(2); time.advance(20000); },
    events => {
      for (let i = 0; i < 3; i++) {
        events.reconnecting(2);
        time.advance(15000);
        events.connected();
      }
    }
  ]) {
    await controller.join(area, channel('manual'));
    assert.equal(state, CallState.CONNECTED, 'manual join is available after release');
    stop(rtcEvents);
    rtcEvents.tokenExpiring();
    await flush();
    time.advance(60000);
    await flush();
    assert.equal(state, CallState.IDLE);
    assert.equal(storage.get('oopzInCall'), false);
  }
  assert.ok(!trace.some(item => item.startsWith('renew:') || item.startsWith('leave:')));
  await controller.join(area, channel('taken'));
  store.session.refresh = async () => { throw new Error('账号在其他设备登录'); };
  rtcEvents.tokenExpiring();
  await flush();
  assert.equal(state, CallState.IDLE);
  assert.match(notice, /通话已切换至其他设备/);
  assert.ok(!trace.includes('leave:taken'));
  store.session.refresh = normalRenew;
  trace.length = 0;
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
  const startup = trace.slice(trace.indexOf('enter:one'));
  assert.deepEqual(startup.filter((event) => event.startsWith('mode:')), ['mode:native-voip', 'mode:standard']);
  assert.equal(startup.filter((event) => event === 'enter:one').length, 1, 'fallback keeps room membership');
  const cleanup = startup.slice(startup.indexOf('mode:native-voip'), startup.indexOf('mode:standard'));
  assert.ok(cleanup.includes('rtc:close') && cleanup.includes('route:close'), 'release native audio before retry');
  assert.equal(storage.get('oopzActiveVoiceMode'), 'standard');
  assert.equal(storage.get('oopzVoiceMode'), 'native-voip', 'fallback is local to the current call');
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
  assert.equal(storage.get('oopzActiveVoiceMode'), 'native-voip', 'next room retries the preferred mode');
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
  console.log('VoiceSessionController: late enter, VoIP fallback, single-flight renewal, switch/logout and background task cleanup passed');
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

async function testNativeCallOutput() {
  const time = clock();
  const deviceInfo = { deviceType: 'phone' };
  const manager = monitor(), streams = monitor(), routing = monitor();
  const earpiece = { deviceType: 1 }, speaker = { deviceType: 2 };
  const bluetooth = { deviceType: 7, name: 'private name', address: 'private address' };
  const wired = { deviceType: 3, name: bluetooth.name };
  let available = [earpiece, speaker], current = earpiece;
  let renderer;
  let status;
  const requests = [], logs = [], sessions = [], mutes = [];
  const log = (...args) => logs.push(args.join(' '));
  const observe = routing.on;
  routing.on = (event, usage, cb) => { assert.equal(usage, 4); observe(event, cb); };
  routing.getAvailableDevices = usage => { assert.equal(usage, 4); return available; };
  streams.getCurrentAudioRendererInfoArraySync = () => [];
  streams.getCurrentAudioCapturerInfoArraySync = () => [];
  const change = device => {
    current = device;
    renderer.emit('outputDeviceChange', [device]);
  };
  const makeRenderer = () => ({
    ...monitor(), start: async () => {}, release: async () => {},
    getAudioStreamId: async () => 12,
    getCurrentOutputDevicesSync: () => [current],
    setDefaultOutputDevice: async type => {
      requests.push(type);
      change(available.find(device => device.deviceType === type));
    }
  });
  const audio = {
    AudioSamplingRate: {}, AudioChannel: {}, AudioSampleFormat: {}, AudioEncodingType: {},
    StreamUsage: { STREAM_USAGE_VOICE_COMMUNICATION: 2, STREAM_USAGE_VIDEO_COMMUNICATION: 17 },
    SourceType: { SOURCE_TYPE_VOICE_COMMUNICATION: 7 }, AudioDataCallbackResult: { VALID: 0 },
    DeviceUsage: { CALL_OUTPUT_DEVICES: 4 },
    DeviceType: { EARPIECE: 1, SPEAKER: 2, BLUETOOTH_SCO: 7, WIRED_HEADSET: 3 },
    getAudioManager: () => ({
      getSessionManager: () => manager, getRoutingManager: () => routing, getStreamManager: () => streams
    }),
    createAudioRenderer: async options => {
      assert.equal(options.rendererInfo.usage, audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION);
      renderer = makeRenderer();
      return renderer;
    },
    createAudioCapturer: async () => ({ ...monitor(), release: async () => {}, getAudioStreamId: async () => 13 })
  };
  const avSession = {
    CallState: { CALL_STATE_ACTIVE: 1 },
    createAVSession: async (_ctx, _tag, type) => {
      sessions.push(type);
      return { on: nothing, activate: async () => {}, destroy: async () => {},
        setAVCallState: async state => { mutes.push(state.muted); } };
    }
  };
  const bridge = { join: () => [0, 0, 0, 0, 0, 0], close: nothing, stats: () => [2, 0, 0, 0, 0, 0, 0],
    pull: buffer => { new Uint8Array(buffer).fill(9); return 9; } };
  const { load } = runtime({
    '@kit.AudioKit': { audio }, '@kit.AVSessionKit': { avSession }, '@kit.ImageKit': {}, '@kit.NetworkKit': {},
    '@kit.BasicServicesKit': { deviceInfo }, '@kit.PerformanceAnalysisKit': { hilog: { debug: log, info: log, warn: log } },
    '@shengwang/rtc-voice': { Constants: { ErrorCode: {}, ConnectionState: {}, ConnectionChangedReason: {} } },
    'liboopz_voip_trial.so': { default: bridge }, 'common/PlatformCompat': { supportsApi: () => true }
  }, time.platform);
  const route = new (load('voice/VoiceAudioRoute').VoiceAudioRoute)();
  const start = async () => {
    route.begin({}, next => { status = next; }, 'native-voip');
    const trial = new (load('voice/CppVoipTrial').CppVoipTrial)({}, {
      systemAudio: (...args) => route.observeCallStreams(...args),
      systemStreams: (...args) => route.identifySystemStreams(...args),
      microphoneChanged: nothing, peerCountChanged: nothing, audioStats: nothing
    }, 100);
    assert.equal(await trial.start({ muted: true, speakerMuted: true }, true), true);
    route.activate(true, nothing);
    await flush();
    return trial;
  };
  const trial = await start();
  assert.deepEqual(sessions, ['voice_call'], 'renderer needs no global stream records or running microphone');
  assert.equal(status.phoneOutput, '听筒');
  assert.equal(status.quickSwitch, true);
  assert.equal(await route.switchBuiltInOutput(), '');
  assert.equal(status.phoneOutput, '扬声器');
  assert.equal(await route.switchBuiltInOutput(), '');
  assert.deepEqual(requests, [2, 1]);
  available = [earpiece, speaker, bluetooth, wired];
  routing.emit('availableDeviceChange');
  assert.equal(status.quickSwitch, false, 'select external devices with the system call picker');
  assert.equal(status.pickerType, 'voice_call');
  change(bluetooth);
  assert.equal(status.phoneOutput, '蓝牙设备');
  assert.equal(status.output, bluetooth.name);
  change(wired);
  assert.equal(status.phoneOutput, '有线耳机', 'same display name, different active route');
  assert.deepEqual(requests, [2, 1], 'no headset forced via setDefaultOutputDevice');
  const buffer = new ArrayBuffer(4);
  renderer.emit('writeData', buffer);
  assert.deepEqual([...new Uint8Array(buffer)], [0, 0, 0, 0], 'switching does not clear continuation mute');
  assert.ok(mutes.length && mutes.every(Boolean));
  trial.setSpeakerMuted(false);
  renderer.emit('writeData', buffer);
  assert.deepEqual([...new Uint8Array(buffer)], [9, 9, 9, 9]);
  available = [speaker, earpiece];
  routing.emit('availableDeviceChange');
  current = earpiece;
  manager.emit('currentOutputDeviceChanged');
  assert.equal(status.quickSwitch, true);
  renderer.setDefaultOutputDevice = async type => { requests.push(type); };
  const delayed = route.switchBuiltInOutput();
  await flush();
  assert.equal(status.phoneOutput, '听筒', 'API acceptance alone cannot flip the icon');
  await route.switchBuiltInOutput();
  change(speaker);
  assert.equal(status.phoneOutput, '扬声器');
  time.advance(1000);
  assert.equal(await delayed, '');
  assert.deepEqual(requests, [2, 1, 2], 'collapse repeated taps while confirming');
  const ignored = route.switchBuiltInOutput();
  await flush();
  time.advance(1000);
  assert.match(await ignored, /未能切换/);
  assert.deepEqual(requests.slice(-2), [1, 2], 'undo a deferred default when audio did not move');
  assert.equal(status.phoneOutput, '扬声器');
  assert.equal(status.quickSwitch, false);
  const stale = renderer.callbacks.get('outputDeviceChange');
  await route.close();
  await trial.close();
  assert.ok([manager, streams, routing].every(source => source.callbacks.size === 0));
  assert.equal(renderer.callbacks.has('outputDeviceChange'), false);
  current = earpiece;
  const nextTrial = await start();
  stale([bluetooth]);
  assert.equal(status.phoneOutput, '听筒', 'a previous renderer cannot change the new call');
  renderer.setDefaultOutputDevice = async () => { throw { code: 6800103 }; };
  assert.match(await route.switchBuiltInOutput(), /未能切换/);
  assert.equal(status.phoneOutput, '听筒');
  assert.equal(status.quickSwitch, false);
  assert.ok(logs.some(line => line.includes('6800103')));
  assert.doesNotMatch(logs.join('\n'), /private name|private address/);
  await route.close();
  await nextTrial.close();
  const normalSession = avSession.createAVSession;
  avSession.createAVSession = async () => { throw { code: 6600101 }; };
  const unavailable = await start();
  assert.equal(status.pickerType, undefined);
  assert.equal(await route.switchBuiltInOutput(), '', 'built-in switching works without AVSession');
  assert.equal(status.phoneOutput, '扬声器');
  available = [earpiece, speaker, bluetooth];
  routing.emit('availableDeviceChange');
  change(bluetooth);
  renderer.getCurrentOutputDevicesSync = () => { throw { code: 6800301 }; };
  assert.match(await route.switchBuiltInOutput(), /系统声音面板/);
  assert.equal(status.phoneOutput, '蓝牙设备', 'retain last confirmed route while the renderer query is unavailable');
  await route.close();
  await unavailable.close();
  avSession.createAVSession = normalSession;
  current = earpiece;
  available = [earpiece, speaker];
  const closing = await start();
  const pending = deferred();
  renderer.setDefaultOutputDevice = () => pending.promise;
  const request = route.switchBuiltInOutput();
  await route.close();
  await closing.close();
  pending.resolve();
  assert.equal(await request, '', 'a late reply cannot show a toast or roll back a later call');
  for (const type of ['tablet', '2in1']) {
    deviceInfo.deviceType = type;
    const other = await start();
    assert.equal(status.phoneOutput, undefined);
    assert.equal(status.pickerType, 'voice_call');
    await route.close();
    await other.close();
  }
  const controls = readFileSync(join(sources, 'components/VoiceCallControls.ets'), 'utf8');
  assert.match(controls, /!this\.routes\.quickSwitch[\s\S]*?AVCastPicker\(\{\s*sessionType: 'voice_call'/);
  assert.match(controls, /this\.voice\.switchBuiltInOutput\(\)[\s\S]*?showToast/);
  console.log('Native VoIP: renderer routing, headset picker, mute, rollback, stale callbacks and restart passed');
}

function testChatPolish() {
  const { load: loadDrafts } = runtime({});
  const { ChatDrafts, channelDraftKey } = loadDrafts('common/ChatDrafts');
  const drafts = new ChatDrafts();
  drafts.save('channel-a', '草稿 A');
  drafts.save('channel-b', '草稿 B');
  assert.equal(drafts.restore('channel-a'), '草稿 A');
  assert.equal(drafts.restore('channel-b'), '草稿 B');
  assert.equal(drafts.restore('channel-c'), '');
  drafts.save('channel-a', '新草稿 A');
  assert.equal(drafts.restore('channel-b'), '草稿 B', 'saving one channel does not touch another');
  drafts.clear('channel-b', '旧草稿 B');
  assert.equal(drafts.restore('channel-b'), '草稿 B', 'stale send result does not clear a newer draft');
  drafts.clear('channel-b', '草稿 B');
  assert.equal(drafts.restore('channel-b'), '');
  drafts.save('channel-a', '');
  assert.equal(drafts.restore('channel-a'), '');
  drafts.save('channel-c', 'C');
  drafts.clearAll();
  assert.equal(drafts.size(), 0);
  for (let index = 0; index <= 100; index++) drafts.save(`channel-${index}`, `draft-${index}`);
  assert.equal(drafts.size(), 100, 'draft store caps retained channels');
  assert.equal(drafts.restore('channel-0'), '', 'oldest channel draft is evicted');
  assert.equal(drafts.restore('channel-1'), 'draft-1');
  assert.equal(drafts.restore('channel-100'), 'draft-100');
  const first = channelDraftKey('area-a', 'same');
  const second = channelDraftKey('area-b', 'same');
  const other = channelDraftKey('area-a', 'other');
  const mentionDraft = { text: '@u1 @全体成员', mentionList: ['u1', 'deleted'], isMentionAll: true };
  drafts.saveDraft(first, mentionDraft);
  drafts.saveDraft(second, { text: '@u2', mentionList: ['u2'], isMentionAll: false });
  assert.deepEqual([...drafts.restoreDraft(first).mentionList], ['u1']);
  assert.equal(drafts.restoreDraft(first).isMentionAll, true);
  assert.equal(drafts.restoreDraft(second).isMentionAll, false);
  assert.equal(drafts.restoreDraft(other).mentionList.length, 0);
  drafts.restoreDraft(first).mentionList.pop();
  assert.equal(drafts.restoreDraft(first).mentionList.length, 1);
  drafts.clear(first, 'stale text');
  assert.equal(drafts.restore(first), mentionDraft.text);
  drafts.clearAll();
  assert.equal(drafts.restoreDraft(first).isMentionAll, false);
  assert.equal(drafts.restoreDraft(second).text, '');

  const protocolMocks = {
    '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  };
  const protocol = runtime(protocolMocks).load('oopz/OopzSession');
  const message = {
    messageId: 'm1', clientMessageId: '', areaId: 'area', channelId: 'channel', senderUid: 'other',
    content: 'hello', timestampMs: 1, attachments: []
  };
  assert.equal(protocol.chatReplyReference(undefined), undefined);
  assert.equal(protocol.chatReplyReference({ ...message, messageId: '' }), undefined);
  assert.equal(protocol.chatReplyReference(message).senderUid, 'other', 'reply target is not limited to own messages');

  const { load } = runtime({ ...protocolMocks, 'oopz/OopzSession': protocol });
  const { isChatImage } = load('components/ChatMessageDataSource');
  const attachment = (attachmentType, url, displayName = '') => ({
    attachmentType, url, fileKey: '', width: 0, height: 0, displayName
  });
  assert.equal(isChatImage(attachment('IMAGE', 'https://cdn.example/a.webp')), true);
  assert.equal(isChatImage(attachment('IMAGE', 'https://cdn.example/opaque?id=1')), true);
  assert.equal(isChatImage(attachment('IMAGE/PNG', 'https://cdn.example/pic')), true);
  assert.equal(isChatImage(attachment('IMAGE', 'https://cdn.example/file.pdf')), false);
  assert.equal(isChatImage(attachment('IMAGE', 'https://cdn.example/a.png', '报告.pdf')), false);
  assert.equal(isChatImage(attachment('', 'https://cdn.example/a.png')), true);
  assert.equal(isChatImage(attachment('', 'https://cdn.example/file.pdf')), false);
  assert.equal(isChatImage(attachment('FILE', 'https://cdn.example/a.png')), false);
  assert.equal(isChatImage(attachment('IMAGE', '')), false);

  const native = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  assert.match(native, /chatDrafts\.saveDraft\(channelDraftKey\(previousArea .*previousChannel .*this\.chatDraft\)/);
  assert.match(native, /chatDrafts\.restoreDraft\(channelDraftKey\(this\.selectedAreaId, nextChannel/);
  assert.match(native, /chatDrafts\.clear\(channelDraftKey\(areaId, ch\.channelId\), draft\)/);
  assert.match(native, /chatDrafts\.clearAll\(\)/);
  assert.match(native, /subscribeBeforeLogout\(async \(\) => \{/);
  const replyStart = native.indexOf('private chooseChatReply');
  const replyEnd = native.indexOf('private async copyChatMessage');
  assert.ok(replyStart >= 0 && replyEnd > replyStart);
  const replyBlock = native.slice(replyStart, replyEnd);
  assert.match(replyBlock, /actionArea !== this\.selectedAreaId \|\| this\.actionChannel !== this\.selectedChannelId/);
  assert.match(replyBlock, /if \(!original \|\| this\.actionSelfUid !== \(this\.store\.session\.getCred\(\)\?\.personUid \?\? ''\)\)/);
  assert.match(replyBlock, /chatReplyReference\(original\)/);
  assert.match(native, /data\.getRecordCount\(\)/);
  assert.match(native, /record\.mimeType === pasteboard\.MIMETYPE_PIXELMAP/);
  assert.match(native, /record\.pixelMap !== undefined/);

  const row = readFileSync(join(sources, 'components/ChatMessageRow.ets'), 'utf8');
  assert.match(row, /\.enableDataDetector\(true\)/);
  assert.match(row, /\.dataDetectorConfig\(\{ types: \[TextDataDetectorType\.URL\]/);
  assert.match(row, /markAttachmentFailed/);
  assert.match(row, /retryAttachment/);
  assert.match(row, /attachmentPlaceholder/);
  assert.match(row, /attachmentCard/);
  assert.match(row, /sys\.symbol\.arrow_clockwise/);
  assert.match(row, /accessibilityText\('重新加载图片'\)/);
  assert.doesNotMatch(row, /非图片附件，无法预览/);
  console.log('Chat polish: per-channel drafts, reply target/account guard, attachment classification and row safeguards passed');
}

async function testAttachmentTransfer() {
  const url = 'https://cdn.example/a.pdf?sign=private-test';
  const file = { attachmentType: 'FILE', displayName: url, url };
  const context = { cacheDir: '/cache' };
  const seen = [];
  const caps = new Set();
  let result = new ArrayBuffer(3);
  let pick = ['file://docs/a.pdf'];
  let writeCount = 3;
  let redirects = 0;
  let previewOk = false;
  let shareOk = false;
  const deviceInfo = { sdkApiVersion: 13 };
  const timer = clock();
  timer.advance(600000);
  let options;
  const { load } = runtime({
    '@kit.ArkTS': { util: { generateRandomUUID: () => 'a'.repeat(36) } },
    '@kit.BasicServicesKit': { deviceInfo },
    '@kit.AbilityKit': {},
    '@kit.ArkData': { uniformTypeDescriptor: { UniformDataType: { AUDIO: 'audio', FILE: 'file' } } },
    'common/PlatformCompat': { hasSystemCapability: (key) => caps.has(key) },
    '@kit.NetworkKit': { http: {
      HttpDataType: { ARRAY_BUFFER: 1 }, RequestMethod: { GET: 'GET' },
      createHttp: () => ({
        request: async (_, opts) => {
          seen.push('get');
          options = opts;
          if (!result) throw new Error(url);
          return { responseCode: 200, result, performanceTiming: { redirectTiming: redirects } };
        },
        destroy: () => seen.push('destroy')
      })
    } },
    '@kit.CoreFileKit': {
      fileIo: {
        OpenMode: { CREATE: 1, WRITE_ONLY: 2, TRUNC: 4 },
        listFile: async () => ['unrelated', 'chat-attachment-1-' + 'f'.repeat(36) + '.pdf'],
        open: async (path) => { seen.push('open ' + path); return { fd: 1 }; },
        write: async () => writeCount, close: async () => seen.push('close'),
        unlink: async (path) => seen.push('unlink ' + path)
      },
      fileUri: { getUriFromPath: (path) => 'file://' + path },
      picker: {
        DocumentSaveOptions: class {},
        DocumentViewPicker: class {
          async save(opts) { seen.push('save ' + opts.newFileNames[0]); return pick; }
        }
      }
    },
    '@kit.PreviewKit': { filePreview: {
      canPreview: async () => true,
      openPreview: async () => { seen.push('preview'); if (!previewOk) throw new Error(url); }
    } },
    '@kit.ShareKit': { systemShare: {
      SharedData: class {}, SharePreviewMode: { DETAIL: 1 }, SelectionMode: { SINGLE: 1 },
      ShareController: class {
        async show() { seen.push('share'); if (!shareOk) throw new Error(url); }
      }
    } }
  }, { ...timer.platform, ArrayBuffer });
  const { transferAttachment } = load('common/ChatAttachmentTransfer');
  const { MAX_ATTACHMENT_BYTES } = load('oopz/OopzAttachments');
  const run = async (saveOnly, overrides = {}, current = () => true) => {
    seen.length = 0;
    const status = await transferAttachment(context, { ...file, ...overrides }, saveOnly, current);
    assert.doesNotMatch(status + seen.join(' '), /sign=|private-test|unrelated/);
    return status;
  };
  assert.match(await run(true), /不支持保存/);
  assert.equal(seen.length, 0);
  caps.add('SystemCapability.FileManagement.UserFileService');
  caps.add('SystemCapability.FileManagement.FilePreview.Core');
  caps.add('SystemCapability.Collaboration.SystemShare');
  assert.match(await run(true, { url: 'file:///secret' }), /不可用/);
  assert.match(await run(true, { fileSize: MAX_ATTACHMENT_BYTES + 1 }), /上限/);
  assert.equal(seen.length, 0);
  assert.equal(await run(true), '附件已保存');
  assert.deepEqual(seen.slice(1), ['get', 'destroy', 'save a.pdf', 'open file://docs/a.pdf', 'close']);
  assert.equal(options.maxLimit, MAX_ATTACHMENT_BYTES);
  assert.equal(options.maxRedirects, undefined);
  assert.match(seen[0], /^unlink \/cache\/chat-attachment-1-/);
  pick = [];
  assert.equal(await run(true), '');
  assert.equal(seen.at(-1), 'save a.pdf');
  pick = ['file://docs/a.pdf'];
  for (result of [undefined, new ArrayBuffer(0), new ArrayBuffer(MAX_ATTACHMENT_BYTES + 1)]) {
    assert.match(await run(true), /下载失败/);
    assert.equal(seen.at(-1), 'destroy');
  }
  result = new ArrayBuffer(3);
  redirects = 1;
  assert.match(await run(true), /下载失败/);
  redirects = 0;
  deviceInfo.sdkApiVersion = 26;
  assert.equal(await run(false), '附件已保存');
  assert.equal(options.maxRedirects, 0);
  assert.equal(seen.filter(x => x === 'get').length, 1, 'fallback reuses bytes');
  assert.deepEqual(seen.slice(5, 7), ['preview', 'share']);
  assert.match(seen[7], /^unlink \/cache\/chat-attachment-/);
  assert.equal(seen[8], 'save a.pdf');
  writeCount = 1;
  assert.match(await run(false), /保存附件失败/);
  assert.match(seen[5], /^unlink \/cache\/chat-attachment-/);
  assert.equal(seen.at(-1), 'close');
  writeCount = 3;
  shareOk = true;
  assert.equal(await run(false, { attachmentType: 'AUDIO' }), '');
  assert.equal(seen.at(-1), 'share');
  assert.ok(!seen.includes('preview'));
  timer.advance(600000);
  assert.match(seen.at(-1), /^unlink \/cache\/chat-attachment-/);
  previewOk = true;
  assert.equal(await run(false), '');
  assert.equal(seen.at(-1), 'preview');
  assert.equal(await run(false, {}, () => !seen.includes('destroy')), '');
  assert.equal(seen.at(-1), 'destroy', 'stale channel cannot open a provider');
  console.log('Chat transfer: isolated save, limits, provider fallback, privacy and cache expiry passed');
}

async function testChatAttachmentsAndOfficialStickers() {
  const { load } = runtime({ '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger });
  const A = load('oopz/OopzAttachments');
  const O = load('oopz/OopzOfficialStickers');
  const att = (fields = {}) => ({
    attachmentType: '', url: '', fileKey: '', width: 0, height: 0, displayName: '',
    fileSize: 0, hash: '', animated: false, previewFileKey: '', ...fields
  });

  for (const kind of ['IMAGE', 'RAWIMAGE', 'IMAGE/GIF', 'STICKER', 'custom_sticker', 'INTERACTION_STICKER', 'GIF', 'animated_image']) {
    assert.equal(A.isImageChatAttachment(att({ attachmentType: kind, url: 'https://cdn.example/a.webp' })), true, kind);
    assert.equal(A.isImageChatAttachment(att({ attachmentType: kind, url: 'https://cdn.example/s.opaque' })), true);
    assert.equal(A.isImageChatAttachment(att({ attachmentType: kind, url: 'https://cdn.example/movie.mp4',
      displayName: 'face.png' })), false, 'URL must also veto a conflicting name');
    assert.equal(A.isImageChatAttachment(att({ attachmentType: kind, url: 'https://cdn.example/a.mp4' })), false, kind + ' video ext');
    assert.equal(A.isImageChatAttachment(att({ attachmentType: kind, url: 'https://cdn.example/a', displayName: '报告.pdf' })), false,
      kind + ' declaration ext');
  }
  assert.equal(A.isImageChatAttachment(att({ url: 'https://cdn.example/opaque', animated: true })), true, 'animated image');
  assert.equal(A.isImageChatAttachment(att({ url: 'https://cdn.example/a.mp3', animated: true })), false, 'animated audio');
  assert.equal(A.isImageChatAttachment(att({ attachmentType: 'IMAGE', url: '' })), false);
  assert.equal(A.isImageChatAttachment(att({ attachmentType: 'FILE', url: 'https://cdn.example/a.png' })), false);
  assert.equal(A.isImageChatAttachment(att({ url: 'https://cdn.example/a.png' })), true);
  assert.equal(A.isImageChatAttachment(att({ attachmentType: 'IMAGE', url: 'https://cdn.example/file.pdf' })), false);

  const video = A.chatAttachmentView(att({
    attachmentType: 'SHORT_VIDEO', url: 'https://cdn.example/v.mp4', displayName: 'clip.mp4', fileSize: 5242880, duration: 65
  }));
  assert.equal(video.kind, 'video');
  assert.equal(video.subtitle, '5 MB · 1:05');
  assert.equal(video.actionable, true);
  assert.equal(video.extension, 'mp4');
  const audio = A.chatAttachmentView(att({
    attachmentType: 'AUDIO', url: 'https://cdn.example/a.mp3', fileSize: 1024
  }));
  assert.equal(audio.kind, 'audio');
  assert.equal(audio.title, '音频附件');
  assert.equal(audio.subtitle, '1 KB');
  assert.equal(audio.actionable, true);
  const fileNoSize = A.chatAttachmentView(att({
    attachmentType: 'FILE', url: 'https://cdn.example/download?id=1', displayName: '报告.pdf'
  }));
  assert.equal(fileNoSize.kind, 'file');
  assert.equal(fileNoSize.title, '报告.pdf');
  assert.equal(fileNoSize.subtitle, '', 'unknown file size must not be guessed');
  assert.equal(fileNoSize.extension, 'pdf');
  const fileSized = A.chatAttachmentView(att({
    attachmentType: 'FILE', url: 'https://cdn.example/archive.zip', fileSize: 1572864
  }));
  assert.equal(fileSized.kind, 'file');
  assert.equal(fileSized.title, '文件附件');
  assert.equal(fileSized.subtitle, '1.5 MB');
  const unknown = A.chatAttachmentView(att({ attachmentType: 'WEIRD', url: 'https://cdn.example/x' }));
  assert.equal(unknown.kind, 'unknown');
  assert.equal(unknown.subtitle, '附件类型暂不支持');
  assert.equal(unknown.actionable, false);
  const missingUrl = A.chatAttachmentView(att({ attachmentType: 'FILE', displayName: 'missing.pdf', fileKey: 'key' }));
  assert.equal(missingUrl.kind, 'file');
  assert.equal(missingUrl.subtitle, '附件地址不可用');
  assert.equal(missingUrl.actionable, false);
  const insecure = A.chatAttachmentView(att({ attachmentType: 'FILE', url: 'http://cdn.example/a.pdf', displayName: 'a.pdf' }));
  assert.equal(insecure.subtitle, '附件地址不可用');
  assert.equal(insecure.actionable, false);

  assert.equal(A.formatAttachmentSize(0), '');
  assert.equal(A.formatAttachmentSize(999), '999 B');
  assert.equal(A.formatAttachmentSize(1024), '1 KB');
  assert.equal(A.formatAttachmentSize(1572864), '1.5 MB');
  assert.equal(A.formatAttachmentDuration(0), '');
  assert.equal(A.formatAttachmentDuration(65), '1:05');
  assert.equal(A.formatAttachmentDuration(3725), '1:02:05');
  for (const value of ['https://cdn.example/a.png?x=1', 'https://cdn.example:8443/a']) {
    assert.equal(A.isHttpsAttachmentUrl(value), true, value);
  }
  for (const value of ['http://cdn.example/a.png', 'https://a.cn@evil.com/a', 'file:///a.png', 'javascript:alert(1)',
    ' https://cdn.example/a.png', 'https://cdn.example/a.png\n', 'https:///a.png', 'https://cdn.example:70000/a', 'https://-bad.example/a', 'https://cdn.example:bad/a', 'data:image/png;base64,AA']) {
    assert.equal(A.isHttpsAttachmentUrl(value), false, value);
  }
  assert.equal(A.safeAttachmentFileName(att({ displayName: '../../evil.pdf', url: 'https://cdn.example/x.pdf' })), 'evil.pdf');
  assert.equal(A.safeAttachmentFileName(att({ displayName: '..\\..\\evil.pdf', url: 'https://cdn.example/x.pdf' })), 'evil.pdf');
  assert.equal(A.safeAttachmentFileName(att({ displayName: 'a:b*c?.pdf', url: 'https://cdn.example/x.pdf' })), 'a_b_c.pdf');
  assert.equal(A.safeAttachmentFileName(att({ displayName: '..', url: 'https://cdn.example/%E6%8A%A5%E5%91%8A.pdf' })), '报告.pdf');
  assert.equal(A.safeAttachmentFileName(att({ attachmentType: 'FILE', url: 'https://cdn.example/' })), '附件');
  assert.equal(A.safeAttachmentFileName(att({ attachmentType: 'FILE', url: 'https://cdn.example/a' })), 'a');
  assert.equal(A.safeAttachmentFileName(att({ displayName: '%2e%2e%2fsecret.pdf%3Fsign%3Dx' })), 'secret.pdf');
  assert.ok(Buffer.byteLength(A.safeAttachmentFileName(att({ displayName: '汉'.repeat(100) + '.pdf' }))) < 256);
  const primary = att({ attachmentType: 'STICKER', url: 'https://cdn.example/a.webp', fileKey: 'k', fileSize: 0 });
  const fallback = att({
    attachmentType: 'STICKER', url: 'https://cdn.example/a.webp', fileKey: 'k', fileSize: 1234, hash: 'abc',
    animated: true, previewFileKey: 'preview', mimeType: 'image/webp', duration: 8, poster: 'https://cdn.example/p.jpg',
    cover: 'https://cdn.example/c.jpg'
  });
  const merged = A.mergeChatAttachments([primary], [fallback]);
  assert.equal(merged[0].fileSize, 1234);
  assert.equal(merged[0].hash, 'abc');
  assert.equal(merged[0].animated, true);
  assert.equal(merged[0].previewFileKey, 'preview');
  assert.equal(merged[0].mimeType, 'image/webp');
  assert.equal(merged[0].duration, 8);
  assert.equal(merged[0].poster, 'https://cdn.example/p.jpg');
  assert.equal(merged[0].cover, 'https://cdn.example/c.jpg');
  assert.equal(A.mergeChatAttachments([primary], [primary])[0].fileSize, 0);
  assert.equal(A.mergeChatAttachments([primary], [{ ...fallback, fileKey: 'other' }])[0].fileSize, 0);
  assert.equal(A.mergeChatAttachments([primary], [att({ fileKey: 'other' }), fallback])[0].fileSize, 1234);
  const completePrimary = A.mergeChatAttachments([fallback], [primary]);
  assert.equal(completePrimary, completePrimary, 'complete primary stays stable');
  assert.equal(completePrimary[0].fileSize, 1234);

  const markerText = "a ![STICKER]('008') ![STICKER](\"009\") ![STICKER](010) ![STICKER]('')";
  assert.deepEqual(Array.from(O.parseOfficialStickerMarkers(markerText), (m) => m.id), ['008', '009', '010', '']);
  assert.equal(O.readableOfficialStickerText(markerText), 'a [表情 008] [表情 009] [表情 010] [表情]');
  assert.equal(O.stripOfficialStickerText("a ![STICKER]('008') b"), 'a b');
  assert.equal(O.officialStickerExcerpt("![STICKER]('008')"), '[表情]');
  assert.equal(O.officialStickerFallback('008'), '[表情 008]');
  assert.equal(O.officialStickerFallback(''), '[表情]');
  assert.equal(O.readableOfficialStickerText("![STICKER]() ![STICKER]('bad name')"), '[表情] [表情]');
  assert.equal(O.hasOfficialStickerMarker("![sticker](008)"), true);

  const entries = O.parseOfficialStickerList({ data: [
    null, 'bad', {}, { id: '008', url: 'https://cdn.example/008.gif', animated: true, animatedUrl: 'https://cdn.example/008.gif',
      width: 128, height: '128', name: '官方表情' },
    { stickerId: '009', imageUrl: 'http://insecure.example/9.png' },
    { stickerId: '010', imageUrl: 'https://cdn.example/10.png', displayName: '第二' },
    { id: '010', url: 'https://cdn.example/duplicate.png' }
  ] });
  assert.equal(entries.length, 2);
  assert.equal(entries[0].id, '008');
  assert.equal(entries[0].url, 'https://cdn.example/008.gif');
  assert.equal(entries[0].width, 128);
  assert.equal(entries[0].height, 128);
  assert.equal(entries[0].animated, true);
  assert.equal(entries[1].id, '010');
  assert.equal(entries[1].displayName, '第二');
  const grouped = O.parseOfficialStickerList({ status: true, data: { groups: [
    { name: '分组', stickers: [{ key: 'g1', src: 'https://cdn.example/g1.webp' }] },
    { list: [{ id: 42, image: { url: 'https://cdn.example/42.png' } }] }
  ] } });
  assert.deepEqual(Array.from(grouped, (entry) => entry.id), ['g1', '42']);
  assert.equal(grouped[1].id, '42');
  assert.deepEqual(Array.from(O.parseOfficialStickerList([{ id: 'top', url: 'https://cdn.example/top.png' }]),
    (entry) => entry.id), ['top']);
  assert.deepEqual(Array.from(O.parseOfficialStickerList({ stickerList: { list: [{ code: 's1', previewUrl: 'https://cdn.example/s1.gif' }] } }),
    (entry) => entry.id), ['s1']);
  for (const raw of [null, true, 'bad', {}, { data: [] }, { status: false, data: [{ id: 'x', url: 'https://cdn.example/x.png' }] }]) {
    assert.equal(O.parseOfficialStickerList(raw).length, 0);
  }
  const cache = new O.OopzOfficialStickerCache();
  cache.replace(entries);
  assert.equal(cache.size(), 2);
  assert.equal(cache.urlFor('008'), 'https://cdn.example/008.gif');
  assert.equal(cache.urlFor('missing'), '');
  assert.equal(cache.urlFor('010'), 'https://cdn.example/10.png');
  cache.replace(O.parseOfficialStickerList({ data: { groups: [{ id: 'group', icon: 'https://cdn.example/g.png',
    stickers: [{ id: 8, url: 'https://cdn.example/8.png' }] }] } }));
  assert.equal(cache.urlFor('008'), 'https://cdn.example/8.png');
  cache.clear();
  assert.equal(cache.urlFor('008'), '');

  const protocolMocks = {
    '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  };
  const protocol = runtime(protocolMocks).load('oopz/OopzSession');
  const parsed = protocol.parseChatMessageRaw({
    messageId: 'att', content: 'x', attachments: [{
      attachmentType: 'STICKER', url: 'https://cdn.example/s.webp', fileKey: 'fk', width: '64', height: 80,
      displayName: 's.webp', fileSize: '12345', hash: 'hash', animated: true, previewFileKey: 'preview-key',
      mimeType: 'image/webp', duration: '12', poster: 'https://cdn.example/poster.jpg', cover: 'https://cdn.example/cover.jpg'
    }, { attachmentType: 'FILE', fileKey: 'missing-key', displayName: 'missing.pdf' }, {}]
  });
  assert.equal(parsed.attachments.length, 2, 'metadata without URL is retained; empty record is dropped');
  const parsedAtt = parsed.attachments[0];
  assert.equal(parsedAtt.width, 64);
  assert.equal(parsedAtt.height, 80);
  assert.equal(parsedAtt.fileSize, 12345);
  assert.equal(parsedAtt.hash, 'hash');
  assert.equal(parsedAtt.animated, true);
  assert.equal(parsedAtt.previewFileKey, 'preview-key');
  assert.equal(parsedAtt.mimeType, 'image/webp');
  assert.equal(parsedAtt.duration, 12);
  assert.equal(parsedAtt.poster, 'https://cdn.example/poster.jpg');
  assert.equal(parsedAtt.cover, 'https://cdn.example/cover.jpg');
  assert.equal(parsed.attachments[1].url, '');
  assert.equal(parsed.attachments[1].fileKey, 'missing-key');
  const rawOnly = protocol.parseChatMessageRaw({ content: 'raw', rawImage: { url: 'https://cdn.example/r.png' } });
  assert.equal(rawOnly.attachments[0].attachmentType, 'IMAGE');
  assert.equal(rawOnly.attachments[0].previewFileKey, '');
  assert.equal(rawOnly.attachments[0].animated, false);
  const session = new protocol.OopzSession();
  session.setCred({ personUid: 'account' });
  let stickerPath = '';
  session.requestJson = async (path, method) => {
    stickerPath = method + ' ' + path;
    return { data: [{ id: '008', url: 'https://cdn.example/008.gif' }] };
  };
  const loaded = await session.getOfficialStickers();
  assert.equal(stickerPath, 'GET /uni/officialSticker/v2/list');
  assert.equal(loaded[0].id, '008');

  const dataRuntime = runtime({ ...protocolMocks, 'oopz/OopzSession': protocol });
  const D = dataRuntime.load('components/ChatMessageDataSource');
  const M = dataRuntime.load('oopz/MessageSearch');
  assert.equal(D.chatMessageExcerpt("![STICKER]('008')", []), '[表情]');
  const source = new D.ChatMessageDataSource();
  const stickerMessage = {
    messageId: 's1', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u', timestampMs: 5,
    content: "看 ![STICKER]('008') ![STICKER](\"009\") 文字", attachments: []
  };
  let stickerUrl = 'https://cdn.example/008.gif';
  const context = {
    selfUid: 'me', findPerson: () => undefined, isRecalled: () => false,
    stickerUrl: (id) => id === '008' ? stickerUrl : ''
  };
  source.update([stickerMessage], context);
  let rowContent = source.getData(0).content;
  assert.equal(rowContent.stickers.length, 2);
  assert.equal(rowContent.stickers[0].url, 'https://cdn.example/008.gif');
  assert.equal(rowContent.stickers[1].url, '');
  assert.equal(rowContent.stickers[1].fallback, '[表情 009]');
  assert.equal(rowContent.bodyText, '看 文字');
  assert.equal(rowContent.cleanText, '看 [表情 008] [表情 009] 文字');
  assert.equal(rowContent.textRuns.length, 0);
  const redacted = { ...stickerMessage, content: '文件 https://cdn.example/a.pdf?x=2&sign=private-test' };
  assert.equal(D.chatReferenceView(redacted, false, () => undefined).excerpt, '文件 [附件]');
  assert.equal(M.searchMessages([redacted], { keyword: '文件' }, 'me')[0].content, '文件 [附件]');
  const referenceMessage = { messageId: 'r', senderUid: 'u', content: "![STICKER]('008')", attachments: [] };
  assert.equal(D.chatReferenceView(referenceMessage, false, () => undefined).excerpt, '[表情]');
  const search = M.searchMessages([{ ...stickerMessage, content: "![STICKER]('008')" }], { keyword: '表情' }, 'me');
  assert.equal(search.length, 1);
  assert.equal(search[0].content, '[表情]');
  assert.doesNotMatch(search[0].content, /STICKER/);
  stickerUrl = 'https://cdn.example/008-new.gif';
  assert.equal(source.update([stickerMessage], context), false);
  rowContent = source.getData(0).content;
  assert.equal(rowContent.stickers[0].url, 'https://cdn.example/008-new.gif', 'resolved sticker URL refreshes row');
  const attMessage = {
    messageId: 's2', clientMessageId: '', areaId: 'a', channelId: 'c', senderUid: 'u', timestampMs: 6,
    content: '', attachments: [att({ attachmentType: 'STICKER', url: 'https://cdn.example/a.webp', fileKey: 'k', fileSize: 1 })]
  };
  source.update([attMessage], context);
  assert.equal(source.getData(0).content.attachments[0].fileSize, 1);
  source.update([{ ...attMessage, attachments: [att({ attachmentType: 'STICKER', url: 'https://cdn.example/a.webp', fileKey: 'k', fileSize: 2, previewFileKey: 'p' })] }], context);
  assert.equal(source.getData(0).content.attachments[0].fileSize, 2, 'attachment fields refresh row');
  assert.equal(source.getData(0).content.attachments[0].previewFileKey, 'p');
  for (const [key, value] of Object.entries(parsedAtt)) {
    const before = { ...attMessage, attachments: [parsedAtt] };
    source.update([before], context);
    const rev = source.getData(0).content.mediaRevision;
    const next = typeof value === 'number' ? value + 1 : typeof value === 'boolean' ? !value : value + 'x';
    source.update([{ ...before, attachments: [{ ...parsedAtt, [key]: next }] }], context);
    assert.ok(source.getData(0).content.mediaRevision > rev, key + ' invalidates cached media');
  }

  // Reuse the ordinary history/WS parser and row with representative bot message bodies.
  for (const [sender, content, expected] of [
    ['域管理机器人', '(met)All(met) 添加表情回应即可领取身份组', ['@全体成员']],
    ['抽奖机器人', '(met)All(met) (met)host(met) 发起了抽奖', ['@全体成员', '@发起者']],
    ['抽奖机器人', '@全体成员 @发起者 发起了抽奖', ['@全体成员', '@发起者']]
  ]) {
    const bot = protocol.parseChatMessageRaw({ messageId: 'b', person: 'bot', content }, 'a', 'c');
    source.update([bot], { ...context, findPerson: uid => ({ name: uid === 'host' ? '发起者' : sender }) });
    const view = source.getData(0).content;
    assert.equal(view.senderName, sender);
    assert.equal(view.attachments.length + view.stickers.length, 0);
    assert.deepEqual(Array.from(view.textRuns.filter(run => run.isMention), run => run.text), expected);
    assert.equal(view.textRuns.map(run => run.text).join(''), view.bodyText);
  }
  const src = name => readFileSync(join(sources, name + '.ets'), 'utf8');
  const rolePanel = src('components/RoleGrantPanel');
  const native = src('pages/NativeVoice');
  const row = src('components/ChatMessageRow');
  const card = pageMethodSource(row, 'attachmentCard');
  const target = pageMethodSource(row, 'attachmentOpenTarget');
  assert.match(card, /this\.attachmentOpenTarget\(att, view\)\s+if [^]*?Button\([^]*?this\.onSaveAttachment/);
  assert.doesNotMatch(card, /this\.onPreview|\.gesture\(|\.onTap\(|stopPropagation/);
  assert.equal(card.match(/\.onClick\(/g).length, 1, 'only the save button has a click inside the card');
  assert.match(target, /TapGesture\(\)[^]*?this\.onPreview/);
  assert.match(target, /\.onClick\([^]*?this\.onPreview/);
  assert.doesNotMatch(target, /onSaveAttachment/);
  assert.doesNotMatch(pageMethodSource(row, 'attachment'), /this\.attachmentCard[^\n]*\n\s*\.(gesture|onClick)/);
  const videoPreview = src('components/ChatVideoPreview');
  assert.match(videoPreview, /Video\(\{ src: this\.videoUrl, controller: this\.controller \}\)/);
  assert.match(videoPreview, /this\.controller\.stop\(\)/);
  assert.match(videoPreview, /setMediaPreview\(true\)/);
  assert.match(videoPreview, /setMediaPreview\(false\)/);
  assert.doesNotMatch(videoPreview, /[Aa][Vv]Session/);
  for (const ui of [rolePanel, videoPreview, card, target, pageMethodSource(native, 'chatActionTool')]) {
    assert.doesNotMatch(ui, /#[0-9a-f]{6}|glassSurface|backgroundEffect|\.fontSize\(\d|\.borderRadius\(\d/i);
  }
  assert.doesNotMatch(rolePanel + native, /待核实协议|openLotteryNotice/);
  // Block on the modal Stack prevents every descendant (including the close button) from being hit.
  const modal = pageMethodSource(rolePanel, 'build');
  assert.doesNotMatch(modal, /HitTestMode\.Block\b/);
  assertPageOrder(modal, 'WindowBackground({ color: DIALOG_SCRIM })', "Column().width('100%').height('100%')",
    '.onClick(() => { this.onClose(); })', 'Column({ space: AppSpacing.md })', ".accessibilityText('关闭')",
    '.onClick(() => { this.onClose(); })', 'Scroll()', 'this.statusView()', 'this.lotteryFields()',
    'this.roleFields()', '.enabled(!this.busy)', '.surfaceSolid)', '.onTouch(', '.hitTestBehavior(HitTestMode.Default)');
  assert.doesNotMatch(modal.slice(0, modal.indexOf('Scroll()')), /\.enabled\(|this\.busy|this\.loading/);
  assertPageOrder(pageMethodSource(native, 'pageContent'), '.enabled(!this.hasChatAction() && !this.chatRobot',
    'if (this.chatRobot)', 'RoleGrantPanel({', 'onClose: () => { this.closeChatRobot(); }');
  assert.match(rolePanel, /scrollBar\(BarState\.Off\)/);
  assert.match(rolePanel, /\.width\('92%'\)[^]*?maxWidth: 440[^]*?this\.safeArea\.contentBottom/);
  assert.match(rolePanel, /DatePicker\([^]*?\.onDateChange\([^]*?TimePicker\([^]*?\.useMilitaryTime\(true\)/);
  assert.match(rolePanel, /\.maxLength\(ROBOT_TEXT_LIMIT\)/);
  assert.match(rolePanel, /确认发起[^]*?确认发放[^]*?\.enabled\(!this\.busy\)\.onClick/);
  assert.match(pageMethodSource(row, 'textBubble'), /if \(run\.isMention\)[^]*?\.accent\)/);
  assert.doesNotMatch([rolePanel, native, src('oopz/OopzAreaAdmin'), src('store/AppStore')].join('\n'),
    /\/role\/(list|editUserRole)|editUserRoles|updateMemberRoles/);
  assert.match(native, /ensureOfficialStickers/);
  const page = pageMethods(ts, 'pages/NativeVoice', ['openChatAttachment', 'hasChatAction', 'narrowChatTools',
    'updateForeground', 'onPageHide'], { ...A, CallState: { IDLE: 0 } });
  Object.assign(page, {
    foreground: true, state: 1, shortcutKeys: { reset() {} }, beginChatAction() {},
    closeChatAction() { this.previewVideo = undefined; }, showChatError(text) { this.error = text; }
  });
  const movie = att({ attachmentType: 'VIDEO', url: 'https://cdn.example/movie.mp4' });
  page.openChatAttachment({}, movie);
  assert.match(page.error, /通话中/);
  assert.equal(page.previewVideo, undefined);
  page.state = 0;
  page.openChatAttachment({}, movie);
  assert.equal(page.previewVideo, movie);
  page.onPageHide();
  assert.equal(page.previewVideo, undefined);
  page.openChatAttachment({}, movie);
  page.foreground = false;
  page.updateForeground();
  assert.equal(page.previewVideo, undefined);
  assert.match(pageMethodSource(native, 'syncVoiceSession'), /roomChanged \|\| snapshot\.state !== CallState\.IDLE[^]*?closeChatAction/);
  const { resolveWindowLayout } = load('common/LayoutBreakpoints');
  for (const [device, contentWidth, narrow] of [['phone', 360, true], ['tablet', 640, false],
    ['2in1', 600, true], ['2in1', 1200, false]]) {
    page.layout = resolveWindowLayout(device, contentWidth, 600);
    page.safeArea = { contentWidth };
    assert.equal(page.narrowChatTools(), narrow);
  }

  let stickerCalls = 0;
  const storeRuntime = runtime({
    ...storeMocks(),
    'oopz/OopzSession': {
      OopzSession: class extends MockSession {
        async getOfficialStickers() {
          stickerCalls++;
          return [{ id: '008', url: 'https://cdn.example/008.gif', displayName: '官方', width: 1, height: 1, animated: true }];
        }
      }
    }
  });
  const store = storeRuntime.load('store/AppStore').AppStore.get();
  const first = store.ensureOfficialStickers();
  assert.equal(store.ensureOfficialStickers(), first, 'concurrent list requests share one promise');
  await first;
  await store.ensureOfficialStickers();
  assert.equal(stickerCalls, 1, 'official sticker list is fetched once');
  assert.equal(store.getOfficialStickerUrl('008'), 'https://cdn.example/008.gif');
  store.resetOfficialStickers();
  let failures = 0;
  store.session.getOfficialStickers = async () => { failures++; throw new Error('offline'); };
  assert.equal(await store.ensureOfficialStickers(), false);
  assert.equal(await store.ensureOfficialStickers(), false);
  assert.equal(failures, 1, 'temporary failures do not retry on every render');
  store.officialStickersRetryAt = 0;
  const pending = deferred();
  store.session.getOfficialStickers = () => pending.promise;
  const stale = store.ensureOfficialStickers();
  store.session.clearCred();
  store.resetOfficialStickers();
  pending.resolve(entries);
  assert.equal(await stale, false);
  assert.equal(store.getOfficialStickerUrl('008'), '');
  console.log('Chat attachments: sticker/animated image types, field parsing/merge, official sticker markers/list cache, tiered cards, transfer guards and role boundary passed');
}

async function testChatRobotPanels() {
  const mocks = { ...storeMocks(), 'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {},
    'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {} };
  delete mocks['oopz/OopzAreaAdmin'];
  delete mocks['oopz/OopzSession'];
  let now = Date.now();
  const { load } = runtime(mocks, { Date: class extends Date { static now() { return now; } } });
  const store = load('store/AppStore').AppStore.get();
  const admin = load('oopz/OopzAreaAdmin');
  const channel = { channelId: 'c', type: 'TEXT' };
  store.channelsByArea.set('a', [channel]);
  const cred = { personUid: 'self' };
  store.session.setCred(cred);
  const timers = clock();
  const focus = [];
  const page = pageMethods(ts, 'pages/NativeVoice', ['openChatRobot', 'chatRobotSent', 'closeChatRobot', 'showChatToast',
    'workspaceLayerOpen', 'hasChatAction', 'dismissTopLayer', 'backToParent', 'chatPaneVisible',
    'restoreFocus', 'updateComposer'], {
    ...load('oopz/OopzMentions'), setTimeout: timers.platform.setTimeout, CHAT_COMPOSER_ID: 'chat-composer-input',
    nativeToastOptions: message => ({ message })
  });
  const toasts = [];
  Object.assign(page, { selectedAreaId: 'a', selectedChannelId: 'c', chatRobot: '',
    foreground: true, activePage: true, isPc: true, desktopPane: 'room', mobilePane: 'room', channelMenuId: '',
    chatDraft: { text: '草稿', mentionList: [], isMentionAll: false }, requestFocus: id => focus.push(id),
    showChatError(text) { this.error = text; },
    getUIContext: () => ({ getPromptAction: () => ({ showToast: options => toasts.push(options.message) }) })
  });
  page.openChatRobot(true);
  assert.match(page.error, /文字频道/);
  page.selectedChannelObj = channel;
  let owner = false, privileges = [], gate, write;
  const calls = [];
  const roles = [{ roleID: 9, name: '成员' }];
  let roleList = { status: true, data: { roles } };
  const reply = (data, status = 200) => ({ text: JSON.stringify(data), status });
  // Mock only the transport below OopzSession's HTTP and API error handling.
  store.session.send = async (path, method, body) => {
    calls.push([method, path, body && JSON.parse(body)]);
    if (path === '/area/v3/info?area=a') {
      if (gate) await gate.promise;
      return reply({ status: true, data: { id: 'a', isOwner: owner, areaRoleInfos: { privilegeKeys: privileges } } });
    }
    if (path === '/area/v3/role/canGiveList?area=a') return reply(roleList);
    assert.equal(method, 'POST');
    return write.promise;
  };
  const writes = () => calls.filter(([method]) => method === 'POST').length;
  function open(lottery) {
    page.openChatRobot(!lottery);
    assert.equal(page.chatRobot, lottery ? 'lottery' : 'role');
    const panel = pageMethods(ts, 'components/RoleGrantPanel',
      ['load', 'submit', 'current', 'dateLabel', 'timeLabel', 'changeDate', 'changeTime', 'aboutToDisappear'], admin);
    return Object.assign(panel, {
      active: true, store, cred, areaId: 'a', channelId: 'c', lottery, roles: [], busy: false, ready: false,
      activity: '活动', prize: '奖励', quantity: '2', drawTime: new Date(now + 3600000), notice: '说明',
      isCurrent: (area, id) => !!page.chatRobot && area === page.selectedAreaId && id === page.selectedChannelId,
      onSent: () => page.chatRobotSent(), onClose: () => page.closeChatRobot()
    });
  }

  function checkDismissed() {
    assert.equal(page.chatRobot, '');
    assert.equal(page.workspaceLayerOpen(), false);
    timers.advance(100);
    assert.deepEqual(focus.splice(0), page.isPc ? ['chat-composer-input'] : []);
    const text = page.chatDraft.text + '字';
    page.updateComposer(text, text.length);
    assert.equal(page.chatDraft.text, text);
    assert.equal(page.chatCursor, text.length);
  }

  for (const lottery of [false, true]) {
    const panel = open(lottery);
    const right = lottery ? 'ORGANIZE_LOTTERY' : 'MANAGE_ROLE_MEMBER';
    for (privileges of [[], [lottery ? 'MANAGE_ROLE_MEMBER' : 'ORGANIZE_LOTTERY']]) {
      calls.length = 0;
      await panel.load();
      assert.match(panel.error, /权限/);
      await panel.submit();
      assert.deepEqual(calls.map(c => c[1]), ['/area/v3/info?area=a']);
    }
    privileges = [right];
    if (!lottery) {
      roleList = { status: false, message: '不允许发卡' };
      await panel.load();
      assert.equal(panel.error, '不允许发卡');
      assert.equal(panel.ready, false);
      roleList = { status: true, data: { roles: [] } };
      await panel.load();
      assert.equal(panel.roles.length, 0);
      roleList = { status: true, data: { roles } };
    }
    calls.length = 0;
    await panel.load();
    assert.equal(panel.ready, true);
    assert.equal(panel.roles.length, lottery ? 0 : 1);
    assert.equal(calls.length, lottery ? 1 : 2);
    if (lottery) {
      panel.changeTime({ hour: 7, minute: 8 });
      panel.changeDate(new Date(2036, 0, 2));
      assert.equal(panel.dateLabel(), '2036-01-02');
      assert.equal(panel.timeLabel(), '07:08');
      panel.quantity = '1.2';
      await panel.submit();
      assert.match(panel.error, /正整数/);
      panel.quantity = '2';
      panel.drawTime = new Date(now + 60000);
      const expires = panel.submit();
      now += 60001;
      await expires;
      assert.match(panel.error, /晚于/);
      panel.drawTime = new Date(now + 3600000);
    } else {
      panel.selected = { roleId: 999 };
      await panel.submit();
      assert.match(panel.error, /请选择/);
      panel.selected = panel.roles[0];
    }
    privileges = [];
    await panel.submit();
    assert.match(panel.error, /权限/, 'permission revoked after opening');
    assert.equal(writes(), 0);
    owner = true;
    for (const [rejection, message] of [
      [reply({ status: false, message: '机器人不可用' }), /机器人不可用/],
      [reply({ message: '没有权限' }, 403), /没有权限/],
      [reply({ status: true, code: 'ERR' }), /未确认/],
      [{ status: 200, text: '' }, /无效数据/]
    ]) {
      write = deferred();
      const before = writes();
      const sending = panel.submit();
      assert.equal(panel.busy, true);
      await panel.submit();
      await flush();
      assert.equal(writes(), before + 1);
      const command = lottery ? new admin.Lottery('活动', '奖励', '1', panel.drawTime) : new admin.RoleCard(9);
      await assert.rejects(store.sendChatRobot('a', 'c', command, () => true), /重复提交/);
      write.resolve(rejection);
      await sending;
      assert.equal(panel.busy, false);
      assert.match(panel.error, message);
      assert.ok(page.chatRobot);
      assert.equal(toasts.length, 0);
    }
    if (lottery) {
      panel.changeDate(new Date(now + 86400000));
      panel.changeTime({ hour: 16, minute: 25 });
    }
    const before = writes();
    write = deferred();
    const success = panel.submit();
    await panel.submit();
    write.resolve(reply({ status: true, data: null, code: lottery ? 'SCC.007.00001' : 'SCC.001.00030' }));
    await success;
    assert.equal(writes(), before + 1);
    assert.equal(panel.busy, false);
    if (lottery) {
      const [, path, body] = calls.at(-1);
      assert.equal(path, '/robot/v1/interactions');
      const draw = new Date(now + 86400000);
      draw.setHours(16, 25, 0, 0);
      assert.equal(JSON.parse(body.data).startTime, draw.getTime() / 1000);
    }
    checkDismissed();
    assert.deepEqual(toasts.splice(0), [lottery ? '抽奖已发起' : '身份组卡片已发送']);
    // Closing during POST must neither trap focus nor dismiss a new panel when the old reply arrives.
    const pending = open(lottery);
    await pending.load();
    pending.selected = pending.roles[0];
    write = deferred();
    const sending = pending.submit();
    await flush();
    assert.equal(writes(), before + 2);
    assert.equal(pending.busy, true);
    pending.onClose();
    pending.aboutToDisappear();
    checkDismissed();
    page.isPc = lottery;
    const next = open(lottery);
    write.resolve(reply({ status: true, code: lottery ? 'SCC.007.00001' : 'SCC.001.00030' }));
    await sending;
    assert.equal(page.workspaceLayerOpen(), true);
    assert.equal(toasts.length, 0);
    gate = deferred();
    const loading = next.load();
    assert.equal(next.loading, true);
    assert.equal(lottery ? page.dismissTopLayer(true) : page.backToParent(), true);
    next.aboutToDisappear();
    gate.resolve();
    await loading;
    gate = undefined;
    assert.equal(next.ready, false);
    checkDismissed();
    page.isPc = true;
    owner = false;
  }
  open(true).onClose();
  page.selectedChannelId = 'other';
  timers.advance(100);
  assert.equal(focus.length, 0, 'delayed focus must stay in the original channel');
  page.selectedChannelId = 'c';
  owner = true;
  for (const change of ['channel', 'removed', 'account', 'closed']) {
    const panel = open(false);
    await panel.load();
    panel.selected = panel.roles[0];
    const before = writes();
    gate = deferred();
    const pending = panel.submit();
    if (change === 'channel') page.selectedChannelId = 'other';
    if (change === 'removed') store.channelsByArea.set('a', []);
    if (change === 'account') store.session.setCred({ personUid: 'other' });
    if (change === 'closed') panel.active = false;
    gate.resolve();
    await pending;
    assert.equal(writes(), before, change + ' blocks delayed writes');
    gate = undefined;
    store.channelsByArea.set('a', [channel]);
    store.session.setCred(cred);
    page.selectedChannelId = 'c';
  }
  assert.equal(toasts.length, 0);
  console.log('Chat robots: permissions, picker payload, retries, duplicate submits, dismissal and composer focus passed');
}

async function testCommunityRequests() {
  const protocol = runtime({
    '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  }).load('oopz/OopzSession');
  const session = new protocol.OopzSession();
  session.setCred({ personUid: 'account1' });
  const calls = [];
  session.requestJson = async (path, method, json, gateway) => {
    calls.push({ path, method, body: json ? JSON.parse(json) : undefined, gateway });
    return { data: { areas: [], lobby: { list: [] }, a1: 3, messageId: 'm' } };
  };
  await session.discoveryHome('0');
  await session.searchAreas('  组队  ');
  assert.equal((await session.areasMentionUnread(['a1'])).get('a1'), 3);
  const gateway = 'https://gateway.oopz.cn';
  assert.deepEqual(calls, [
    { path: '/discovery/v3/home?needTop=1&areaCount=20&tagGameId=0', method: 'GET', body: undefined, gateway },
    { path: '/uni/search/v1/cross', method: 'POST', body: { keyword: '组队', searchType: 0 }, gateway },
    { path: '/im/session/v1/areasMentionUnread', method: 'POST', body: { areas: ['a1'] }, gateway }
  ]);
  await assert.rejects(session.discoveryHome('1&extra=yes'));
  await assert.rejects(session.searchAreas('  '));
  await assert.rejects(session.searchAreas('a'.repeat(65)));
  assert.equal((await session.areasMentionUnread([])).size, 0);
  assert.equal(calls.length, 3);
  const text = '@小明 @全体成员';
  const reference = { messageId: 'original', senderUid: 'u2', content: '引用', attachments: [] };
  const mentions = { text, mentionList: ['u1', 'deleted'], isMentionAll: true, spans: [
    { start: 0, label: '@小明', uid: 'u1' }, { start: 4, label: '@全体成员', uid: 'All' },
    { start: 15, label: '@已删除', uid: 'deleted' }
  ] };
  const sent = await session.sendChannelMessage('a1', 'c', text, {
    clientMessageId: 'local', reference, mentions
  });
  const payload = calls.at(-1).body.message;
  assert.equal(calls.at(-1).path, '/im/session/v2/sendGimMessage?a=a1&c=c');
  assert.equal(calls.at(-1).method, 'POST');
  assert.equal(payload.isMentionAll, true);
  assert.deepEqual(payload.mentionList, [{ person: 'u1', isBot: false, botType: '', offset: -1 }]);
  assert.equal(payload.content, '(met)u1(met) (met)All(met)');
  assert.equal(payload.text, payload.content);
  assert.equal(payload.referenceMessageId, 'original');
  assert.equal(sent.reference, reference);
  assert.deepEqual([...sent.mentionList], ['u1']);
  const image = { width: 100, height: 80, fileKey: 'image.png' };
  await session.sendChannelMessage('a1', 'c', text, { mentions, image, reference });
  const withImage = calls.at(-1).body.message;
  assert.deepEqual(withImage.attachments, [image]);
  assert.equal(withImage.content, payload.content + '\n![IMAGEw100h80](image.png)');
  assert.equal(withImage.referenceMessageId, 'original');
  await session.sendChannelMessage('a1', 'c', '@小明', { mentions });
  assert.deepEqual(calls.at(-1).body.message.mentionList, []);
  assert.equal(calls.at(-1).body.message.isMentionAll, false);
  const parsed = protocol.parseChatMessageRaw({
    text: '(met)u1(met)', mentionList: [null, 2, {}, 'u1', 'x'.repeat(129), { person: 'u2' }], isMentionAll: 'false'
  });
  assert.deepEqual([...parsed.mentionList], ['u1', 'u2']);
  assert.equal(parsed.isMentionAll, false);
  assert.equal(protocol.parseChatMessageRaw({ content: payload.content }).isMentionAll, true);
  session.requestJson = async (path, method) => {
    assert.equal(method, 'GET');
    assert.match(path, /^\/im\/session\/v2\/messageBefore\?/);
    return { data: {
      messages: [{ ...payload, messageId: 'reply', person: 'other' }],
      referenceMessages: [{ id: 'original', person: 'u2', text: '(met)u1(met)', mentionList: payload.mentionList }]
    } };
  };
  const [reply] = await session.getChannelMessages('a1', 'c');
  assert.deepEqual([...reply.mentionList], ['u1']);
  assert.equal(reply.isMentionAll, true);
  assert.deepEqual([...reply.reference.mentionList], ['u1']);
  calls.length = 0;
  const url = 'https://oopz.cn/i/Ab12Cd';
  let response;
  session.requestJson = async (path, method, body, host) => {
    assert.equal(host, gateway);
    calls.push([method, path, body && JSON.parse(body)]);
    return { status: true, data: response };
  };
  response = { url };
  assert.equal(await session.generateInvite('a1'), url);
  response = { id: 'a1', code: '', name: '域' };
  assert.equal((await session.findArea(url)).areaId, 'a1');
  assert.equal((await session.findArea('123456')).name, '域');
  await assert.rejects(session.findArea('https://oopz.cn.evil.cn/i/Ab12Cd'));
  response = true;
  await assert.rejects(session.findArea('https://oopz.cn/i/zz0000'), /未找到/);
  for (const joined of [false, true]) {
    response = { joined };
    assert.equal(await session.enterArea('a1'), joined);
  }
  response = true;
  await session.quitArea('a1');
  response = { members: [{ uid: 'u1' }], total: 1, totalPage: 1 };
  assert.deepEqual([...await session.mentionMembers('a1', 'c', 'a&b')], ['u1']);
  const enter = ['POST', '/client/v1/area/v1/enter?area=a1&recover=false', { area: 'a1', recover: false }];
  assert.deepEqual(calls, [
    ['POST', '/uni/invite/v1/generate?area=a1&channel=&talkRoomId=', { area: 'a1', channel: '', talkRoomId: '' }],
    ['GET', '/client/v1/area/v1/find?code=Ab12Cd&isInviteCode=true', undefined],
    ['GET', '/client/v1/area/v1/find?code=123456&isInviteCode=false', undefined],
    ['GET', '/client/v1/area/v1/find?code=zz0000&isInviteCode=true', undefined],
    enter, enter,
    ['DELETE', '/client/v1/area/v1/quit?area=a1', undefined],
    ['GET', '/area/v3/search/mentionMembers?area=a1&channel=c&keyword=a%26b&page=1', undefined]
  ]);
  response = { url: 'https://evil.com/i/Ab12Cd' };
  await assert.rejects(session.generateInvite('a1'));
  response = { joined: 'false' };
  await assert.rejects(session.enterArea('a1'));
  response = false;
  await assert.rejects(session.quitArea('a1'));
  const stale = deferred();
  session.requestJson = () => stale.promise;
  const oldHome = session.discoveryHome('5');
  const oldSearch = session.searchAreas('test');
  const oldUnread = session.areasMentionUnread(['a1']);
  const oldLookup = session.findArea('12345');
  const oldMembers = session.mentionMembers('a1', 'c', 'a');
  session.setCred({ personUid: 'account2' });
  stale.resolve({ data: { areas: [], lobby: { list: [] }, a1: 2 } });
  await assert.rejects(oldHome, /会话已切换/);
  await assert.rejects(oldSearch, /会话已切换/);
  await assert.rejects(oldLookup, /会话已切换/);
  await assert.rejects(oldMembers, /会话已切换/);
  assert.equal((await oldUnread).size, 0);
  session.requestJson = async () => { throw new Error('offline'); };
  assert.equal((await session.areasMentionUnread(['a1'])).size, 0);
  console.log('Community: verified request shapes, account changes, read-only badges and mention encoding passed');
}

async function testMembership() {
  const mocks = storeMocks();
  delete mocks['oopz/OopzAreaAdmin'];
  mocks['oopz/OopzSession'].chatClientMessageKey = () => '';
  const { load } = runtime(mocks);
  const store = load('store/AppStore').AppStore.get();
  const { UnreadPersistence, MemoryUnreadStorage } = load('store/UnreadPersistence');
  store.unreadPersistence = new UnreadPersistence(new MemoryUnreadStorage());
  const previous = { areaId: 'previous', name: '原域' };
  const next = { areaId: 'next', name: '目标域' };
  store.areas = [previous];
  let subscribed;
  store.ws.start = (_cred, ids) => { subscribed = [...ids]; };
  const calls = [];
  let joined = false;
  store.session.enterArea = async (id) => { calls.push('enter/' + id); return joined; };
  store.session.areas = async () => { calls.push('areas'); return joined ? [previous, next] : [previous]; };
  store.session.signedRequestJson = async (path) => {
    calls.push(path);
    if (path.includes('/channels?')) return { data: [{ id: 'g', channels: [{ id: 'c', type: 'TEXT' }] }] };
    if (path.includes('/info?')) return { data: { id: 'next', subscribed: true, isOwner: false,
      areaRoleInfos: { privilegeKeys: [] }, roleList: [] } };
    if (path.includes('/members?')) return { data: { members: [{ uid: 'u1' }], totalCount: 1 } };
    assert.fail('unexpected path ' + path);
  };
  for (joined of [false, true]) {
    await store.enterArea(next);
    assert.deepEqual(calls.splice(0), [
      'enter/next', '/client/v1/area/v1/detail/v1/channels?area=next', '/area/v3/info?area=next',
      '/area/v3/members?area=next&offsetStart=0&offsetEnd=49', 'areas'
    ]);
    assert.deepEqual(subscribed, ['previous', 'next']);
    assert.equal(store.getAreaDetail('next').subscribed, true);
    assert.deepEqual([...store.areaMemberIds.get('next')], ['u1']);
    assert.equal((await store.loadChannels('next', true))[0].channelId, 'c');
  }
  await assert.rejects(store.sendChannelMessage('next', 'c', '@全体成员', { mentions: { isMentionAll: true } }), /缺少域权限/);
  const message = { areaId: 'next', channelId: 'c', senderUid: 'u1', messageId: 'm', timestampMs: 1, content: 'hi' };
  await store.handleIncomingMessage(message);
  await store.unreadPersistence.recordUnread('self', 'unloaded', 'm', 1, 'next');
  await store.unreadPersistence.recordUnread('self', 'keep', 'm', 1, 'previous');
  await store.restoreUnread('self');
  assert.equal(store.unreadChatChannels().length, 3);
  store.session.quitArea = async () => { throw new Error('不可退出'); };
  await assert.rejects(store.quitArea('next'), /不可退出/);
  assert.equal(store.areas.length, 2);
  assert.equal(store.getChatMessage('c', 'm'), message);
  store.getAreaDetail('next').isOwner = true;
  await assert.rejects(store.quitArea('next'), /域主/);
  store.getAreaDetail('next').isOwner = false;
  const late = deferred();
  store.session.getChannelMessages = () => late.promise;
  const history = store.loadChannelMessages('next', 'c');
  store.session.quitArea = async (id) => assert.equal(id, 'next');
  await store.quitArea('next');
  late.resolve([message]);
  await history;
  await store.handleIncomingMessage(message);
  assert.deepEqual(subscribed, ['previous']);
  assert.equal(store.areas[0], previous);
  assert.equal(store.channels.length, 0);
  assert.equal(store.channelsByArea.has('next'), false);
  assert.equal(store.areaMemberIds.has('next'), false);
  assert.equal(store.getAreaDetail('next'), undefined);
  assert.equal(store.getChatMessage('c', 'm'), undefined);
  assert.deepEqual([...store.unreadChatChannels()], ['keep']);
  assert.deepEqual(Array.from(await store.unreadPersistence.list('self'), (item) => item.channelId), ['keep']);
  console.log('Membership: both enter states, ordered refresh, owner guard, quit cleanup and late responses passed');
}

async function testChatReactions() {
  const plain = (value) => JSON.parse(JSON.stringify(value));
  const protocolMocks = {
    '@kit.ArkTS': {}, '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': {}, 'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  };
  const protocol = runtime(protocolMocks).load('oopz/OopzSession');
  const { load } = runtime({ ...protocolMocks, 'oopz/OopzSession': protocol });
  const R = load('oopz/OopzReactions');
  assert.equal(R.REACTION_PROTOCOL_VERIFIED, true, 'add reaction protocol is verified');
  assert.equal(R.REACTION_REMOVE_PROTOCOL_VERIFIED, false);
  assert.equal(R.REACTION_BATCH_PROTOCOL_VERIFIED, true);
  assert.equal(R.REACTION_PENDING_NOTICE, '待核实协议');
  assert.equal(R.REACTION_REMOVE_PENDING_NOTICE, '取消回应协议待核实');
  assert.deepEqual({ ...R.REACTION_ENDPOINTS }, {
    addOrRemove: '/im/session/v1/gimReaction',
    batchList: '/im/session/v1/gimReactions',
    persons: '/im/session/v2/gimReactionPersons'
  });
  const emoji = '\u{103200}';
  const designated = '\u{103202}';
  const largeId = '9223372036854775807';
  const literal = 'quoted "messageId":9223372036854775807';
  const wire = R.parseChatJson('{"messageId":' + largeId + ',"person":9007199254740995,"content":' +
    JSON.stringify(literal) + ',"timestamp":123}');
  assert.deepEqual(plain(wire), { messageId: largeId, person: '9007199254740995', content: literal, timestamp: 123 });
  assert.equal(R.addReactionPath('a&b', 'c+d'), '/im/session/v1/gimReaction?a=a%26b&c=c%2Bd');
  assert.deepEqual(plain(R.buildAddReactionBody('area', 'channel', 'm1', emoji, 'sender')), {
    messageId: 'm1', emoji, type: 'REPLY', channel: 'channel', area: 'area', target: '', anchor: 'sender'
  });
  assert.deepEqual(plain(R.addChatReactionLocal([
    { emoji, count: 1, reactedBySelf: false, personUids: ['u1'] },
    { emoji: '👍', count: 2, reactedBySelf: false, personUids: ['u2', 'u3'] }
  ], emoji, 'me')), [
    { emoji, count: 2, reactedBySelf: true, personUids: ['u1', 'me'] },
    { emoji: '👍', count: 2, reactedBySelf: false, personUids: ['u2', 'u3'] }
  ]);
  assert.deepEqual(plain(R.addChatReactionLocal([], '🎉', 'me')), [
    { emoji: '🎉', count: 1, reactedBySelf: true, personUids: ['me'] }
  ]);
  assert.equal(R.addChatReactionLocal([
    { emoji, count: 2, reactedBySelf: true, personUids: ['me'] }
  ], emoji, 'me')[0].count, 2, 'self add is idempotent');
  const parsed = R.parseChatReactions([
    { emoji, count: 2, personUids: ['u1', 'me'] },
    { value: emoji, count: '3', persons: ['u2', 'me'] },
    { emoji: '👍', count: 1, me: true },
    { emoji: '   ', count: 5 },
    { emoji: 'x', count: 0 },
    { emoji: 'y', personUids: ['u3'] }
  ], 'me');
  assert.equal(parsed.length, 3);
  assert.equal(parsed[0].emoji, emoji);
  assert.equal(parsed[0].count, 3);
  assert.equal(parsed[0].reactedBySelf, true);
  assert.deepEqual(Array.from(parsed[0].personUids), ['u1', 'me', 'u2']);
  assert.equal(parsed[1].emoji, '👍');
  assert.equal(parsed[1].reactedBySelf, true);
  assert.equal(parsed[2].count, 1);
  assert.equal(R.parseChatReactions([{ emoji, persons: ['a'] }, { emoji, persons: ['b'] }])[0].count, 2);
  assert.equal(R.parseChatReactions([{ emoji: '👍\n', count: 1 }]).length, 0);
  assert.equal(R.parseChatReactions(undefined, 'me').length, 0);
  assert.equal(R.canToggleChatReaction('m', false, true), true);
  assert.equal(R.canToggleChatReaction('m', true, true), false);
  assert.equal(R.canToggleChatReaction('', false, true), false);
  assert.equal(R.canToggleChatReaction('0', false, true), false);
  assert.equal(R.canToggleChatReaction('m', false, false), false);

  const primary = [{ emoji: emoji, count: 2, reactedBySelf: true, personUids: ['me'] }];
  const fallback = [
    { emoji: emoji, count: 9, reactedBySelf: false, personUids: ['u1'] },
    { emoji: '👍', count: 1, reactedBySelf: false, personUids: ['u2'] }
  ];
  assert.deepEqual(plain(R.mergeChatReactions(primary, fallback)), [
    { emoji: emoji, count: 2, reactedBySelf: true, personUids: ['me'] },
    { emoji: '👍', count: 1, reactedBySelf: false, personUids: ['u2'] }
  ]);
  assert.equal(R.mergeChatReactions([], fallback).length, 2, 'empty primary preserves fallback');
  assert.equal(R.sameChatReactions(primary, primary.slice()), true);
  assert.equal(R.sameChatReactions(primary, fallback), false);
  const views = R.chatReactionViews([
    { emoji, count: 2, reactedBySelf: false, personUids: ['me'] },
    { emoji: '👍', count: 0, reactedBySelf: true, personUids: [] }
  ], 'me');
  assert.deepEqual(plain(views), [{ emoji, count: 2, reactedBySelf: true }]);

  const parsedMessage = protocol.parseChatMessageRaw({
    messageId: 'react-1', person: 'u', content: 'hello', timestamp: 10,
    reactions: [{ emoji, count: 2, personUids: ['me', 'u2'] }]
  }, 'area', 'channel');
  assert.equal(parsedMessage.reactions.length, 1);
  assert.equal(parsedMessage.reactions[0].count, 2);
  assert.equal(protocol.parseChatMessageRaw({ messageId: 'react-2', content: 'x' }).reactions, undefined);

  const session = new protocol.OopzSession();
  session.setCred({ personUid: 'me' });
  const httpCalls = [];
  let sendResult = { status: 200, text: JSON.stringify({ status: true, data: true }) };
  session.send = async (path, method, body) => {
    httpCalls.push({ path, method, body: body ? JSON.parse(body) : undefined });
    return sendResult;
  };
  await session.addChannelReaction('a&b', 'c+d', 'msg 1', emoji, 'sender');
  assert.deepEqual(plain(httpCalls.at(-1)), {
    path: '/im/session/v1/gimReaction?a=a%26b&c=c%2Bd', method: 'POST',
    body: { messageId: 'msg 1', emoji, type: 'REPLY', channel: 'c+d', area: 'a&b', target: '', anchor: 'sender' }
  });
  for (const value of ['👍', '👩🏽‍💻', '❤️', ...Array.from({ length: 16 }, (_, i) => String.fromCodePoint(0x103200 + i))]) {
    await session.addChannelReaction('a', 'c', 'm', value, '');
    assert.equal(httpCalls.at(-1).body.emoji, value, 'Unicode sequences and PUA must survive JSON verbatim');
    assert.equal(httpCalls.at(-1).body.anchor, '');
  }
  for (const response of [{}, { data: true }, { status: true }, { status: true, data: false },
    { status: true, data: null }, { status: true, data: 'true' }, { status: true, data: true, error: 'failed' }]) {
    sendResult = { status: 200, text: JSON.stringify(response) };
    await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji, 'sender'));
  }
  for (const args of [['', 'c', 'm', '👍'], ['a', '', 'm', '👍'], ['a', 'c', '', '👍'], ['a', 'c', 'm', '  ']]) {
    await assert.rejects(session.addChannelReaction(...args), /缺少表情回应参数/);
  }
  sendResult = { status: 200, text: JSON.stringify({ status: false, message: '不让回应' }) };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /不让回应/);
  sendResult = { status: 500, text: JSON.stringify({ status: false, message: '服务端错误' }) };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /服务端错误/);
  sendResult = { status: 403, text: 'null' };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /HTTP 403/);
  for (const text of ['null', 'false', '0', '"error"', '[]']) {
    sendResult = { status: 200, text };
    await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /无效数据/);
  }
  sendResult = { status: 204, text: '' };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /HTTP 204/);
  sendResult = { status: 200, text: '' };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /无效数据/);
  sendResult = { status: 200, text: 'not-json' };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /无效数据/);
  sendResult = { status: 200, text: '{"status":true,"data":[{"messageId":' + largeId +
    ',"emojis":[{"emoji":"' + designated + '","personCount":7,"me":true,"createdAt":"12"}]},' +
    '{"messageId":"clear","emojis":[]},{"messageId":"missing"},{"messageId":"extra","emojis":[]}]}' };
  const snapshots = await session.getChannelReactions([largeId, largeId, 'clear', 'missing', '', '0']);
  assert.deepEqual(plain(httpCalls.at(-1)), { method: 'POST', path: '/im/session/v1/gimReactions',
    body: [{ messageId: largeId }, { messageId: 'clear' }, { messageId: 'missing' }] });
  assert.deepEqual(plain([...snapshots]), [[largeId, [{ emoji: designated, count: 7, reactedBySelf: true,
    personUids: [] }]], ['clear', []]]);
  for (const response of [{ status: false, data: [] }, { status: true, data: {} }, { data: [] }]) {
    sendResult = { status: 200, text: JSON.stringify(response) };
    await assert.rejects(session.getChannelReactions(['m']));
  }
  session.send = async () => {
    session.clearCred();
    return { status: 200, text: JSON.stringify({ status: true }) };
  };
  await assert.rejects(session.addChannelReaction('a', 'c', 'm', emoji), /会话已切换/);

  const dataRuntime = runtime({ ...protocolMocks, 'oopz/OopzSession': protocol });
  const { ChatMessageDataSource } = dataRuntime.load('components/ChatMessageDataSource');
  const source = new ChatMessageDataSource();
  const context = { selfUid: 'me', findPerson: () => undefined, isRecalled: () => false };
  const message = {
    messageId: 'react-1', clientMessageId: '', areaId: 'area', channelId: 'channel', senderUid: 'u',
    content: 'hello', timestampMs: 10, attachments: [], reactions: parsedMessage.reactions
  };
  assert.equal(source.update([message], context), true, 'PUA in a capsule alone loads the font');
  let rowContent = source.getData(0).content;
  assert.deepEqual(plain(rowContent.reactions), [{ emoji, count: 2, reactedBySelf: true }]);
  assert.equal(rowContent.reactionRevision, 1);
  const rowItem = source.getData(0);
  source.update([message], context);
  assert.equal(source.getData(0).content, rowContent, 'same reaction snapshot keeps the row content');
  source.update([{ ...message, reactions: [{ emoji, count: 3, reactedBySelf: true, personUids: ['me', 'u2', 'u3'] }] }], context);
  rowContent = source.getData(0).content;
  assert.equal(rowContent.reactions[0].count, 3);
  assert.ok(rowContent.reactionRevision > 1);
  source.update([{ ...message, reactions: [] }], context);
  assert.equal(source.getData(0).content.reactions.length, 0, 'empty reactions leave no capsule placeholder');
  source.update([{ ...message, reactions: undefined }], context);
  assert.equal(source.getData(0).content.reactions.length, 0);
  assert.equal(rowItem.key, source.getData(0).key);
  const media = { ...message, content: "![STICKER]('008')",
    attachments: [{ attachmentType: 'IMAGE', url: 'https://cdn.example/image.png' }] };
  source.update([media], context);
  const before = rowItem.content;
  const changes = [];
  const listener = { onDataChange: index => changes.push(index) };
  source.registerDataChangeListener(listener);
  source.update([{ ...media, reactions: [{ emoji, count: 2, reactedBySelf: false, personUids: [] }] }], context);
  assert.deepEqual(changes, [0], 'self-only changes invalidate the row');
  assert.equal(rowItem.content.reactionRevision, before.reactionRevision + 1);
  assert.equal(rowItem.content.mediaRevision, before.mediaRevision);
  assert.equal(rowItem.content.stickers[0].id, '008');
  assert.equal(rowItem.content.attachments, before.attachments);
  source.unregisterDataChangeListener(listener);

  const storeRuntime = runtime({
    ...storeMocks(), 'oopz/OopzSession': { ...protocol, OopzSession: MockSession }
  });
  const store = storeRuntime.load('store/AppStore').AppStore.get();
  const channel = 'reaction-channel';
  const storeMessage = {
    messageId: 'react-1', clientMessageId: '', areaId: 'area', channelId: channel, senderUid: 'u',
    content: 'hello', timestampMs: 10, attachments: []
  };
  const timers = [];
  const remote = runtime({ ...storeMocks(), 'oopz/OopzSession': { ...protocol, OopzSession: MockSession } },
    { setTimeout: fn => timers.push(fn) }).load('store/AppStore').AppStore.get();
  const card = { ...storeMessage, messageId: largeId, senderUid: 'robot', referenceMessageId: 'not-the-card' };
  const change = { area: 'area', channel, messageId: largeId, person: 'self', emoji: designated, type: 'REPLY' };
  const changesSeen = [];
  const remoteState = () => plain(remote.getChatReactions(channel, largeId));
  const snapshot = (count, me) => new Map([[largeId, count ?
    [{ emoji: designated, count, reactedBySelf: me, personUids: [] }] : []]]);
  const batchCalls = [];
  remote.subscribeChat((_, kind) => changesSeen.push(kind));
  remote.session.getChannelMessages = async () => [card, storeMessage];
  remote.session.getChannelReactions = async ids => { batchCalls.push([...ids]); return snapshot(4, false); };
  await remote.loadChannelMessages('area', channel);
  await flush();
  assert.deepEqual(batchCalls.splice(0), [[largeId, 'react-1']]);
  assert.deepEqual(changesSeen.splice(0), ['history', 'reaction']);
  assert.equal(remoteState()[0].count, 4);
  const staleRead = deferred();
  remote.session.getChannelReactions = () => staleRead.promise;
  const reading = remote.refreshChatReactions('area', channel, [largeId]);
  const broadcast = remote.ws.callbacks.onReaction;
  broadcast({ ...change, area: 'other' });
  broadcast({ ...change, channel: 'other' });
  assert.equal(timers.length, 0);
  broadcast(change);
  broadcast(change);
  staleRead.resolve(snapshot(4, false));
  await reading;
  assert.equal(remoteState()[0].count, 5);
  assert.equal(remoteState()[0].reactedBySelf, true);
  assert.deepEqual(changesSeen.splice(0), ['reaction'], 'same-account echo is idempotent and beats stale history');
  assert.deepEqual([...remote.unreadChatChannels()], []);
  broadcast({ ...change, person: 'peer' });
  broadcast({ ...change, person: 'peer' });
  assert.equal(timers.length, 1);
  remote.session.getChannelReactions = async ids => { batchCalls.push([...ids]); return snapshot(6, true); };
  timers.shift()();
  await flush();
  assert.deepEqual(batchCalls.splice(0), [[largeId]], 'burst refreshes only the affected message');
  assert.equal(remoteState()[0].count, 6);
  broadcast({ ...change, type: 'WITHDRAWN' });
  broadcast({ ...change, type: 'WITHDRAWN' });
  assert.equal(remoteState()[0].count, 5);
  assert.equal(remoteState()[0].reactedBySelf, false);
  remote.session.getChannelReactions = async () => { throw new Error('offline'); };
  timers.shift()();
  await flush();
  assert.equal(remoteState()[0].count, 5, 'refresh failure keeps the previous count');
  const ack = deferred();
  const writes = [];
  remote.session.addChannelReaction = (...args) => { writes.push(args); return ack.promise; };
  const sending = remote.toggleChatReaction('area', channel, largeId, designated);
  broadcast(change);
  ack.resolve();
  await sending;
  assert.deepEqual(writes, [['area', channel, largeId, designated, 'robot']]);
  assert.equal(remoteState()[0].count, 6, 'WS before HTTP confirmation increments only once');
  remote.session.getChannelReactions = async () => snapshot(0, false);
  timers.shift()();
  await flush();
  assert.deepEqual(remoteState(), [], 'explicit empty snapshot clears a sticky self reaction');
  const switched = deferred();
  remote.session.getChannelReactions = () => switched.promise;
  const lateRead = remote.refreshChatReactions('area', channel, [largeId]);
  remote.session.cred = { personUid: 'other' };
  switched.resolve(snapshot(8, true));
  await lateRead;
  assert.deepEqual(remoteState(), []);
  store.appendMessage(channel, storeMessage);
  assert.equal(store.canReactToMessage(channel, 'react-1'), true);
  const events = [];
  store.subscribeChat((channelId, change, messageId) => events.push(`${change}:${channelId}:${messageId}`));
  const canonical = [{ emoji, count: 2, reactedBySelf: true, personUids: ['me', 'u2'] }];
  assert.equal(store.applyChatReactions(channel, 'react-1', canonical), true);
  assert.deepEqual(events.splice(0), [`reaction:${channel}:react-1`]);
  assert.deepEqual(plain(store.getChatReactions(channel, 'react-1')), canonical);
  assert.deepEqual(plain(store.getChatMessage(channel, 'react-1').reactions), canonical);
  store.session.getChannelMessages = async () => [storeMessage];
  await store.loadChannelMessages('area', channel);
  assert.deepEqual(plain(store.getChatReactions(channel, 'react-1')), canonical, 'metadata history keeps stored reactions');
  assert.equal(store.applyChatReactions(channel, 'react-1', [
    { emoji: '👍', count: 1, reactedBySelf: false, personUids: ['u3'] }
  ], false), true);
  const mergedReactions = store.getChatReactions(channel, 'react-1');
  assert.equal(mergedReactions.length, 2);
  assert.equal(mergedReactions[0].emoji, '👍');
  assert.equal(mergedReactions[1].emoji, emoji);
  const addCalls = [];
  store.session.addChannelReaction = async (area, channelId, messageId, emojiValue, anchor) => {
    addCalls.push({ area, channelId, messageId, emoji: emojiValue, anchor });
  };
  events.splice(0);
  await store.toggleChatReaction('area', channel, 'react-1', '👍');
  assert.deepEqual(plain(addCalls), [{ area: 'area', channelId: channel, messageId: 'react-1', emoji: '👍', anchor: 'u' }]);
  assert.deepEqual(events.splice(0), [`reaction:${channel}:react-1`]);
  let afterAdd = store.getChatReactions(channel, 'react-1');
  let thumbs = afterAdd.find((reaction) => reaction.emoji === '👍');
  assert.equal(thumbs.count, 2);
  assert.equal(thumbs.reactedBySelf, true);
  assert.deepEqual(Array.from(thumbs.personUids), ['u3', 'self']);
  assert.deepEqual(plain(store.getChatMessage(channel, 'react-1').reactions), plain(afterAdd));
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', '👍'),
    (error) => error.message === '取消回应协议待核实');
  assert.equal(addCalls.length, 1, 'unverified remove does not send a request');
  const own = protocol.parseChatMessageRaw({ person: 'self', messageId: '9007199254740993', target: 'recipient',
    referenceMessageId: 'must-not-use' }, 'area', channel);
  store.appendMessage(channel, own);
  await store.toggleChatReaction('area', channel, own.messageId, '👍');
  await store.toggleChatReaction('area', channel, own.messageId, '🎉');
  assert.deepEqual(addCalls.splice(1).map(call => [call.messageId, call.anchor]), [
    [own.messageId, 'recipient'], [own.messageId, 'recipient']
  ], 'a reaction update retains the original target on a self-authored message');
  events.splice(0);
  store.session.addChannelReaction = async () => { throw new Error('服务器拒绝'); };
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', '🎉'), /服务器拒绝/);
  assert.equal(store.getChatReactions(channel, 'react-1').some((reaction) => reaction.emoji === '🎉'), false,
    'failed add keeps local capsules unchanged');
  assert.equal(events.length, 0, 'failed add emits no reaction change');
  let releaseAdd;
  let inflightCalls = 0;
  const addGate = new Promise((resolve) => { releaseAdd = resolve; });
  store.session.addChannelReaction = async () => {
    inflightCalls++;
    await addGate;
  };
  const firstAdd = store.toggleChatReaction('area', channel, 'react-1', '🎉');
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', '🎉'), /请勿重复点击/);
  assert.equal(inflightCalls, 1, 'double click shares one in-flight guard');
  releaseAdd();
  await firstAdd;
  afterAdd = store.getChatReactions(channel, 'react-1');
  assert.equal(afterAdd.find((reaction) => reaction.emoji === '🎉').count, 1);
  assert.equal(afterAdd.find((reaction) => reaction.emoji === '🎉').reactedBySelf, true);
  let releaseStale;
  const staleGate = new Promise((resolve) => { releaseStale = resolve; });
  store.session.addChannelReaction = async () => { await staleGate; };
  const staleAdd = store.toggleChatReaction('area', channel, 'react-1', '🔥');
  store.session.cred = { personUid: 'other' };
  releaseStale();
  await assert.rejects(staleAdd, /会话已切换/);
  assert.equal(store.getChatReactions(channel, 'react-1').some((reaction) => reaction.emoji === '🔥'), false,
    'session switch after await cannot apply stale reaction');
  store.session.cred = { personUid: 'self' };
  store.session.addChannelReaction = async () => { addCalls.push('unexpected'); };
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', '  '), /请选择表情/);
  await assert.rejects(store.toggleChatReaction('other', channel, 'react-1', emoji), /无法回应/);
  assert.equal(addCalls.filter((entry) => entry === 'unexpected').length, 0);
  const live = R.parseChatReactions([{ emoji: '👍', count: 5 }, { emoji: '🌟', count: 2 }]);
  store.appendMessage(channel, { ...storeMessage, reactions: live });
  const currentReactions = () => store.getChatReactions(channel, 'react-1');
  assert.deepEqual(plain(currentReactions()), plain(store.getChatMessage(channel, 'react-1').reactions));
  assert.equal(currentReactions().find(r => r.emoji === '👍').count, 5);
  assert.equal(currentReactions().find(r => r.emoji === '👍').reactedBySelf, true);
  assert.ok(currentReactions().some(r => r.emoji === '🎉'), 'partial live data preserves other adds');
  store.appendMessage(channel, { ...storeMessage, reactions: [] });
  assert.ok(currentReactions().some(r => r.emoji === '🌟'), 'empty echo is not an explicit clear');
  store.session.getChannelMessages = async () => [{ ...storeMessage, reactions: R.parseChatReactions([
    { emoji: '🌟', count: 7 }, { emoji: '🏆', count: 3 }
  ]) }];
  await store.loadChannelMessages('area', channel);
  assert.equal(currentReactions().find(r => r.emoji === '🌟').count, 7, 'fresh history wins over stale cache');
  assert.ok(currentReactions().some(r => r.emoji === '🏆'));
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', '👍'), /取消回应/);
  assert.equal(addCalls.filter(entry => entry === 'unexpected').length, 0);
  store.session.addChannelReaction = async () => {};
  await store.toggleChatReaction('area', channel, 'react-1', '🌟');
  assert.equal(currentReactions().find(r => r.emoji === '🌟').count, 8, 'add uses the displayed count');
  assert.equal(store.applyChatReactions(channel, 'react-1', []), true);
  assert.equal(currentReactions().length, 0, 'explicit replacement can clear all groups');
  const delayed = deferred();
  store.session.addChannelReaction = () => delayed.promise;
  const afterRecall = store.toggleChatReaction('area', channel, 'react-1', '🎉');
  store.handleMessageRecall('area', channel, 'react-1');
  delayed.resolve();
  await assert.rejects(afterRecall, /无法回应/);
  assert.equal(store.canReactToMessage(channel, 'react-1'), false);
  await assert.rejects(store.toggleChatReaction('area', channel, 'react-1', emoji), /无法回应/);
  assert.equal(store.getChatReactions(channel, 'react-1').length, 0);

  const src = (name) => readFileSync(join(sources, name + '.ets'), 'utf8');
  const row = src('components/ChatMessageRow');
  const reactionsSource = src('oopz/OopzReactions');
  assert.match(row, /private reactionCapsules\(\)/);
  assert.match(row, /this\.item\.content\.reactions\.length > 0/);
  assert.match(row, /reactedBySelf \?\s*getTheme\(this\.isDark\)\.accentSoft : getTheme\(this\.isDark\)\.surfaceAlt/);
  assert.match(row, /this\.item\.content\.reactionRevision/);
  assert.match(row, /添加回应/);
  assert.match(row, /CHAT_EMOJIS/);
  assert.match(row, /待核实协议/);
  assert.match(row, /REACTION_PROTOCOL_VERIFIED/);
  assert.match(row, /onReact: \(emoji: string\)/);
  assert.match(row, /\.hitTestBehavior\(HitTestMode\.Default\)/);
  assert.doesNotMatch(row, /HitTestMode\.Block/);
  assert.doesNotMatch(row, /#[0-9a-f]{6}/i);
  assert.doesNotMatch(row, /glassSurface|backgroundEffect|\.blur\(/);
  assert.match(reactionsSource, /REACTION_PROTOCOL_VERIFIED: boolean = true/);
  assert.match(reactionsSource, /REACTION_REMOVE_PROTOCOL_VERIFIED: boolean = false/);
  assert.match(reactionsSource, /REACTION_BATCH_PROTOCOL_VERIFIED: boolean = true/);
  assert.match(reactionsSource, /type: 'REPLY'/);
  assert.doesNotMatch(reactionsSource, /httpSend|createHttp|@kit\.NetworkKit|fetch\(/);
  assert.match(reactionsSource, /\/im\/session\/v1\/gimReactions/);
  const sessionSource = src('oopz/OopzSession');
  assert.match(sessionSource, /addChannelReaction/);
  assert.match(sessionSource, /addReactionPath|gimReaction/);
  assert.match(sessionSource, /getChannelReactions[\s\S]*REACTION_ENDPOINTS\.batchList/);
  assert.doesNotMatch(sessionSource, /gimReactionPersons|removeChannelReaction/);
  const timeline = src('components/ChatTimeline');
  const native = src('pages/NativeVoice');
  assert.match(timeline, /onReactionTap: this\.onReactionTap/);
  assert.match(native, /onReact: \(emoji: string\) => \{ this\.reactToActionItem\(emoji\); \}/);
  assert.match(native, /onReactionTap: \(item: ChatMessageItem, reaction: ChatReactionView\)/);
  assert.match(native, /已添加表情回应/);
  assert.doesNotMatch(native, /待核实协议/);
  assert.match(native, /onChooseReaction: \(\) => \{ this\.loadOopzEmojiFont\(\); \}/);
  const palette = pageMethodSource(row, 'reactionPalette');
  const overlay = row.slice(row.indexOf('export struct ChatMessageActions'));
  assertPageOrder(overlay, 'WindowBackground({ color: DIALOG_SCRIM })', "Column().width('100%').height('100%')",
    'this.onDismiss()', 'Scroll() { this.menu() }', '.scrollBar(BarState.Off)', '.hitTestBehavior(HitTestMode.Default)');
  assertPageOrder(palette, "sys.symbol.xmark", ".accessibilityText('关闭')", 'this.onDismiss()',
    'FlexWrap.Wrap', 'this.pickReaction(item.value)', '.hitTestBehavior(HitTestMode.Default)');
  assertPageOrder(pageMethodSource(row, 'menu'), "this.menuButton('添加回应'", 'this.onChooseReaction()',
    '.surfaceSolid)', '.onTouch(', '.hitTestBehavior(HitTestMode.Default)');
  const picker = src('components/ChatEmojiPicker');
  for (const ui of [palette, pageMethodSource(row, 'reactionCapsules'), pageMethodSource(row, 'menuButton'), picker]) {
    assert.doesNotMatch(ui, /HitTestMode\.Block|#[0-9a-f]{6}|glassSurface|backgroundEffect|\.fontSize\(\d|\.borderRadius\(\d/i);
  }
  const messageRow = pageMethodSource(row.slice(row.indexOf('export struct ChatMessageRow')), 'build');
  assertPageOrder(messageRow, 'Text(this.item.content.timeText)', 'LongPressGesture', 'this.onMessageMenu(this.item',
    'if (this.item.content.bodyText.length > 0)', 'this.textBubble()', 'LongPressGesture', 'this.onMessageMenu(this.item');
  const ui = pageMethods(ts, 'pages/NativeVoice', ['openMessageMenu', 'beginChatAction', 'hasChatAction',
    'updateForeground', 'onChatConnection', 'refreshVisibleReactions',
    'reactToActionItem', 'reactToMessageCapsule', 'reactToMessage', 'chatPaneVisible', 'closeChatAction',
    'backToParent', 'dismissTopLayer'], { setTimeout: fn => fn(), CHAT_COMPOSER_ID: 'composer' });
  const focus = [], feedback = [], sent = [];
  Object.assign(ui, {
    store, chatMessages: source, selectedAreaId: 'area', selectedChannelId: channel,
    selectedChannelObj: { type: 'TEXT', channelId: channel }, mobilePane: 'room', desktopPane: 'room',
    activePage: true, foreground: true, chatInteraction: 0, chatComposerFocused: true,
    captureChatAnchors: () => [], updateChatEnd: nothing, syncChatMessages: nothing,
    requestFocus: id => focus.push(id), showChatToast: text => feedback.push(text), showChatError: text => feedback.push(text)
  });
  const trigger = pageMethods(ts, 'components/ChatMessageRow', ['hasActions', 'handleMouse', 'handleContextKey'], {
    MouseButton: { Right: 2 }, MouseAction: { Press: 1 }, isContextMenuKey: () => true
  });
  trigger.getUIContext = () => ({ px2vp: x => x, getComponentUtils: () => ({
    getRectangleById: () => ({ windowOffset: { x: 12, y: 18 }, size: { height: 24 } })
  }) });
  trigger.onMessageMenu = (...args) => ui.openMessageMenu(...args);
  const menu = pageMethods(ts, 'components/ChatMessageRow', ['menuItems', 'reactionOptions', 'onOverlayKey',
    'menuTop', 'menuHeight', 'menuWidth', 'menuRightBoundary'], {
    MENU_CANCEL: 'close', MENU_REPLY: 'reply', MENU_COPY: 'copy', MENU_RECALL: 'recall', MENU_REACT: 'add',
    MENU_EDGE: 8, MENU_PADDING: 8, MENU_SPACING: 4, REACTION_COLUMNS: 5, REACTION_EMOJI_SIZE: 40,
    STANDARD_REACTIONS: [{ value: '👍' }], CHAT_EMOJIS: [{ value: emoji }],
    KeyType: { Down: 1 }, KeyCode: { KEYCODE_TAB: 9 }
  });
  menu.getUIContext = () => ({ getFocusController: () => ({ requestFocus: id => focus.push(id) }) });
  for (const [bot, content] of [['域管理机器人', '(met)All(met) 添加表情回应即可领取身份组'], ['抽奖机器人', '发起了抽奖']]) {
    const msg = protocol.parseChatMessageRaw({ person: 'bot', messageId: bot, content }, 'area', channel);
    store.appendMessage(channel, msg);
    source.update([msg], { ...context, findPerson: () => ({ name: bot }) });
    trigger.item = source.getData(0);
    for (const open of [
      () => trigger.onMessageMenu(trigger.item, 0, 0),
      () => trigger.handleMouse({ button: 2, action: 1, stopPropagation: nothing }),
      () => trigger.handleContextKey({ stopPropagation: nothing })
    ]) {
      open();
      assert.equal(ui.actionItem.content.senderName, bot);
      menu.item = ui.actionItem;
      assert.deepEqual(Array.from(menu.menuItems()), ['reply', 'add', 'copy', 'close']);
      assert.equal(ui.backToParent(), true);
      assert.equal(focus.pop(), 'composer');
    }
    store.session.addChannelReaction = async (...args) => { sent.push(args); };
    trigger.onMessageMenu(trigger.item, 0, 0);
    ui.reactToActionItem(emoji);
    ui.closeChatAction();
    await flush();
    assert.deepEqual(sent.pop(), ['area', channel, bot, emoji, 'bot']);
    assert.equal(feedback.pop(), '已添加表情回应');
  }
  const withCapsule = { ...card, messageId: 'role-card', reactions: [...snapshot(3, false).get(largeId)] };
  store.appendMessage(channel, withCapsule);
  source.update([withCapsule], context);
  const roleRow = source.getData(0);
  ui.reactToMessageCapsule(roleRow, roleRow.content.reactions[0]);
  await flush();
  assert.deepEqual(sent.pop(), ['area', channel, 'role-card', designated, 'robot']);
  assert.equal(feedback.pop(), '已添加表情回应', 'reaction success alone cannot confirm a role grant');
  const visible = [];
  store.session.getChannelReactions = async ids => { visible.push([...ids]); return new Map(); };
  Object.assign(ui, { chatMessageCount: 1, chatFirstVisible: 0, chatLastVisible: 0, chatConnected: true,
    alignChatAfterLayout: nothing });
  ui.updateForeground();
  ui.onChatConnection();
  ui.foreground = false;
  ui.onChatConnection();
  ui.foreground = true;
  assert.deepEqual(visible, [['role-card'], ['role-card']]);
  trigger.item = roleRow;
  menu.choosingReaction = true;
  assert.deepEqual(Array.from(menu.menuItems()), ['close', 'add👍'], 'usable without a downloaded font');
  menu.emojiFontReady = true;
  for (const [width, height] of [[320, 640], [760, 330], [1280, 720], [240, 180]]) {
    Object.assign(menu, { viewportWidth: width, viewportHeight: height, windowY: height, originX: 0, originY: 0,
      safeArea: { width, contentLeft: 20, contentRight: 12, contentTop: 24, contentBottom: 18,
        captionBottom: 40, captionRight: 48 } });
    assert.ok(menu.menuTop() >= 24 && menu.menuTop() + menu.menuHeight() <= height - 18);
    assert.ok(menu.menuWidth() + 20 <= menu.menuRightBoundary());
  }
  menu.focusedItem = 'add👍';
  menu.onOverlayKey({ type: 1, keyCode: 9, stopPropagation: nothing });
  assert.equal(focus.pop(), 'add' + emoji, 'Tab reaches Oopz emoji too');
  const late = deferred();
  store.session.addChannelReaction = () => late.promise;
  ui.reactToMessageCapsule(trigger.item, { emoji: '👍' });
  ui.selectedChannelId = 'other';
  late.resolve();
  await flush();
  assert.deepEqual(feedback, [], 'no success toast in another channel');
  ui.selectedChannelId = channel;
  store.session.addChannelReaction = async () => { throw new Error('服务器拒绝'); };
  ui.reactToMessageCapsule(trigger.item, { emoji: '❤️' });
  await flush();
  assert.equal(feedback.pop(), '服务器拒绝');
  ui.reactToMessageCapsule(trigger.item, { emoji: '❤️' });
  store.session.cred = { personUid: 'other' };
  await flush();
  assert.deepEqual(feedback, [], 'no delayed error in another account');

  const pending = pageMethods(ts, 'components/ChatMessageRow', ['pickReaction'], { REACTION_PROTOCOL_VERIFIED: false });
  let reacted = 0;
  let dismissed = 0;
  pending.reactionNotice = '';
  pending.onReact = () => { reacted++; };
  pending.onDismiss = () => { dismissed++; };
  pending.pickReaction(emoji);
  assert.equal(pending.reactionNotice, '待核实协议');
  assert.equal(reacted, 0);
  assert.equal(dismissed, 0);
  const ready = pageMethods(ts, 'components/ChatMessageRow', ['pickReaction'], { REACTION_PROTOCOL_VERIFIED: true });
  let picked = '';
  ready.reactionNotice = '';
  ready.onReact = (value) => { picked = value; };
  ready.onDismiss = () => { dismissed++; };
  ready.pickReaction(emoji);
  assert.equal(ready.reactionNotice, '');
  assert.equal(picked, emoji);
  assert.equal(dismissed, 1);
  console.log('Chat reactions: parsing, merge, row refresh, store permission, protocol boundary and modal hit testing passed');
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
  const media = (url, fields) => protocol.parseChatMessageRaw({
    messageId: 'media', person: 'self', channel, area: 'area', timestamp: 50,
    attachments: [{ fileKey: 'k', url, attachmentType: 'CUSTOM_STICKER', ...fields }]
  });
  store.appendMessage(channel, media('https://cdn.example/first', { hash: 'abc', fileSize: 123 }));
  store.appendMessage(channel, media('https://cdn.example/second', { animated: true }));
  let merged = store.getChatMessage(channel, 'media').attachments[0];
  assert.equal(merged.url, 'https://cdn.example/second');
  assert.equal(merged.hash, 'abc');
  assert.equal(merged.fileSize, 123);
  store.session.getChannelMessages = async () => [media('https://cdn.example/history', { previewFileKey: 'p' })];
  await store.loadChannelMessages('area', channel);
  merged = store.getChatMessage(channel, 'media').attachments[0];
  assert.equal(merged.url, 'https://cdn.example/history');
  assert.equal(merged.previewFileKey, 'p');
  assert.equal(merged.animated, true);
  console.log('ChatMessageDataSource: append/update/delete/reload, client-to-server key, theme/font, history and recall passed');
}

function testWindowLayout() {
  const types = { TYPE_SYSTEM: 0, TYPE_NAVIGATION_INDICATOR: 1, TYPE_CUTOUT: 2, TYPE_KEYBOARD: 3 };
  const { load, storage } = runtime({
    '@kit.ArkUI': { window: { AvoidAreaType: types } },
    '@kit.BasicServicesKit': { deviceInfo: { deviceType: 'tablet' } },
    '@kit.PerformanceAnalysisKit': logger
  });
  const { BottomBarLayout: dock, MOBILE_DOMAIN_RAIL_WIDTH, resolveWindowLayout: layout } = load('common/LayoutBreakpoints');
  const { WindowSafeAreaState, windowSafeArea } = load('common/WindowSafeArea');
  const shell = pageMethods(ts, 'pages/NativeVoice',
    ['showsMobileBottomBar', 'mobileDockVisible', 'mobileDockHeight', 'mobilePaneInset'], { BottomBarLayout: dock });
  shell.isPc = false;
  shell.layout = layout('phone', 360, 732);
  const clearance = (pane, sidebar = false) => {
    shell.safeArea = storage.get('oopzWindowSafeArea');
    return shell.mobilePaneInset(pane, sidebar);
  };
  assert.equal(dock.capsuleHeight, 42 + 2 * 4);
  assert.equal(dock.topGap, 6);
  for (const inset of [0, 8, 12, 20, 31.5]) {
    for (const miniCall of [false, true]) {
      assert.equal(dock.height(inset, miniCall),
        50 + 6 + Math.max(12, inset) + (miniCall ? 40 + 8 : 0), 'reserve each overlay region once');
    }
  }
  const edges = { top: 0, right: 0, bottom: 0, left: 0 };
  const viewport = new WindowSafeAreaState(880, 600, { ...edges, top: 18 },
    { ...edges, right: 24, bottom: 24 }, { ...edges, left: 30 }, { ...edges, bottom: 334 });
  assert.deepEqual([viewport.contentWidth, viewport.contentHeight], [826, 248]);
  assert.equal(layout('tablet', viewport.contentWidth, viewport.contentHeight).domainRailWidth, 0,
    'insets can fold the domain rail without closing the channel pane');
  assert.equal(layout('tablet', viewport.contentWidth, viewport.contentHeight).compactChat, true);

  const listeners = new Map();
  const bars = [];
  const area = (top = 0, bottom = 0, left = 0) => ({
    topRect: { top: 0, height: top }, bottomRect: { top: 1080 - bottom, height: bottom },
    leftRect: { left: 0, width: left }, rightRect: { left: 0, width: 0 }
  });
  const areas = [area(120, 42), area(0, 84), area(108), area()];
  const mainWindow = {
    on: (event, listener) => listeners.set(event, listener),
    off: (event, listener) => { assert.equal(listener, listeners.get(event)); listeners.delete(event); },
    getUIContext: () => ({ px2vp: px => px / 3 }),
    getWindowProperties: () => ({ windowRect: { width: 1080, height: 2400 } }),
    getWindowAvoidArea: type => areas[type]
  };
  const geometry = () => {
    const state = storage.get('oopzWindowSafeArea');
    return [state.contentWidth, state.contentHeight, state.contentLeft, state.contentTop, state.contentBottom];
  };
  const refreshBars = () => bars.push(windowSafeArea.systemBarProperties('#FAF9F6', '#FF202628'));
  windowSafeArea.attach(mainWindow, refreshBars);
  assert.deepEqual(geometry(), [360, 732, 0, 0, 0], 'ArkUI default or failed fullscreen must not double-pad');
  assert.equal(clearance('channels'), 68, 'fallback uses the minimum gap above the system-managed edge');
  assert.equal(windowSafeArea.systemBarProperties('#FAF9F6', '#FF202628').statusBarColor, '#FAF9F6');
  windowSafeArea.setImmersive({});
  assert.deepEqual(geometry(), [360, 732, 0, 0, 0], 'a stale window cannot switch the active layout');
  windowSafeArea.setImmersive(mainWindow);
  assert.deepEqual(geometry(), [360, 732, 0, 40, 28], 'convert px once and take the largest inset per edge');
  shell.selectedChannelObj = { type: 'TEXT' };
  for (const pane of ['channels', 'discover', 'account']) assert.equal(clearance(pane), 84);
  assert.equal(clearance('room'), 0, 'text chat pads its composer separately');
  shell.selectedChannelObj = { type: 'VOICE' };
  assert.equal(clearance('room'), 84);
  for (const width of [639, 640, 839, 840, 1280]) {
    shell.layout = layout('tablet', width, 600);
    for (const grip of ['left', 'center', 'right']) {
      shell.handGrip = grip;
      const insets = width < 640 ? [84, 84] : grip === 'left' ? [84, 28] : [28, 84];
      for (const pane of ['channels', 'discover', 'room']) {
        assert.deepEqual([clearance(pane, true), clearance(pane)], insets, [width, grip, pane].join('/'));
      }
      assert.equal(clearance('account'), 84, 'account replaces both panes');
      shell.selectedChannelObj = { type: 'TEXT' };
      assert.deepEqual([clearance('room', true), clearance('room')], [0, 0], 'no dock over a chat');
      shell.selectedChannelObj = { type: 'VOICE' };
    }
  }
  shell.layout = layout('phone', 360, 732);
  shell.isPc = true;
  assert.equal(clearance('account'), 0, 'desktop shell owns the inset without a dock');
  shell.isPc = false;
  refreshBars();
  windowSafeArea.setMediaPreview(true);
  windowSafeArea.setMediaPreview(false);
  assert.deepEqual(bars.map(bar => [bar.statusBarColor, bar.navigationBarColor, bar.statusBarContentColor,
    bar.navigationBarContentColor]), ['#FF202628', '#FFFFFFFF', '#FF202628'].map(content =>
    ['#00000000', '#00000000', content, content]));
  const change = (type, value) => listeners.get('avoidAreaChange')({ type, area: value });
  change(types.TYPE_KEYBOARD, area(0, 900));
  assert.deepEqual(geometry(), [360, 460, 0, 40, 0], 'RESIZE and gesture regions overlap');
  for (const pane of ['account', 'discover', 'channels', 'room']) assert.equal(clearance(pane), 0);
  change(types.TYPE_KEYBOARD, area());
  assert.deepEqual(geometry(), [360, 732, 0, 40, 28], 'keyboard close restores the dock');
  assert.equal(clearance('discover'), 84);
  listeners.get('windowSizeChange')({ width: 2400, height: 1080 });
  change(types.TYPE_CUTOUT, {
    ...area(), topRect: { top: 30, height: 105 }, bottomRect: { top: 984, height: 60 },
    leftRect: { left: 30, width: 60 }
  });
  assert.deepEqual(geometry(), [770, 283, 30, 45, 32], 'rotation updates all cutout edges');
  assert.equal(clearance('account'), 88, 'cutout replaces, rather than adds to, the gesture inset');
  change(types.TYPE_CUTOUT, { ...area(), rightRect: { left: 2280, width: 84 } });
  assert.deepEqual(geometry(), [760, 292, 0, 40, 28], 'include the gap beyond a right-hand camera island');
  windowSafeArea.refresh();
  assert.deepEqual(geometry(), [360, 732, 0, 40, 28], 'foreground re-reads geometry');
  windowSafeArea.detach();
  assert.equal(listeners.size, 0);
  assert.deepEqual(geometry(), [0, 0, 0, 0, 0]);

  for (const width of [360, 680, 900]) {
    assert.equal(layout('phone', width, 700).splitChannels, false, 'phone keeps the Navigation stack');
  }
  for (const width of [320, 1280 / 3.5]) {
    for (const height of [700, 420, 240]) {
      assert.equal(layout('phone', width, height).compactComposer, true, 'typing width survives keyboard changes');
    }
  }
  assert.equal(layout('tablet', 640, 600).compactComposer, false);
  assert.equal(layout('2in1', 599, 320).compactComposer, false);
  assert.equal(layout('2in1', 1280, 800).compactComposer, false);
  const tablet = [639, 640, 839, 840].map((width) => layout('tablet', width, 600));
  assert.deepEqual(tablet.map((window) => [window.widthClass, window.splitChannels, window.channelPaneWidth,
    window.domainRailWidth]), [
    ['compact', false, 0, 0], ['medium', true, 208, 0], ['medium', true, 208, 0], ['expanded', true, 224, 56]
  ]);
  const desktop = [599, 600, 839, 840, 1280].map((width) => layout('2in1', width, 600));
  assert.deepEqual(desktop.map((window) => [window.splitChannels, window.domainRailWidth, window.channelPaneWidth]),
    [[false, 0, 0], [true, 0, 208], [true, 0, 208], [true, 64, 224], [true, 64, 224]]);
  assert.equal(layout('2in1', 600, 359).compactHeight, true);
  assert.equal(layout('2in1', 600, 360).compactHeight, false);
  assert.equal(layout('2in1', 600, 264).hideChatNavigation, false);
  assert.equal(layout('2in1', 600, 263).hideChatNavigation, true);
  assert.equal(layout('phone', 360, 264).compactChat, false);
  assert.equal(layout('phone', 360, 263).compactChat, true);
  assert.equal(layout('phone', 360, 168).hideChatNavigation, false);
  assert.equal(layout('phone', 360, 167).hideChatNavigation, true);
  assert.equal(layout('phone', 0, 0).hideChatNavigation, false, 'before the first window geometry snapshot');
  const page = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  const header = readFileSync(join(sources, 'components/DesktopVoiceHeader.ets'), 'utf8');
  const desktopShell = page.slice(page.indexOf('private desktopShell()'), page.indexOf('private mobileShell('));
  assert.match(desktopShell, /if \(this\.layout\.splitChannels\) \{\s*Column\(\) \{[\s\S]*?if \(this\.isInCall\(\)\) \{\s*this\.sidebarVoiceDock\(\)\s*\}/,
    'only the split sidebar mounts the dock and only during a call');
  assert.match(desktopShell, /if \(this\.layout\.domainRailWidth === 0\) \{\s*Row[\s\S]*?this\.desktopUserButton\(false, true\)\s*this\.desktopUserButton\(true, true\)/);
  assert.equal((page.match(/this\.sidebarVoiceDock\(\)/g) ?? []).length, 1);
  assert.doesNotMatch(desktopShell, /desktopCallBar|BottomBar|callActions/);
  assert.match(desktopShell, /showCall: !this\.layout\.splitChannels && this\.isInCall\(\)/);
  assert.match(desktopShell, /actions: \(\) => \{ this\.desktopHeaderActions\(\); \}/);
  assert.match(page, /private desktopHeaderActions\(\) \{\s*if \(!this\.layout\.splitChannels\) \{\s*if \(this\.isInCall\(\)\) \{[\s\S]*?this\.returnToCallButton[\s\S]*?this\.voice\.toggleMicrophone\(\)/);
  assert.match(header, /this\.actions\(\)[\s\S]*?this\.safeArea\.captionRight - this\.safeArea\.layoutRight - this\.safeArea\.contentRight/);
  assert.match(page, /return this\.isInCall\(\) && \(pane !== 'room' \|\| !this\.isViewingActiveRoom\(\)\);/);
  assert.match(page, /if \(this\.showsMobileCallCapsule\(\$\$\.pane\)\) \{\s*this\.returnToCallButton\('通话中', false\)/);
  assert.match(page, /private mobileShell[\s\S]*?if \(this\.showsMobileCallCapsule\(\$\$\.pane\) \|\|[\s\S]*?this\.headerBar/);
  assert.match(page, /if \(this\.mobileDockVisible\(\$\$\.pane\)\) \{\s*BottomBar\(\{[\s\S]*?showMiniBar: false/);
  assert.match(page, /private showsMobileBottomBar\(pane: MobilePane\): boolean \{\s*return pane !== 'room' \|\| this\.selectedChannelObj\?\.type !== 'TEXT';/);
  const mobile = page.slice(page.indexOf('private mobileShell('), page.indexOf('private mobileDestination('));
  assert.match(page, /if \(this\.chatToolsOpen\) \{\s*Scroll\(\)[^]*?if \(this\.narrowChatTools\(\)\) \{\s*this\.chatImageTools\(\)\s*this\.chatEmojiTool\(\)/);
  assert.match(page, /placeholder: this\.layout\.compactComposer \? '发消息…' : `发消息到 #/);
  assert.match(page, /this\.chatEmojiTool\(\)\s*this\.mentionTool\(\)\s*}\s*this\.chatActionTool\(true\)\s*this\.chatActionTool\(false\)[^]*?scrollBar\(BarState\.Off\)/);
  const composer = page.slice(page.indexOf('Row({ space: this.layout.compactComposer ||'), page.indexOf('private desktopRoomHeader'));
  assert.doesNotMatch(composer, /this\.mentionTool\(\)/, 'the phone input row keeps its full width');
  assert.match(composer, /\.onTextSelectionChange\(/);
  assert.match(page, /desired\.push\('discover'\)/);
  assert.doesNotMatch(page, /sys\.symbol\.discover|joinAreaEntry|findAreaOpen/);
  assert.match(page, /private discoveryEntry[\s\S]*?sys\.symbol\.plus[\s\S]*?this\.toggleDiscovery\(\)/);
  assert.match(pageMethodSource(page, 'mobileChannels'),
    /this\.mobileChannelBrowser\([^\n]+\s*if \(this\.layout\.splitChannels && this\.layout\.domainRailWidth === 0\) \{\s*Row\(\) \{ this\.discoveryEntry\(true\)/);
  assert.match(desktopShell, /this\.discoveryEntry\(true\)\s*this\.desktopUserButton/);
  assert.match(page, /private desktopChannelPane[\s\S]*?if \(!this\.layout\.splitChannels\) \{[^]*?this\.discoveryEntry\(true\)/);
  const discovery = readFileSync(join(sources, 'components/DiscoveryPanel.ets'), 'utf8');
  const discoveryBuild = discovery.slice(discovery.indexOf('build() {'));
  const discoveryMain = discoveryBuild.slice(0, discoveryBuild.indexOf('if (this.preview)'));
  assert.doesNotMatch(discovery, /onClose/, 'discovery is a peer rail view rather than a modal');
  assert.doesNotMatch(discoveryMain, /closeButton/, 'wide discovery has no top-right close x');
  assert.match(discovery, /private closeButton\(\)[\s\S]*?accessibilityText\('关闭域预览'\)/);
  assert.doesNotMatch(discovery, /sys\.symbol\.plus|findAreaOpen|toggleLookup/);
  assert.match(page, /onEnter: .*this\.enterDiscoveredArea\(area\)/);
  assert.match(page, /if \(areas\.length === 0\) \{[\s\S]*?this\.openDiscovery\(\);/);
  assert.match(page, /private confirmQuit\(\)[\s\S]*?showAlertDialog\([\s\S]*?secondaryButton:[\s\S]*?this\.quitArea\(area\.areaId\)/);
  assert.match(page, /await this\.store\.quitArea\(id\);[\s\S]*?this\.chatDrafts\.clearArea\(id\);[\s\S]*?this\.openDiscovery\(\);/);
  assert.match(discovery, /搜索域名称、域 ID 或粘贴邀请链接/);
  assert.match(discovery, /'加入该域'[\s\S]*?this\.enter\(area\)/);
  assert.match(page, /showBack: !this\.layout\.splitChannels && this\.desktopPane === 'room' &&\s*\(this\.mobilePane === 'room' \|\| \(this\.mobilePane === 'discover' && this\.areas\.length > 0\)\)/);
  assert.match(page, /if \(\(\$\$\.pane === 'room' \|\| \(\$\$\.pane === 'discover' && this\.areas\.length > 0\)\) && !this\.layout\.splitChannels\)/);
  const railGeometry = page.match(new RegExp(
    'const DISCOVERY_ENTRY_SIZE = (\\d+);\\s*' +
    'const DESKTOP_DOMAIN_RAIL_SLOT_WIDTH = (\\d+);\\s*' +
    'const DESKTOP_DOMAIN_RAIL_SLOT_HEIGHT = (\\d+);\\s*' +
    'const DESKTOP_DOMAIN_AVATAR_SIZE = (\\d+);\\s*' +
    'const DESKTOP_DOMAIN_INDICATOR_WIDTH = (\\d+);\\s*' +
    'const DESKTOP_DOMAIN_INDICATOR_HEIGHT = (\\d+);\\s*' +
    'const MOBILE_DOMAIN_RAIL_SLOT_SIZE = (\\d+);\\s*' +
    'const MOBILE_DOMAIN_AVATAR_SIZE = (\\d+);'
  ));
  assert.ok(railGeometry, 'domain rail geometry constants exist');
  const discoverSize = Number(railGeometry[1]);
  const desktopSlotWidth = Number(railGeometry[2]);
  const desktopAvatarSize = Number(railGeometry[4]);
  const desktopIndicatorWidth = Number(railGeometry[5]);
  const mobileSlotSize = Number(railGeometry[7]);
  const mobileAvatarSize = Number(railGeometry[8]);
  const desktopRailWidth = layout('2in1', 1100, 700).domainRailWidth;
  const desktopDiscoverCenter = (desktopRailWidth - discoverSize) / 2 + discoverSize / 2;
  const desktopSlotCenter = (desktopRailWidth - desktopSlotWidth) / 2 + desktopSlotWidth / 2;
  assert.equal(desktopRailWidth, 64);
  assert.equal(desktopDiscoverCenter, desktopSlotCenter, 'desktop discover and domain slot centers match');
  assert.equal(desktopSlotCenter, desktopRailWidth / 2);
  assert.equal((desktopSlotWidth - desktopAvatarSize) / 2 + desktopAvatarSize / 2, desktopSlotWidth / 2);
  assert.ok(desktopSlotWidth - desktopIndicatorWidth > desktopAvatarSize, 'indicator does not shift the avatar');
  const mobileRailWidth = MOBILE_DOMAIN_RAIL_WIDTH;
  assert.equal((mobileRailWidth - discoverSize) / 2 + discoverSize / 2, mobileRailWidth / 2);
  assert.equal((mobileRailWidth - mobileSlotSize) / 2 + mobileSlotSize / 2, mobileRailWidth / 2);
  assert.ok(mobileSlotSize > mobileAvatarSize);
  const desktopRail = page.slice(page.indexOf('private desktopDomainRail()'), page.indexOf('private domainMenu()'));
  assert.match(desktopRail, /\.scrollBar\(BarState\.Off\)\s*this\.desktopUserButton\(false\)\s*this\.desktopUserButton\(true\)/);
  assert.match(desktopRail, /Stack\(\{ alignContent: Alignment\.Center \}\)/);
  assert.match(desktopRail, /\.position\(\{\s*x: 0,\s*y: \(DESKTOP_DOMAIN_RAIL_SLOT_HEIGHT - DESKTOP_DOMAIN_INDICATOR_HEIGHT\) \/ 2\s*\}\)/);
  const mobileRail = pageMethodSource(page, 'mobileDomainRail');
  for (const rail of [desktopRail, mobileRail]) {
    assert.match(rail, /this\.discoveryEntry\(\)\s*\}\s*\.width\('100%'\)\s*\.alignItems\(HorizontalAlign\.Center\)/,
      'the discovery button shares the full-width centered avatar column');
    assert.match(rail, /Scroll\(\)[\s\S]*?ForEach\(this\.areas,[\s\S]*?this\.discoveryEntry\(\)[\s\S]*?\.layoutWeight\(1\)\s*\.align\(Alignment\.Top\)/,
      'avatars and discovery scroll together from the top');
  }
  assert.match(page, /if \(result === PasteButtonOnClickResult\.SUCCESS\) \{\s*this\.pasteChatImageFromClipboard\(\);/);
  assert.match(mobile, /Stack\(\{ alignContent: Alignment.Bottom \}\)[\s\S]*PageNotice\([\s\S]*BottomBar\([\s\S]*\.layoutWeight\(1\)/);
  assert.doesNotMatch(mobile.slice(mobile.indexOf('BottomBar({')), /[Nn]otice|[Tt]oast|[Bb]anner/,
    'no status row below mobile navigation');
  const notice = readFileSync(join(sources, 'components/PageNotice.ets'), 'utf8');
  assert.match(notice, /hitTestBehavior\(HitTestMode.None\)/);
  assert.match(notice, /aboutToDisappear\(\): void \{\s*clearTimeout\(this.timer\)/);
  console.log('Layout: insets, keyboard, system bars, desktop sidebar, mobile notices and chat footer passed');
}

function testDockInteraction() {
  const TouchType = { Down: 0, Up: 1, Cancel: 2 };
  const HorizontalAlign = { Start: 0, Center: 1, End: 2 };
  const locks = [], tabs = [];
  const bar = pageMethods(ts, 'components/BottomBar', ['go', 'alignOfGrip', 'handleDockTouch', 'releaseDockGrip',
    'aboutToDisappear', 'openActiveRoom'], { TouchType, HorizontalAlign,
    AppStore: { get: () => ({ setGripInteractionActive: (...args) => locks.push(args) }) } });
  Object.assign(bar, { active: 'voice', onNavigate: tab => tabs.push(tab), onReturnRoom: () => tabs.push('room') });
  for (const [grip, align] of [['left', 0], ['center', 1], ['right', 2]]) {
    bar.handGrip = grip;
    assert.equal(bar.alignOfGrip(), align);
    bar.handleDockTouch({ type: TouchType.Down });
    bar.handleDockTouch({ type: TouchType.Down });
    if (grip === 'center') bar.aboutToDisappear();
    else bar.handleDockTouch({ type: grip === 'left' ? TouchType.Up : TouchType.Cancel });
    assert.deepEqual(locks.splice(0), [['bottom-dock-voice', true], ['bottom-dock-voice', false]]);
  }
  bar.go('voice');
  bar.go('account');
  bar.active = 'account';
  bar.go('voice');
  bar.openActiveRoom();
  assert.deepEqual(tabs, ['account', 'voice', 'room']);
  for (const [canIUse, supported] of [[undefined, false], [() => false, false], [() => { throw Error(); }, false],
    [cap => cap === 'SystemCapability.ArkUI.ArkUI.Full', true]]) {
    const { load } = runtime({ '@kit.BasicServicesKit': { deviceInfo: { sdkApiVersion: 13 } } }, { canIUse });
    assert.equal(load('common/PlatformCompat').hasSystemCapability('SystemCapability.ArkUI.ArkUI.Full'), supported);
  }
}

function testWorkspaceShortcuts() {
  const KeyType = { Down: 0, Up: 1 };
  const KeyCode = {
    KEYCODE_A: 2017, KEYCODE_C: 2019, KEYCODE_D: 2020, KEYCODE_L: 2028, KEYCODE_M: 2029, KEYCODE_V: 2038,
    KEYCODE_MENU: 2067, KEYCODE_ESCAPE: 2070, KEYCODE_F10: 2099
  };
  const { load } = runtime({ '@kit.InputKit': { KeyCode } }, { KeyType });
  const { WorkspaceShortcutKeys, isContextMenuKey, resolveWorkspaceShortcut } = load('common/WorkspaceShortcuts');
  const key = (name, modifiers = [], extra = {}) => ({
    type: KeyType.Down, keyCode: KeyCode[`KEYCODE_${name}`], metaKey: 0,
    getModifierKeyState: (keys) => keys.every((modifier) => modifiers.includes(modifier)), ...extra
  });
  const ready = {
    enabled: true, editingText: false, layerOpen: false, dismissible: false, callActive: true, canFocusChannels: true
  };
  const mic = key('M', ['Ctrl']);
  const speaker = key('D', ['Ctrl', 'Shift']);
  const channels = key('L', ['Ctrl', 'Shift']);
  const escape = key('ESCAPE');
  assert.equal(resolveWorkspaceShortcut(mic, ready), 'microphone');
  assert.equal(resolveWorkspaceShortcut(speaker, ready), 'speaker');
  assert.equal(resolveWorkspaceShortcut(channels, { ...ready, callActive: false }), 'channels');
  assert.equal(resolveWorkspaceShortcut(channels, { ...ready, canFocusChannels: false }), undefined);
  assert.equal(resolveWorkspaceShortcut(escape, ready), undefined);
  assert.equal(resolveWorkspaceShortcut(escape, { ...ready, dismissible: true }), 'escape');
  for (const event of [mic, speaker, channels]) {
    for (const guard of [{ editingText: true }, { layerOpen: true }, { enabled: false }]) {
      assert.equal(resolveWorkspaceShortcut(event, { ...ready, ...guard }), undefined);
    }
  }
  for (const event of [mic, speaker]) {
    assert.equal(resolveWorkspaceShortcut(event, { ...ready, callActive: false }), undefined);
  }
  for (const event of [key('M'), key('M', ['Ctrl', 'Shift']), key('D', ['Ctrl']), key('L', ['Ctrl']),
    key('D', ['Ctrl', 'Shift', 'Alt']), key('A', ['Ctrl']), key('C', ['Ctrl']), key('V', ['Ctrl']),
    key('ESCAPE', ['Shift']), key('M', ['Ctrl'], { metaKey: 1 }), key('M', ['Ctrl'], { type: KeyType.Up })]) {
    assert.equal(resolveWorkspaceShortcut(event, { ...ready, dismissible: true }), undefined);
  }
  assert.equal(isContextMenuKey(key('F10', ['Shift'])), true);
  assert.equal(isContextMenuKey(key('MENU')), true);
  assert.equal(isContextMenuKey(key('F10')), false);
  assert.equal(isContextMenuKey(key('F10', ['Shift', 'Alt'])), false);

  const keys = new WorkspaceShortcutKeys();
  assert.equal(keys.read(mic, ready), 'microphone');
  assert.equal(keys.read(mic, ready), 'held', 'autorepeat must not toggle mute again');
  assert.equal(keys.read(mic, { ...ready, editingText: true }), undefined);
  assert.equal(keys.read({ ...mic, type: KeyType.Up }, ready), undefined);
  assert.equal(keys.read(mic, ready), 'microphone');
  assert.equal(keys.read(escape, { ...ready, dismissible: true, layerOpen: true }), 'escape');
  assert.equal(keys.read(escape, { ...ready, dismissible: true }), 'held', 'one press closes one layer');
  keys.release(escape.keyCode);
  assert.equal(keys.read(escape, { ...ready, dismissible: true, editingText: true }), 'escape');
  keys.reset();
  assert.equal(keys.read(mic, ready), 'microphone', 'foreground changes release stale keys');

  const page = readFileSync(join(sources, 'pages/NativeVoice.ets'), 'utf8');
  assert.match(page, /case 'microphone': this\.voice\.toggleMicrophone\(\)/);
  assert.match(page, /case 'speaker': this\.voice\.toggleSpeaker\(\)/);
  assert.match(page, /case 'channels': this\.focusChannelList\(\)/);
  assert.match(page, /\.onFocus\(\(\) => \{\s*this\.chatComposerFocused = true;\s*this\.chatToolsOpen = false;\s*\}\)/);
  assert.match(page, /\.onKeyPreIme\([\s\S]*?return false;\s*\}\)/, 'IME sees the original input events first');
  console.log('WorkspaceShortcuts: exact modifiers, call state, editor and overlay priority, key hold and release passed');
}

function testThemeContrast() {
  const { load } = runtime({ '@kit.ArkUI': {}, '@kit.BasicServicesKit': { deviceInfo: {} } });
  const { getTheme, glassSurface, RoomCoverColors, MediaViewerColors } = load('common/Theme');
  const luminance = (color) => color.slice(1).match(/../g).reduce((sum, byte, index) => {
    const srgb = Number.parseInt(byte, 16) / 255;
    const linear = srgb <= 0.04045 ? srgb / 12.92 : ((srgb + 0.055) / 1.055) ** 2.4;
    return sum + [0.2126, 0.7152, 0.0722][index] * linear;
  }, 0);
  const ratio = (fg, bg) => {
    const levels = [luminance(fg), luminance(bg)];
    return (Math.max(...levels) + 0.05) / (Math.min(...levels) + 0.05);
  };
  const blend = (argb, bg) => {
    assert.match(argb, /^#[0-9A-F]{8}$/);
    const [alpha, ...rgb] = argb.slice(1).match(/../g).map(hex => parseInt(hex, 16));
    assert.ok(alpha > 0 && alpha < 255);
    const base = bg.slice(1).match(/../g).map(hex => parseInt(hex, 16));
    return '#' + rgb.map((color, i) => Math.round(base[i] + (color - base[i]) * alpha / 255)
      .toString(16).padStart(2, '0')).join('');
  };
  for (const dark of [false, true]) {
    const theme = getTheme(dark);
    assert.ok(ratio(theme.accent, theme.accentSoft) >= 4.5, 'self reaction count contrast');
    assert.ok(ratio(theme.textSecondary, theme.surfaceAlt) >= 4.5, 'reaction count and close icon contrast');
    for (const fill of [theme.bg, theme.rail, theme.canvasTint, theme.surface, theme.surfaceSolid, theme.surfaceAlt]) {
      assert.match(fill, /^#[0-9A-F]{6}$/, 'headers, sidebar, menus and return-to-call use opaque fills');
      assert.ok(ratio(theme.borderSubtle, fill) < 2, 'no high-contrast separator against ' + fill);
      for (const fg of [theme.text, theme.textSecondary, theme.textMuted, theme.accent, theme.dangerForeground]) {
        assert.ok(ratio(fg, fill) >= 4.5, `${fg} on ${fill}`);
      }
    }
    for (const [enabled, blur] of [[true, true], [false, true], [true, false], [false, false]]) {
      const surface = role => glassSurface(role, dark, enabled, { blur, systemMaterial: true });
      const bar = surface('floatingBar'), mini = surface('miniBar'), selection = surface('selection');
      assert.equal(selection.effect, undefined, 'no second blur over the capsule');
      assert.equal(selection.shadow, undefined);
      for (const base of [bar, mini]) {
        if (enabled && blur) {
          assert.equal(base.fill, theme.dockGlass);
          assert.equal(base.effect.radius, 22);
          assert.equal(base.effect.saturation, 1.15);
          assert.equal(base.border.width, 0.75);
          assert.equal(base.border.color, theme.dockEdge);
          assert.equal(base.shadow.color, theme.shadowColor);
          assert.equal(selection.fill, theme.dockSelection);
          assert.equal(selection.border.width, 0.5);
          assert.equal(selection.border.color, theme.dockSelectionEdge);
        } else {
          assert.equal(base.fill, theme.surfaceSolid);
          assert.equal(base.effect, undefined);
          assert.equal(base.shadow, undefined);
          assert.equal(base.border.width, 1);
          assert.equal(base.border.color, theme.border);
          assert.equal(selection.fill, theme.accentSoft);
          assert.equal(selection.border.width, 0);
          assert.equal(selection.border.color, theme.border);
        }
        for (const backdrop of ['#000000', '#FFFFFF', '#FF0055', '#00FF00', '#0055FF', theme.surface]) {
          const fill = enabled && blur ? blend(base.fill, backdrop) : base.fill;
          const selected = enabled && blur ? blend(selection.fill, fill) : selection.fill;
          if (enabled && blur) {
            const edge = blend(base.border.color, fill);
            assert.ok(ratio(edge, fill) < 2.4, 'soft capsule edge over ' + backdrop);
          }
          // While the highlight slides either label can be over either surface.
          for (const color of [fill, selected]) {
            assert.ok(ratio(theme.text, color) >= 4.5, 'dock label over ' + backdrop);
            assert.ok(ratio(theme.dockAccent, color) >= 4.5, 'active dock label over ' + backdrop);
          }
        }
      }
    }
    for (const [text, surface] of [[theme.text, theme.surface], [theme.text, theme.tint],
      [theme.speaking, theme.speakingSoft], [theme.warn, theme.warnSoft], [theme.warn, theme.surfaceSolid], [theme.textSecondary, theme.surfaceSolid],
      [theme.textMuted, theme.surfaceAlt], [theme.dangerForeground, theme.surfaceSolid],
      [theme.accentText, theme.accent], [theme.accent, theme.accentSoft], [theme.dangerText, theme.dangerFill]]) {
      assert.ok(ratio(text, surface) >= 4.5, `${text} on ${surface}`);
    }
    assert.ok(ratio(theme.border, theme.surfaceSolid) > ratio(theme.borderSubtle, theme.surfaceSolid));
  }
  assert.ok(ratio(RoomCoverColors.detail, RoomCoverColors.surface) >= 4.5);
  assert.ok(ratio(RoomCoverColors.speaking, RoomCoverColors.surface) >= 4.5);
  assert.ok(ratio(MediaViewerColors.text, MediaViewerColors.control) >= 4.5);
  assert.ok(ratio(MediaViewerColors.text, MediaViewerColors.surface) >= 4.5);
  console.log('Theme: normal surfaces, destructive actions, cover text and media viewer contrast passed');
}

function testWsFrames() {
  const handlers = new Map();
  const decodeLengths = [];
  let decoderCreations = 0;
  const { load } = runtime({
    '@kit.ArkTS': { util: { TextDecoder: { create: () => {
      decoderCreations++;
      const decoder = new TextDecoder('utf-8');
      return { decodeToString: (bytes) => { decodeLengths.push(bytes.byteLength); return decoder.decode(bytes); } };
    } } } },
    '@kit.NetworkKit': { webSocket: { createWebSocket: () => ({
      on: (event, handler) => handlers.set(event, handler), connect: async () => {}, close: async () => {}
    }) } },
    '@kit.PerformanceAnalysisKit': logger,
    'oopz/OopzKeyMaterial': { OOPZ_APP_VERSION_NUMBER: '0', OOPZ_PLATFORM: 'web' },
    'oopz/OopzCrypto': {}, 'oopz/Md5': {}, 'oopz/OopzHttp': {}, 'oopz/OopzToken': {}
  });
  const { OopzWsClient } = load('oopz/OopzWs');
  const socket = new OopzWsClient();
  const seen = [];
  const chat = [];
  const reactions = [];
  let replacements = 0;
  socket.setCallbacks({
    onAccountReplaced: () => { replacements++; },
    onVoicePresence: (presence) => seen.push([presence.areaId, presence.channelId, presence.activeNum]),
    onChatMessage: (msg) => chat.push(msg),
    onReaction: (event) => reactions.push(event)
  });
  socket.start({ deviceId: 'test-device', personUid: 'test-user' }, []);
  const message = handlers.get('message');
  const body = { areaId: '测试域', channelId: '聊天室', activeNum: 2 };
  const frame = JSON.stringify({ event: 20, body: JSON.stringify(body) });
  const sendBytes = (bytes) => message(null, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));

  message(null, frame);
  assert.deepEqual(decodeLengths.splice(0), [], 'string frames bypass the decoder');
  const jsonBytes = Buffer.from('\uFEFF  ' + frame);
  sendBytes(jsonBytes);
  assert.deepEqual(decodeLengths.splice(0), [jsonBytes.byteLength]);
  sendBytes(deflateSync(frame));
  assert.deepEqual(decodeLengths.splice(0), [Buffer.byteLength(frame)], 'zlib decodes only inflated bytes');
  sendBytes(deflateRawSync(frame));
  assert.deepEqual(seen, Array.from({ length: 4 }, () => ['测试域', '聊天室', 2]));
  assert.equal(decoderCreations, 1);
  message(null, 'null');
  message(null, JSON.stringify({ event: 20, body: 'null' }));
  assert.equal(seen.length, 4);
  const data = { id: 'm', channel: 'c', text: '(met)u1(met) (met)All(met)', mentionList: [{ person: 'u1' }] };
  message(null, JSON.stringify({ event: 9, body: JSON.stringify({ data }) }));
  assert.deepEqual([...chat[0].mentionList], ['u1']);
  assert.equal(chat[0].isMentionAll, true);
  assert.equal(load('oopz/OopzMentions').readableMentions(chat[0].content), '@成员 @全体成员');
  const rx = { area: 'a', channel: 'c', messageId: '9007199254740993', type: 'REPLY',
    person: 'test-user', emoji: '\u{103202}' };
  message(null, JSON.stringify({ event: 32, body: JSON.stringify(rx).replace('"9007199254740993"', rx.messageId) }));
  sendBytes(deflateSync(JSON.stringify({ event: 32, body: { ...rx, type: 'WITHDRAWN' } })));
  message(null, JSON.stringify({ event: 31, body: rx }));
  for (const bad of [{ messageId: '' }, { type: 'other' }, { person: '' }, { emoji: null }]) {
    message(null, JSON.stringify({ event: 32, body: { ...rx, ...bad } }));
  }
  assert.deepEqual(JSON.parse(JSON.stringify(reactions)), [rx, { ...rx, type: 'WITHDRAWN' }]);
  assert.equal(chat.length, 1, 'reaction events cannot create messages or unread counts');
  message(null, JSON.stringify({ event: 27, body: { person: 'other', reason: 'duplicate login' } }));
  message(null, JSON.stringify({ event: 27, body: { person: 'test-user', reason: 'online' } }));
  assert.equal(replacements, 0);
  message(null, JSON.stringify({ event: 27, body: { person: 'test-user', reason: 'duplicate login' } }));
  assert.equal(replacements, 1);
  assert.equal(socket.running, false);
  socket.start({ personUid: 'test-user' }, []);
  handlers.get('close')(null, { code: 1000, reason: 'session replaced' });
  assert.equal(replacements, 2);
  assert.equal(socket.reconnectTimer, -1);
  socket.stop();
  console.log('OopzWs: JSON strings, binary UTF-8, zlib, raw DEFLATE and null frames passed');
}

await testPrivacyPolicy();
await testGlassPreferences();
await testVoiceModePreferences();
await testRtcOwnershipEvents();
await testVoiceSession();
await testAppStore();
await testVoiceRoute();
await testNativeCallOutput();
testChatPolish();
await testChatAttachmentsAndOfficialStickers();
await testChatRobotPanels();
await testAttachmentTransfer();
await testCommunityRequests();
await testMembership();
await testChatReactions();
await testChatTimeline();
testWindowLayout();
testDockInteraction();
testBottomBarViews();
testWorkspaceShortcuts();
testThemeContrast();
testWsFrames();
