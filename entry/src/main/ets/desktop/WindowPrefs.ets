// PC/2in1 window bounds persistence. All persisted and window-API values are in px.
// Supports negative coordinates on multi-monitor secondary displays.

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'OopzWindowPrefs';
export const WINDOW_PREF_STORE = 'oopz_window_prefs';
export const WINDOW_PREFS_SCHEMA_VERSION = 2;

export const MIN_WINDOW_WIDTH_VP = 720;
export const MIN_WINDOW_HEIGHT_VP = 520;
export const MAX_WINDOW_WIDTH_PX = 3840;
export const MAX_WINDOW_HEIGHT_PX = 2160;
const MAX_UNKNOWN_SCREEN_COORD = 16384;

export interface WindowBounds {
  width: number;
  height: number;
  x: number;
  y: number;
}

export interface WindowLimitsConfig {
  minWidthPx?: number;
  minHeightPx?: number;
  maxWidthPx?: number;
  maxHeightPx?: number;
  screenX?: number;
  screenY?: number;
  screenWidthPx?: number;
  screenHeightPx?: number;
}

export interface WindowPrefsStorage {
  getNumber(key: string, fallback: number): Promise<number>;
  putNumber(key: string, value: number): Promise<void>;
  deleteNumber(key: string): Promise<void>;
  flush(): Promise<void>;
}

interface ResolvedWindowLimits {
  readonly minW: number;
  readonly minH: number;
  readonly maxW: number;
  readonly maxH: number;
  readonly screenW: number;
  readonly screenH: number;
  readonly hasScreenW: boolean;
  readonly hasScreenH: boolean;
  readonly screenX: number;
  readonly screenY: number;
  readonly hasScreenX: boolean;
  readonly hasScreenY: boolean;
}

const KEY_SCHEMA_VERSION = 'win_schema_version';
const KEY_WIDTH = 'win_width';
const KEY_HEIGHT = 'win_height';
const KEY_X = 'win_x';
const KEY_Y = 'win_y';
const PREF_KEYS: string[] = [KEY_SCHEMA_VERSION, KEY_WIDTH, KEY_HEIGHT, KEY_X, KEY_Y];

export function vpToPx(vp: number, densityPixels: number): number {
  const safeVp = Number.isFinite(vp) && vp > 0 ? vp : 0;
  const density = Number.isFinite(densityPixels) && densityPixels > 0 ? densityPixels : 1;
  return Math.max(1, Math.round(safeVp * density));
}

export function createDesktopWindowLimits(
  screenWidthPx?: number,
  screenHeightPx?: number,
  densityPixels?: number,
  screenX?: number,
  screenY?: number
): WindowLimitsConfig {
  const density = densityPixels !== undefined && Number.isFinite(densityPixels) && densityPixels > 0 ? densityPixels : 1;
  return {
    minWidthPx: vpToPx(MIN_WINDOW_WIDTH_VP, density),
    minHeightPx: vpToPx(MIN_WINDOW_HEIGHT_VP, density),
    maxWidthPx: MAX_WINDOW_WIDTH_PX,
    maxHeightPx: MAX_WINDOW_HEIGHT_PX,
    screenX: screenX,
    screenY: screenY,
    screenWidthPx: screenWidthPx,
    screenHeightPx: screenHeightPx
  };
}

function sanitizeLimit(value: number | undefined, fallback: number, floor: number): number {
  if (value === undefined || !Number.isFinite(value)) return fallback;
  const rounded = Math.round(value);
  return rounded < floor ? floor : rounded;
}

function clampInt(value: number, min: number, max: number, fallback: number): number {
  if (!Number.isFinite(value)) return fallback;
  const rounded = Math.round(value);
  if (rounded < min) return min;
  if (rounded > max) return max;
  return rounded;
}

function resolveWindowLimits(limits?: WindowLimitsConfig): ResolvedWindowLimits {
  const defaultDensity = 1;
  let minW = sanitizeLimit(limits?.minWidthPx, vpToPx(MIN_WINDOW_WIDTH_VP, defaultDensity), 320);
  let minH = sanitizeLimit(limits?.minHeightPx, vpToPx(MIN_WINDOW_HEIGHT_VP, defaultDensity), 240);
  const rawMaxW = sanitizeLimit(limits?.maxWidthPx, MAX_WINDOW_WIDTH_PX, minW);
  const rawMaxH = sanitizeLimit(limits?.maxHeightPx, MAX_WINDOW_HEIGHT_PX, minH);

  const rawScreenW = limits?.screenWidthPx;
  const rawScreenH = limits?.screenHeightPx;
  const hasScreenW = rawScreenW !== undefined && Number.isFinite(rawScreenW) && rawScreenW > 0;
  const hasScreenH = rawScreenH !== undefined && Number.isFinite(rawScreenH) && rawScreenH > 0;
  const screenW = hasScreenW ? Math.round(rawScreenW) : 0;
  const screenH = hasScreenH ? Math.round(rawScreenH) : 0;

  let maxW = hasScreenW ? Math.min(rawMaxW, screenW) : rawMaxW;
  let maxH = hasScreenH ? Math.min(rawMaxH, screenH) : rawMaxH;
  maxW = Math.max(1, maxW);
  maxH = Math.max(1, maxH);
  minW = Math.min(minW, maxW);
  minH = Math.min(minH, maxH);

  const rawScreenX = limits?.screenX;
  const rawScreenY = limits?.screenY;
  const hasScreenX = rawScreenX !== undefined && Number.isFinite(rawScreenX);
  const hasScreenY = rawScreenY !== undefined && Number.isFinite(rawScreenY);
  const screenX = hasScreenX ? Math.round(rawScreenX) : 0;
  const screenY = hasScreenY ? Math.round(rawScreenY) : 0;

  return {
    minW: minW,
    minH: minH,
    maxW: maxW,
    maxH: maxH,
    screenW: screenW,
    screenH: screenH,
    hasScreenW: hasScreenW,
    hasScreenH: hasScreenH,
    screenX: screenX,
    screenY: screenY,
    hasScreenX: hasScreenX,
    hasScreenY: hasScreenY
  };
}

export function clampWindowBounds(
  raw: Partial<WindowBounds>,
  limits?: WindowLimitsConfig
): WindowBounds {
  const resolved = resolveWindowLimits(limits);
  const defaultW = clampInt(resolved.minW, resolved.minW, resolved.maxW, resolved.minW);
  const defaultH = clampInt(resolved.minH, resolved.minH, resolved.maxH, resolved.minH);
  const width = clampInt(raw.width ?? defaultW, resolved.minW, resolved.maxW, defaultW);
  const height = clampInt(raw.height ?? defaultH, resolved.minH, resolved.maxH, defaultH);

  // Allow negative coordinates for secondary monitors placed left/above the primary display.
  const minX = resolved.hasScreenX
    ? resolved.screenX
    : (resolved.hasScreenW ? -resolved.screenW : -MAX_UNKNOWN_SCREEN_COORD);
  const minY = resolved.hasScreenY
    ? resolved.screenY
    : (resolved.hasScreenH ? -resolved.screenH : -MAX_UNKNOWN_SCREEN_COORD);
  const maxX = resolved.hasScreenW
    ? (resolved.hasScreenX ? resolved.screenX : 0) + Math.max(0, resolved.screenW - width)
    : MAX_UNKNOWN_SCREEN_COORD;
  const maxY = resolved.hasScreenH
    ? (resolved.hasScreenY ? resolved.screenY : 0) + Math.max(0, resolved.screenH - height)
    : MAX_UNKNOWN_SCREEN_COORD;

  const safeMaxX = Math.max(minX, maxX);
  const safeMaxY = Math.max(minY, maxY);
  const defaultX = clampInt(0, minX, safeMaxX, minX);
  const defaultY = clampInt(0, minY, safeMaxY, minY);
  const x = clampInt(raw.x ?? defaultX, minX, safeMaxX, defaultX);
  const y = clampInt(raw.y ?? defaultY, minY, safeMaxY, defaultY);

  return { width: width, height: height, x: x, y: y };
}

export class MemoryWindowPrefsStorage implements WindowPrefsStorage {
  private readonly values: Map<string, number> = new Map<string, number>();

  async getNumber(key: string, fallback: number): Promise<number> {
    return this.values.has(key) ? (this.values.get(key) as number) : fallback;
  }

  async putNumber(key: string, value: number): Promise<void> {
    this.values.set(key, value);
  }

  async deleteNumber(key: string): Promise<void> {
    this.values.delete(key);
  }

  async flush(): Promise<void> {
    // In-memory store commits synchronously.
  }
}

class PreferencesWindowStorage implements WindowPrefsStorage {
  private readonly context: common.UIAbilityContext;
  private cached?: Promise<preferences.Preferences>;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private open(): Promise<preferences.Preferences> {
    if (this.cached === undefined) {
      try {
        this.cached = preferences.getPreferences(this.context, WINDOW_PREF_STORE);
      } catch (error) {
        return Promise.reject(error as Error);
      }
    }
    return this.cached;
  }

  async getNumber(key: string, fallback: number): Promise<number> {
    try {
      const store = await this.open();
      const val = await store.get(key, fallback);
      return typeof val === 'number' && Number.isFinite(val) ? val : fallback;
    } catch {
      return fallback;
    }
  }

  async putNumber(key: string, value: number): Promise<void> {
    try {
      const store = await this.open();
      await store.put(key, value);
    } catch {
      hilog.warn(0x0, TAG, 'Unable to save window pref key=%{public}s', key);
    }
  }

  async deleteNumber(key: string): Promise<void> {
    try {
      const store = await this.open();
      await store.delete(key);
    } catch {
      hilog.warn(0x0, TAG, 'Unable to delete window pref key=%{public}s', key);
    }
  }

  async flush(): Promise<void> {
    try {
      const store = await this.open();
      await store.flush();
    } catch {
      hilog.warn(0x0, TAG, 'Unable to flush window prefs');
    }
  }
}

export function createPreferencesWindowStorage(context: common.UIAbilityContext): WindowPrefsStorage {
  return new PreferencesWindowStorage(context);
}

export class WindowPrefsManager {
  private storage: WindowPrefsStorage;

  constructor(storage?: WindowPrefsStorage) {
    this.storage = storage ?? new MemoryWindowPrefsStorage();
  }

  bind(context: common.UIAbilityContext): void {
    this.storage = createPreferencesWindowStorage(context);
  }

  private async clearStoredBounds(): Promise<void> {
    for (let i = 0; i < PREF_KEYS.length; i++) {
      await this.storage.deleteNumber(PREF_KEYS[i]);
    }
    await this.storage.flush();
  }

  async load(limits?: WindowLimitsConfig): Promise<WindowBounds | undefined> {
    const schema = await this.storage.getNumber(KEY_SCHEMA_VERSION, 0);
    const width = await this.storage.getNumber(KEY_WIDTH, Number.NaN);
    const height = await this.storage.getNumber(KEY_HEIGHT, Number.NaN);
    const x = await this.storage.getNumber(KEY_X, Number.NaN);
    const y = await this.storage.getNumber(KEY_Y, Number.NaN);
    const resolved = resolveWindowLimits(limits);
    const valid = schema === WINDOW_PREFS_SCHEMA_VERSION &&
      Number.isFinite(width) && Number.isFinite(height) &&
      Number.isFinite(x) && Number.isFinite(y) &&
      width >= resolved.minW && height >= resolved.minH;
    if (!valid) {
      await this.clearStoredBounds();
      return undefined;
    }
    return clampWindowBounds({ width: width, height: height, x: x, y: y }, limits);
  }

  async save(bounds: WindowBounds, limits?: WindowLimitsConfig): Promise<WindowBounds> {
    const safe = clampWindowBounds(bounds, limits);
    await this.storage.putNumber(KEY_SCHEMA_VERSION, WINDOW_PREFS_SCHEMA_VERSION);
    await this.storage.putNumber(KEY_WIDTH, safe.width);
    await this.storage.putNumber(KEY_HEIGHT, safe.height);
    await this.storage.putNumber(KEY_X, safe.x);
    await this.storage.putNumber(KEY_Y, safe.y);
    await this.storage.flush();
    return safe;
  }

  async saveFromWindow(mainWindow: window.Window, limits?: WindowLimitsConfig): Promise<WindowBounds | undefined> {
    if (deviceInfo.deviceType !== '2in1') return undefined;
    try {
      const rect = mainWindow.getWindowProperties().windowRect;
      if (!Number.isFinite(rect.width) || !Number.isFinite(rect.height) ||
        !Number.isFinite(rect.left) || !Number.isFinite(rect.top) ||
        rect.width <= 0 || rect.height <= 0) {
        return undefined;
      }
      return await this.save({
        width: rect.width,
        height: rect.height,
        x: rect.left,
        y: rect.top
      }, limits);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Unable to read window rect: %{public}s', (error as Error).message);
      return undefined;
    }
  }

  async applyToWindow(mainWindow: window.Window, limits?: WindowLimitsConfig): Promise<WindowBounds | undefined> {
    if (deviceInfo.deviceType !== '2in1') return undefined;
    const resolved = resolveWindowLimits(limits);
    try {
      await mainWindow.setWindowLimits({
        minWidth: resolved.minW,
        minHeight: resolved.minH,
        maxWidth: resolved.maxW,
        maxHeight: resolved.maxH
      });
    } catch (error) {
      hilog.warn(0x0, TAG, 'setWindowLimits failed: %{public}s', (error as Error).message);
    }
    const target = await this.load(limits);
    if (target === undefined) return undefined;
    try {
      await mainWindow.resize(target.width, target.height);
      await mainWindow.moveWindowTo(target.x, target.y);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Unable to restore window bounds: %{public}s', (error as Error).message);
    }
    return target;
  }
}
