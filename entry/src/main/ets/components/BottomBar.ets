import { BottomBarLayout } from '../common/LayoutBreakpoints';
import { hasSystemCapability } from '../common/PlatformCompat';
import { AppSpacing, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { AppStore } from '../store/AppStore';

@Component
export struct BottomBar {
  @Prop active: string = 'voice';
  @Prop showMiniBar: boolean = false;
  onNavigate?: (key: string) => void;
  onReturnRoom?: () => void;

  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @StorageProp('oopzCallChannelName') private callChannelName: string = '';
  @StorageProp('oopzCallMuted') private callMuted: boolean = false;
  @StorageProp('oopzHandGrip') private handGrip: string = 'center';
  private readonly canBlur: boolean = hasSystemCapability('SystemCapability.ArkUI.ArkUI.Full');
  private gripLockSource?: string;

  aboutToDisappear(): void {
    this.releaseDockGrip();
  }

  private handleDockTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down && this.gripLockSource === undefined) {
      const source = `bottom-dock-${this.active}`;
      this.gripLockSource = source;
      AppStore.get().setGripInteractionActive(source, true);
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.releaseDockGrip();
    }
  }

  private releaseDockGrip(): void {
    const source = this.gripLockSource;
    if (source !== undefined) {
      this.gripLockSource = undefined;
      AppStore.get().setGripInteractionActive(source, false);
    }
  }

  private go(key: string): void {
    if (key === this.active) {
      return;
    }
    if (this.onNavigate !== undefined) {
      this.onNavigate(key);
      return;
    }
    const router = this.getUIContext().getRouter();
    if (key === 'account') {
      router.pushUrl({ url: 'pages/Account' }).catch(() => {});
    } else {
      if (router.getStateByUrl('pages/NativeVoice').length > 0) {
        router.back();
      } else {
        router.replaceUrl({ url: 'pages/NativeVoice' }).catch(() => {});
      }
    }
  }

  private openActiveRoom(): void {
    if (this.onReturnRoom !== undefined) {
      this.onReturnRoom();
      return;
    }
    AppStorage.setOrCreate<boolean>('oopzRequestReturnRoom', true);
    const router = this.getUIContext().getRouter();
    if (router.getStateByUrl('pages/NativeVoice').length > 0) {
      router.back();
    } else {
      router.replaceUrl({ url: 'pages/NativeVoice' }).catch(() => {});
    }
  }

  private alignOfGrip(): HorizontalAlign {
    if (this.handGrip === 'left') {
      return HorizontalAlign.Start;
    }
    if (this.handGrip === 'right') {
      return HorizontalAlign.End;
    }
    return HorizontalAlign.Center;
  }

  @Builder
  private glass(height: number) {
    // A custom Stack is outside the systemMaterial title/tab bar subtrees.
    // Tint separately so the labels stay legible even without backdrop filtering.
    if (this.canBlur) {
      Row()
        .width('100%').height(height)
        .borderRadius(height / 2)
        .backgroundEffect({ radius: 22, saturation: 1.15 })
        .hitTestBehavior(HitTestMode.None)
        .accessibilityLevel('no')
    }
    Row()
      .width('100%').height(height)
      .borderRadius(height / 2)
      .backgroundColor(getTheme(this.isDark).dockGlass)
      .border({ width: 0.75, color: getTheme(this.isDark).dockEdge })
      .shadow({ radius: 20, color: getTheme(this.isDark).shadowColor, offsetY: 5, fill: false })
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no')
  }

  @Builder
  private tabItem(label: string, key: string) {
    Column({ space: 2 }) {
      SymbolGlyph(key === 'voice' ? $r('sys.symbol.waveform') : $r('sys.symbol.person'))
        .fontSize(16)
        .fontColor([this.active === key ? getTheme(this.isDark).dockAccent : getTheme(this.isDark).text])
      Text(label)
        .fontSize(11)
        .fontColor(this.active === key ? getTheme(this.isDark).dockAccent : getTheme(this.isDark).text)
        .fontWeight(this.active === key ? FontWeight.Bold : FontWeight.Medium)
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .accessibilityText(label)
    .accessibilitySelected(this.active === key)
    .onClick(() => { this.go(key); })
  }

  @Builder
  private miniCall() {
    Stack() {
      this.glass(BottomBarLayout.miniCallHeight)
      Row({ space: 8 }) {
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(getTheme(this.isDark).speaking)
        Text(`${this.callChannelName.length > 0 ? this.callChannelName : '语音频道'} · 通话中`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.callMuted ? '已闭麦' : '开麦')
          .fontSize(11)
          .fontColor(this.callMuted ? getTheme(this.isDark).warn : getTheme(this.isDark).speaking)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(AppSpacing.radiusSm)
          .backgroundColor(this.callMuted ? getTheme(this.isDark).warnSoft : getTheme(this.isDark).speakingSoft)
      }
      .width('100%')
      .padding({ left: 14, right: 10 })
    }
    .width('100%').constraintSize({ maxWidth: 300 })
    .height(BottomBarLayout.miniCallHeight)
    .hitTestBehavior(HitTestMode.Default)
    .onTouch((event: TouchEvent) => { this.handleDockTouch(event); })
    .onClick(() => { this.openActiveRoom(); })
  }

  @Builder
  private capsule() {
    Stack() {
      this.glass(BottomBarLayout.capsuleHeight)
      Stack() {
        Row()
          .width('50%').height(BottomBarLayout.tabHeight)
          .borderRadius(BottomBarLayout.tabHeight / 2)
          .backgroundColor(getTheme(this.isDark).dockSelection)
          .border({ width: 0.5, color: getTheme(this.isDark).dockSelectionEdge })
          .translate({ x: this.active === 'account' ? '50%' : '-50%' })
          .animation({ duration: 210, curve: Curve.EaseOut })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      .width('100%').padding(BottomBarLayout.tabPadding)
      .hitTestBehavior(HitTestMode.None)
      Row() {
        this.tabItem('频道', 'voice')
        this.tabItem('我的', 'account')
      }
      .width('100%').height('100%')
    }
    .width('100%').constraintSize({ maxWidth: 164 })
    .height(BottomBarLayout.capsuleHeight)
    .hitTestBehavior(HitTestMode.Default)
    .onTouch((event: TouchEvent) => { this.handleDockTouch(event); })
  }

  build() {
    Column({ space: BottomBarLayout.miniCallGap }) {
      if (this.showMiniBar) {
        this.miniCall()
      }
      this.capsule()
    }
    .width('100%')
    .height(BottomBarLayout.height(this.safeArea.contentBottom, this.showMiniBar))
    .padding({ left: 16, right: 16,
      top: BottomBarLayout.topGap, bottom: BottomBarLayout.bottomPadding(this.safeArea.contentBottom) })
    .alignItems(this.alignOfGrip())
    .hitTestBehavior(HitTestMode.None)
  }
}
