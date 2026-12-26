import { getTheme, glassSurface, GlassSurfaceModifier } from '../common/Theme';
import { DESKTOP_CAPTION_HEIGHT, WindowSafeAreaState } from '../common/WindowSafeArea';
import { PcTrayManager } from '../desktop/PcTrayManager';

const DESKTOP_HEADER_CONTROL_HEIGHT = 34;
export const DESKTOP_BACK_TO_CHANNELS_ID = 'desktop-back-to-channels';

@Component
export struct DesktopVoiceHeader {
  @Prop showCall: boolean = false;
  @Prop showBack: boolean = false;
  @Prop compactWidth: boolean = false;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzGlassEnabled') private glassEnabled: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @BuilderParam actions: () => void = this.emptyActions;
  onBack: () => void = () => {};

  @Builder
  private emptyActions() {}

  private desktopHeaderTopPadding(): number {
    const buttons = this.safeArea.titleButtons;
    return this.safeArea.captionMerged
      ? Math.max(3, buttons.top + (buttons.height - DESKTOP_HEADER_CONTROL_HEIGHT) / 2) : 3;
  }

  build() {
    Column() {
      Row({ space: this.compactWidth ? 4 : 10 }) {
        if (this.showBack) {
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16).fontColor([getTheme(this.isDark).text])
          }
          .id(DESKTOP_BACK_TO_CHANNELS_ID)
          .width(34)
          .height(DESKTOP_HEADER_CONTROL_HEIGHT)
          .padding(0)
          .borderRadius(8)
          .backgroundColor(Color.Transparent)
          .accessibilityText('返回频道列表')
          .hoverEffect(HoverEffect.Highlight)
          .onClick(() => { this.onBack(); })
        }

        if (this.safeArea.captionMerged && !this.compactWidth) {
          Image($r('app.media.app_icon')).width(25).height(25)
          Text($r('app.string.app_name')).fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (!this.showCall) {
          Blank()
        }
        this.actions()
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.square_and_arrow_down'))
            .fontSize(19).fontColor([getTheme(this.isDark).textSecondary])
        }
        .width(36)
        .height(DESKTOP_HEADER_CONTROL_HEIGHT)
        .padding(0)
        .borderRadius(8)
        .backgroundColor(Color.Transparent)
        .accessibilityText('最小化到托盘')
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { PcTrayManager.get().minimizeToTray(); })
      }
      .width('100%')
      .constraintSize({ minHeight: Math.max(DESKTOP_CAPTION_HEIGHT, this.safeArea.captionBottom) })
      .padding({ left: this.compactWidth ? 6 : 12,
        right: (this.compactWidth ? 6 : 12) + Math.max(0,
          this.safeArea.captionRight - this.safeArea.layoutRight - this.safeArea.contentRight),
        top: this.desktopHeaderTopPadding(), bottom: 3 })
    }
    .width('100%')
    .attributeModifier(new GlassSurfaceModifier(glassSurface('header', this.isDark, this.glassEnabled), { bottom: 1 }))
  }
}
