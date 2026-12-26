import { AppSpacing, getTheme } from '../common/Theme';

// The chat timeline already excludes its composer. Other pages can have an overlay.
@Component
export struct PageNotice {
  @Link @Watch('restartTimer') message: string;
  @Prop warning: boolean = true;
  @Prop dockHeight: number = 0;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  private timer: number = -1;

  aboutToAppear(): void {
    this.restartTimer();
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer);
  }

  private restartTimer(): void {
    clearTimeout(this.timer);
    if (!this.message) return;
    this.timer = setTimeout(() => { this.message = ''; }, 3500);
  }

  build() {
    Text(this.message)
      .fontSize(13)
      .fontColor(this.warning ? getTheme(this.isDark).warn : getTheme(this.isDark).accent)
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: '90%' })
      .padding({ left: 14, right: 14, top: 9, bottom: 9 })
      .borderRadius(AppSpacing.radius)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .backgroundColor(getTheme(this.isDark).surfaceSolid)
      .shadow({ radius: 12, color: getTheme(this.isDark).shadowColor, offsetY: 3 })
      .margin({ top: 10, bottom: this.dockHeight + 10 })
      .hitTestBehavior(HitTestMode.None)
  }
}
