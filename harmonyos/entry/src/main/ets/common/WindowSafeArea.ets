import { UIContext, window } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { hasSystemCapability } from './PlatformCompat';

const TAG = 'OopzWindowSafeArea';
const STORAGE_KEY = 'oopzWindowSafeArea';
const WINDOW_SESSION_CAPABILITY = 'SystemCapability.Window.SessionManager';
const AVOID_AREA_TYPES: window.AvoidAreaType[] = [
  window.AvoidAreaType.TYPE_SYSTEM,
  window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR,
  window.AvoidAreaType.TYPE_CUTOUT,
  window.AvoidAreaType.TYPE_KEYBOARD
];

export const DESKTOP_CAPTION_HEIGHT = 40;

interface WindowInsets {
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly left: number;
}

const EMPTY_INSETS: WindowInsets = { top: 0, right: 0, bottom: 0, left: 0 };
const EMPTY_TITLE_BUTTONS: window.TitleButtonRect = { top: 0, right: 0, width: 0, height: 0 };

// All geometry in a published snapshot is in vp.
export class WindowSafeAreaState {
  readonly width: number;
  readonly height: number;
  readonly system: WindowInsets;
  readonly navigationIndicator: WindowInsets;
  readonly cutout: WindowInsets;
  readonly keyboard: WindowInsets;
  readonly titleButtons: window.TitleButtonRect;
  readonly captionMerged: boolean;

  constructor(
    width: number = 0, height: number = 0, system: WindowInsets = EMPTY_INSETS,
    navigationIndicator: WindowInsets = EMPTY_INSETS, cutout: WindowInsets = EMPTY_INSETS,
    keyboard: WindowInsets = EMPTY_INSETS, titleButtons: window.TitleButtonRect = EMPTY_TITLE_BUTTONS,
    captionMerged: boolean = false
  ) {
    this.width = width;
    this.height = height;
    this.system = system;
    this.navigationIndicator = navigationIndicator;
    this.cutout = cutout;
    this.keyboard = keyboard;
    this.titleButtons = titleButtons;
    this.captionMerged = captionMerged;
  }

  // ArkUI handles system and navigation insets. Add the uncovered part of the cutout.
  get contentLeft(): number {
    return Math.max(0, this.cutout.left - this.layoutLeft);
  }

  get contentRight(): number {
    return Math.max(0, this.cutout.right - this.layoutRight);
  }

  get layoutLeft(): number {
    return Math.max(this.system.left, this.navigationIndicator.left);
  }

  get layoutRight(): number {
    return Math.max(this.system.right, this.navigationIndicator.right);
  }

  get layoutTop(): number {
    return Math.max(this.system.top, this.navigationIndicator.top);
  }

  get layoutBottom(): number {
    return Math.max(this.system.bottom, this.navigationIndicator.bottom);
  }

  get contentWidth(): number {
    return Math.max(0, this.width - this.layoutLeft - this.contentLeft - this.layoutRight - this.contentRight);
  }

  get contentHeight(): number {
    return Math.max(0, this.height - this.layoutTop - Math.max(this.layoutBottom, this.keyboard.bottom));
  }

  get captionRight(): number {
    return this.captionMerged && this.titleButtons.width > 0 ? this.titleButtons.right + this.titleButtons.width : 0;
  }

  get captionBottom(): number {
    return this.captionMerged && this.titleButtons.height > 0 ? this.titleButtons.top + this.titleButtons.height : 0;
  }
}

class WindowSafeArea {
  private mainWindow?: window.Window;
  private size?: window.Size;
  private readonly areas: Map<window.AvoidAreaType, window.AvoidArea> = new Map();
  private titleButtons: window.TitleButtonRect = EMPTY_TITLE_BUTTONS;
  private supportsCaption: boolean = false;
  private originalCaptionHeight?: number;
  private readonly unsubscribers: (() => void)[] = [];

  private readonly onAvoidAreaChange = (options: window.AvoidAreaOptions): void => {
    if (!AVOID_AREA_TYPES.includes(options.type)) return;
    this.areas.set(options.type, options.area);
    this.publish();
  };

  private readonly onWindowSizeChange = (size: window.Size): void => {
    this.size = size;
    this.publish();
  };

  private readonly onTitleButtonsChange = (rect: window.TitleButtonRect): void => {
    this.titleButtons = rect;
    this.publish();
  };

  attach(mainWindow: window.Window): void {
    if (this.mainWindow === mainWindow) return;
    this.detach();
    this.mainWindow = mainWindow;
    this.supportsCaption = deviceInfo.deviceType === '2in1' && hasSystemCapability(WINDOW_SESSION_CAPABILITY);
    this.subscribe(() => mainWindow.on('avoidAreaChange', this.onAvoidAreaChange),
      () => mainWindow.off('avoidAreaChange', this.onAvoidAreaChange));
    this.subscribe(() => mainWindow.on('windowSizeChange', this.onWindowSizeChange),
      () => mainWindow.off('windowSizeChange', this.onWindowSizeChange));
    if (this.supportsCaption) {
      this.subscribe(() => mainWindow.on('windowTitleButtonRectChange', this.onTitleButtonsChange),
        () => mainWindow.off('windowTitleButtonRectChange', this.onTitleButtonsChange));
    }
    this.refresh();
  }

  refresh(): void {
    const mainWindow = this.mainWindow;
    if (mainWindow === undefined) return;
    try {
      this.size = mainWindow.getWindowProperties().windowRect;
    } catch {
      // A window can report its initial size through the listener once it is shown.
    }
    for (const type of AVOID_AREA_TYPES) {
      try {
        this.areas.set(type, mainWindow.getWindowAvoidArea(type));
      } catch {
        // Some window modes expose a subset of the avoid areas.
      }
    }
    this.readTitleButtons(mainWindow);
    this.publish();
  }

  setMergedCaption(merged: boolean): void {
    const mainWindow = this.mainWindow;
    if (mainWindow === undefined || !this.supportsCaption ||
      merged === (this.originalCaptionHeight !== undefined)) return;
    if (merged) {
      try {
        this.originalCaptionHeight = mainWindow.getWindowDecorHeight();
        mainWindow.setWindowDecorVisible(false);
        mainWindow.setWindowDecorHeight(DESKTOP_CAPTION_HEIGHT);
      } catch {
        this.restoreCaption(mainWindow);
      }
    } else {
      this.restoreCaption(mainWindow);
    }
    this.readTitleButtons(mainWindow);
    this.publish();
  }

  detach(): void {
    if (this.mainWindow === undefined) return;
    for (const unsubscribe of this.unsubscribers) {
      try {
        unsubscribe();
      } catch {
        // The window may already have been destroyed.
      }
    }
    this.unsubscribers.length = 0;
    this.restoreCaption(this.mainWindow);
    this.mainWindow = undefined;
    this.size = undefined;
    this.areas.clear();
    this.titleButtons = EMPTY_TITLE_BUTTONS;
    this.supportsCaption = false;
    AppStorage.setOrCreate(STORAGE_KEY, new WindowSafeAreaState());
  }

  private subscribe(on: () => void, off: () => void): void {
    try {
      on();
      this.unsubscribers.push(off);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Unable to observe window geometry, code=%{public}d', (error as BusinessError).code);
    }
  }

  private restoreCaption(mainWindow: window.Window): void {
    const originalHeight = this.originalCaptionHeight;
    if (originalHeight === undefined) return;
    this.originalCaptionHeight = undefined;
    try {
      mainWindow.setWindowDecorVisible(true);
      mainWindow.setWindowDecorHeight(originalHeight);
    } catch {
      // The window may no longer have decorations.
    }
  }

  private readTitleButtons(mainWindow: window.Window): void {
    if (!this.supportsCaption) return;
    try {
      // getTitleButtonRect and its event already report coordinates in vp.
      this.titleButtons = mainWindow.getTitleButtonRect();
    } catch {
      // Keep the last rect until the window reports new geometry.
    }
  }

  private insets(type: window.AvoidAreaType, ui: UIContext): WindowInsets {
    const area = this.areas.get(type);
    if (area === undefined) return EMPTY_INSETS;
    return {
      top: ui.px2vp(area.topRect.height),
      right: ui.px2vp(area.rightRect.width),
      bottom: ui.px2vp(area.bottomRect.height),
      left: ui.px2vp(area.leftRect.width)
    };
  }

  private publish(): void {
    try {
      const ui = this.mainWindow?.getUIContext();
      if (ui === undefined) return;
      AppStorage.setOrCreate(STORAGE_KEY, new WindowSafeAreaState(
        ui.px2vp(this.size?.width ?? 0),
        ui.px2vp(this.size?.height ?? 0),
        this.insets(window.AvoidAreaType.TYPE_SYSTEM, ui),
        this.insets(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR, ui),
        this.insets(window.AvoidAreaType.TYPE_CUTOUT, ui),
        this.insets(window.AvoidAreaType.TYPE_KEYBOARD, ui),
        this.titleButtons, this.originalCaptionHeight !== undefined
      ));
    } catch {
      // The UI context can be unavailable before loadContent and during teardown.
    }
  }
}

export const windowSafeArea = new WindowSafeArea();
