import { AppFont, AppSpacing, DIALOG_SCRIM, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { GrantableRole, Lottery, ROBOT_TEXT_LIMIT, RoleCard } from '../oopz/OopzAreaAdmin';
import type { OopzCred } from '../oopz/OopzSession';
import { AppStore } from '../store/AppStore';
import { WindowBackground } from './WindowBackground';

type RobotField = 'notice' | 'activity' | 'prize';

@Component
export struct RoleGrantPanel {
  @Prop areaId: string = '';
  @Prop channelId: string = '';
  @Prop lottery: boolean = false;
  @Prop isDark: boolean = true;
  @Prop compactHeight: boolean = false;
  isCurrent: (area: string, channel: string) => boolean = () => false;
  onSent: () => void = () => {};
  onClose: () => void = () => {};

  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @State private loading: boolean = false;
  @State private busy: boolean = false;
  @State private ready: boolean = false;
  @State private error: string = '';
  @State private roles: GrantableRole[] = [];
  @State private selected?: GrantableRole = undefined;
  @State private choosingRole: boolean = false;
  @State private notice: string = '';
  @State private activity: string = '';
  @State private prize: string = '';
  @State private quantity: string = '1';
  @State private drawTime: Date = new Date(Date.now() + 3600000);
  @State private picker: 'date' | 'time' | '' = '';
  private readonly store: AppStore = AppStore.get();
  private cred?: OopzCred;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.cred = this.store.session.getCred();
    this.drawTime.setSeconds(0, 0);
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private current(): boolean {
    return this.active && !!this.cred && this.cred === this.store.session.getCred() &&
      this.isCurrent(this.areaId, this.channelId);
  }

  private async load(): Promise<void> {
    if (this.loading || this.busy) return;
    if (!this.current()) {
      this.error = '请重新选择文字频道';
      return;
    }
    this.loading = true;
    this.ready = false;
    this.error = '';
    this.selected = undefined;
    try {
      const roles = await this.store.loadChatRobot(this.areaId, this.channelId, this.lottery, () => this.current());
      if (!this.current()) return;
      this.roles = roles;
      this.ready = true;
    } catch (e) {
      if (this.current()) this.error = (e as Error).message || '加载失败';
    } finally {
      if (this.active) this.loading = false;
    }
  }

  private async submit(): Promise<void> {
    if (!this.ready || this.busy || !this.current()) return;
    this.error = '';
    this.busy = true;
    try {
      if (!this.lottery && !this.roles.some((role: GrantableRole) => role.roleId === this.selected?.roleId)) {
        throw new Error('请选择身份组');
      }
      const request = this.lottery ? new Lottery(this.activity, this.prize, this.quantity, this.drawTime) :
        new RoleCard(this.selected?.roleId ?? 0, this.notice);
      await this.store.sendChatRobot(this.areaId, this.channelId, request, () => this.current());
      if (this.current()) this.onSent();
    } catch (e) {
      if (this.current()) this.error = (e as Error).message || '发送失败';
    } finally {
      if (this.active) this.busy = false;
    }
  }

  private fieldText(field: RobotField): string {
    return field === 'notice' ? this.notice : field === 'activity' ? this.activity : this.prize;
  }

  private dateLabel(): string {
    return this.drawTime.getFullYear() + '-' + String(this.drawTime.getMonth() + 1).padStart(2, '0') +
      '-' + String(this.drawTime.getDate()).padStart(2, '0');
  }

  private timeLabel(): string {
    return String(this.drawTime.getHours()).padStart(2, '0') + ':' + String(this.drawTime.getMinutes()).padStart(2, '0');
  }

  private changeDate(date: Date): void {
    this.drawTime = new Date(date.getFullYear(), date.getMonth(), date.getDate(),
      this.drawTime.getHours(), this.drawTime.getMinutes());
    this.error = '';
  }

  private changeTime(time: TimePickerResult): void {
    const date = this.drawTime;
    this.drawTime = new Date(date.getFullYear(), date.getMonth(), date.getDate(), time.hour, time.minute);
    this.error = '';
  }

  @Builder
  private textField(field: RobotField, label: string) {
    Column({ space: AppSpacing.xs }) {
      Row({ space: AppSpacing.sm }) {
        Text(label).layoutWeight(1).fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
        Text(this.fieldText(field).length + '/' + ROBOT_TEXT_LIMIT)
          .fontSize(AppFont.caption).fontColor(getTheme(this.isDark).textSecondary)
      }.width('100%')
      TextInput({ text: this.fieldText(field) })
        .width('100%').height(42).borderRadius(AppSpacing.radiusSm)
        .fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .maxLength(ROBOT_TEXT_LIMIT).accessibilityText(label)
        .onChange((text: string) => {
          if (field === 'notice') this.notice = text;
          else if (field === 'activity') this.activity = text;
          else this.prize = text;
          this.error = '';
        })
    }.width('100%')
  }

  @Builder
  private roleFields() {
    Text('身份组').fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
    Button({ type: ButtonType.Normal }) {
      Row({ space: AppSpacing.sm }) {
        Text(this.selected?.name || '请选择身份组').layoutWeight(1)
          .fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
        SymbolGlyph(this.choosingRole ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(AppFont.body).fontColor([getTheme(this.isDark).textSecondary])
      }.width('100%')
    }
    .width('100%').padding(AppSpacing.md).borderRadius(AppSpacing.radiusSm)
    .backgroundColor(getTheme(this.isDark).surfaceAlt)
    .accessibilityText('选择身份组，' + (this.selected?.name || '未选择'))
    .onClick(() => { this.choosingRole = !this.choosingRole; })
    if (this.choosingRole) {
      ForEach(this.roles, (role: GrantableRole) => {
        Button({ type: ButtonType.Normal }) {
          Text(role.name).width('100%').fontSize(AppFont.body)
            .fontColor(this.selected?.roleId === role.roleId ? getTheme(this.isDark).accent : getTheme(this.isDark).text)
        }
        .width('100%').padding(AppSpacing.md).borderRadius(AppSpacing.radiusSm)
        .backgroundColor(this.selected?.roleId === role.roleId ?
          getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
        .accessibilityText(role.name)
        .onClick(() => {
          this.selected = role;
          this.choosingRole = false;
          this.error = '';
        })
      }, (role: GrantableRole) => String(role.roleId))
    } else {
      this.textField('notice', '领取说明（选填）')
      Text('机器人会在频道发卡，添加表情回应即可领取。撤回卡片可停止发放，已领取的身份组保留。')
        .fontSize(AppFont.body).fontColor(getTheme(this.isDark).textSecondary)
    }
  }

  @Builder
  private pickerButton(kind: 'date' | 'time') {
    Button(kind === 'date' ? this.dateLabel() : this.timeLabel(), { type: ButtonType.Normal })
      .layoutWeight(kind === 'date' ? 3 : 2).height(42).padding(AppSpacing.xs)
      .borderRadius(AppSpacing.radiusSm).fontSize(AppFont.body)
      .backgroundColor(this.picker === kind ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
      .fontColor(this.picker === kind ? getTheme(this.isDark).accent : getTheme(this.isDark).text)
      .accessibilityText(kind === 'date' ? '开奖日期 ' + this.dateLabel() : '开奖时间 ' + this.timeLabel())
      .onClick(() => { this.picker = this.picker === kind ? '' : kind; })
  }

  @Builder
  private lotteryFields() {
    this.textField('activity', '活动名称')
    this.textField('prize', '奖品名称')
    Text('份数').fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
    TextInput({ text: this.quantity }).type(InputType.Number).accessibilityText('奖品份数')
      .width('100%').height(42).borderRadius(AppSpacing.radiusSm)
      .fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
      .backgroundColor(getTheme(this.isDark).surfaceAlt)
      .onChange((value: string) => { this.quantity = value; this.error = ''; })
    Text('开奖时间').fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
    Row({ space: AppSpacing.sm }) {
      this.pickerButton('date')
      this.pickerButton('time')
    }.width('100%')
    if (this.picker === 'date') {
      DatePicker({ start: new Date(), selected: this.drawTime })
        .width('100%').height(168).backgroundColor(getTheme(this.isDark).surfaceSolid)
        .textStyle({ color: getTheme(this.isDark).textSecondary, font: { size: AppFont.body } })
        .disappearTextStyle({ color: getTheme(this.isDark).textMuted, font: { size: AppFont.caption } })
        .selectedTextStyle({ color: getTheme(this.isDark).accent, font: { size: AppFont.title } })
        .onDateChange((date: Date) => { this.changeDate(date); })
    } else if (this.picker === 'time') {
      TimePicker({ selected: this.drawTime }).useMilitaryTime(true)
        .width('100%').height(168).backgroundColor(getTheme(this.isDark).surfaceSolid)
        .textStyle({ color: getTheme(this.isDark).textSecondary, font: { size: AppFont.body } })
        .disappearTextStyle({ color: getTheme(this.isDark).textMuted, font: { size: AppFont.caption } })
        .selectedTextStyle({ color: getTheme(this.isDark).accent, font: { size: AppFont.title } })
        .onChange((time: TimePickerResult) => { this.changeTime(time); })
    }
  }

  @Builder
  private statusView() {
    Column({ space: AppSpacing.md }) {
      if (this.loading) {
        LoadingProgress().width(32).height(32).color(getTheme(this.isDark).accent)
        Text('正在加载…').fontSize(AppFont.body).fontColor(getTheme(this.isDark).textSecondary)
      } else {
        Text(this.error || '暂无可发放的身份组').fontSize(AppFont.body)
          .fontColor(this.error ? getTheme(this.isDark).dangerForeground : getTheme(this.isDark).textSecondary)
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(AppFont.icon)
            .fontColor([getTheme(this.isDark).accent])
        }
        .width(44).height(44).padding(0).borderRadius(AppSpacing.radiusSm)
        .backgroundColor(getTheme(this.isDark).accentSoft)
        .accessibilityText('重新加载').onClick(() => { this.load(); })
      }
    }.width('100%').padding(AppSpacing.card)
  }

  build() {
    Stack() {
      WindowBackground({ color: DIALOG_SCRIM })
      // Keep dismissal behind the form. Block on the Stack would also block every form control.
      Column().width('100%').height('100%')
        .focusable(false).accessibilityLevel('no')
        .onClick(() => { this.onClose(); })
      Column({ space: AppSpacing.md }) {
        Row({ space: AppSpacing.sm }) {
          Text(this.lottery ? '发起抽奖' : '自动发放身份组').fontSize(AppFont.title).fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text).layoutWeight(1)
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(AppFont.title)
              .fontColor([getTheme(this.isDark).textSecondary])
          }
          .width(36).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
          .backgroundColor(getTheme(this.isDark).surfaceAlt)
          .defaultFocus(true).accessibilityText('关闭').onClick(() => { this.onClose(); })
        }.width('100%')
        Scroll() {
          Column({ space: AppSpacing.sm }) {
            if (!this.ready || (!this.lottery && !this.roles.length)) {
              this.statusView()
            } else {
              if (this.lottery) {
                this.lotteryFields()
              } else {
                this.roleFields()
              }
              if (!this.choosingRole) {
                if (this.error) {
                  Text(this.error).fontSize(AppFont.body).fontColor(getTheme(this.isDark).dangerForeground)
                }
                Button(this.busy ? '正在发送…' : this.lottery ? '确认发起' : '确认发放', { type: ButtonType.Normal })
                  .width('100%').height(44).borderRadius(AppSpacing.radiusSm).margin({ top: AppSpacing.sm })
                  .fontSize(AppFont.title).fontColor(getTheme(this.isDark).accentText)
                  .backgroundColor(getTheme(this.isDark).accent)
                  .enabled(!this.busy).onClick(() => { this.submit(); })
              }
            }
          }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy)
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      }
      .width('92%').height(this.compactHeight ? '94%' : '86%')
      .constraintSize({ maxWidth: 440, maxHeight: this.lottery ? 510 : 400 })
      .padding(this.compactHeight ? AppSpacing.sm : AppSpacing.card)
      .borderRadius(AppSpacing.radius).backgroundColor(getTheme(this.isDark).surfaceSolid)
      // Give empty card space a touch target so taps there cannot reach the scrim.
      .onTouch(() => {})
    }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.Default)
    .padding({ left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
      top: this.safeArea.contentTop, bottom: this.safeArea.contentBottom })
  }
}
