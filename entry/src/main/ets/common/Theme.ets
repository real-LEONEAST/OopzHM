import { promptAction, uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hasSystemCapability, supportsHarmonyVersion } from './PlatformCompat';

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
  speakingSoft: '#E2F0E5',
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

const ARK_UI_FULL = 'SystemCapability.ArkUI.ArkUI.Full';

export interface GlassCapabilities {
  blur: boolean;
  systemMaterial: boolean;
}

// backgroundEffect (API 11) is available throughout the app's API 13+ range.
export const GLASS_CAPS: GlassCapabilities = {
  blur: hasSystemCapability(ARK_UI_FULL),
  systemMaterial: supportsHarmonyVersion('26.0.0', ARK_UI_FULL)
};

export type GlassRole = 'floatingBar' | 'miniBar' | 'selection' | 'header' | 'dock' | 'popup';

export interface GlassSurface {
  fill: string;
  border: BorderOptions;
  effect?: BackgroundEffectOptions;
  shadow?: ShadowOptions;
}

export function glassSurface(role: GlassRole, isDark: boolean, enabled: boolean,
  caps: GlassCapabilities = GLASS_CAPS): GlassSurface {
  const theme = getTheme(isDark);
  const selection = role === 'selection';
  if (!enabled || !caps.blur) {
    return {
      fill: selection ? theme.accentSoft : theme.surfaceSolid,
      border: { width: selection ? 0 : 1, color: theme.border }
    };
  }
  if (selection) {
    return { fill: theme.dockSelection, border: { width: 0.5, color: theme.dockSelectionEdge } };
  }
  return {
    fill: theme.dockGlass,
    border: { width: 0.75, color: theme.dockEdge },
    effect: { radius: 22, saturation: 1.15 },
    shadow: { radius: 20, color: theme.shadowColor, offsetY: 5, fill: false }
  };
}

type NativeMaterialStyle = 'thick' | 'default';
type NativeDialogOptions = AlertDialogParamWithConfirm | AlertDialogParamWithButtons;

let popupMaterial: uiMaterial.Material | undefined;

export function nativePopupMaterial(enabled: boolean, style: NativeMaterialStyle = 'thick'): uiMaterial.Material | undefined {
  if (!GLASS_CAPS.systemMaterial) return undefined;
  try {
    // With UIMaterial.state=enable, omitting the override can leave global material active.
    if (!enabled) return uiMaterial.Material.empty;
    if (style === 'default') return undefined;
    if (popupMaterial !== undefined) return popupMaterial;
    if (uiMaterial.isImmersiveMaterialSupported()) {
      popupMaterial = new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THICK });
    }
  } catch {
    return undefined;
  }
  return popupMaterial;
}

// Keep the API 26 attribute call itself off older Toggle and Slider implementations.
export class GlassControlModifier implements AttributeModifier<ToggleAttribute | SliderAttribute> {
  private readonly enabled: boolean;

  constructor(enabled: boolean) {
    this.enabled = enabled;
  }

  applyNormalAttribute(instance: ToggleAttribute | SliderAttribute): void {
    if (!GLASS_CAPS.systemMaterial || typeof instance.systemMaterial !== 'function') return;
    if (deviceInfo.apiAvailable('26.0.0')) {
      // A Slider needs an explicit material to re-enable its preset after Material.empty.
      instance.systemMaterial(nativePopupMaterial(this.enabled));
    }
  }
}

export function nativeMenuOptions(isDark: boolean, enabled: boolean, onDisappear?: () => void,
  style: NativeMaterialStyle = 'default'): MenuOptions {
  const material = nativePopupMaterial(enabled, style);
  const solid = !enabled || (style === 'thick' && material === undefined);
  return {
    systemMaterial: material,
    backgroundColor: solid ? getTheme(isDark).surfaceSolid : undefined,
    backgroundBlurStyle: solid ? BlurStyle.NONE : undefined,
    onDisappear: onDisappear
  };
}

export function nativeDialogOptions(isDark: boolean, enabled: boolean, options: NativeDialogOptions): NativeDialogOptions {
  if (enabled) return options;
  options.backgroundColor = getTheme(isDark).surfaceSolid;
  options.backgroundBlurStyle = BlurStyle.NONE;
  if (!GLASS_CAPS.systemMaterial) return options;
  if (deviceInfo.apiAvailable('26.0.0')) {
    options.systemMaterial = nativePopupMaterial(false);
  }
  return options;
}

export function nativeToastOptions(message: string, isDark: boolean, enabled: boolean): promptAction.ShowToastOptions {
  if (enabled) return { message: message };
  return {
    message: message,
    systemMaterial: nativePopupMaterial(false),
    backgroundColor: getTheme(isDark).surfaceSolid,
    textColor: getTheme(isDark).text,
    backgroundBlurStyle: BlurStyle.NONE
  };
}

export class AppSpacing {
  static readonly page: number = 20;
  static readonly card: number = 16;
  static readonly gap: number = 14;
  static readonly radiusLg: number = 24;
  static readonly radius: number = 16;
  static readonly radiusSm: number = 12;
}
