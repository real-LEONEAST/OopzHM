// Cross-device call continuation payload, validation, and handoff coordinator.
// Strictly excludes credentials (JWT, privateKey, deviceId, phone, password, etc.) from wantParam.

export const CONTINUATION_SCHEMA_VERSION = 1;
export const MIN_CONTINUATION_APP_VERSION_CODE = 600;
export const CONTINUATION_TTL_MS = 60 * 1000;
export const CONTINUATION_MAX_CLOCK_SKEW_MS = 5 * 1000;
export const CONTINUATION_MAX_PAYLOAD_BYTES = 4096;
export const CONTINUATION_MAX_ID_LENGTH = 128;
export const CONTINUATION_MAX_HANDOFF_ID_LENGTH = 64;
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
export const KEY_CALL_ACTIVE = 'oopzInCall';
export const KEY_CALL_MUTED = 'oopzCallMuted';
export const KEY_CALL_SPEAKER_MUTED = 'oopzCallSpeakerMuted';
export const KEY_CONTINUATION_PENDING = 'oopzPendingContinuation';
export const KEY_CONTINUATION_HANDOFF_STATE = 'oopzContinuationHandoffState';

export type ContinuationDeviceType = 'phone' | 'tablet' | '2in1' | 'wearable' | 'default' | 'unknown';
export type ContinuationHandoffState = 'idle' | 'pending' | 'confirmed' | 'cancelled';

export interface ContinuationPayload {
  version: number;
  handoffId: string;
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
  handoffId?: string;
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
export type AccountUidProvider = () => string;

export interface ContinuationCoordinatorOptions {
  now?: () => number;
  deviceType?: string;
  minTargetAppVersion?: number;
  ttlMs?: number;
  snapshotProvider?: ContinuationSnapshotProvider;
  onSourceLeave?: ContinuationSourceLeaveHandler;
  accountUidProvider?: AccountUidProvider;
  sourceExitWhenInCall?: boolean;
}

const ALLOWED_PAYLOAD_KEYS: Set<string> = new Set<string>([
  'version',
  'handoffId',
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
let handoffCounter = 0;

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

export function generateHandoffId(nowMs: number = Date.now()): string {
  handoffCounter = (handoffCounter + 1) % 0xffff;
  const ts = Math.max(0, Math.floor(nowMs)).toString(36);
  const seq = handoffCounter.toString(36);
  const rand = Math.floor(Math.random() * 0xffffffff).toString(36);
  return `h_${ts}_${seq}_${rand}`.slice(0, CONTINUATION_MAX_HANDOFF_ID_LENGTH);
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

function isSafeId(value: string, maxLength: number = CONTINUATION_MAX_ID_LENGTH): boolean {
  return value.length <= maxLength && SAFE_ID_PATTERN.test(value);
}

function hasUsableContext(payload: ContinuationPayload): boolean {
  if (payload.inCall) {
    return payload.areaId.length > 0 && payload.channelId.length > 0;
  }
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

function cloneSafePayload(input: ContinuationPayload, nowMs?: number, handoffIdOverride?: string): ContinuationPayload {
  const timestamp = nowMs !== undefined ? Math.floor(nowMs) : Math.floor(input.timestamp);
  const rawHandoffId = handoffIdOverride !== undefined ? handoffIdOverride.trim() : input.handoffId.trim();
  const handoffId = rawHandoffId.length > 0 ? rawHandoffId : generateHandoffId(timestamp);
  return {
    version: CONTINUATION_SCHEMA_VERSION,
    handoffId: handoffId,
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

  const handoffId = obj['handoffId'];
  if (typeof handoffId !== 'string' || handoffId.length === 0 ||
    !isSafeId(handoffId, CONTINUATION_MAX_HANDOFF_ID_LENGTH)) {
    return { ok: false, reason: 'invalid_field' };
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
    handoffId: handoffId,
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

/**
 * Builds a sanitized wantParam object containing only whitelisted continuation fields.
 * Always use the returned Record<string, Object> because ArkTS forbids `delete` when
 * stripping accidental secret keys from a caller-provided object.
 */
export function buildContinuationWantParam(
  payload: ContinuationPayload,
  target: Record<string, Object> = {},
  options?: BuildWantParamOptions
): Record<string, Object> {
  const safe = cloneSafePayload(payload, options?.nowMs, options?.handoffId);
  if (!isSafeId(safe.areaId) || !isSafeId(safe.channelId) || !isSafeId(safe.textChannelId) ||
    !isSafeId(safe.handoffId, CONTINUATION_MAX_HANDOFF_ID_LENGTH)) {
    throw new Error('Invalid identifier in continuation payload');
  }
  if (!Number.isFinite(safe.timestamp) || safe.timestamp <= 0) {
    throw new Error('Invalid timestamp in continuation payload');
  }
  if (!hasUsableContext(safe)) {
    throw new Error('Continuation payload has no usable channel context');
  }

  const serialized = JSON.stringify(safe);
  if (serialized.length > CONTINUATION_MAX_PAYLOAD_BYTES ||
    utf8ByteLength(serialized) > CONTINUATION_MAX_PAYLOAD_BYTES) {
    throw new Error('Continuation payload exceeds maximum allowed size');
  }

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
  out[CONTINUATION_SOURCE_EXIT_KEY] = options?.sourceExit ?? false;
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
  // Check UTF-16 code unit length first to avoid scanning oversized payloads.
  if (raw.length === 0 || raw.length > CONTINUATION_MAX_PAYLOAD_BYTES ||
    utf8ByteLength(raw) > CONTINUATION_MAX_PAYLOAD_BYTES) {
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

// The page owns browsing state only. VoiceSessionController owns call identity and audio state,
// including while the page is detached or the user is browsing another area.
export function syncActiveContinuationContext(
  areaId: string,
  channelId: string,
  channelName: string,
  textChannelId: string
): void {
  AppStorage.setOrCreate<string>(KEY_ACTIVE_AREA_ID, areaId);
  AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_ID, channelId);
  AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_NAME, sanitizeChannelName(channelName));
  AppStorage.setOrCreate<string>(KEY_ACTIVE_TEXT_CHANNEL_ID, textChannelId);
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
  private readonly minTargetAppVersion: number;
  private readonly ttlMs: number;
  private readonly sourceExitWhenInCall: boolean;
  private readonly accountUidProvider: AccountUidProvider;
  private readonly consumedHandoffs: Map<string, number> = new Map<string, number>();
  private snapshotProvider?: ContinuationSnapshotProvider;
  private onSourceLeave?: ContinuationSourceLeaveHandler;
  private restoreHandler?: ContinuationRestoreHandler;
  private failureHandler?: () => void;
  private restoreFailed: boolean = false;
  private notifiedHandoff: string = '';
  private explicitlyLoggedOut: boolean = false;
  private handoffState: ContinuationHandoffState = 'idle';

  constructor(options?: ContinuationCoordinatorOptions) {
    this.nowFn = options?.now ?? ((): number => Date.now());
    this.deviceType = normalizeDeviceType(options?.deviceType);
    this.minTargetAppVersion = options?.minTargetAppVersion ?? MIN_CONTINUATION_APP_VERSION_CODE;
    this.ttlMs = options?.ttlMs ?? CONTINUATION_TTL_MS;
    this.sourceExitWhenInCall = options?.sourceExitWhenInCall ?? false;
    this.accountUidProvider = options?.accountUidProvider ?? ((): string => AppStorage.get<string>('oopzAccountUid') ?? '');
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

  setRestoreHandler(handler?: ContinuationRestoreHandler, onFailure?: () => void): void {
    if (handler !== this.restoreHandler) this.notifiedHandoff = '';
    this.restoreHandler = handler;
    this.failureHandler = onFailure;
    this.notifyPending();
  }

  removeRestoreHandler(handler: ContinuationRestoreHandler): void {
    if (this.restoreHandler === handler) this.setRestoreHandler(undefined);
  }

  reportRestoreFailure(): void {
    this.restoreFailed = this.failureHandler === undefined;
    this.failureHandler?.();
  }

  setLoggedIn(loggedIn: boolean): void {
    this.explicitlyLoggedOut = !loggedIn;
    this.notifyPending();
  }

  // Notification is not consumption. Window replacement can interrupt asynchronous preparation.
  private notifyPending(): void {
    if (!this.restoreHandler || !this.isReadyToRestore()) return;
    const payload = this.peekPendingContinuation();
    if (payload && this.notifiedHandoff !== payload.handoffId) {
      this.notifiedHandoff = payload.handoffId;
      this.restoreHandler(payload);
    } else if (this.restoreFailed) this.reportRestoreFailure();
  }

  getHandoffState(): ContinuationHandoffState {
    return this.handoffState;
  }

  private isReadyToRestore(): boolean {
    if (this.explicitlyLoggedOut) return false;
    return this.accountUidProvider().length > 0;
  }

  private pruneConsumedHandoffs(nowMs: number): void {
    const expiredIds: string[] = [];
    this.consumedHandoffs.forEach((expiresAt: number, id: string) => {
      if (expiresAt <= nowMs) {
        expiredIds.push(id);
      }
    });
    for (let i = 0; i < expiredIds.length; i++) {
      this.consumedHandoffs.delete(expiredIds[i]);
    }
  }

  private isHandoffConsumed(handoffId: string, nowMs: number): boolean {
    this.pruneConsumedHandoffs(nowMs);
    const expiresAt = this.consumedHandoffs.get(handoffId);
    return expiresAt !== undefined && expiresAt > nowMs;
  }

  captureSnapshot(nowMs?: number): ContinuationPayload | undefined {
    const timestamp = Math.floor(nowMs ?? this.nowFn());
    if (this.snapshotProvider !== undefined) {
      const provided = this.snapshotProvider();
      if (provided === undefined) return undefined;
      const safe = cloneSafePayload(provided, timestamp, provided.handoffId || generateHandoffId(timestamp));
      return hasUsableContext(safe) ? safe : undefined;
    }

    if (this.accountUidProvider().length === 0) return undefined;

    const activeAreaId = AppStorage.get<string>(KEY_ACTIVE_AREA_ID) ?? '';
    const activeChannelId = AppStorage.get<string>(KEY_ACTIVE_CHANNEL_ID) ?? '';
    const activeChannelName = AppStorage.get<string>(KEY_ACTIVE_CHANNEL_NAME) ?? '';
    const textChannelId = AppStorage.get<string>(KEY_ACTIVE_TEXT_CHANNEL_ID) ?? '';
    const callAreaId = AppStorage.get<string>('oopzCallAreaId') ?? '';
    const callChannelId = AppStorage.get<string>('oopzCallChannelId') ?? '';
    const callChannelName = AppStorage.get<string>('oopzCallChannelName') ?? '';
    const inCall = AppStorage.get<boolean>(KEY_CALL_ACTIVE) === true;
    const muted = AppStorage.get<boolean>(KEY_CALL_MUTED) === true;
    const speakerMuted = AppStorage.get<boolean>(KEY_CALL_SPEAKER_MUTED) === true;

    const candidate: ContinuationPayload = {
      version: CONTINUATION_SCHEMA_VERSION,
      handoffId: generateHandoffId(timestamp),
      timestamp: timestamp,
      areaId: inCall ? callAreaId : activeAreaId,
      channelId: inCall ? callChannelId : activeChannelId,
      channelName: inCall ? callChannelName : activeChannelName,
      textChannelId: inCall && callAreaId !== activeAreaId ? '' : textChannelId,
      inCall: inCall,
      muted: muted,
      speakerMuted: speakerMuted,
      sourceDeviceType: this.deviceType
    };
    const safe = cloneSafePayload(candidate, timestamp, candidate.handoffId);
    return hasUsableContext(safe) ? safe : undefined;
  }

  handleSourceContinue(wantParam: Record<string, Object>, nowMs?: number): number {
    const incomingKeys = Object.keys(wantParam);
    for (let i = 0; i < incomingKeys.length; i++) {
      if (isForbiddenContinuationKey(incomingKeys[i])) {
        return CONTINUATION_RESULT_REJECT;
      }
    }

    // System-injected wantParam['version'] carries the target app's versionCode (e.g. 600), not payload schema version.
    const targetVersion = wantParam['version'];
    if (typeof targetVersion === 'number' && Number.isInteger(targetVersion) &&
      targetVersion < this.minTargetAppVersion) {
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
        nowMs: snapshot.timestamp,
        handoffId: snapshot.handoffId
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
      return false;
    }
    const pending = this.peekPendingContinuation(now);
    if (this.isHandoffConsumed(safe.handoffId, now) || pending?.handoffId === safe.handoffId ||
      (pending !== undefined && pending.timestamp > safe.timestamp)) {
      return false;
    }
    if (pending) this.consumedHandoffs.set(pending.handoffId, pending.timestamp + this.ttlMs + 1);
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_PENDING, JSON.stringify(safe));
    this.restoreFailed = false;
    this.notifyPending();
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
      this.reportRestoreFailure();
      return undefined;
    }
    return result.payload;
  }

  isPendingFor(handoffId: string, handler: ContinuationRestoreHandler): boolean {
    return handler === this.restoreHandler && this.isReadyToRestore() &&
      this.peekPendingContinuation()?.handoffId === handoffId;
  }

  consumePendingContinuation(handoffId: string, handler: ContinuationRestoreHandler): boolean {
    if (!this.isPendingFor(handoffId, handler)) return false;
    this.clearPendingContinuation();
    this.consumedHandoffs.set(handoffId, this.nowFn() + this.ttlMs + CONTINUATION_MAX_CLOCK_SKEW_MS + 1);
    return true;
  }

  clearPendingContinuation(): void {
    this.notifiedHandoff = '';
    this.restoreFailed = false;
    AppStorage.setOrCreate<string>(KEY_CONTINUATION_PENDING, '');
  }
}
