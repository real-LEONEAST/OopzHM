export type VoiceMode = 'standard' | 'native-voip';

export const DEFAULT_VOICE_MODE: VoiceMode = 'native-voip';

export function resolveVoiceMode(value: string | undefined): VoiceMode {
  return value === 'standard' || value === 'native-voip' ? value : DEFAULT_VOICE_MODE;
}

export function voiceModeLabel(mode: VoiceMode): string {
  return mode === 'native-voip' ? '鸿蒙原生 VoIP' : '标准语音';
}
