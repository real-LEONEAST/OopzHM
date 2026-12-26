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
  readonly immersive: boolean;

  constructor(
    width: number = 0, height: number = 0, system: WindowInsets = EMPTY_INSETS,
    navigationIndicator: WindowInsets = EMPTY_INSETS, cutout: WindowInsets = EMPTY_INSETS,
    keyboard: WindowInsets = EMPTY_INSETS, titleButtons: window.TitleButtonRect = EMPTY_TITLE_BUTTONS,
    captionMerged: boolean = false, immersive: boolean = false
  ) {
    this.width = width;
    this.height = height;
    this.system = system;
    this.navigationIndicator = navigationIndicator;
    this.cutout = cutout;
    this.keyboard = keyboard;
    this.titleButtons = titleButtons;
    this.captionMerged = captionMerged;
    this.immersive = immersive;
  }

  // layout* is already reserved by ArkUI. Only the remaining content* belongs in padding.
  get contentLeft(): number {
    return Math.max(this.system.left, this.navigationIndicator.left, this.cutout.left) - this.layoutLeft;
  }

  get contentRight(): number {
    return Math.max(this.system.right, this.navigationIndicator.right, this.cutout.right) - this.layoutRight;
  }

  get contentTop(): number {
    return Math.max(this.system.top, this.navigationIndicator.top, this.cutout.top) - this.layoutTop;
  }

  get contentBottom(): number {
    // RESIZE already ends the page at the keyboard. Never stack the gesture inset on top of it.
    const edge = Math.max(this.system.bottom, this.navigationIndicator.bottom, this.cutout.bottom);
    return Math.max(0, edge - Math.max(this.layoutBottom, this.keyboard.bottom));
  }

  get layoutLeft(): number {
    return this.immersive ? 0 : Math.max(this.system.left, this.navigationIndicator.left);
  }

  get layoutRight(): number {
    return this.immersive ? 0 : Math.max(this.system.right, this.navigationIndicator.right);
  }

  get layoutTop(): number {
    return this.immersive ? 0 : Math.max(this.system.top, this.navigationIndicator.top);
  }

  get layoutBottom(): number {
    return this.immersive ? 0 : Math.max(this.system.bottom, this.navigationIndicator.bottom);
  }

  get contentWidth(): number {
    return Math.max(0, this.width - this.layoutLeft - this.contentLeft - this.layoutRight - this.contentRight);
  }

  get contentHeight(): number {
    return Math.max(0, this.height - this.layoutTop - this.contentTop -
      Math.max(this.layoutBottom, this.keyboard.bottom) - this.contentBottom);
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
  private immersive: boolean = false;
  private mediaPreview: boolean = false;
  private refreshBars?: () => void;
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

  setImmersive(mainWindow: window.Window): void {
    if (this.mainWindow !== mainWindow) return;
    this.immersive = true;
    this.refresh();
  }

  setMediaPreview(visible: boolean): void {
    if (!this.immersive || visible === this.mediaPreview) return;
    this.mediaPreview = visible;
    this.refreshBars?.();
  }

  systemBarProperties(bg: string, text: string): window.SystemBarProperties {
    const background = this.immersive ? '#00000000' : bg;
    const content = this.mediaPreview ? '#FFFFFFFF' : text;
    return {
      statusBarColor: background, statusBarContentColor: content,
      navigationBarColor: background, navigationBarContentColor: content
    };
  }

  attach(mainWindow: window.Window, refreshBars?: () => void): void {
    if (this.mainWindow === mainWindow) return;
    this.detach();
    this.mainWindow = mainWindow;
    this.refreshBars = refreshBars;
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
    this.immersive = false;
    this.mediaPreview = false;
    this.refreshBars = undefined;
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
    if (type === window.AvoidAreaType.TYPE_CUTOUT) {
      // A camera island can start inside the display. Avoid up to its inner edge,
      // including the gap between the island and the corresponding window edge.
      const top = area.topRect;
      const left = area.leftRect;
      const right = area.rightRect;
      const bottom = area.bottomRect;
      return {
        top: ui.px2vp(top.height > 0 ? Math.max(0, top.top + top.height) : 0),
        left: ui.px2vp(left.width > 0 ? Math.max(0, left.left + left.width) : 0),
        right: ui.px2vp(right.width > 0 ? Math.max(right.width, (this.size?.width ?? 0) - right.left) : 0),
        bottom: ui.px2vp(bottom.height > 0 ? Math.max(bottom.height, (this.size?.height ?? 0) - bottom.top) : 0)
      };
    }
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
        this.titleButtons, this.originalCaptionHeight !== undefined, this.immersive
      ));
    } catch {
      // The UI context can be unavailable before loadContent and during teardown.
    }
  }
}

export const windowSafeArea = new WindowSafeArea();
