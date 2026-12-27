import { AppFont, AppSpacing, MediaViewerColors } from '../common/Theme';
import { windowSafeArea, WindowSafeAreaState } from '../common/WindowSafeArea';
import { WindowBackground } from './WindowBackground';

const CLOSE_BUTTON = 'chat-video-preview-close';

@Component
export struct ChatVideoPreview {
  @Prop videoUrl: string = '';
  @Prop videoTitle: string = '';
  @Prop isDesktop: boolean = false;
  @Prop compactWidth: boolean = false;
  @Prop compactHeight: boolean = false;
  onClose: () => void = () => {};

  @State private failed: boolean = false;
  private readonly controller: VideoController = new VideoController();
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();

  aboutToAppear(): void {
    windowSafeArea.setMediaPreview(true);
  }

  aboutToDisappear(): void {
    try {
      this.controller.stop();
    } catch {
      // The Video node may already have been removed by the error view.
    } finally {
      windowSafeArea.setMediaPreview(false);
    }
  }

  private panelWidthPercent(): number {
    if (!this.isDesktop) return 100;
    return this.compactWidth ? 94 : 84;
  }

  private panelHeightPercent(): number {
    if (!this.isDesktop) return 100;
    return this.compactWidth || this.compactHeight ? 94 : 86;
  }

  @Builder
  private closeButton() {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph(this.isDesktop ? $r('sys.symbol.xmark') : $r('sys.symbol.chevron_left'))
        .fontSize(AppFont.title).fontColor([MediaViewerColors.text])
    }
      .id(CLOSE_BUTTON).defaultFocus(true).width(42).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(MediaViewerColors.control).accessibilityText('关闭视频预览，返回聊天')
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.onClose(); })
  }

  @Builder
  private title() {
    Text(this.videoTitle || '视频附件').layoutWeight(1).fontSize(AppFont.title).fontColor(MediaViewerColors.text)
      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .textAlign(this.isDesktop ? TextAlign.Start : TextAlign.End)
  }

  @Builder
  private player() {
    if (this.failed) {
      Column({ space: AppSpacing.md }) {
        Text('视频加载失败').fontSize(AppFont.body).fontColor(MediaViewerColors.text)
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(AppFont.icon).fontColor([MediaViewerColors.text])
        }
          .width(42).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
          .accessibilityText('重新加载视频').backgroundColor(MediaViewerColors.control)
          .onClick(() => { this.failed = false; })
      }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
    } else {
      Video({ src: this.videoUrl, controller: this.controller })
        .width('100%')
        .layoutWeight(1)
        .autoPlay(true)
        .controls(true)
        .objectFit(ImageFit.Contain)
        .onError(() => { this.failed = true; })
        .accessibilityText(this.videoTitle || '视频附件')
    }
  }

  @Builder
  private panel() {
    Column() {
      Row({ space: AppSpacing.md }) {
        if (this.isDesktop) {
          this.title()
          this.closeButton()
        } else {
          this.closeButton()
          this.title()
        }
      }.width('100%').padding({ left: AppSpacing.md, right: AppSpacing.md,
        top: AppSpacing.sm, bottom: AppSpacing.sm })
      this.player()
    }
    .width(`${this.panelWidthPercent()}%`)
    .height(`${this.panelHeightPercent()}%`)
    .backgroundColor(MediaViewerColors.surface).borderRadius(this.isDesktop ? AppSpacing.radiusSm : 0)
    .clip(true)
  }

  build() {
    Stack() {
      WindowBackground({ color: this.safeArea.immersive ? MediaViewerColors.surface : MediaViewerColors.scrim })
      Stack() {
        this.panel()
      }
      .width('100%')
      .height('100%')
      .padding({ left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
        top: this.safeArea.contentTop, bottom: this.safeArea.contentBottom })
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.Block)
  }
}
