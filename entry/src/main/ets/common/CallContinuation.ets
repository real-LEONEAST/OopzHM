// Cross-device call continuation payload, validation, and handoff coordinator.
// Strictly excludes credentials (JWT, privateKey, deviceId, phone, password, etc.) from wantParam.

export const CONTINUATION_SCHEMA_VERSION = 1;
export const CONTINUATION_TTL_MS = 60 * 1000;
export const CONTINUATION_MAX_CLOCK_SKEW_MS = 5 * 1000;
export const CONTINUATION_MAX_PAYLOAD_BYTES = 4096;
export const CONTINUATION_MAX_ID_LENGTH = 128;
export const CONTINUATION_MAX_NAME_LENGTH = 128;

export const CONTINUATION_WANT_KEY = 'oopzContinuationPayload';
export const CONTINUATION_PAGE_STACK_KEY = 'ohos.extra.param.key.supportContinuePageStack';
export const CONTINUATION_SOURCE_EXIT_KEY = 'ohos.extra.param.key.supportContinueSourceExit';

// Mirrors AbilityConstant.OnContinueResult values verified in SDK @ohos.app.ability.AbilityConstant.d.ts.
export const CONTINUATION_RESULT_AGREE = 0;
export const CONTINUATION_RESULT_REJECT = 1;
export const CONTINUATION_RESULT_MISMATCH = 2;

// Minimal AppStorage keys shared between EntryAbility and NativeVoice.
export const KEY_ACTIVE_AREA_ID = 'oopzActiveAreaId';
export const KEY_ACTIVE_CHANNEL_ID = 'oopzActiveChannelId';
export const KEY_ACTIVE_CHANNEL_NAME = 'oopzActiveChannelName';
export const KEY_ACTIVE_TEXT_CHANNEL_ID = 'oopzActiveTextChannelId';
export const KEY_CALL_ACTIVE = 'oopzCallActive';
export const KEY_CALL_MUTED = 'oopzCallMuted';
export const KEY_CALL_SPEAKER_MUTED = 'oopzCallSpeakerMuted';
export const KEY_CONTINUATION_PENDING = 'oopzPendingContinuation';
export const KEY_CONTINUATION_HANDOFF_STATE = 'oopzContinuationHandoffState';

export type ContinuationDeviceType = 'phone' | 'tablet' | '2in1' | 'wearable' | 'default' | 'unknown';
export type ContinuationHandoffState = 'idle' | 'pending' | 'confirmed' | 'cancelled';

export interface ContinuationPayload {
  version: number;
  timestamp: number;
  areaId: string;
  channelId: string;
  channelName: string;
  textChannelId: string;
  inCall: boolean;
  muted: boolean;
  speakerMuted: boolean;
  sourceDeviceType: ContinuationDeviceType;
}

export interface BuildWantParamOptions {
  sourceExit?: boolean;
  nowMs?: number;
}

export type ContinuationRejectReason =
  | 'missing_payload'
  | 'invalid_type'
  | 'payload_too_large'
  | 'invalid_json'
  | 'forbidden_field'
  | 'unexpected_field'
  | 'version_mismatch'
  | 'invalid_field'
  | 'expired'
  | 'future_timestamp'
  | 'empty_context';

export interface ContinuationParseResult {
  ok: boolean;
  payload?: ContinuationPayload;
  reason?: ContinuationRejectReason;
}

export type ContinuationRestoreHandler = (payload: ContinuationPayload) => void;
export type ContinuationSnapshotProvider = () => ContinuationPayload | undefined;
export type ContinuationSourceLeaveHandler = () => void;

export interface ContinuationCoordinatorOptions {
  now?: () => number;
  deviceType?: string;
  expectedVersion?: number;
  ttlMs?: number;
  snapshotProvider?: ContinuationSnapshotProvider;
  onSourceLeave?: ContinuationSourceLeaveHandler;
  sourceExitWhenInCall?: boolean;
}

const ALLOWED_PAYLOAD_KEYS: Set<string> = new Set<string>([
  'version',
  'timestamp',
  'areaId',
  'channelId',
  'channelName',
  'textChannelId',
  'inCall',
  'muted',
  'speakerMuted',
  'sourceDeviceType'
]);

const FORBIDDEN_SECRET_KEYS: Set<string> = new Set<string>([
  'jwt',
  'jwttoken',
  'token',
  'accesstoken',
  'refreshtoken',
  'privatekey',
  'privkey',
  'secret',
  'secretkey',
  'deviceid',
  'phone',
  'mobile',
  'password',
  'pass',
  'passwd',
  'credential',
  'cred',
  'cookie',
  'authorization',
  'auth',
  'smscode',
  'verifycode',
  'personuid',
  'oopzphone',
  'oopzpass',
  'oopzjwt',
  'oopzperson',
  'oopzdevice'
]);

const ALLOWED_DEVICE_TYPES: Set<string> = new Set<string>([
  'phone',
  'tablet',
  '2in1',
  'wearable',
  'default',
  'unknown'
]);

const SAFE_ID_PATTERN = /^[A-Za-z0-9._:-]*$/;

function hasControlChars(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return true;
  }
  return false;
}

function sanitizeChannelName(raw: string): string {
  let out = '';
  for (let i = 0; i < raw.length && out.length < CONTINUATION_MAX_NAME_LENGTH; i++) {
    const code = raw.charCodeAt(i);
    if (code >= 0x20 && code !== 0x7f) {
      out += raw[i];
    }
  }
  return out.trim();
}

export function normalizeDeviceType(deviceType?: string): ContinuationDeviceType {
  if (deviceType === undefined) return 'unknown';
  const normalized = deviceType.trim().toLowerCase();
  if (normalized === 'phone') return 'phone';
  if (normalized === 'tablet') return 'tablet';
  if (normalized === '2in1' || normalized === 'pc') return '2in1';
  if (normalized === 'wearable') return 'wearable';
  if (normalized === 'default') return 'default';
  return 'unknown';
}

export function isForbiddenContinuationKey(key: string): boolean {
  return FORBIDDEN_SECRET_KEYS.has(key.trim().toLowerCase());
}

function isPlainRecord(value: Object | null | undefined): boolean {
  return value !== null && value !== undefined && typeof value === 'object' && !Array.isArray(value);
}

function isSafeId(value: string): boolean {
  return value.length <= CONTINUATION_MAX_ID_LENGTH && SAFE_ID_PATTERN.test(value);
}

function hasUsableContext(payload: ContinuationPayload): boolean {
  return (payload.areaId.length > 0 && payload.channelId.length > 0) || payload.textChannelId.length > 0;
}

function utf8ByteLength(text: string): number {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code <= 0x7f) {
      bytes += 1;
    } else if (code <= 0x7ff) {
      bytes += 2;
    } else if (code >= 0xd800 && code <= 0xdbff) {
      bytes += 4;
      i++;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

function cloneSafePayload(input: ContinuationPayload, nowMs?: number): ContinuationPayload {
  const timestamp = nowMs !== undefined ? Math.floor(nowMs) : Math.floor(input.timestamp);
  return {
    version: CONTINUATION_SCHEMA_VERSION,
    timestamp: timestamp,
    areaId: input.areaId.trim(),
    channelId: input.channelId.trim(),
    channelName: sanitizeChannelName(input.channelName),
    textChannelId: input.textChannelId.trim(),
    inCall: input.inCall === true,
    muted: input.inCall === true ? input.muted === true : false,
    speakerMuted: input.inCall === true ? input.speakerMuted === true : false,
    sourceDeviceType: normalizeDeviceType(input.sourceDeviceType)
  };
}

function validatePayloadObject(obj: Record<string, Object>, nowMs: number, ttlMs: number): ContinuationParseResult {
  const keys = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    const key = keys[i];
    if (isForbiddenContinuationKey(key)) {
      return { ok: false, reason: 'forbidden_field' };
    }
    if (!ALLOWED_PAYLOAD_KEYS.has(key)) {
      return { ok: false, reason: 'unexpected_field' };
    }
  }

  const version = obj['version'];
  if (typeof version !== 'number' || !Number.isInteger(version)) {
    return { ok: false, reason: 'invalid_field' };
  }
  if (version !== CONTINUATION_SCHEMA_VERSION) {
    return { ok: false, reason: 'version_mismatch' };
  }

  const timestamp = obj['timestamp'];
  if (typeof timestamp !== 'number' || !Number.isFinite(timestamp) || timestamp <= 0) {
    return { ok: false, reason: 'invalid_field' };
  }
  if (timestamp - nowMs > CONTINUATION_MAX_CLOCK_SKEW_MS) {
    return { ok: false, reason: 'future_timestamp' };
  }
  if (nowMs - timestamp > ttlMs) {
    return { ok: false, reason: 'expired' };
  }

  const areaId = obj['areaId'];
  const channelId = obj['channelId'];
  const channelName = obj['channelName'];
  const textChannelId = obj['textChannelId'];
  const inCall = obj['inCall'];
  const muted = obj['muted'];
  const speakerMuted = obj['speakerMuted'];
  const sourceDeviceType = obj['sourceDeviceType'];

  if (typeof areaId !== 'string' || !isSafeId(areaId) ||
    typeof channelId !== 'string' || !isSafeId(channelId) ||
    typeof textChannelId !== 'string' || !isSafeId(textChannelId) ||
    typeof channelName !== 'string' || channelName.length > CONTINUATION_MAX_NAME_LENGTH ||
    hasControlChars(channelName) ||
    typeof inCall !== 'boolean' ||
    typeof muted !== 'boolean' ||
    typeof speakerMuted !== 'boolean' ||
    typeof sourceDeviceType !== 'string' || !ALLOWED_DEVICE_TYPES.has(sourceDeviceType)) {
    return { ok: false, reason: 'invalid_field' };
  }

  const payload: ContinuationPayload = {
    version: version,
    timestamp: Math.floor(timestamp),
    areaId: areaId,
    channelId: channelId,
    channelName: channelName,
    textChannelId: textChannelId,
    inCall: inCall,
    muted: muted,
    speakerMuted: speakerMuted,
    sourceDeviceType: sourceDeviceType as ContinuationDeviceType
  };
  if (!hasUsableContext(payload)) {
    return { ok: false, reason: 'empty_context' };
  }
  return { ok: true, payload: payload };
}

export function buildContinuationWantParam(
  payload: ContinuationPayload,
  target: Record<string, Object> = {},
  options?: BuildWantParamOptions
): Record<string, Object> {
  const safe = cloneSafePayload(payload, options?.nowMs);
  if (!isSafeId(safe.areaId) || !isSafeId(safe.channelId) || !isSafeId(safe.textChannelId)) {
    throw new Error('Invalid identifier in continuation payload');
  }
  if (!Number.isFinite(safe.timestamp) || safe.timestamp <= 0) {
    throw new Error('Invalid timestamp in continuation payload');
  }
  if (!hasUsableContext(safe)) {
    throw new Error('Continuation payload has no usable channel context');
  }

  const serialized = JSON.stringify(safe);
  if (utf8ByteLength(serialized) > CONTINUATION_MAX_PAYLOAD_BYTES) {
    throw new Error('Continuation payload exceeds maximum allowed size');
  }

  // Strip any accidental secret fields without using delete (ArkTS strict mode disallows delete).
  const existingKeys = Object.keys(target);
  let hasForbidden = false;
  for (let i = 0; i < existingKeys.length; i++) {
    if (isForbiddenContinuationKey(existingKeys[i])) {
      hasForbidden = true;
      break;
    }
  }

  const out: Record<string, Object> = hasForbidden ? {} : target;
  if (hasForbidden) {
    for (let i = 0; i < existingKeys.length; i++) {
      const key = existingKeys[i];
      if (!isForbiddenContinuationKey(key)) {
        out[key] = target[key];
      }
    }
  }

  out[CONTINUATION_WANT_KEY] = serialized;
  out[CONTINUATION_PAGE_STACK_KEY] = false;
  out[CONTINUATION_SOURCE_EXIT_KEY] = options?.sourceExit !== undefined ? options.sourceExit : safe.inCall;
  return out;
}

export function parseContinuationWantParam(
  wantParam: Record<string, Object> | undefined,
  nowMs: number = Date.now(),
  ttlMs: number = CONTINUATION_TTL_MS
): ContinuationParseResult {
  if (wantParam === undefined || wantParam === null || typeof wantParam !== 'object') {
    return { ok: false, reason: 'missing_payload' };
  }

  const topKeys = Object.keys(wantParam);
  for (let i = 0; i < topKeys.length; i++) {
    if (isForbiddenContinuationKey(topKeys[i])) {
      return { ok: false, reason: 'forbidden_field' };
    }
  }

  const raw = wantParam[CONTINUATION_WANT_KEY];
  if (raw === undefined || raw === null) {
    return { ok: false, reason: 'missing_payload' };
  }
  if (typeof raw !== 'string') {
    return { ok: false, reason: 'invalid_type' };
  }
  if (raw.length === 0 || utf8ByteLength(raw) > CONTINUATION_MAX_PAYLOAD_BYTES) {
    return { ok: false, reason: 'payload_too_large' };
  }

  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch {
    return { ok: false, reason: 'invalid_json' };
  }
  if (!isPlainRecord(parsed)) {
    return { ok: false, reason: 'invalid_type' };
  }
  return validatePayloadObject(parsed as Record<string, Object>, nowMs, ttlMs);
}

export function isContinuationPayloadExpired(
  payload: ContinuationPayload,
  nowMs: number = Date.now(),
  ttlMs: number = CONTINUATION_TTL_MS
): boolean {
  if (!Number.isFinite(payload.timestamp) || payload.timestamp <= 0) return true;
  if (payload.timestamp - nowMs > CONTINUATION_MAX_CLOCK_SKEW_MS) return true;
  return nowMs - payload.timestamp > ttlMs;
}

export function syncActiveContinuationContext(
  areaId: string,
  channelId: string,
  channelName: string,
  textChannelId: string,
  inCall: boolean,
  muted: boolean,
  speakerMuted: boolean
): void {
  AppStorage.setOrCreate<string>(KEY_ACTIVE_AREA_ID, areaId);
  AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_ID, channelId);
  AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_NAME, sanitizeChannelName(channelName));
  AppStorage.setOrCreate<string>(KEY_ACTIVE_TEXT_CHANNEL_ID, textChannelId);
  AppStorage.setOrCreate<boolean>(KEY_CALL_ACTIVE, inCall);
  AppStorage.setOrCreate<boolean>(KEY_CALL_MUTED, muted);
  AppStorage.setOrCreate<boolean>(KEY_CALL_SPEAKER_MUTED, speakerMuted);
}

export class CallContinuationCoordinator {
  private static instance?: CallContinuationCoordinator;

  static get(): CallContinuationCoordinator {
    if (CallContinuationCoordinator.instance === undefined) {
      CallContinuationCoordinator.instance = new CallContinuationCoordinator();
    }
    return CallContinuationCoordinator.instance;
  }

  private readonly nowFn: () => number;
  private deviceType: ContinuationDeviceType;
  private readonly expectedVersion: number;
  private readonly ttlMs: number;
  private readonly sourceExitWhenInCall: boolean;
  private snapshotProvider?: ContinuationSnapshotProvider;
  private onSourceLeave?: ContinuationSourceLeaveHandler;
  private restoreHandler?: ContinuationRestoreHandler;
  private loggedIn: boolean = false;
  private handoffState: ContinuationHandoffState = 'idle';

  constructor(options?: ContinuationCoordinatorOptions) {
    this.nowFn = options?.now ?? ((): number => Date.now());
    this.deviceType = normalizeDeviceType(options?.deviceType);
    this.expectedVersion = options?.expectedVersion ?? CONTINUATION_SCHEMA_VERSION;
    this.ttlMs = options?.ttlMs ?? CONTINUATION_TTL_MS;
    this.sourceExitWhenInCall = options?.sourceExitWhenInCall ?? true;
    this.snapshotProvider = options?.snapshotProvider;
    this.onSourceLeave = options?.onSourceLeave;
  }

  setDeviceType(deviceType?: string): void {
    this.deviceType = normalizeDeviceType(deviceType);
  }

  setSnapshotProvider(provider?: ContinuationSnapshotProvider): void {
    this.snapshotProvider = provider;
  }

  setSourceLeaveHandler(handler?: ContinuationSourceLeaveHandler): void {
    this.onSourceLeave = handler;
  }

  setRestoreHandler(handler?: ContinuationRestoreHandler): void {
    this.restoreHandler = handler;
    if (handler !== undefined && this.isReadyToRestore()) {
      this.consumePendingContinuation();
    }
  }

  setLoggedIn(loggedIn: boolean): void {
    this.loggedIn = loggedIn;
    if (loggedIn && this.restoreHandler !== undefined) {
      this.consumePendingContinuation();
    }
  }

  getHandoffState(): ContinuationHandoffState {
    return this.handoffState;
  }

  private isReadyToRestore(): boolean {
    if (this.loggedIn) return true;
    const uid = AppStorage.get<string>('oopzAccountUid') ?? '';
    return uid.length > 0;
  }

  captureSnapshot(nowMs?: number): ContinuationPayload | undefined {
    const timestamp = Math.floor(nowMs ?? this.nowFn());
    if (this.snapshotProvider !== undefined) {
      const provided = this.snapshotProvider();
      if (provided === undefined) return undefined;
      const safe = cloneSafePayload(provided, timestamp);
      return hasUsableContext(safe) ? safe : undefined;
    }

    const accountUid = AppStorage.get<string>('oopzAccountUid') ?? '';
    if (accountUid.length === 0) return undefined;

    // Prefer dedicated active keys; fall back to existing AppStore call keys for zero-friction wiring.
    const activeAreaId = AppStorage.get<string>(KEY_ACTIVE_AREA_ID) ?? '';
    const activeChannelId = AppStorage.get<string>(KEY_ACTIVE_CHANNEL_ID) ?? '';
    const activeChannelName = AppStorage.get<string>(KEY_ACTIVE_CHANNEL_NAME) ?? '';
    const textChannelId = AppStorage.get<string>(KEY_ACTIVE_TEXT_CHANNEL_ID) ?? '';
    const callAreaId = AppStorage.get<string>('oopzCallAreaId') ?? '';
    const callChannelId = AppStorage.get<string>('oopzCallChannelId') ?? '';
    const callChannelName = AppStorage.get<string>('oopzCallChannelName') ?? '';
    const inCall = AppStorage.get<boolean>(KEY_CALL_ACTIVE) === true || AppStorage.get<boolean>('oopzInCall') === true;
    const muted = AppStorage.get<boolean>(KEY_CALL_MUTED) === true;
    const speakerMuted = AppStorage.get<boolean>(KEY_CALL_SPEAKER_MUTED) === true;

    const areaId = activeAreaId.length > 0 ? activeAreaId : callAreaId;
    const channelId = activeChannelId.length > 0 ? activeChannelId : callChannelId;
    const channelName = activeChannelName.length > 0 ? activeChannelName : callChannelName;

    const candidate: ContinuationPayload = {
      version: this.expectedVersion,
      timestamp: timestamp,
      areaId: areaId,
      channelId: channelId,
      channelName: channelName,
      textChannelId: textChannelId,
      inCall: inCall,
      muted: muted,
      speakerMuted: speakerMuted,
      sourceDeviceType: this.deviceType
    };
    const safe = cloneSafePayload(candidate, timestamp);
    return hasUsableContext(safe) ? safe : undefined;
  }

  handleSourceContinue(wantParam: Record<string, Object>, nowMs?: number): number {
    const incomingKeys = Object.keys(wantParam);
    for (let i = 0; i < incomingKeys.length; i++) {
      if (isForbiddenContinuationKey(incomingKeys[i])) {
        return CONTINUATION_RESULT_REJECT;
      }
    }

    const targetVersion = wantParam['version'];
    if (typeof targetVersion === 'number' && Number.isInteger(targetVersion) &&
      targetVersion !== this.expectedVersion) {
      return CONTINUATION_RESULT_MISMATCH;
    }

    const snapshot = this.captureSnapshot(nowMs);
    if (snapshot === undefined) {
      return CONTINUATION_RESULT_REJECT;
    }

    try {
      const sourceExit = snapshot.inCall ? this.sourceExitWhenInCall : false;
      buildContinuationWantParam(snapshot, wantParam, {
        sourceExit: sourceExit,
        nowMs: snapshot.timestamp
      });
    } catch {
      return CONTINUATION_RESULT_REJECT;
    }

    // Never leave the call inside onContinue: HarmonyOS API 13+ has no synchronous failure rollback callback,
    // so dropping audio here would disconnect the source user if continuation fails.
    this.handoffState = 'pending';
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_HANDOFF_STATE, 'pending');
    return CONTINUATION_RESULT_AGREE;
  }

  confirmSourceHandoff(): boolean {
    if (this.handoffState !== 'pending') return false;
    this.handoffState = 'confirmed';
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_HANDOFF_STATE, 'confirmed');
    this.onSourceLeave?.();
    return true;
  }

  cancelSourceHandoff(): void {
    if (this.handoffState === 'pending') {
      this.handoffState = 'cancelled';
      AppStorage.setOrCreate<string>(KEY_CONTINUATION_HANDOFF_STATE, 'cancelled');
    }
  }

  storePendingContinuation(payload: ContinuationPayload, nowMs?: number): boolean {
    const now = nowMs ?? this.nowFn();
    const safe = cloneSafePayload(payload);
    if (!hasUsableContext(safe) || isContinuationPayloadExpired(safe, now, this.ttlMs)) {
      this.clearPendingContinuation();
      return false;
    }
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_PENDING, JSON.stringify(safe));
    if (this.isReadyToRestore() && this.restoreHandler !== undefined) {
      this.consumePendingContinuation(now);
    }
    return true;
  }

  peekPendingContinuation(nowMs?: number): ContinuationPayload | undefined {
    const raw = AppStorage.get<string>(KEY_CONTINUATION_PENDING);
    if (raw === undefined || raw.length === 0) return undefined;
    const holder: Record<string, Object> = {};
    holder[CONTINUATION_WANT_KEY] = raw;
    const result = parseContinuationWantParam(holder, nowMs ?? this.nowFn(), this.ttlMs);
    if (!result.ok || result.payload === undefined) {
      this.clearPendingContinuation();
      return undefined;
    }
    return result.payload;
  }

  consumePendingContinuation(nowMs?: number): ContinuationPayload | undefined {
    const payload = this.peekPendingContinuation(nowMs);
    if (payload === undefined) return undefined;
    this.clearPendingContinuation();
    this.restoreHandler?.(payload);
    return payload;
  }

  clearPendingContinuation(): void {
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_PENDING, '');
  }
}
