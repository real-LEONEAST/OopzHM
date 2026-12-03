@Component
export struct WindowBackground {
  @Prop color: string = '#181B1E';

  build() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(this.color)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .hitTestBehavior(HitTestMode.None)
  }
}
