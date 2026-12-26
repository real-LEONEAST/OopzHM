import { uiMaterial } from '@kit.ArkUI';
import { supportsHarmonyVersion } from './PlatformCompat';

// Application colors for light and dark themes.
export interface ThemePalette {
  bg: string;
  rail: string;
  canvasTint: string;
  surface: string;
  surfaceSolid: string;
  surfaceAlt: string;
  tint: string;
  border: string;
  borderSubtle: string;
  accent: string;
  accentSoft: string;
  accentText: string;
  speaking: string;
  speakingSoft: string;
  text: string;
  textSecondary: string;
  textMuted: string;
  dangerFill: string;
  dangerText: string;
  dangerForeground: string;
  warn: string;
  warnSoft: string;
  shadowColor: string;
  dockGlass: string;
  dockEdge: string;
  dockAccent: string;
  dockSelection: string;
  dockSelectionEdge: string;
  isDark: boolean;
}

export const DARK_THEME: ThemePalette = {
  bg: '#181B1E',
  rail: '#14171A',
  canvasTint: '#1B1E21',
  surface: '#222629',
  surfaceSolid: '#212528',
  surfaceAlt: '#2C3134',
  tint: '#293A37',
  border: '#545D61',
  borderSubtle: '#3D4548',
  accent: '#A5E4D0',
  accentSoft: '#2B403C',
  accentText: '#142B25',
  speaking: '#81DDA8',
  speakingSoft: '#274033',
  text: '#F2F4F2',
  textSecondary: '#C4CAC7',
  textMuted: '#A5AEAA',
  dangerFill: '#AA3547',
  dangerText: '#FFF6F6',
  dangerForeground: '#FFB8B4',
  warn: '#F0C17C',
  warnSoft: '#3F3428',
  shadowColor: '#42000000',
  dockGlass: '#B821272C',
  dockEdge: '#52FFFFFF',
  dockAccent: '#BEF6E3',
  dockSelection: '#9922574B',
  dockSelectionEdge: '#42BAFFEA',
  isDark: true
};

export const LIGHT_THEME: ThemePalette = {
  bg: '#FAF9F6',
  rail: '#E8EAEB',
  canvasTint: '#F0F1F1',
  surface: '#F3F2EF',
  surfaceSolid: '#FFFFFF',
  surfaceAlt: '#E9E9E6',
  tint: '#E4EEE9',
  border: '#BFC5C1',
  borderSubtle: '#D3D7D3',
  accent: '#136451',
  accentSoft: '#D8EAE4',
  accentText: '#FFFFFF',
  speaking: '#23794B',
  speakingSoft: '#E0EEE3',
  text: '#202628',
  textSecondary: '#4A5553',
  textMuted: '#596360',
  dangerFill: '#AC3748',
  dangerText: '#FFFFFF',
  dangerForeground: '#942838',
  warn: '#8A591F',
  warnSoft: '#F5EADB',
  shadowColor: '#1A0F172A',
  dockGlass: '#C2FFFFFF',
  dockEdge: '#EDFFFFFF',
  dockAccent: '#095043',
  dockSelection: '#B3C0E9DC',
  dockSelectionEdge: '#702B886B',
  isDark: false
};

export class RoomCoverColors {
  static readonly surface: string = '#22312E';
  static readonly title: string = '#FFFFFF';
  static readonly detail: string = '#E0E9E5';
  static readonly speaking: string = '#A5ECCC';
  static readonly scrimBottom: string = '#F0212D2A';
  static readonly scrimMiddle: string = '#DF212D2A';
  static readonly scrimTop: string = '#39212D2A';
}

export class MediaViewerColors {
  static readonly surface: string = '#161B1B';
  static readonly scrim: string = '#A6121616';
  static readonly control: string = '#313B39';
  static readonly border: string = '#5A6462';
  static readonly text: string = '#F4F7F6';
  static readonly progress: string = '#A5E4D0';
}

export const DIALOG_SCRIM = '#64000000';

export function getTheme(isDark: boolean): ThemePalette {
  return isDark ? DARK_THEME : LIGHT_THEME;
}

export function resolveIsDark(mode: string, systemIsDark: boolean): boolean {
  if (mode === 'dark') {
    return true;
  }
  if (mode === 'light') {
    return false;
  }
  return systemIsDark;
}

let popupMaterial: uiMaterial.Material | undefined;

export function nativePopupMaterial(): uiMaterial.Material | undefined {
  if (popupMaterial !== undefined) return popupMaterial;
  if (!supportsHarmonyVersion('26.0.0', 'SystemCapability.ArkUI.ArkUI.Full')) return undefined;
  try {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      popupMaterial = new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THICK });
    }
  } catch {
    return undefined;
  }
  return popupMaterial;
}

export class AppSpacing {
  static readonly page: number = 20;
  static readonly card: number = 16;
  static readonly gap: number = 14;
  static readonly radiusLg: number = 24;
  static readonly radius: number = 16;
  static readonly radiusSm: number = 12;
}
