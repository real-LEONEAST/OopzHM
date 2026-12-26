import { AccountPanel } from '../components/AccountPanel';
import { BottomBar } from '../components/BottomBar';
import { WindowBackground } from '../components/WindowBackground';
import { getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';

@Entry
@Component
struct Account {
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();

  @Builder
  private pageContent() {
    Stack() {
      WindowBackground({ color: getTheme(this.isDark).bg })
      Column() {
        Column() {
          AccountPanel({ bottomBarVisible: this.safeArea.keyboard.bottom === 0 })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
          bottom: this.safeArea.keyboard.bottom > 0 ? this.safeArea.contentBottom : 0 })
        if (this.safeArea.keyboard.bottom === 0) {
          BottomBar({ active: 'account', showMiniBar: true })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.safeArea.contentTop })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    WithTheme({ colorMode: this.isDark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT }) {
      this.pageContent()
    }
  }
}
