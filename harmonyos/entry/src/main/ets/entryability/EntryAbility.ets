import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { IS_MATE90_EMULATOR } from '../common/BuildFlags';
import { getTheme } from '../common/Theme';
import { PcTrayManager } from '../desktop/PcTrayManager';
import { AppStore } from '../store/AppStore';

const LOG_TAG = 'OopzVoiceTest';

export default class EntryAbility extends UIAbility {
  private page = 'pages/NativeVoice';
  private mainWindow?: window.Window;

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
    try {
      mainWindow.setWindowBackgroundColor(theme.bg);
    } catch (error) {
      hilog.warn(0x0, LOG_TAG, 'Unable to update window background, code=%{public}d', (error as BusinessError).code);
    }
    if (deviceInfo.deviceType === '2in1') return;
    try {
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: theme.bg,
        statusBarContentColor: theme.text,
        navigationBarColor: theme.bg,
        navigationBarContentColor: theme.text
      }).catch((error: BusinessError) => {
        hilog.warn(0x0, LOG_TAG, 'Unable to update system bars, code=%{public}d', error.code);
      });
    } catch (error) {
      hilog.warn(0x0, LOG_TAG, 'Unable to update system bars, code=%{public}d', (error as BusinessError).code);
    }
  }

  onCreate(want: Want): void {
    this.syncThemeColors(this.context.config.colorMode);
    if (!IS_MATE90_EMULATOR) return;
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
  }

  onForeground(): void {
    AppStore.get().setForeground(true);
  }

  onBackground(): void {
    AppStore.get().setForeground(false);
  }

  onNewWant(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    PcTrayManager.get().showMainWindow().catch(() => {});
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      this.mainWindow = windowStage.getMainWindowSync();
    } catch {
      this.mainWindow = undefined;
    }
    AppStore.get().setThemeListener((isDark: boolean) => { this.applyWindowTheme(isDark); });
    try {
      windowStage.on('windowStageEvent', (event: window.WindowStageEventType) => {
        hilog.info(0x0, LOG_TAG, 'Window stage event: %{public}d', event);
        if (deviceInfo.deviceType === '2in1') {
          if (event === window.WindowStageEventType.SHOWN) AppStore.get().setForeground(true);
          if (event === window.WindowStageEventType.HIDDEN) AppStore.get().setForeground(false);
        }
      });
    } catch (error) {
      hilog.warn(0x0, LOG_TAG, 'Unable to observe the window stage, code=%{public}d', (error as BusinessError).code);
    }
    PcTrayManager.get().init(this.context, windowStage).catch(() => {});
    AppStorage.setOrCreate<boolean>('oopzStartupCoverPending', this.page === 'pages/NativeVoice');
    windowStage.loadContent(this.page).then(() => {
      this.applyWindowTheme(AppStorage.get<boolean>('oopzIsDark') ?? true);
    }).catch((error: BusinessError) => {
      hilog.error(0x0, LOG_TAG, 'Unable to load the test page, code=%{public}d', error.code);
    });
  }

  onWindowStageDestroy(): void {
    AppStore.get().setThemeListener();
    this.mainWindow = undefined;
  }

  onDestroy(): void {
    AppStore.get().setForeground(false);
    PcTrayManager.get().cleanup();
  }
}
