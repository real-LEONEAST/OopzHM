import { getTheme } from '../common/Theme';
import { DESKTOP_CAPTION_HEIGHT, WindowSafeAreaState } from '../common/WindowSafeArea';
import { PcTrayManager } from '../desktop/PcTrayManager';

const DESKTOP_HEADER_CONTROL_HEIGHT = 34;

@Component
export struct DesktopVoiceHeader {
  @Prop showBack: boolean = false;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  onBack: () => void = () => {};

  private desktopHeaderTopPadding(): number {
    const buttons = this.safeArea.titleButtons;
    return this.safeArea.captionMerged
      ? Math.max(3, buttons.top + (buttons.height - DESKTOP_HEADER_CONTROL_HEIGHT) / 2) : 3;
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        if (this.showBack) {
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16).fontColor([getTheme(this.isDark).text])
          }
          .width(34)
          .height(DESKTOP_HEADER_CONTROL_HEIGHT)
          .borderRadius(8)
          .backgroundColor(Color.Transparent)
          .accessibilityText('返回频道列表')
          .hoverEffect(HoverEffect.Highlight)
          .onClick(() => { this.onBack(); })
        }

        if (this.safeArea.captionMerged) {
          Image($r('app.media.app_icon')).width(25).height(25)
          Text($r('app.string.app_name')).fontSize(14).fontWeight(FontWeight.Medium).fontColor(getTheme(this.isDark).text)
        }
        Blank()
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.square_and_arrow_down'))
            .fontSize(19).fontColor([getTheme(this.isDark).textSecondary])
        }
        .width(36)
        .height(DESKTOP_HEADER_CONTROL_HEIGHT)
        .borderRadius(8)
        .backgroundColor(Color.Transparent)
        .accessibilityText('最小化到托盘')
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { PcTrayManager.get().minimizeToTray(); })
      }
      .width('100%')
      .constraintSize({ minHeight: Math.max(DESKTOP_CAPTION_HEIGHT, this.safeArea.captionBottom) })
      .padding({ left: 12, right: 12 + this.safeArea.captionRight, top: this.desktopHeaderTopPadding(), bottom: 3 })
    }
    .width('100%')
    .backgroundColor(getTheme(this.isDark).surfaceSolid)
    .border({ width: { bottom: 1 }, color: getTheme(this.isDark).borderSubtle })
  }
}
