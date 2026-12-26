// PC/2in1 window size and position persistence with strict boundary clamping.
// Supports negative coordinates on multi-monitor secondary displays.

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'OopzWindowPrefs';
export const WINDOW_PREF_STORE = 'oopz_window_prefs';

export const DEFAULT_WINDOW_WIDTH = 1280;
export const DEFAULT_WINDOW_HEIGHT = 800;
export const DEFAULT_WINDOW_X = 80;
export const DEFAULT_WINDOW_Y = 60;
export const MIN_WINDOW_WIDTH = 720;
export const MIN_WINDOW_HEIGHT = 520;
export const MAX_WINDOW_WIDTH = 3840;
export const MAX_WINDOW_HEIGHT = 2160;
const MAX_UNKNOWN_SCREEN_COORD = 16384;

export interface WindowBounds {
  width: number;
  height: number;
  x: number;
  y: number;
}

export interface WindowLimitsConfig {
  minWidth?: number;
  minHeight?: number;
  maxWidth?: number;
  maxHeight?: number;
  screenX?: number;
  screenY?: number;
  screenWidth?: number;
  screenHeight?: number;
}

export interface WindowPrefsStorage {
  getNumber(key: string, fallback: number): Promise<number>;
  putNumber(key: string, value: number): Promise<void>;
  flush(): Promise<void>;
}

const KEY_WIDTH = 'win_width';
const KEY_HEIGHT = 'win_height';
const KEY_X = 'win_x';
const KEY_Y = 'win_y';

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

export function createDefaultWindowBounds(): WindowBounds {
  return {
    width: DEFAULT_WINDOW_WIDTH,
    height: DEFAULT_WINDOW_HEIGHT,
    x: DEFAULT_WINDOW_X,
    y: DEFAULT_WINDOW_Y
  };
}

export function clampWindowBounds(
  raw: Partial<WindowBounds>,
  limits?: WindowLimitsConfig
): WindowBounds {
  const minW = sanitizeLimit(limits?.minWidth, MIN_WINDOW_WIDTH, 320);
  const minH = sanitizeLimit(limits?.minHeight, MIN_WINDOW_HEIGHT, 240);
  const rawMaxW = sanitizeLimit(limits?.maxWidth, MAX_WINDOW_WIDTH, minW);
  const rawMaxH = sanitizeLimit(limits?.maxHeight, MAX_WINDOW_HEIGHT, minH);

  const hasScreenW = limits?.screenWidth !== undefined && Number.isFinite(limits.screenWidth) && limits.screenWidth > 0;
  const hasScreenH = limits?.screenHeight !== undefined && Number.isFinite(limits.screenHeight) && limits.screenHeight > 0;
  const screenW = hasScreenW ? Math.round(limits!.screenWidth as number) : 0;
  const screenH = hasScreenH ? Math.round(limits!.screenHeight as number) : 0;

  const maxW = hasScreenW ? Math.max(minW, Math.min(rawMaxW, screenW)) : Math.max(minW, rawMaxW);
  const maxH = hasScreenH ? Math.max(minH, Math.min(rawMaxH, screenH)) : Math.max(minH, rawMaxH);

  const defaultW = clampInt(DEFAULT_WINDOW_WIDTH, minW, maxW, minW);
  const defaultH = clampInt(DEFAULT_WINDOW_HEIGHT, minH, maxH, minH);
  const width = clampInt(raw.width ?? defaultW, minW, maxW, defaultW);
  const height = clampInt(raw.height ?? defaultH, minH, maxH, defaultH);

  const hasScreenX = limits?.screenX !== undefined && Number.isFinite(limits.screenX);
  const hasScreenY = limits?.screenY !== undefined && Number.isFinite(limits.screenY);

  // Allow negative coordinates for secondary monitors placed left/above the primary display.
  const minX = hasScreenX
    ? Math.round(limits!.screenX as number)
    : (hasScreenW ? -screenW : -MAX_UNKNOWN_SCREEN_COORD);
  const minY = hasScreenY
    ? Math.round(limits!.screenY as number)
    : (hasScreenH ? -screenH : -MAX_UNKNOWN_SCREEN_COORD);
  const maxX = hasScreenW
    ? (hasScreenX ? Math.round(limits!.screenX as number) : 0) + Math.max(0, screenW - width)
    : MAX_UNKNOWN_SCREEN_COORD;
  const maxY = hasScreenH
    ? (hasScreenY ? Math.round(limits!.screenY as number) : 0) + Math.max(0, screenH - height)
    : MAX_UNKNOWN_SCREEN_COORD;

  const safeMaxX = Math.max(minX, maxX);
  const safeMaxY = Math.max(minY, maxY);

  const defaultX = clampInt(DEFAULT_WINDOW_X, minX, safeMaxX, minX);
  const defaultY = clampInt(DEFAULT_WINDOW_Y, minY, safeMaxY, minY);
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

  async load(limits?: WindowLimitsConfig): Promise<WindowBounds> {
    const defaults = createDefaultWindowBounds();
    const raw: WindowBounds = {
      width: await this.storage.getNumber(KEY_WIDTH, defaults.width),
      height: await this.storage.getNumber(KEY_HEIGHT, defaults.height),
      x: await this.storage.getNumber(KEY_X, defaults.x),
      y: await this.storage.getNumber(KEY_Y, defaults.y)
    };
    return clampWindowBounds(raw, limits);
  }

  async save(bounds: Partial<WindowBounds>, limits?: WindowLimitsConfig): Promise<WindowBounds> {
    const safe = clampWindowBounds(bounds, limits);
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
    const minW = sanitizeLimit(limits?.minWidth, MIN_WINDOW_WIDTH, 320);
    const minH = sanitizeLimit(limits?.minHeight, MIN_WINDOW_HEIGHT, 240);
    const maxW = Math.max(minW, sanitizeLimit(limits?.maxWidth, MAX_WINDOW_WIDTH, minW));
    const maxH = Math.max(minH, sanitizeLimit(limits?.maxHeight, MAX_WINDOW_HEIGHT, minH));
    try {
      await mainWindow.setWindowLimits({
        minWidth: minW,
        minHeight: minH,
        maxWidth: maxW,
        maxHeight: maxH
      });
    } catch (error) {
      hilog.warn(0x0, TAG, 'setWindowLimits failed: %{public}s', (error as Error).message);
    }
    const target = await this.load(limits);
    try {
      await mainWindow.resize(target.width, target.height);
      await mainWindow.moveWindowTo(target.x, target.y);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Unable to restore window bounds: %{public}s', (error as Error).message);
    }
    return target;
  }
}
