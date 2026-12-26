import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';
import { pageMethods } from './native-page-test.mjs';

const require = createRequire(import.meta.url);
function loadTypeScript() {
  const sdk = process.env.DEVECO_SDK_HOME;
  if (sdk) {
    return require(join(
      sdk, 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader',
      'node_modules', 'typescript', 'lib', 'typescript.js'
    ));
  }
  return require('typescript');
}

const ts = loadTypeScript();
const sources = fileURLToPath(new URL('../entry/src/main/ets/', import.meta.url));
const nothing = () => {};
const logger = { hilog: { debug: nothing, info: nothing, warn: nothing, error: nothing } };
const plain = (value) => JSON.parse(JSON.stringify(value));

function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

function runtime(mocks = {}, platform = {}) {
  const cache = new Map();
  const storage = new Map();
  const context = createContext({
    AppStorage: {
      get: (key) => storage.get(key),
      has: (key) => storage.has(key),
      setOrCreate: (key, value) => storage.set(key, value)
    },
    setTimeout,
    clearTimeout,
    setInterval,
    clearInterval,
    ...platform
  });

  function load(name) {
    if (Object.hasOwn(mocks, name)) return mocks[name];
    if (cache.has(name)) return cache.get(name).exports;
    assert.ok(!name.startsWith('@'), `Missing mock for ${name}`);
    const file = join(sources, name + '.ets');
    const compiled = ts.transpileModule(readFileSync(file, 'utf8'), {
      fileName: name + '.ts',
      reportDiagnostics: true,
      compilerOptions: {
        target: ts.ScriptTarget.ES2020,
        module: ts.ModuleKind.CommonJS,
        experimentalDecorators: true
      }
    });
    const msgs = compiled.diagnostics.map((d) => ts.flattenDiagnosticMessageText(d.messageText, '\n')).join('; ');
    assert.equal(compiled.diagnostics.length, 0, `TypeScript diagnostics for ${name}: ${msgs}`);
    const module = { exports: {} };
    cache.set(name, module);
    const evaluate = new Script(`(function (require, module, exports) { ${compiled.outputText}\n})`, { filename: file });
    evaluate.runInContext(context)((importName) => load(importName.startsWith('.')
      ? normalize(join(dirname(name), importName)).replaceAll('\\', '/') : importName), module, module.exports);
    return module.exports;
  }

  return { load, storage };
}

function testContinuationSecurityAndParsing() {
  const { load } = runtime();
  const cc = load('common/CallContinuation');
  const now = 1_700_000_000_000;

  const sample = {
    version: cc.CONTINUATION_SCHEMA_VERSION,
    handoffId: 'h_test_001',
    timestamp: now,
    areaId: 'area_001',
    channelId: 'ch-voice-42',
    channelName: '开黑语音房\n\t',
    textChannelId: 'ch-text-1',
    inCall: true,
    muted: true,
    speakerMuted: false,
    sourceDeviceType: '2in1'
  };

  // Strip accidental top-level credentials when building wantParam.
  const dirtyTarget = {
    jwtToken: 'mock-jwt-token',
    privateKey: 'mock-private-key',
    deviceId: 'mock-device-id',
    phone: 'mock-phone-value',
    password: 'mock-password-value'
  };
  const wantParam = cc.buildContinuationWantParam(sample, dirtyTarget, { nowMs: now });
  assert.equal(Object.hasOwn(wantParam, 'jwtToken'), false);
  assert.equal(Object.hasOwn(wantParam, 'privateKey'), false);
  assert.equal(Object.hasOwn(wantParam, 'deviceId'), false);
  assert.equal(Object.hasOwn(wantParam, 'phone'), false);
  assert.equal(Object.hasOwn(wantParam, 'password'), false);
  assert.equal(wantParam[cc.CONTINUATION_PAGE_STACK_KEY], false);
  assert.equal(wantParam[cc.CONTINUATION_SOURCE_EXIT_KEY], true);
  if (process.env.DEVECO_SDK_HOME) {
    const api = join(process.env.DEVECO_SDK_HOME, 'default', 'openharmony', 'ets', 'api');
    const declarations = readFileSync(join(api, '@ohos.app.ability.wantConstant.d.ts'), 'utf8');
    assert.ok(declarations.includes(`SUPPORT_CONTINUE_SOURCE_EXIT_KEY = '${cc.CONTINUATION_SOURCE_EXIT_KEY}'`));
    assert.ok(declarations.includes(`SUPPORT_CONTINUE_PAGE_STACK_KEY = '${cc.CONTINUATION_PAGE_STACK_KEY}'`));
  }

  const parsed = cc.parseContinuationWantParam(wantParam, now + 5_000);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.payload.handoffId, 'h_test_001');
  assert.equal(parsed.payload.areaId, 'area_001');
  assert.equal(parsed.payload.channelId, 'ch-voice-42');
  assert.equal(parsed.payload.channelName, '开黑语音房');
  assert.equal(parsed.payload.inCall, true);
  assert.equal(parsed.payload.muted, true);
  assert.equal(parsed.payload.sourceDeviceType, '2in1');

  // Non-call browsing continuation keeps source app open by default.
  const browseParam = cc.buildContinuationWantParam({ ...sample, inCall: false, muted: true }, {}, { nowMs: now });
  assert.equal(browseParam[cc.CONTINUATION_SOURCE_EXIT_KEY], false);
  const browseParsed = cc.parseContinuationWantParam(browseParam, now);
  assert.equal(browseParsed.ok, true);
  assert.equal(browseParsed.payload.muted, false);

  // Reject any forbidden secret field injected in top-level or payload JSON.
  for (const secretKey of ['jwt', 'jwtToken', 'token', 'privateKey', 'deviceId', 'phone', 'password', 'secret']) {
    const topBad = { ...wantParam };
    topBad[secretKey] = 'leaked';
    const topRes = cc.parseContinuationWantParam(topBad, now);
    assert.equal(topRes.ok, false);
    assert.equal(topRes.reason, 'forbidden_field');

    const obj = JSON.parse(wantParam[cc.CONTINUATION_WANT_KEY]);
    obj[secretKey] = 'leaked';
    const nestedRes = cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(obj) }, now);
    assert.equal(nestedRes.ok, false);
    assert.equal(nestedRes.reason, 'forbidden_field');
  }

  // Reject unexpected extra field (strict whitelist).
  const extraObj = JSON.parse(wantParam[cc.CONTINUATION_WANT_KEY]);
  extraObj.evil = 'payload';
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(extraObj) }, now)),
    { ok: false, reason: 'unexpected_field' }
  );

  // Reject TTL expiry and future timestamps.
  assert.deepEqual(
    plain(cc.parseContinuationWantParam(wantParam, now + cc.CONTINUATION_TTL_MS + 1)),
    { ok: false, reason: 'expired' }
  );
  assert.deepEqual(
    plain(cc.parseContinuationWantParam(wantParam, now - cc.CONTINUATION_MAX_CLOCK_SKEW_MS - 1)),
    { ok: false, reason: 'future_timestamp' }
  );

  // Reject version mismatch, malformed JSON, wrong types, oversized payload, empty context, bad IDs.
  const wrongVer = JSON.parse(wantParam[cc.CONTINUATION_WANT_KEY]);
  wrongVer.version = 99;
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(wrongVer) }, now)),
    { ok: false, reason: 'version_mismatch' }
  );
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: '{not-json' }, now)),
    { ok: false, reason: 'invalid_json' }
  );
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: 12345 }, now)),
    { ok: false, reason: 'invalid_type' }
  );
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: 'x'.repeat(cc.CONTINUATION_MAX_PAYLOAD_BYTES + 10) }, now)),
    { ok: false, reason: 'payload_too_large' }
  );
  const emptyCtx = { ...sample, channelName: '开黑语音房', inCall: false, areaId: '', channelId: '', textChannelId: '' };
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(emptyCtx) }, now)),
    { ok: false, reason: 'empty_context' }
  );
  // inCall === true requires both areaId and channelId (textChannelId alone is insufficient).
  const inCallTextOnly = { ...sample, channelName: '开黑语音房', inCall: true, areaId: '', channelId: '', textChannelId: 't1' };
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(inCallTextOnly) }, now)),
    { ok: false, reason: 'empty_context' }
  );
  const missingHandoff = { ...sample, channelName: '开黑语音房', handoffId: '' };
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(missingHandoff) }, now)),
    { ok: false, reason: 'invalid_field' }
  );
  const badId = { ...sample, channelName: '开黑语音房', areaId: '../bad/id' };
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(badId) }, now)),
    { ok: false, reason: 'invalid_field' }
  );
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(sample) }, now)),
    { ok: false, reason: 'invalid_field' }
  );
}

function testContinuationCoordinatorLifecycle() {
  const { load, storage } = runtime();
  const cc = load('common/CallContinuation');
  const now = 1_700_000_000_000;

  // Source rejects when not logged in / no context.
  const source = new cc.CallContinuationCoordinator({
    now: () => now,
    deviceType: '2in1'
  });
  assert.equal(source.handleSourceContinue({}), cc.CONTINUATION_RESULT_REJECT);

  // While in call, captureSnapshot prefers oopzCallAreaId/oopzCallChannelId over browsing keys.
  storage.set('oopzAccountUid', 'user_1');
  storage.set('oopzCallAreaId', 'call_area');
  storage.set('oopzCallChannelId', 'call_ch');
  storage.set('oopzCallChannelName', '通话房');
  storage.set('oopzInCall', true);
  storage.set('oopzCallMuted', true);
  storage.set('oopzCallSpeakerMuted', true);
  storage.set('oopzCallOutput', 'private headset name');
  cc.syncActiveContinuationContext('browse_area', 'browse_ch', '浏览房', 't1');
  const callSnap = source.captureSnapshot(now);
  assert.equal(callSnap.areaId, 'call_area');
  assert.equal(callSnap.channelId, 'call_ch');
  assert.equal(callSnap.channelName, '通话房');
  assert.equal(callSnap.textChannelId, '');
  storage.set('oopzCallChannelId', '');
  assert.equal(source.captureSnapshot(now), undefined, 'missing call ID cannot fall back to browsing');
  storage.set('oopzCallChannelId', 'call_ch');

  // Target app versionCode check: 600/601 pass, 500 returns MISMATCH.
  assert.equal(source.handleSourceContinue({ version: 500 }), cc.CONTINUATION_RESULT_MISMATCH);
  const want600 = { version: 600 };
  assert.equal(source.handleSourceContinue(want600), cc.CONTINUATION_RESULT_AGREE);
  assert.equal(want600[cc.CONTINUATION_SOURCE_EXIT_KEY], true);
  const want601 = { version: 601 };
  assert.equal(source.handleSourceContinue(want601), cc.CONTINUATION_RESULT_AGREE);
  assert.doesNotMatch(JSON.stringify(want601), /private headset name|outputType|deviceAddress/);

  // Reject incoming wantParam carrying forbidden secret key.
  assert.equal(source.handleSourceContinue({ jwtToken: 'should-not-exist' }), cc.CONTINUATION_RESULT_REJECT);

  // Target side: require valid AppStorage account UID even if setLoggedIn(true) was called.
  const targetEnv = runtime();
  const tcc = targetEnv.load('common/CallContinuation');
  let tNow = now;
  const restored = [];
  const target = new tcc.CallContinuationCoordinator({ now: () => tNow, deviceType: 'phone' });
  const handler = (payload) => restored.push(payload);
  target.setRestoreHandler(handler);

  const incoming = tcc.parseContinuationWantParam(want601, tNow);
  assert.equal(incoming.ok, true);
  assert.equal(target.storePendingContinuation(incoming.payload), true);
  target.setLoggedIn(true);
  assert.equal(restored.length, 0, '空 oopzAccountUid 时不得触发恢复');

  // Once real UID exists, the page can prepare. Only the mounted page may consume.
  targetEnv.storage.set('oopzAccountUid', 'user_1');
  target.setLoggedIn(true);
  assert.equal(restored.length, 1);
  assert.equal(restored[0].areaId, 'call_area');
  assert.equal(restored[0].channelId, 'call_ch');
  assert.equal(restored[0].muted, true);
  assert.equal(restored[0].speakerMuted, true);
  assert.equal(target.peekPendingContinuation().handoffId, incoming.payload.handoffId);
  target.setLoggedIn(true);
  assert.equal(restored.length, 1, 'repeat readiness notifications must not start duplicate preparation');
  assert.equal(target.storePendingContinuation(incoming.payload), false);
  assert.equal(target.consumePendingContinuation(incoming.payload.handoffId, nothing), false);
  assert.equal(target.consumePendingContinuation(incoming.payload.handoffId, handler), true);
  assert.equal(target.peekPendingContinuation(), undefined);

  // Replay of the exact same handoffId within TTL is rejected/deduplicated.
  assert.equal(target.storePendingContinuation(incoming.payload), false);
  assert.equal(restored.length, 1);

  // Clearing oopzAccountUid blocks restore even if caller forgot setLoggedIn(false).
  targetEnv.storage.set('oopzAccountUid', '');
  const freshPayload = { ...incoming.payload, handoffId: 'h_fresh_002' };
  assert.equal(target.storePendingContinuation(freshPayload), true);
  assert.equal(restored.length, 1);
  assert.equal(target.peekPendingContinuation().handoffId, 'h_fresh_002');

  // setLoggedIn(false) blocks restore even when UID is present.
  targetEnv.storage.set('oopzAccountUid', 'user_1');
  target.setLoggedIn(false);
  assert.equal(target.storePendingContinuation({ ...freshPayload, handoffId: 'h_fresh_003' }), true);
  assert.equal(target.storePendingContinuation(freshPayload), false, 'replaced handoff must not return');
  assert.equal(restored.length, 1);
  target.cancelPendingCall();
  assert.equal(target.peekPendingContinuation(), undefined);
  assert.equal(target.storePendingContinuation({ ...freshPayload, handoffId: 'h_fresh_003' }), false,
    'duplicate delivery cannot resume a call revoked during preparation');
  assert.equal(target.storePendingContinuation({ ...freshPayload, handoffId: 'h_fresh_004' }), true);

  // Expired pending payload is discarded automatically on read/login.
  tNow += tcc.CONTINUATION_TTL_MS + 1000;
  target.setLoggedIn(true);
  assert.equal(restored.length, 1);
  assert.equal(target.peekPendingContinuation(), undefined);
}

async function testFirstPaintPreferences() {
  for (const page of ['pages/NativeVoice', 'pages/Index', 'pages/AudioLab', 'pages/WebAudioLab']) {
    const storage = new Map([['oopzGlassEnabled', true]]);
    const trace = [];
    const ready = deferred();
    const store = { loadUiPrefs: async () => {
      await ready.promise;
      storage.set('oopzGlassEnabled', false);
    } };
    const stage = { loadContent: async name => { trace.push([name, storage.get('oopzGlassEnabled')]); } };
    const ability = pageMethods(ts, 'entryability/EntryAbility', ['loadWindowContent'], {
      deviceInfo: { deviceType: 'phone' }, windowSafeArea: { refresh: nothing },
      AppStorage: { get: key => storage.get(key), setOrCreate: (key, value) => storage.set(key, value) },
      VoiceSessionController: { get: () => ({ attach: () => trace.push('voice') }) }
    });
    Object.assign(ability, { page, windowStage: stage, applyWindowTheme: nothing });
    const loading = ability.loadWindowContent(stage, store);
    assert.deepEqual(trace, [], 'wait for local preference before attaching or painting');
    ready.resolve();
    await loading;
    const firstPaint = [page, false];
    const expected = page === 'pages/NativeVoice' ? ['voice', firstPaint] : [firstPaint];
    assert.deepEqual(trace, expected);
    const stale = ability.loadWindowContent(stage, store);
    ability.windowStage = {};
    await stale;
    assert.deepEqual(trace, expected, 'replaced stage must not mount twice');
  }
}

async function testDesktopWindowTheme() {
  const deviceInfo = { deviceType: '2in1', sdkApiVersion: 13 };
  const caps = new Set(['SystemCapability.Window.SessionManager']);
  const modes = [], reports = [];
  let probes = 0, bars = 0, failed = false;
  let types = [100];
  const hdsMaterial = {
    MaterialType: { IMMERSIVE: 101 },
    getSystemMaterialTypes() {
      probes++;
      if (failed) throw Error('material unavailable');
      return types;
    }
  };
  const { load } = runtime({
    '@kit.AbilityKit': { UIAbility: class {}, ConfigurationConstant: {
      ColorMode: { COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1 }
    } },
    '@kit.ArkUI': {}, '@kit.BasicServicesKit': { deviceInfo }, '@kit.UIDesignKit': { hdsMaterial },
    '@kit.PerformanceAnalysisKit': { hilog: { ...logger.hilog, info: (...args) => reports.push(args.at(-1)) } },
    'common/BuildFlags': {}, 'common/WindowSafeArea': { windowSafeArea: {
      refresh: nothing, systemBarProperties: () => ({})
    } },
    'desktop/PcTrayManager': {}, 'desktop/WindowPrefs': { WindowPrefsManager: class {} },
    'store/AppStore': {}, 'voice/CallLiveView': {}, 'voice/VoiceSessionController': {}
  }, { canIUse: cap => caps.has(cap) });
  const Ability = load('entryability/EntryAbility').default;
  const ability = new Ability();
  const stage = { loadContent: async () => { assert.deepEqual(modes, [], 'no caption update before loadContent'); } };
  Object.assign(ability, { page: 'pages/Index', windowStage: stage, mainWindow: {
    setWindowBackgroundColor: nothing,
    setDecorButtonStyle: style => modes.push(plain(style)),
    setWindowSystemBarProperties: async () => { bars++; }
  } });
  ability.contentLoaded = true;
  ability.applyWindowTheme(true);
  deviceInfo.sdkApiVersion = 14;
  caps.clear();
  ability.applyWindowTheme(false);
  caps.add('SystemCapability.Window.SessionManager');
  ability.contentLoaded = false;
  await ability.loadWindowContent(stage, { loadUiPrefs: nothing });
  ability.applyWindowTheme(false);
  ability.applyWindowTheme(true);
  assert.deepEqual(modes, [{ colorMode: 0 }, { colorMode: 1 }, { colorMode: 0 }]);
  assert.equal(bars, 0);
  ability.mainWindow.setDecorButtonStyle = () => { throw { code: 801 }; };
  assert.doesNotThrow(() => ability.applyWindowTheme(false));
  deviceInfo.deviceType = 'tablet';
  ability.mainWindow.setDecorButtonStyle = () => modes.push('tablet');
  ability.applyWindowTheme(false);
  assert.equal(modes.length, 3);
  assert.equal(bars, 1);

  deviceInfo.deviceType = '2in1';
  const hds = 'SystemCapability.UIDesign.HDSComponent.Core';
  caps.add(hds);
  deviceInfo.sdkApiVersion = 22;
  await ability.reportDesktopMaterial();
  deviceInfo.sdkApiVersion = 23;
  caps.delete(hds);
  await ability.reportDesktopMaterial();
  assert.equal(probes, 0, 'both API level and HDS Core are required');
  caps.add(hds);
  await ability.reportDesktopMaterial();
  types = [100, 101];
  await ability.reportDesktopMaterial();
  failed = true;
  await ability.reportDesktopMaterial();
  assert.equal(probes, 3);
  assert.deepEqual(reports, [0, 1], 'ADAPTIVE alone is insufficient and probe errors are non-fatal');
}

async function testContinuationLaunch() {
  const reason = { launchReason: 1 };
  let api = 18;
  let busy = false;
  let release = deferred();
  let released = 0;
  const callState = { IDLE: 0, JOINING: 1, CONNECTED: 2, RECONNECTING: 3 };
  const { load, storage } = runtime({
    '@kit.AbilityKit': { UIAbility: class {}, AbilityConstant: {
      LaunchReason: { CONTINUATION: 1 }, OnContinueResult: { AGREE: 0, REJECT: 1, MISMATCH: 2 }
    } },
    '@kit.ArkUI': {}, '@kit.BasicServicesKit': { deviceInfo: { deviceType: 'phone' } },
    '@kit.PerformanceAnalysisKit': logger, 'common/BuildFlags': { IS_MATE90_EMULATOR: false },
    'common/PlatformCompat': { supportsApi: level => api >= level },
    'common/Theme': {}, 'common/WindowSafeArea': { windowSafeArea: { refresh: nothing } },
    'desktop/PcTrayManager': { PcTrayManager: { get: () => ({ showMainWindow: async () => {}, init: async () => {} }) } },
    'desktop/WindowPrefs': { WindowPrefsManager: class {} },
    'store/AppStore': { AppStore: { get: () => ({ subscribeTheme: nothing }) } },
    'voice/CallLiveView': {}, 'voice/VoiceSessionController': {
      VoiceSessionController: { get: () => ({
        isTransitioning: () => busy,
        handOff: () => { released++; return release.promise; }
      }) }
    }
  });
  const cc = load('common/CallContinuation');
  const coordinator = cc.CallContinuationCoordinator.get();
  const Ability = load('entryability/EntryAbility').default;
  const ability = new Ability();
  ability.context = { config: {} };
  ability.syncThemeColors = nothing;
  storage.set('oopzAccountUid', 'self');
  storage.set('oopzInCall', true);
  storage.set('oopzCallAreaId', 'target');
  storage.set('oopzCallChannelId', 'audio');
  storage.set('oopzCallChannelName', '语音');
  storage.set('oopzCallMuted', true);
  storage.set('oopzCallSpeakerMuted', true);
  storage.set('oopzGlassEnabled', false);
  cc.syncActiveContinuationContext('other', 'browse', '浏览', '');
  busy = true;
  assert.equal(ability.onContinue({}), cc.CONTINUATION_RESULT_REJECT);
  busy = false;
  assert.equal(ability.onContinue({ version: 599 }), cc.CONTINUATION_RESULT_MISMATCH);
  assert.equal(ability.onContinue({ password: 'invalid' }), cc.CONTINUATION_RESULT_REJECT);
  storage.set('oopzInCall', false);
  const browsing = {};
  assert.equal(ability.onContinue(browsing), cc.CONTINUATION_RESULT_AGREE);
  assert.equal(browsing[cc.CONTINUATION_SOURCE_EXIT_KEY], false);
  assert.equal(released, 0, 'reject, mismatch and browsing cannot stop voice');
  storage.set('oopzInCall', true);
  api = 17;
  assert.equal(ability.onContinue({}), cc.CONTINUATION_RESULT_AGREE);
  assert.equal(released, 1, 'old API starts releasing before returning synchronously');
  release.resolve(true);
  api = 18;
  release = deferred();
  const failed = ability.onContinue({});
  release.resolve(false);
  assert.equal(await failed, cc.CONTINUATION_RESULT_REJECT);
  release = deferred();
  const params = { version: 700 };
  let agreed = false;
  const handoff = ability.onContinue(params).then(code => { agreed = true; return code; });
  assert.equal(released, 3);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(agreed, false, 'API 18+ cannot send the Want before local release');
  release.resolve(true);
  assert.equal(await handoff, cc.CONTINUATION_RESULT_AGREE);
  assert.equal(params[cc.CONTINUATION_SOURCE_EXIT_KEY], true);
  assert.doesNotMatch(JSON.stringify(params), /glassEnabled/i, 'glass is local to each device');
  const payload = cc.parseContinuationWantParam(params).payload;
  assert.deepEqual(plain(payload), {
    version: 1, handoffId: payload.handoffId, timestamp: payload.timestamp, areaId: 'target',
    channelId: 'audio', channelName: '语音', textChannelId: '', inCall: true,
    muted: true, speakerMuted: true, sourceDeviceType: 'phone'
  });
  storage.clear();
  const want = { parameters: { ...params, deviceId: 'platform-only' } };
  ability.onCreate(want, { launchReason: 0 });
  assert.equal(coordinator.peekPendingContinuation(), undefined);
  ability.onCreate(want, reason);
  assert.deepEqual(plain(coordinator.peekPendingContinuation()), plain(payload));
  assert.equal(storage.get(cc.KEY_CONTINUATION_PENDING).includes('platform-only'), false);
  const stage = { on: nothing, off: nothing };
  let mounts = 0;
  ability.loadWindowContent = async () => { mounts++; };
  ability.onWindowStageCreate(stage);
  ability.onWindowStageRestore(stage);
  assert.equal(mounts, 1);
  assert.equal(coordinator.peekPendingContinuation().handoffId, payload.handoffId);

  const areas = deferred(), channels = deferred(), engine = deferred();
  const joins = [], notices = [], trace = [];
  const cred = { personUid: 'self' };
  const area = { areaId: 'target' };
  const channel = { channelId: 'audio', type: 'AUDIO' };
  const page = pageMethods(ts, 'pages/NativeVoice', [
    'applyLaunch', 'loadAreas', 'selectArea', 'pickDefaultChannel', 'selectChannel',
    'restoreFromContinuation', 'failContinuation', 'isInCall', 'isViewingActiveRoom',
    'showsMobileCallCapsule', 'showsMobileBottomBar', 'mobileDockVisible', 'mobileDockHeight'
  ], { BottomBarLayout: load('common/LayoutBreakpoints').BottomBarLayout,
    joinedArea: load('oopz/OopzDiscovery').joinedArea, CallState: callState, TAG: '', ...logger });
  Object.assign(page, {
    activePage: true, signedIn: true, state: callState.IDLE, continuation: coordinator, navigationRevision: 0,
    areaRead: 0, selectedAreaId: '', selectedChannelId: '',
    store: {
      session: { getCred: () => cred, areasMentionUnread: async () => new Map() },
      selfProfile: {}, isLoggingOut: () => false, channelsByArea: new Map(),
      loadAreas: async () => { await areas.promise; return [{ areaId: 'default' }, area]; },
      loadChannels: async (id) => {
        trace.push('loading:' + id);
        await channels.promise;
        const result = [{ type: 'VOICE', channelId: 'default' }, channel];
        page.store.channelsByArea.set(id, result);
        return result;
      },
      loadAreaPresence: async () => {}
    },
    rememberChannelPosition: nothing, restoreChannelPosition: nothing, refreshAdminPermission: nothing,
    closeChatAction: nothing, setAreaAdminOpen: nothing, syncViewModels: nothing,
    setMobilePane: (pane) => { page.navigationRevision++; trace.push(pane + ':' + page.selectedChannelId); },
    voice: {
      isTransitioning: () => false,
      readyForContinuation: async () => { await engine.promise; return true; },
      join: async (...args) => { joins.push(args); }
    },
    autoPickAndJoin: () => assert.fail('must not race normal auto-join'),
    showChatError: (message) => notices.push(message),
    handleContinuation: (data) => { page.work = page.restoreFromContinuation(data); }
  });
  storage.set('oopzAccountUid', 'self');
  const launch = page.applyLaunch();
  assert.deepEqual(trace, []);
  areas.resolve();
  await launch;
  assert.deepEqual(trace, ['loading:target']);
  ability.onNewWant(want, reason);
  assert.equal(coordinator.peekPendingContinuation().handoffId, payload.handoffId);
  channels.resolve();
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(trace, ['loading:target', 'room:audio']);
  assert.equal(joins.length, 0);
  assert.ok(coordinator.peekPendingContinuation());
  const oldHandler = page.handleContinuation;
  ability.onWindowStageRestore({ on: nothing, off: nothing });
  assert.equal(mounts, 2);
  engine.resolve();
  await page.work;
  assert.equal(joins.length, 0, 'detached window may not consume or join');
  page.handleContinuation = (data) => { page.work = page.restoreFromContinuation(data); };
  coordinator.setRestoreHandler(page.handleContinuation);
  coordinator.removeRestoreHandler(oldHandler);
  await page.work;
  assert.deepEqual(plain(joins), [[area, channel, plain(payload)]]);
  assert.equal(coordinator.peekPendingContinuation(), undefined);
  const warm = (extra) => ability.onNewWant({ parameters: {
    [cc.CONTINUATION_WANT_KEY]: JSON.stringify({ ...payload, ...extra })
  } }, reason);
  warm({ handoffId: 'warm' });
  await page.work;
  warm({ handoffId: 'warm' });
  assert.equal(joins.length, 2);
  Object.assign(page, { state: callState.CONNECTED, callAreaId: area.areaId, callChannelId: channel.channelId,
    muted: false, speakerMuted: false, mobilePane: 'room', selectedChannelObj: channel, isPc: false,
    safeArea: { keyboard: { bottom: 0 }, contentBottom: 24 } });
  assert.equal(page.mobileDockVisible('room'), true, 'a resumed audio room keeps its navigation');
  assert.equal(page.mobileDockHeight('room'), 80, 'resumed audio members clear one capsule');
  assert.equal(page.showsMobileCallCapsule('room'), false, 'no return shortcut inside the active room');
  assert.equal(page.showsMobileCallCapsule('account'), true, 'the account header returns to the resumed call');
  page.safeArea.keyboard.bottom = 300;
  assert.equal(page.mobileDockVisible('discover'), false, 'keyboard hides the dock during discovery');
  assert.equal(page.mobileDockHeight('discover'), 0, 'no stale overlay space while searching');
  assert.equal(page.showsMobileCallCapsule('discover'), true, 'the call remains reachable from the header');
  page.safeArea.keyboard.bottom = 0;
  assert.equal(page.mobileDockVisible('account'), true);
  assert.equal(page.mobileDockHeight('account'), 80, 'the header returns to the call without a second mini bar');
  const account = pageMethods(ts, 'pages/Account', ['dockHeight'],
    { BottomBarLayout: load('common/LayoutBreakpoints').BottomBarLayout });
  Object.assign(account, { inCall: true, safeArea: page.safeArea });
  assert.equal(account.dockHeight(), 128, 'standalone account reserves the mini bar and gap once');
  page.safeArea.keyboard.bottom = 300;
  assert.equal(account.dockHeight(), 0);
  page.safeArea.keyboard.bottom = 0;
  account.inCall = false;
  assert.equal(account.dockHeight(), 80);
  const changes = [];
  Object.assign(page.voice, {
    toggleMicrophone: () => changes.push('mic'),
    toggleSpeaker: () => changes.push('playbackMute'),
    refreshRoute: () => changes.push('localOutput')
  });
  warm({ handoffId: 'same-rtc' });
  await page.work;
  assert.deepEqual(changes, ['mic', 'playbackMute', 'localOutput'], 'restore mute, re-read local route without switching');
  assert.equal(joins.length, 2);
  page.state = callState.IDLE;
  warm({ handoffId: 'missing', channelId: 'unknown' });
  await page.work;
  assert.equal(notices.length, 1);
  warm({ handoffId: 'navigated' });
  page.navigationRevision++;
  await page.work;
  assert.equal(notices.length, 2);
  page.voice.readyForContinuation = async () => false;
  warm({ handoffId: 'unavailable' });
  await page.work;
  assert.match(notices.at(-1), /语音引擎/);
  warm({ handoffId: 'invalid', deviceId: 'forbidden' });
  assert.equal(coordinator.peekPendingContinuation(), undefined);
  assert.equal(joins.length, 2);
}

async function testVoiceAudioPrefs() {
  const { load } = runtime({
    '@kit.AbilityKit': {},
    '@kit.ArkData': { preferences: {} }
  });
  const mod = load('voice/VoiceAudioPrefs');
  const storage = new mod.MemoryAudioPrefsStorage();
  const prefs = new mod.VoiceAudioPrefs(storage);

  const initial = await prefs.load();
  assert.equal(initial.pttEnabled, false);
  assert.equal(initial.pttKey, 'Space');
  assert.equal(initial.pttMobileHoldMode, false);
  assert.equal(initial.ansEnabled, true);
  assert.equal(initial.ansLevel, 'medium');
  assert.equal(initial.aecEnabled, true);
  assert.equal(initial.agcEnabled, true);

  const saved = await prefs.save({
    pttEnabled: true,
    pttKey: 'bad key!!',
    pttMobileHoldMode: true,
    ansEnabled: true,
    ansLevel: 'high',
    aecEnabled: true,
    aecLevel: 'off',
    agcEnabled: false,
    agcLevel: 'low'
  });
  assert.equal(saved.pttEnabled, true);
  assert.equal(saved.pttKey, 'Space', '非法 PTT 按键应回退默认值');
  assert.equal(saved.pttMobileHoldMode, true);
  assert.equal(saved.ansLevel, 'high');
  assert.equal(saved.aecEnabled, false, 'level 为 off 时应自动关闭开关');
  assert.equal(saved.agcEnabled, false);

  const reloaded = new mod.VoiceAudioPrefs(storage);
  const loaded = await reloaded.load();
  assert.deepEqual(plain(loaded), plain(saved));

  // Unverified private Agora setParameters keys are not emitted by default.
  const rtcParams = reloaded.getRtcParams();
  assert.equal(rtcParams.ansMode, 3);
  assert.equal(rtcParams.aecMode, 0);
  assert.equal(rtcParams.agcMode, 0);
  assert.deepEqual(plain(rtcParams.sdkParameters), []);
  assert.equal(rtcParams.sdkParametersVerified, false);

  // Stale load() finishing after a newer save() must NOT overwrite the newer save().
  const gate = deferred();
  const slowStorage = {
    getBoolean: async (_key, fallback) => { await gate.promise; return fallback; },
    getString: async (_key, fallback) => fallback,
    putBoolean: async () => {},
    putString: async () => {},
    flush: async () => {}
  };
  const racePrefs = new mod.VoiceAudioPrefs(slowStorage);
  const loadPromise = racePrefs.load();
  const savePromise = racePrefs.save({ ...saved, pttEnabled: true, pttKey: 'KeyV' });
  gate.resolve();
  const [afterLoad, afterSave] = await Promise.all([loadPromise, savePromise]);
  assert.equal(afterLoad.pttEnabled, true);
  assert.equal(afterLoad.pttKey, 'KeyV');
  assert.equal(afterSave.pttKey, 'KeyV');
  assert.equal(racePrefs.snapshot().pttKey, 'KeyV');
}

function fakeWindow(rect, failures = {}) {
  const calls = [];
  return {
    calls,
    setWindowLimits: async (limits) => {
      calls.push(['limits', limits]);
      if (failures.limits) throw new Error('limits failed');
    },
    resize: async (width, height) => {
      calls.push(['resize', width, height]);
      if (failures.resize) throw new Error('resize failed');
    },
    moveWindowTo: async (x, y) => {
      calls.push(['move', x, y]);
      if (failures.move) throw new Error('move failed');
    },
    getWindowProperties: () => ({ windowRect: rect })
  };
}

async function testWindowPrefs() {
  const loadPrefs = (deviceType = '2in1') => runtime({
    '@kit.AbilityKit': {},
    '@kit.ArkData': { preferences: {} },
    '@kit.ArkUI': {},
    '@kit.BasicServicesKit': { deviceInfo: { deviceType } },
    '@kit.PerformanceAnalysisKit': logger
  }).load('desktop/WindowPrefs');
  const mod = loadPrefs();
  const screen = mod.createDesktopWindowLimits(1920, 1080, 1);
  assert.equal(mod.vpToPx(720, 1.9), 1368);
  assert.equal(mod.vpToPx(520, 1.9), 988);
  assert.deepEqual(plain(screen), {
    minWidthPx: 720,
    minHeightPx: 520,
    maxWidthPx: 3840,
    maxHeightPx: 2160,
    screenWidthPx: 1920,
    screenHeightPx: 1080
  });

  // Secondary monitor negative coordinates are preserved when within bounds.
  const negMonitor = mod.clampWindowBounds({ width: 1280, height: 800, x: -500, y: -300 }, screen);
  assert.deepEqual(plain(negMonitor), { width: 1280, height: 800, x: -500, y: -300 });
  const multiScreen = mod.createDesktopWindowLimits(1920, 1080, 1, -1920, 0);
  const negExplicit = mod.clampWindowBounds({ width: 1280, height: 800, x: -1600, y: 100 }, multiScreen);
  assert.deepEqual(plain(negExplicit), { width: 1280, height: 800, x: -1600, y: 100 });

  // Extreme negative/positive coordinates are still clamped to prevent lost windows.
  const clampedExtreme = mod.clampWindowBounds({ width: -100, height: 100, x: -99999, y: -99999 }, screen);
  assert.deepEqual(plain(clampedExtreme), { width: 720, height: 520, x: -1920, y: -1080 });

  const clampedHuge = mod.clampWindowBounds({ width: 9999, height: 9999, x: 9999, y: 9999 }, screen);
  assert.deepEqual(plain(clampedHuge), { width: 1920, height: 1080, x: 0, y: 0 });

  const clampedOffscreen = mod.clampWindowBounds({ width: 1200, height: 700, x: 1800, y: 1000 }, screen);
  assert.deepEqual(plain(clampedOffscreen), { width: 1200, height: 700, x: 720, y: 380 });

  // Invalid limits (NaN / min > max) are sanitized cleanly.
  const badLimits = mod.clampWindowBounds(
    { width: 900, height: 600, x: 10, y: 20 },
    {
      minWidthPx: 1000, maxWidthPx: 400, minHeightPx: Number.NaN, maxHeightPx: 500,
      screenWidthPx: Number.NaN, screenHeightPx: -1
    }
  );
  assert.equal(badLimits.width, 1000);
  assert.equal(badLimits.height, 520);

  const clampedNaN = mod.clampWindowBounds(
    { width: Number.NaN, height: Number.POSITIVE_INFINITY, x: Number.NaN, y: -1 }, screen);
  assert.deepEqual(plain(clampedNaN), { width: 720, height: 520, x: 0, y: -1 });

  // High-DPI displays convert VP minimums to px and clamp against screen pixels.
  const highDpi = mod.createDesktopWindowLimits(3120, 2080, 1.9);
  assert.equal(highDpi.minWidthPx, 1368);
  assert.equal(highDpi.minHeightPx, 988);
  const hdClamped = mod.clampWindowBounds({ width: 1280, height: 800, x: 9999, y: -1 }, highDpi);
  assert.deepEqual(plain(hdClamped), { width: 1368, height: 988, x: 1752, y: -1 });
  const hdHuge = mod.clampWindowBounds({ width: 9999, height: 9999, x: -9999, y: 9999 }, highDpi);
  assert.deepEqual(plain(hdHuge), { width: 3120, height: 2080, x: -3120, y: 0 });

  // No saved record: enforce limits only, never force resize or move.
  const emptyStorage = new mod.MemoryWindowPrefsStorage();
  const emptyMgr = new mod.WindowPrefsManager(emptyStorage);
  assert.equal(await emptyMgr.load(highDpi), undefined);
  const freshWin = fakeWindow({ left: 626, top: 392, width: 1894, height: 1300 });
  assert.equal(await emptyMgr.applyToWindow(freshWin, highDpi), undefined);
  assert.deepEqual(plain(freshWin.calls.map((call) => call[0])), ['limits']);
  assert.deepEqual(plain(freshWin.calls[0][1]), { minWidth: 1368, minHeight: 988, maxWidth: 3120, maxHeight: 2080 });
  assert.equal(await emptyStorage.getNumber('win_schema_version', -1), -1);

  // Legacy schema-less files (including 1894x1300 / 1280x800 dirty bounds) are ignored and cleared.
  for (const legacy of [
    { width: 1894, height: 1300, x: 626, y: 392 },
    { width: 1280, height: 800, x: 80, y: 60 }
  ]) {
    const legacyStorage = new mod.MemoryWindowPrefsStorage();
    await legacyStorage.putNumber('win_width', legacy.width);
    await legacyStorage.putNumber('win_height', legacy.height);
    await legacyStorage.putNumber('win_x', legacy.x);
    await legacyStorage.putNumber('win_y', legacy.y);
    const legacyMgr = new mod.WindowPrefsManager(legacyStorage);
    const legacyWin = fakeWindow({ left: legacy.x, top: legacy.y, width: legacy.width, height: legacy.height });
    assert.equal(await legacyMgr.applyToWindow(legacyWin, highDpi), undefined);
    assert.equal(legacyWin.calls.some((call) => call[0] === 'resize' || call[0] === 'move'), false);
    for (const key of ['win_schema_version', 'win_width', 'win_height', 'win_x', 'win_y']) {
      assert.equal(await legacyStorage.getNumber(key, -999), -999, `${key} should be cleared`);
    }
  }

  // Current schema but abnormally small px bounds are also ignored and cleaned once.
  const smallStorage = new mod.MemoryWindowPrefsStorage();
  await smallStorage.putNumber('win_schema_version', mod.WINDOW_PREFS_SCHEMA_VERSION);
  await smallStorage.putNumber('win_width', 1280);
  await smallStorage.putNumber('win_height', 800);
  await smallStorage.putNumber('win_x', 80);
  await smallStorage.putNumber('win_y', 60);
  const smallMgr = new mod.WindowPrefsManager(smallStorage);
  const smallWin = fakeWindow({ left: 80, top: 60, width: 1280, height: 800 });
  assert.equal(await smallMgr.applyToWindow(smallWin, highDpi), undefined);
  assert.equal(smallWin.calls.some((call) => call[0] === 'resize' || call[0] === 'move'), false);
  assert.equal(await smallStorage.getNumber('win_width', -999), -999);

  // A valid user-saved px record (with schema) is restored with resize then move.
  const storage = new mod.MemoryWindowPrefsStorage();
  const mgr = new mod.WindowPrefsManager(storage);
  const saved = await mgr.save({ width: 1400, height: 860, x: -1200, y: 120 }, screen);
  assert.deepEqual(plain(saved), { width: 1400, height: 860, x: -1200, y: 120 });
  assert.equal(await storage.getNumber('win_schema_version', -1), mod.WINDOW_PREFS_SCHEMA_VERSION);
  const reloaded = new mod.WindowPrefsManager(storage);
  assert.deepEqual(plain(await reloaded.load(screen)), { width: 1400, height: 860, x: -1200, y: 120 });
  const restoreWin = fakeWindow({ left: -1200, top: 120, width: 1400, height: 860 });
  assert.deepEqual(plain(await reloaded.applyToWindow(restoreWin, screen)), { width: 1400, height: 860, x: -1200, y: 120 });
  assert.deepEqual(plain(restoreWin.calls.map((call) => call[0])), ['limits', 'resize', 'move']);
  assert.deepEqual(plain(restoreWin.calls[1]), ['resize', 1400, 860]);
  assert.deepEqual(plain(restoreWin.calls[2]), ['move', -1200, 120]);

  // Saving from the live px windowRect persists the schema and clamps against high-DPI screen bounds.
  const savedFrom = await reloaded.saveFromWindow(
    fakeWindow({ left: 626, top: 392, width: 1894, height: 1300 }), highDpi);
  assert.deepEqual(plain(savedFrom), { width: 1894, height: 1300, x: 626, y: 392 });

  // Window API failures are swallowed without breaking the app.
  const failureStorage = new mod.MemoryWindowPrefsStorage();
  const failureMgr = new mod.WindowPrefsManager(failureStorage);
  await failureMgr.save({ width: 1400, height: 860, x: -1200, y: 120 }, screen);
  const failingWin = fakeWindow({ left: 0, top: 0, width: 1400, height: 860 }, { limits: true, resize: true, move: true });
  assert.deepEqual(plain(await failureMgr.applyToWindow(failingWin, screen)), { width: 1400, height: 860, x: -1200, y: 120 });

  // 2in1-only guard: phone devices never read/apply/save desktop bounds.
  const phoneMod = loadPrefs('phone');
  const phoneStorage = new phoneMod.MemoryWindowPrefsStorage();
  const phoneMgr = new phoneMod.WindowPrefsManager(phoneStorage);
  const phoneWin = fakeWindow({ left: 10, top: 20, width: 1280, height: 800 });
  assert.equal(await phoneMgr.applyToWindow(phoneWin, phoneMod.createDesktopWindowLimits(1920, 1080, 1)), undefined);
  assert.equal(await phoneMgr.saveFromWindow(phoneWin, phoneMod.createDesktopWindowLimits(1920, 1080, 1)), undefined);
  assert.deepEqual(plain(phoneWin.calls), []);
  assert.equal(await phoneStorage.getNumber('win_width', -999), -999);
}

function testDropImageHelper() {
  const utdHierarchy = {
    'general.png': ['general.image', 'general.file'],
    'general.file-uri': ['general.file-uri']
  };
  const { load } = runtime({
    '@kit.ArkData': {
      unifiedDataChannel: {},
      uniformTypeDescriptor: {
        UniformDataType: { IMAGE: 'general.image', FILE: 'general.file', FILE_URI: 'general.file-uri' },
        getTypeDescriptor: (typeId) => ({
          belongsTo: (base) => (utdHierarchy[typeId] ?? []).includes(base)
        })
      }
    }
  });
  const mod = load('common/DropImageHelper');

  const result = mod.filterDroppedImages([
    { uri: 'file:///tmp/photo.png', name: 'photo.png', mimeType: 'image/png', sizeBytes: 1024 },
    { uri: 'datashare://media/image/12', name: 'pic.JPG', mimeType: 'image/jpeg', sizeBytes: 2048 },
    { uri: 'file:///tmp/photo.png', name: 'photo.png', mimeType: 'image/png', sizeBytes: 1024 }, // duplicate
    { uri: 'file:///tmp/xss.svg', name: 'xss.svg', mimeType: 'image/svg+xml', sizeBytes: 128 },
    { uri: 'file:///tmp/app.exe', name: 'app.exe', mimeType: 'application/octet-stream', sizeBytes: 512 },
    { uri: 'file:///tmp/spoof.png', name: 'spoof.png', mimeType: 'image/jpeg', sizeBytes: 512 },
    { uri: 'file:///tmp/evil.exe', name: 'a.png', mimeType: 'image/png', sizeBytes: 512 }, // URI extension bypass
    { uri: 'file:///tmp/real.jpg', name: 'a.png', mimeType: 'image/png', sizeBytes: 512 }, // name vs URI mismatch
    { uri: 'file:///tmp/big.webp', name: 'big.webp', mimeType: 'image/webp', sizeBytes: mod.MAX_DROP_IMAGE_BYTES + 1 },
    { uri: 'file:///tmp/empty.png', name: 'empty.png', mimeType: 'image/png', sizeBytes: 0 },
    { uri: 'https://evil.example/a.png', name: 'a.png', mimeType: 'image/png', sizeBytes: 512 },
    { uri: 'file:///tmp/../../etc/passwd.png', name: 'passwd.png', mimeType: 'image/png', sizeBytes: 512 },
    { uri: 'file:///tmp/ok3.webp', name: 'ok3.webp', mimeType: 'image/webp', sizeBytes: 500 },
    { uri: 'file:///tmp/ok4.heic', name: 'ok4.heic', mimeType: 'image/heic', sizeBytes: 500 },
    { uri: 'file:///tmp/ok5.gif', name: 'ok5.gif', mimeType: 'image/gif', sizeBytes: 500 } // over maxCount=4
  ]);

  assert.equal(result.accepted.length, 4);
  assert.deepEqual(
    plain(result.accepted.map((item) => item.name)),
    ['photo.png', 'pic.JPG', 'ok3.webp', 'ok4.heic']
  );
  assert.deepEqual(
    plain(result.rejected.map((item) => item.reason)),
    [
      'duplicate',
      'unsupported_mime',
      'unsupported_mime',
      'mime_extension_mismatch',
      'unsupported_extension',
      'mime_extension_mismatch',
      'file_too_large',
      'invalid_size',
      'unsupported_scheme',
      'path_traversal',
      'too_many_files'
    ]
  );

  // UTD subtype recognition + imageUri fallback to uri.
  const extracted = mod.extractDroppedImageCandidates({
    getData: () => ({
      getRecords: () => [
        { getType: () => 'general.png', imageUri: '', uri: 'file:///tmp/sub.png', details: { name: 'sub.png' } },
        { getType: () => 'general.file-uri', uri: 'file:///tmp/pic.webp', details: { name: 'pic.webp' } }
      ]
    })
  });
  assert.deepEqual(
    plain(extracted.map((item) => item.uri)),
    ['file:///tmp/sub.png', 'file:///tmp/pic.webp']
  );
}

async function testCallLiveViewCompilesDegradesAndRaces() {
  let now = 1000;
  let enabled = false;
  let enabledCalls = 0;
  let stopCalls = 0;
  const startGate = deferred();
  const startEntered = deferred();
  let delayStart = false;

  const { load } = runtime({
    '@kit.BasicServicesKit': {},
    '@kit.LiveViewKit': {
      liveViewManager: {
        LayoutType: { LAYOUT_TYPE_DEFAULT: -1 },
        CapsuleType: { CAPSULE_TYPE_TIMER: 2 },
        isLiveViewEnabled: async () => { enabledCalls++; return enabled; },
        startLiveView: async () => {
          if (delayStart) {
            startEntered.resolve();
            await startGate.promise;
          }
          return { code: 0 };
        },
        updateLiveView: async () => ({ code: 0 }),
        stopLiveView: async () => { stopCalls++; return { code: 0 }; }
      }
    },
    '@kit.PerformanceAnalysisKit': logger,
    'common/PlatformCompat': { hasSystemCapability: () => true }
  }, {
    Date: class extends Date { static now() { return now; } }
  });

  const mod = load('voice/CallLiveView');
  const liveView = mod.CallLiveView.get();

  // Disabled switch backs off temporarily instead of permanently locking out LiveView.
  assert.equal(await liveView.start('开黑房', false), false);
  assert.equal(enabledCalls, 1);
  assert.equal(await liveView.start('开黑房', false), false);
  assert.equal(enabledCalls, 1);

  // After cooldown, user turning the switch on allows LiveView to start.
  now += 31_000;
  enabled = true;
  delayStart = true;
  const startPromise = liveView.start('开黑房', false);
  await startEntered.promise;
  // Concurrent stop() while startLiveView() is in flight must clean up the started LiveView.
  await liveView.stop();
  startGate.resolve();
  assert.equal(await startPromise, false);
  assert.equal(liveView.isActive(), false);
  assert.equal(stopCalls, 1);
}

await testContinuationSecurityAndParsing();
testContinuationCoordinatorLifecycle();
await testFirstPaintPreferences();
await testDesktopWindowTheme();
await testContinuationLaunch();
await testVoiceAudioPrefs();
await testWindowPrefs();
testDropImageHelper();
await testCallLiveViewCompilesDegradesAndRaces();
console.log('hm-continuation-self-test: ALL PASSED');
