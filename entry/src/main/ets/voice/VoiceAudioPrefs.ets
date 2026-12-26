// Voice enhancement and Push-to-Talk (PTT) preferences with injectable storage for unit testing.
// Operations are serialized and versioned so a stale load() can never overwrite a newer save().

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

export const VOICE_AUDIO_PREF_STORE = 'oopz_voice_audio_prefs';
export const DEFAULT_PTT_KEY = 'Space';

export type AudioEnhanceLevel = 'off' | 'low' | 'medium' | 'high';

export interface VoiceAudioPrefsData {
  pttEnabled: boolean;
  pttKey: string;
  pttMobileHoldMode: boolean;
  ansEnabled: boolean;
  ansLevel: AudioEnhanceLevel;
  aecEnabled: boolean;
  aecLevel: AudioEnhanceLevel;
  agcEnabled: boolean;
  agcLevel: AudioEnhanceLevel;
}

export interface RtcAudioEnhancementParams {
  pttEnabled: boolean;
  pttKey: string;
  pttMobileHoldMode: boolean;
  ansEnabled: boolean;
  ansMode: number;
  aecEnabled: boolean;
  aecMode: number;
  agcEnabled: boolean;
  agcMode: number;
  // Intentionally empty by default: @shengwang/rtc-voice@4.4.2 declares setParameters(string)
  // without public ANS/AEC/AGC key constants in its .d.ets. Populate only after SDK verification.
  sdkParameters: string[];
  sdkParametersVerified: boolean;
}

export interface AudioPrefsStorage {
  getString(key: string, fallback: string): Promise<string>;
  getBoolean(key: string, fallback: boolean): Promise<boolean>;
  putString(key: string, value: string): Promise<void>;
  putBoolean(key: string, value: boolean): Promise<void>;
  flush(): Promise<void>;
}

const KEY_PTT_ENABLED = 'ptt_enabled';
const KEY_PTT_KEY = 'ptt_key';
const KEY_PTT_MOBILE_HOLD = 'ptt_mobile_hold';
const KEY_ANS_ENABLED = 'ans_enabled';
const KEY_ANS_LEVEL = 'ans_level';
const KEY_AEC_ENABLED = 'aec_enabled';
const KEY_AEC_LEVEL = 'aec_level';
const KEY_AGC_ENABLED = 'agc_enabled';
const KEY_AGC_LEVEL = 'agc_level';

const VALID_LEVELS: Set<string> = new Set<string>(['off', 'low', 'medium', 'high']);
const VALID_PTT_KEY_PATTERN = /^[A-Za-z0-9_+]{1,24}$/;

export function createDefaultVoiceAudioPrefs(): VoiceAudioPrefsData {
  return {
    pttEnabled: false,
    pttKey: DEFAULT_PTT_KEY,
    pttMobileHoldMode: false,
    ansEnabled: true,
    ansLevel: 'medium',
    aecEnabled: true,
    aecLevel: 'medium',
    agcEnabled: true,
    agcLevel: 'medium'
  };
}

export function normalizeEnhanceLevel(raw: string, fallback: AudioEnhanceLevel = 'medium'): AudioEnhanceLevel {
  const normalized = raw.trim().toLowerCase();
  return VALID_LEVELS.has(normalized) ? (normalized as AudioEnhanceLevel) : fallback;
}

export function isValidPttKey(key: string): boolean {
  const trimmed = key.trim();
  return trimmed.length > 0 && VALID_PTT_KEY_PATTERN.test(trimmed);
}

export function sanitizePttKey(raw: string): string {
  const trimmed = raw.trim();
  return isValidPttKey(trimmed) ? trimmed : DEFAULT_PTT_KEY;
}

export function cloneVoiceAudioPrefs(input: VoiceAudioPrefsData): VoiceAudioPrefsData {
  const ansLevel = normalizeEnhanceLevel(input.ansLevel);
  const aecLevel = normalizeEnhanceLevel(input.aecLevel);
  const agcLevel = normalizeEnhanceLevel(input.agcLevel);
  return {
    pttEnabled: input.pttEnabled === true,
    pttKey: sanitizePttKey(input.pttKey),
    pttMobileHoldMode: input.pttMobileHoldMode === true,
    ansEnabled: input.ansEnabled === true && ansLevel !== 'off',
    ansLevel: ansLevel,
    aecEnabled: input.aecEnabled === true && aecLevel !== 'off',
    aecLevel: aecLevel,
    agcEnabled: input.agcEnabled === true && agcLevel !== 'off',
    agcLevel: agcLevel
  };
}

function levelToMode(enabled: boolean, level: AudioEnhanceLevel): number {
  if (!enabled || level === 'off') return 0;
  if (level === 'low') return 1;
  if (level === 'high') return 3;
  return 2;
}

export function toRtcAudioEnhancementParams(prefs: VoiceAudioPrefsData): RtcAudioEnhancementParams {
  const safe = cloneVoiceAudioPrefs(prefs);
  return {
    pttEnabled: safe.pttEnabled,
    pttKey: safe.pttKey,
    pttMobileHoldMode: safe.pttMobileHoldMode,
    ansEnabled: safe.ansEnabled,
    ansMode: levelToMode(safe.ansEnabled, safe.ansLevel),
    aecEnabled: safe.aecEnabled,
    aecMode: levelToMode(safe.aecEnabled, safe.aecLevel),
    agcEnabled: safe.agcEnabled,
    agcMode: levelToMode(safe.agcEnabled, safe.agcLevel),
    sdkParameters: [],
    sdkParametersVerified: false
  };
}

export class MemoryAudioPrefsStorage implements AudioPrefsStorage {
  private readonly strings: Map<string, string> = new Map<string, string>();
  private readonly booleans: Map<string, boolean> = new Map<string, boolean>();

  async getString(key: string, fallback: string): Promise<string> {
    return this.strings.has(key) ? (this.strings.get(key) as string) : fallback;
  }

  async getBoolean(key: string, fallback: boolean): Promise<boolean> {
    return this.booleans.has(key) ? (this.booleans.get(key) as boolean) : fallback;
  }

  async putString(key: string, value: string): Promise<void> {
    this.strings.set(key, value);
  }

  async putBoolean(key: string, value: boolean): Promise<void> {
    this.booleans.set(key, value);
  }

  async flush(): Promise<void> {
    // In-memory store commits synchronously.
  }
}

class PreferencesAudioStorage implements AudioPrefsStorage {
  private readonly context: common.UIAbilityContext;
  private cached?: Promise<preferences.Preferences>;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private open(): Promise<preferences.Preferences> {
    if (this.cached === undefined) {
      this.cached = preferences.getPreferences(this.context, VOICE_AUDIO_PREF_STORE);
    }
    return this.cached;
  }

  async getString(key: string, fallback: string): Promise<string> {
    const store = await this.open();
    const val = await store.get(key, fallback);
    return typeof val === 'string' ? val : fallback;
  }

  async getBoolean(key: string, fallback: boolean): Promise<boolean> {
    const store = await this.open();
    const val = await store.get(key, fallback);
    return typeof val === 'boolean' ? val : fallback;
  }

  async putString(key: string, value: string): Promise<void> {
    const store = await this.open();
    await store.put(key, value);
  }

  async putBoolean(key: string, value: boolean): Promise<void> {
    const store = await this.open();
    await store.put(key, value);
  }

  async flush(): Promise<void> {
    const store = await this.open();
    await store.flush();
  }
}

export function createPreferencesAudioStorage(context: common.UIAbilityContext): AudioPrefsStorage {
  return new PreferencesAudioStorage(context);
}

export class VoiceAudioPrefs {
  private static instance?: VoiceAudioPrefs;

  static get(): VoiceAudioPrefs {
    if (VoiceAudioPrefs.instance === undefined) {
      VoiceAudioPrefs.instance = new VoiceAudioPrefs();
    }
    return VoiceAudioPrefs.instance;
  }

  private storage: AudioPrefsStorage;
  private current: VoiceAudioPrefsData = createDefaultVoiceAudioPrefs();
  private revision: number = 0;
  private opChain: Promise<void> = Promise.resolve();

  constructor(storage?: AudioPrefsStorage) {
    this.storage = storage ?? new MemoryAudioPrefsStorage();
  }

  bind(context: common.UIAbilityContext): void {
    this.storage = createPreferencesAudioStorage(context);
  }

  snapshot(): VoiceAudioPrefsData {
    return cloneVoiceAudioPrefs(this.current);
  }

  getRtcParams(): RtcAudioEnhancementParams {
    return toRtcAudioEnhancementParams(this.current);
  }

  private serialize<T>(op: () => Promise<T>): Promise<T> {
    const result = this.opChain.then(op);
    this.opChain = result.then(() => {}, () => {});
    return result;
  }

  load(): Promise<VoiceAudioPrefsData> {
    const loadRevision = this.revision;
    const storage = this.storage;
    return this.serialize(async (): Promise<VoiceAudioPrefsData> => {
      const defaults = createDefaultVoiceAudioPrefs();
      const loaded: VoiceAudioPrefsData = {
        pttEnabled: await storage.getBoolean(KEY_PTT_ENABLED, defaults.pttEnabled),
        pttKey: await storage.getString(KEY_PTT_KEY, defaults.pttKey),
        pttMobileHoldMode: await storage.getBoolean(KEY_PTT_MOBILE_HOLD, defaults.pttMobileHoldMode),
        ansEnabled: await storage.getBoolean(KEY_ANS_ENABLED, defaults.ansEnabled),
        ansLevel: normalizeEnhanceLevel(await storage.getString(KEY_ANS_LEVEL, defaults.ansLevel), defaults.ansLevel),
        aecEnabled: await storage.getBoolean(KEY_AEC_ENABLED, defaults.aecEnabled),
        aecLevel: normalizeEnhanceLevel(await storage.getString(KEY_AEC_LEVEL, defaults.aecLevel), defaults.aecLevel),
        agcEnabled: await storage.getBoolean(KEY_AGC_ENABLED, defaults.agcEnabled),
        agcLevel: normalizeEnhanceLevel(await storage.getString(KEY_AGC_LEVEL, defaults.agcLevel), defaults.agcLevel)
      };
      // Guard against any save() that updated the revision while this load() was queued or running.
      if (loadRevision === this.revision) {
        this.current = cloneVoiceAudioPrefs(loaded);
      }
      return this.snapshot();
    });
  }

  save(next: VoiceAudioPrefsData): Promise<VoiceAudioPrefsData> {
    const safe = cloneVoiceAudioPrefs(next);
    this.revision++;
    this.current = safe;
    const storage = this.storage;
    return this.serialize(async (): Promise<VoiceAudioPrefsData> => {
      await storage.putBoolean(KEY_PTT_ENABLED, safe.pttEnabled);
      await storage.putString(KEY_PTT_KEY, safe.pttKey);
      await storage.putBoolean(KEY_PTT_MOBILE_HOLD, safe.pttMobileHoldMode);
      await storage.putBoolean(KEY_ANS_ENABLED, safe.ansEnabled);
      await storage.putString(KEY_ANS_LEVEL, safe.ansLevel);
      await storage.putBoolean(KEY_AEC_ENABLED, safe.aecEnabled);
      await storage.putString(KEY_AEC_LEVEL, safe.aecLevel);
      await storage.putBoolean(KEY_AGC_ENABLED, safe.agcEnabled);
      await storage.putString(KEY_AGC_LEVEL, safe.agcLevel);
      await storage.flush();
      return this.snapshot();
    });
  }
}
