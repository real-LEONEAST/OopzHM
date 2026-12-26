import { AccountPanel } from '../components/AccountPanel';
import { BottomBar } from '../components/BottomBar';
import { WindowBackground } from '../components/WindowBackground';
import { BottomBarLayout } from '../common/LayoutBreakpoints';
import { getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';

@Entry
@Component
struct Account {
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @StorageProp('oopzInCall') private inCall: boolean = false;

  private dockHeight(): number {
    return this.safeArea.keyboard.bottom === 0 ? BottomBarLayout.height(this.safeArea.contentBottom, this.inCall) : 0;
  }

  @Builder
  private pageContent() {
    Stack() {
      WindowBackground({ color: getTheme(this.isDark).bg })
      Stack({ alignContent: Alignment.Bottom }) {
        AccountPanel({ dockHeight: this.dockHeight() })
        if (this.dockHeight() > 0) {
          BottomBar({ active: 'account', showMiniBar: this.inCall })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.safeArea.contentTop, left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
        bottom: this.dockHeight() > 0 ? 0 : this.safeArea.contentBottom })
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
