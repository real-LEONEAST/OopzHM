import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { display, KeyboardAvoidMode, window } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { IS_MATE90_EMULATOR } from '../common/BuildFlags';
import { hasSystemCapability, supportsApi } from '../common/PlatformCompat';
import {
  CallContinuationCoordinator,
  CONTINUATION_RESULT_AGREE,
  CONTINUATION_RESULT_MISMATCH,
  CONTINUATION_WANT_KEY,
  KEY_ACTIVE_AREA_ID,
  KEY_ACTIVE_CHANNEL_ID,
  KEY_ACTIVE_CHANNEL_NAME,
  KEY_ACTIVE_TEXT_CHANNEL_ID,
  KEY_CALL_ACTIVE,
  KEY_CALL_MUTED,
  KEY_CALL_SPEAKER_MUTED,
  parseContinuationWantParam
} from '../common/CallContinuation';
import { getTheme } from '../common/Theme';
import { windowSafeArea } from '../common/WindowSafeArea';
import { PcTrayManager } from '../desktop/PcTrayManager';
import { createDesktopWindowLimits, WindowLimitsConfig, WindowPrefsManager } from '../desktop/WindowPrefs';
import { AppStore } from '../store/AppStore';
import { CallLiveView } from '../voice/CallLiveView';
import { VoiceSessionController } from '../voice/VoiceSessionController';

const LOG_TAG = 'OopzVoiceTest';

export default class EntryAbility extends UIAbility {
  private page = 'pages/NativeVoice';
  private mainWindow?: window.Window;
  private windowStage?: window.WindowStage;
  private contentLoaded: boolean = false;
  private unsubscribeTheme?: () => void;
  private readonly windowPrefs = new WindowPrefsManager();
  private windowBoundsSaveTimer: number = -1;
  private observingWindowBounds: boolean = false;
  private windowBoundsAdjusted: boolean = false;

  private desktopWindowLimits(): WindowLimitsConfig {
    try {
      const currentDisplay = display.getDefaultDisplaySync();
      return createDesktopWindowLimits(currentDisplay.width, currentDisplay.height, currentDisplay.densityPixels);
    } catch {
      return createDesktopWindowLimits();
    }
  }

  private scheduleWindowBoundsSave(): void {
    if (this.windowBoundsSaveTimer >= 0) clearTimeout(this.windowBoundsSaveTimer);
    this.windowBoundsSaveTimer = setTimeout(() => {
      this.windowBoundsSaveTimer = -1;
      this.flushWindowBoundsSave().catch(() => {});
    }, 500);
  }

  private async flushWindowBoundsSave(): Promise<void> {
    if (deviceInfo.deviceType !== '2in1' || this.mainWindow === undefined || !this.windowBoundsAdjusted) return;
    const saved = await this.windowPrefs.saveFromWindow(this.mainWindow, this.desktopWindowLimits());
    if (saved !== undefined) this.windowBoundsAdjusted = false;
  }

  private readonly onMainWindowRectChange = (options: window.RectChangeOptions): void => {
    if (deviceInfo.deviceType !== '2in1' || this.mainWindow === undefined) return;
    const reason = options.reason;
    if (reason !== window.RectChangeReason.MOVE && reason !== window.RectChangeReason.DRAG &&
      reason !== window.RectChangeReason.DRAG_END) return;
    this.windowBoundsAdjusted = true;
    this.scheduleWindowBoundsSave();
  };
  private readonly onWindowStageEvent = (event: window.WindowStageEventType): void => {
    hilog.info(0x0, LOG_TAG, 'Window stage event: %{public}d', event);
    if (event === window.WindowStageEventType.SHOWN) windowSafeArea.refresh();
    if (deviceInfo.deviceType === '2in1') {
      if (event === window.WindowStageEventType.SHOWN) this.setForeground(true);
      if (event === window.WindowStageEventType.HIDDEN) this.setForeground(false);
    }
  };

  private syncThemeColors(systemColorMode?: ConfigurationConstant.ColorMode): void {
    if (systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT ||
      systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      AppStore.get().updateSystemTheme(systemColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  private applyWindowTheme(isDark: boolean): void {
    const mainWindow = this.mainWindow;
    if (mainWindow === undefined) return;

    const theme = getTheme(isDark);
    if (this.contentLoaded) {
      try {
        mainWindow.setWindowBackgroundColor(theme.bg);
      } catch (error) {
        hilog.warn(0x0, LOG_TAG, 'Unable to update window background, code=%{public}d', (error as BusinessError).code);
      }
    }
    if (deviceInfo.deviceType === '2in1') {
      if (this.contentLoaded && deviceInfo.sdkApiVersion >= 14 &&
        hasSystemCapability('SystemCapability.Window.SessionManager')) {
        try {
          mainWindow.setDecorButtonStyle({
            colorMode: isDark ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
              ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
          });
        } catch (error) {
          hilog.warn(0x0, LOG_TAG, 'Unable to update caption buttons, code=%{public}d', (error as BusinessError).code);
        }
      }
      return;
    }
    const bars = windowSafeArea.systemBarProperties(theme.bg, '#FF' + theme.text.slice(1));
    try {
      mainWindow.setWindowSystemBarProperties(bars).catch((error: BusinessError) => {
        hilog.warn(0x0, LOG_TAG, 'Unable to update system bars, code=%{public}d', error.code);
      });
    } catch (error) {
      hilog.warn(0x0, LOG_TAG, 'Unable to update system bars, code=%{public}d', (error as BusinessError).code);
    }
  }

  // Probe once per desktop stage, off the first-paint path. Never load the HDS
  // module on older hosts or let its availability change the navigation tree.
  private async reportDesktopMaterial(): Promise<void> {
    if (!supportsApi(23, 'SystemCapability.UIDesign.HDSComponent.Core')) return;
    try {
      const probe = await import('../desktop/DesktopMaterial');
      hilog.info(0x0, LOG_TAG, 'Desktop HDS IMMERSIVE=%{public}d', probe.supportsImmersive() ? 1 : 0);
    } catch {
      hilog.debug(0x0, LOG_TAG, 'Desktop HDS material probe unavailable');
    }
  }

  private initContinuationDefaults(): void {
    CallContinuationCoordinator.get().setDeviceType(deviceInfo.deviceType);
    if (!AppStorage.has(KEY_ACTIVE_AREA_ID)) AppStorage.setOrCreate<string>(KEY_ACTIVE_AREA_ID, '');
    if (!AppStorage.has(KEY_ACTIVE_CHANNEL_ID)) AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_ID, '');
    if (!AppStorage.has(KEY_ACTIVE_CHANNEL_NAME)) AppStorage.setOrCreate<string>(KEY_ACTIVE_CHANNEL_NAME, '');
    if (!AppStorage.has(KEY_ACTIVE_TEXT_CHANNEL_ID)) AppStorage.setOrCreate<string>(KEY_ACTIVE_TEXT_CHANNEL_ID, '');
    if (!AppStorage.has(KEY_CALL_ACTIVE)) AppStorage.setOrCreate<boolean>(KEY_CALL_ACTIVE, false);
    if (!AppStorage.has(KEY_CALL_MUTED)) AppStorage.setOrCreate<boolean>(KEY_CALL_MUTED, false);
    if (!AppStorage.has(KEY_CALL_SPEAKER_MUTED)) AppStorage.setOrCreate<boolean>(KEY_CALL_SPEAKER_MUTED, false);
  }

  private handleContinuationLaunch(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (launchParam.launchReason !== AbilityConstant.LaunchReason.CONTINUATION) return;
    // HarmonyOS adds its own metadata to the launch Want. Only the application envelope
    // crosses this boundary. The parser still rejects any extra/secret fields in its JSON.
    const envelope: Record<string, Object> = {};
    const raw = want.parameters?.[CONTINUATION_WANT_KEY];
    if (raw !== undefined) envelope[CONTINUATION_WANT_KEY] = raw;
    const parsed = parseContinuationWantParam(envelope);
    if (!parsed.ok || parsed.payload === undefined) {
      hilog.warn(0x0, LOG_TAG, 'Continuation restore failed reason=%{public}s',
        parsed.reason ?? 'unknown');
      CallContinuationCoordinator.get().reportRestoreFailure();
      return;
    }
    const stored = CallContinuationCoordinator.get().storePendingContinuation(parsed.payload);
    hilog.info(0x0, LOG_TAG, 'Continuation restore inCall=%{public}d stored=%{public}d',
      parsed.payload.inCall ? 1 : 0, stored ? 1 : 0);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.syncThemeColors(this.context.config.colorMode);
    this.initContinuationDefaults();
    this.handleContinuationLaunch(want, launchParam);
    if (!IS_MATE90_EMULATOR || launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION) return;
    const params = want.parameters;
    AppStorage.setOrCreate<boolean>('oopzNativeSelfTest', params?.['oopzSelfTest'] === 'yes');
    AppStorage.setOrCreate<string>('oopzAutoPhone', String(params?.['oopzPhone'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoPass', String(params?.['oopzPass'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoJwt', String(params?.['oopzJwt'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoPerson', String(params?.['oopzPerson'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoDevice', String(params?.['oopzDevice'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoArea', String(params?.['oopzArea'] ?? ''));
    AppStorage.setOrCreate<string>('oopzAutoChannel', String(params?.['oopzChannel'] ?? ''));
    const lab = String(params?.['oopzAudioLab'] ?? '');
    AppStorage.setOrCreate<boolean>('oopzIndexLab', lab === 'index-local');
    AppStorage.setOrCreate<boolean>('oopzWebLabQuiet', params?.['oopzWebQuiet'] === 'yes');
    if (lab === 'index-local') {
      this.page = 'pages/Index';
    } else if (lab === 'native') {
      this.page = 'pages/AudioLab';
    } else if (lab === 'web-standard' || lab === 'web-active' || lab === 'web-voip' || lab === 'web-native-mic') {
      this.page = 'pages/WebAudioLab';
      AppStorage.setOrCreate<string>('oopzWebLabMode', lab);
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.syncThemeColors(newConfig.colorMode);
    windowSafeArea.refresh();
  }

  onForeground(): void {
    windowSafeArea.refresh();
    this.setForeground(true);
  }

  onBackground(): void {
    this.setForeground(false);
  }

  private setForeground(foreground: boolean): void {
    AppStore.get().setForeground(foreground);
    VoiceSessionController.get().setForeground(foreground);
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult | Promise<AbilityConstant.OnContinueResult> {
    const voice = VoiceSessionController.get();
    const coordinator = CallContinuationCoordinator.get();
    if (voice.isTransitioning() || coordinator.peekPendingContinuation() !== undefined) {
      hilog.info(0x0, LOG_TAG, 'Continuation onContinue rejected during room transition');
      return AbilityConstant.OnContinueResult.REJECT;
    }
    coordinator.setDeviceType(deviceInfo.deviceType);
    const code = coordinator.handleSourceContinue(wantParam);
    if (code === CONTINUATION_RESULT_AGREE) {
      // Snapshot and validate first. No later window lifecycle event is required to stop the call.
      if (!AppStorage.get<boolean>(KEY_CALL_ACTIVE)) return AbilityConstant.OnContinueResult.AGREE;
      const released = voice.handOff();
      if (supportsApi(18)) {
        return released.then((ready: boolean): AbilityConstant.OnContinueResult => {
          hilog.info(0x0, LOG_TAG, 'Continuation source released=%{public}d', ready ? 1 : 0);
          return ready ? AbilityConstant.OnContinueResult.AGREE : AbilityConstant.OnContinueResult.REJECT;
        });
      }
      // API 13–17 only accepts synchronous results. RTC leave is already dispatched.
      hilog.info(0x0, LOG_TAG, 'Continuation onContinue agreed after local RTC leave request');
      return AbilityConstant.OnContinueResult.AGREE;
    }
    if (code === CONTINUATION_RESULT_MISMATCH) {
      hilog.warn(0x0, LOG_TAG, 'Continuation rejected: version mismatch');
      return AbilityConstant.OnContinueResult.MISMATCH;
    }
    hilog.info(0x0, LOG_TAG, 'Continuation rejected: no eligible active context');
    return AbilityConstant.OnContinueResult.REJECT;
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.handleContinuationLaunch(want, launchParam);
    PcTrayManager.get().showMainWindow().catch(() => {});
  }

  onWindowStageRestore(windowStage: window.WindowStage): void {
    if (this.windowStage === windowStage) {
      windowSafeArea.refresh();
      return;
    }
    // SUPPORT_CONTINUE_PAGE_STACK_KEY is set to false, so cold restore mounts NativeVoice cleanly.
    this.onWindowStageCreate(windowStage);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    CallContinuationCoordinator.get().setRestoreHandler(undefined);
    if (this.windowStage !== undefined) {
      try {
        this.windowStage.off('windowStageEvent', this.onWindowStageEvent);
      } catch {
        // The previous stage may already be closed.
      }
    }
    this.windowStage = windowStage;
    this.contentLoaded = false;
    try {
      this.mainWindow = windowStage.getMainWindowSync();
      windowSafeArea.attach(this.mainWindow, () => this.applyWindowTheme(AppStorage.get<boolean>('oopzIsDark') ?? true));
      if (deviceInfo.deviceType === '2in1') {
        this.windowPrefs.bind(this.context);
        this.windowBoundsAdjusted = false;
        this.windowPrefs.applyToWindow(this.mainWindow, this.desktopWindowLimits()).catch(() => {});
        try {
          if (this.observingWindowBounds) this.mainWindow.off('windowRectChange', this.onMainWindowRectChange);
          this.mainWindow.on('windowRectChange', this.onMainWindowRectChange);
          this.observingWindowBounds = true;
        } catch {
          this.observingWindowBounds = false;
        }
      }
    } catch {
      this.mainWindow = undefined;
    }
    const store = AppStore.get();
    this.unsubscribeTheme?.();
    this.unsubscribeTheme = store.subscribeTheme((isDark: boolean) => { this.applyWindowTheme(isDark); });
    try {
      windowStage.off('windowStageEvent', this.onWindowStageEvent);
    } catch {
      // No prior listener on this stage.
    }
    try {
      windowStage.on('windowStageEvent', this.onWindowStageEvent);
    } catch (error) {
      hilog.warn(0x0, LOG_TAG, 'Unable to observe the window stage, code=%{public}d', (error as BusinessError).code);
    }
    PcTrayManager.get().init(this.context, windowStage).catch(() => {});
    this.loadWindowContent(windowStage, store).catch((error: BusinessError) => {
      hilog.error(0x0, LOG_TAG, 'Unable to load the test page, code=%{public}d', error.code);
    });
  }

  private async loadWindowContent(windowStage: window.WindowStage, store: AppStore): Promise<void> {
    await store.loadUiPrefs(this.context);
    if (this.windowStage !== windowStage) return;
    const nativePage = this.page === 'pages/NativeVoice';
    if (nativePage) {
      const mainWindow = this.mainWindow;
      if (deviceInfo.deviceType === 'phone' && mainWindow !== undefined) {
        try {
          await mainWindow.setWindowLayoutFullScreen(true);
          windowSafeArea.setImmersive(mainWindow);
        } catch (error) {
          hilog.warn(0x0, LOG_TAG, 'Unable to enable immersive layout, code=%{public}d', (error as BusinessError).code);
        }
        if (this.windowStage !== windowStage) return;
      }
      VoiceSessionController.get().attach(this.context);
    }

    this.applyWindowTheme(AppStorage.get<boolean>('oopzIsDark') ?? true);
    AppStorage.setOrCreate<boolean>('oopzStartupCoverPending', nativePage);
    try {
      await windowStage.loadContent(this.page);
    } catch (error) {
      hilog.error(0x0, LOG_TAG, 'Unable to load the test page, code=%{public}d', (error as BusinessError).code);
      return;
    }
    if (this.windowStage !== windowStage) return;

    this.contentLoaded = true;
    if (deviceInfo.deviceType === '2in1') this.reportDesktopMaterial();
    if (nativePage) {
      try {
        // ArkUI resizes the page so the chat timeline yields space to the composer.
        this.mainWindow?.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      } catch (error) {
        hilog.warn(0x0, LOG_TAG, 'Unable to set keyboard avoidance, code=%{public}d', (error as BusinessError).code);
      }
    }
    windowSafeArea.refresh();
    this.applyWindowTheme(AppStorage.get<boolean>('oopzIsDark') ?? true);
  }

  onWindowStageDestroy(): void {
    CallContinuationCoordinator.get().setRestoreHandler(undefined);
    if (this.windowBoundsSaveTimer >= 0) {
      clearTimeout(this.windowBoundsSaveTimer);
      this.windowBoundsSaveTimer = -1;
    }
    if (deviceInfo.deviceType === '2in1' && this.mainWindow !== undefined) {
      if (this.observingWindowBounds) {
        try {
          this.mainWindow.off('windowRectChange', this.onMainWindowRectChange);
        } catch {
          // The window may already be closed.
        }
        this.observingWindowBounds = false;
      }
      if (this.windowBoundsAdjusted) {
        this.windowBoundsAdjusted = false;
        this.windowPrefs.saveFromWindow(this.mainWindow, this.desktopWindowLimits()).catch(() => {});
      }
    }
    try {
      this.windowStage?.off('windowStageEvent', this.onWindowStageEvent);
    } catch {
      // The stage may already be closed.
    }
    this.windowStage = undefined;
    this.contentLoaded = false;
    windowSafeArea.detach();
    this.unsubscribeTheme?.();
    this.unsubscribeTheme = undefined;
    this.mainWindow = undefined;
  }

  async onDestroy(): Promise<void> {
    this.setForeground(false);
    const callCleanup = VoiceSessionController.get().destroy(this.context);
    AppStore.get().ws.stop();
    CallLiveView.get().stop().catch(() => {});
    PcTrayManager.get().cleanup();
    await callCleanup;
  }
}
