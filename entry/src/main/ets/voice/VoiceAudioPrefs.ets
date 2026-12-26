// Voice enhancement and Push-to-Talk (PTT) preferences with injectable storage for unit testing.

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
  sdkParameters: string[];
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
  const ansMode = levelToMode(safe.ansEnabled, safe.ansLevel);
  const aecMode = levelToMode(safe.aecEnabled, safe.aecLevel);
  const agcMode = levelToMode(safe.agcEnabled, safe.agcLevel);
  const sdkParameters: string[] = [
    `{"che.audio.enable.ns":${safe.ansEnabled ? 'true' : 'false'}}`,
    `{"che.audio.ns.mode":${ansMode}}`,
    `{"che.audio.enable.aec":${safe.aecEnabled ? 'true' : 'false'}}`,
    `{"che.audio.aec.mode":${aecMode}}`,
    `{"che.audio.enable.agc":${safe.agcEnabled ? 'true' : 'false'}}`,
    `{"che.audio.agc.mode":${agcMode}}`
  ];
  return {
    pttEnabled: safe.pttEnabled,
    pttKey: safe.pttKey,
    pttMobileHoldMode: safe.pttMobileHoldMode,
    ansEnabled: safe.ansEnabled,
    ansMode: ansMode,
    aecEnabled: safe.aecEnabled,
    aecMode: aecMode,
    agcEnabled: safe.agcEnabled,
    agcMode: agcMode,
    sdkParameters: sdkParameters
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

export function createPreferencesAudioStorage(context: common.UIAbilityContext): AudioPrefsStorage {
  const open = (): Promise<preferences.Preferences> => preferences.getPreferences(context, VOICE_AUDIO_PREF_STORE);
  return {
    getString: async (key: string, fallback: string): Promise<string> => {
      const store = await open();
      const val = await store.get(key, fallback);
      return typeof val === 'string' ? val : fallback;
    },
    getBoolean: async (key: string, fallback: boolean): Promise<boolean> => {
      const store = await open();
      const val = await store.get(key, fallback);
      return typeof val === 'boolean' ? val : fallback;
    },
    putString: async (key: string, value: string): Promise<void> => {
      const store = await open();
      await store.put(key, value);
    },
    putBoolean: async (key: string, value: boolean): Promise<void> => {
      const store = await open();
      await store.put(key, value);
    },
    flush: async (): Promise<void> => {
      const store = await open();
      await store.flush();
    }
  };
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

  async load(): Promise<VoiceAudioPrefsData> {
    const defaults = createDefaultVoiceAudioPrefs();
    const loaded: VoiceAudioPrefsData = {
      pttEnabled: await this.storage.getBoolean(KEY_PTT_ENABLED, defaults.pttEnabled),
      pttKey: await this.storage.getString(KEY_PTT_KEY, defaults.pttKey),
      pttMobileHoldMode: await this.storage.getBoolean(KEY_PTT_MOBILE_HOLD, defaults.pttMobileHoldMode),
      ansEnabled: await this.storage.getBoolean(KEY_ANS_ENABLED, defaults.ansEnabled),
      ansLevel: normalizeEnhanceLevel(await this.storage.getString(KEY_ANS_LEVEL, defaults.ansLevel), defaults.ansLevel),
      aecEnabled: await this.storage.getBoolean(KEY_AEC_ENABLED, defaults.aecEnabled),
      aecLevel: normalizeEnhanceLevel(await this.storage.getString(KEY_AEC_LEVEL, defaults.aecLevel), defaults.aecLevel),
      agcEnabled: await this.storage.getBoolean(KEY_AGC_ENABLED, defaults.agcEnabled),
      agcLevel: normalizeEnhanceLevel(await this.storage.getString(KEY_AGC_LEVEL, defaults.agcLevel), defaults.agcLevel)
    };
    this.current = cloneVoiceAudioPrefs(loaded);
    return this.snapshot();
  }

  async save(next: VoiceAudioPrefsData): Promise<VoiceAudioPrefsData> {
    const safe = cloneVoiceAudioPrefs(next);
    this.current = safe;
    await this.storage.putBoolean(KEY_PTT_ENABLED, safe.pttEnabled);
    await this.storage.putString(KEY_PTT_KEY, safe.pttKey);
    await this.storage.putBoolean(KEY_PTT_MOBILE_HOLD, safe.pttMobileHoldMode);
    await this.storage.putBoolean(KEY_ANS_ENABLED, safe.ansEnabled);
    await this.storage.putString(KEY_ANS_LEVEL, safe.ansLevel);
    await this.storage.putBoolean(KEY_AEC_ENABLED, safe.aecEnabled);
    await this.storage.putString(KEY_AEC_LEVEL, safe.aecLevel);
    await this.storage.putBoolean(KEY_AGC_ENABLED, safe.agcEnabled);
    await this.storage.putString(KEY_AGC_LEVEL, safe.agcLevel);
    await this.storage.flush();
    return this.snapshot();
  }
}
