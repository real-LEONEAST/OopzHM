import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createContext, Script } from 'node:vm';

const sdk = process.env.DEVECO_SDK_HOME;
assert.ok(sdk, '请将 DEVECO_SDK_HOME 指向 DevEco Studio 的 sdk 目录');
const ts = createRequire(import.meta.url)(join(
  sdk, 'default', 'openharmony', 'ets', 'build-tools', 'ets-loader',
  'node_modules', 'typescript', 'lib', 'typescript.js'
));
const sources = fileURLToPath(new URL('../entry/src/main/ets/', import.meta.url));
const nothing = () => {};
const logger = { hilog: { debug: nothing, info: nothing, warn: nothing, error: nothing } };

const plain = (value) => JSON.parse(JSON.stringify(value));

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
    assert.equal(compiled.diagnostics.length, 0, `TypeScript diagnostics for ${name}: ${JSON.stringify(compiled.diagnostics)}`);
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
    jwtToken: 'secret-jwt',
    privateKey: '-----BEGIN PRIVATE KEY-----',
    deviceId: 'dev-123',
    phone: '13800138000',
    password: 'pw'
  };
  const wantParam = cc.buildContinuationWantParam(sample, dirtyTarget, { nowMs: now });
  assert.equal(Object.hasOwn(wantParam, 'jwtToken'), false);
  assert.equal(Object.hasOwn(wantParam, 'privateKey'), false);
  assert.equal(Object.hasOwn(wantParam, 'deviceId'), false);
  assert.equal(Object.hasOwn(wantParam, 'phone'), false);
  assert.equal(Object.hasOwn(wantParam, 'password'), false);
  assert.equal(wantParam[cc.CONTINUATION_PAGE_STACK_KEY], false);
  assert.equal(wantParam[cc.CONTINUATION_SOURCE_EXIT_KEY], true);

  const parsed = cc.parseContinuationWantParam(wantParam, now + 5_000);
  assert.equal(parsed.ok, true);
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
  const emptyCtx = { ...sample, channelName: '开黑语音房', areaId: '', channelId: '', textChannelId: '' };
  assert.deepEqual(
    plain(cc.parseContinuationWantParam({ [cc.CONTINUATION_WANT_KEY]: JSON.stringify(emptyCtx) }, now)),
    { ok: false, reason: 'empty_context' }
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
  let now = 1_700_000_000_000;
  let sourceLeaveCount = 0;

  // Source rejects when not logged in / no context.
  const source = new cc.CallContinuationCoordinator({
    now: () => now,
    deviceType: '2in1',
    onSourceLeave: () => { sourceLeaveCount++; }
  });
  const emptyWant = {};
  assert.equal(source.handleSourceContinue(emptyWant), cc.CONTINUATION_RESULT_REJECT);
  assert.equal(sourceLeaveCount, 0);

  // Logged in with active call context -> AGREE, but DO NOT leave source call on onContinue!
  storage.set('oopzAccountUid', 'user_1');
  cc.syncActiveContinuationContext('a1', 'c1', '大厅语音', 't1', true, true, false);
  const want = {};
  assert.equal(source.handleSourceContinue(want), cc.CONTINUATION_RESULT_AGREE);
  assert.equal(source.getHandoffState(), 'pending');
  assert.equal(sourceLeaveCount, 0, '交接未确认前绝不能误断源端通话');

  // Cancelled handoff keeps source call alive.
  source.cancelSourceHandoff();
  assert.equal(source.getHandoffState(), 'cancelled');
  assert.equal(source.confirmSourceHandoff(), false);
  assert.equal(sourceLeaveCount, 0);

  // Version mismatch returns MISMATCH without leaving source.
  const mismatchWant = { version: 2 };
  assert.equal(source.handleSourceContinue(mismatchWant), cc.CONTINUATION_RESULT_MISMATCH);
  assert.equal(sourceLeaveCount, 0);

  // Retry and explicitly confirm handoff -> leaves source exactly once.
  const retryWant = {};
  assert.equal(source.handleSourceContinue(retryWant), cc.CONTINUATION_RESULT_AGREE);
  assert.equal(source.confirmSourceHandoff(), true);
  assert.equal(sourceLeaveCount, 1);
  assert.equal(source.confirmSourceHandoff(), false);
  assert.equal(sourceLeaveCount, 1);

  // Target side: store pending while logged out -> retained until login completes.
  const targetEnv = runtime();
  const tcc = targetEnv.load('common/CallContinuation');
  let tNow = now;
  const restored = [];
  const target = new tcc.CallContinuationCoordinator({ now: () => tNow, deviceType: 'phone' });
  target.setRestoreHandler((payload) => restored.push(payload));

  const incoming = tcc.parseContinuationWantParam(retryWant, tNow);
  assert.equal(incoming.ok, true);
  assert.equal(target.storePendingContinuation(incoming.payload), true);
  assert.equal(restored.length, 0);
  assert.equal(target.peekPendingContinuation().channelId, 'c1');

  target.setLoggedIn(true);
  assert.equal(restored.length, 1);
  assert.equal(restored[0].areaId, 'a1');
  assert.equal(restored[0].channelId, 'c1');
  assert.equal(restored[0].muted, true);
  assert.equal(target.peekPendingContinuation(), undefined);

  // Expired pending payload is discarded automatically on read/login.
  const expTarget = new tcc.CallContinuationCoordinator({ now: () => tNow, deviceType: 'phone' });
  const expRestored = [];
  expTarget.setRestoreHandler((payload) => expRestored.push(payload));
  assert.equal(expTarget.storePendingContinuation(incoming.payload), true);
  tNow += tcc.CONTINUATION_TTL_MS + 1000;
  expTarget.setLoggedIn(true);
  assert.equal(expRestored.length, 0);
  assert.equal(expTarget.peekPendingContinuation(), undefined);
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

  const rtcParams = reloaded.getRtcParams();
  assert.equal(rtcParams.ansMode, 3);
  assert.equal(rtcParams.aecMode, 0);
  assert.equal(rtcParams.agcMode, 0);
  assert.ok(rtcParams.sdkParameters.includes('{"che.audio.ns.mode":3}'));
  assert.ok(rtcParams.sdkParameters.includes('{"che.audio.enable.aec":false}'));
  assert.ok(rtcParams.sdkParameters.includes('{"che.audio.enable.agc":false}'));
}

async function testWindowPrefs() {
  const { load } = runtime({
    '@kit.AbilityKit': {},
    '@kit.ArkData': { preferences: {} },
    '@kit.ArkUI': {},
    '@kit.BasicServicesKit': { deviceInfo: { deviceType: '2in1' } },
    '@kit.PerformanceAnalysisKit': logger
  });
  const mod = load('desktop/WindowPrefs');
  const screen = { screenWidth: 1920, screenHeight: 1080 };

  const clampedNeg = mod.clampWindowBounds({ width: -100, height: 100, x: -500, y: -300 }, screen);
  assert.deepEqual(plain(clampedNeg), { width: 720, height: 520, x: 0, y: 0 });

  const clampedHuge = mod.clampWindowBounds({ width: 9999, height: 9999, x: 9999, y: 9999 }, screen);
  assert.deepEqual(plain(clampedHuge), { width: 1920, height: 1080, x: 0, y: 0 });

  const clampedOffscreen = mod.clampWindowBounds({ width: 1200, height: 700, x: 1800, y: 1000 }, screen);
  assert.deepEqual(plain(clampedOffscreen), { width: 1200, height: 700, x: 720, y: 380 });

  const clampedNaN = mod.clampWindowBounds({ width: Number.NaN, height: Number.POSITIVE_INFINITY, x: Number.NaN, y: -1 }, screen);
  assert.deepEqual(plain(clampedNaN), { width: 1280, height: 800, x: 80, y: 0 });

  const storage = new mod.MemoryWindowPrefsStorage();
  const mgr = new mod.WindowPrefsManager(storage);
  await mgr.save({ width: 1400, height: 860, x: 200, y: 120 }, screen);
  assert.deepEqual(plain(await mgr.load(screen)), { width: 1400, height: 860, x: 200, y: 120 });
}

function testDropImageHelper() {
  const { load } = runtime({
    '@kit.ArkData': {
      unifiedDataChannel: {},
      uniformTypeDescriptor: { UniformDataType: { IMAGE: 'image', FILE: 'file' } }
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
      'file_too_large',
      'invalid_size',
      'unsupported_scheme',
      'path_traversal',
      'too_many_files'
    ]
  );
}

async function testCallLiveViewCompilesAndDegrades() {
  let enabledCalls = 0;
  const { load } = runtime({
    '@kit.BasicServicesKit': {},
    '@kit.LiveViewKit': {
      liveViewManager: {
        LayoutType: { LAYOUT_TYPE_DEFAULT: -1 },
        CapsuleType: { CAPSULE_TYPE_TIMER: 2 },
        isLiveViewEnabled: async () => { enabledCalls++; return false; },
        startLiveView: async () => ({ code: 0 }),
        updateLiveView: async () => ({ code: 0 }),
        stopLiveView: async () => ({ code: 0 })
      }
    },
    '@kit.PerformanceAnalysisKit': logger,
    'common/PlatformCompat': { hasSystemCapability: () => true }
  });
  const mod = load('voice/CallLiveView');
  const liveView = mod.CallLiveView.get();
  assert.equal(await liveView.start('开黑房', false), false);
  assert.equal(enabledCalls, 1);
  // Once disabled, subsequent calls degrade silently without re-querying IPC.
  assert.equal(await liveView.update('开黑房', true, '张三'), false);
  assert.equal(await liveView.stop(), false);
  assert.equal(enabledCalls, 1);
}

await testContinuationSecurityAndParsing();
testContinuationCoordinatorLifecycle();
await testVoiceAudioPrefs();
await testWindowPrefs();
testDropImageHelper();
await testCallLiveViewCompilesAndDegrades();
console.log('hm-continuation-self-test: ALL PASSED');
