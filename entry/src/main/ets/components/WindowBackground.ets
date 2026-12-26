import { DARK_THEME } from '../common/Theme';

@Component
export struct WindowBackground {
  @Prop color: string = DARK_THEME.bg;

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(this.color)
      .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM,
        SafeAreaEdge.START, SafeAreaEdge.END])
      .hitTestBehavior(HitTestMode.None)
  }
}
