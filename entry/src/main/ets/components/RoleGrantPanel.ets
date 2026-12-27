import { AppFont, AppSpacing, DIALOG_SCRIM, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { hasAreaPrivilege, OopzAreaRole, OopzPrivilege } from '../oopz/OopzAreaAdmin';
import { AppStore } from '../store/AppStore';
import { WindowBackground } from './WindowBackground';

@Component
export struct RoleGrantPanel {
  @Prop areaId: string = '';
  @Prop isDark: boolean = true;
  @Prop compactHeight: boolean = false;
  onClose: () => void = () => {};

  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @State private roles: OopzAreaRole[] = [];
  @State private status: string = '正在加载…';
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.loadRoles();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private async loadRoles(): Promise<void> {
    const store = AppStore.get();
    const cred = store.session.getCred();
    if (!cred || !this.areaId) {
      this.status = '请重新选择域';
      return;
    }
    try {
      const detail = await store.loadAreaDetail(this.areaId, true);
      if (!this.active || store.session.getCred() !== cred || detail.areaId !== this.areaId) return;
      if (!hasAreaPrivilege(detail, OopzPrivilege.MANAGE_ROLE_MEMBER)) {
        this.status = '需要管理成员身份权限';
        return;
      }
      this.roles = detail.roleList;
      this.status = this.roles.length ? '' : '暂无身份';
    } catch {
      if (this.active) this.status = '身份列表加载失败';
    }
  }

  build() {
    Stack() {
      WindowBackground({ color: DIALOG_SCRIM })
      Column({ space: AppSpacing.sm }) {
        Row({ space: AppSpacing.sm }) {
          Text('发放身份').fontSize(AppFont.title).fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text).layoutWeight(1)
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(AppFont.title)
              .fontColor([getTheme(this.isDark).textSecondary])
          }
            .width(36).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
            .backgroundColor(getTheme(this.isDark).surfaceAlt)
            .defaultFocus(true).accessibilityText('关闭发放身份')
            .onClick(() => { this.onClose(); })
        }.width('100%')
        Scroll() {
          Column({ space: AppSpacing.sm }) {
            Text('发放、收回身份和机器人发卡待核实协议')
              .fontSize(AppFont.body).fontColor(getTheme(this.isDark).warn)
            if (this.status) {
              Text(this.status).fontSize(AppFont.body).fontColor(getTheme(this.isDark).textSecondary)
            }
            ForEach(this.roles, (role: OopzAreaRole) => {
              Text(role.name || '身份 ' + role.roleId)
                .fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
                .width('100%').padding(AppSpacing.md).borderRadius(AppSpacing.radiusSm)
                .backgroundColor(getTheme(this.isDark).surfaceAlt)
            }, (role: OopzAreaRole, index: number) => String(role.roleId) + '-' + index)
          }.width('100%').alignItems(HorizontalAlign.Start)
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      }
      .width('92%').height(this.compactHeight ? '94%' : '78%')
      .constraintSize({ maxWidth: 440, maxHeight: 500 })
      .padding(this.compactHeight ? AppSpacing.sm : AppSpacing.card)
      .borderRadius(AppSpacing.radius).backgroundColor(getTheme(this.isDark).surfaceSolid)
    }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.Block)
    .padding({ left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
      top: this.safeArea.contentTop, bottom: this.safeArea.contentBottom })
  }
}
