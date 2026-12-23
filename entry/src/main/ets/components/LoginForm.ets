import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppStore } from '../store/AppStore';
import { openLegalPage } from '../common/LegalLinks';
import { PRIVACY_POLICY_URL, USER_AGREEMENT_URL } from '../common/PrivacyPolicy';
import { AppSpacing, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { QrLoginPanel } from './QrLoginPanel';
import { SmsLoginPanel } from './SmsLoginPanel';

const TAG = 'OopzLogin';

@Component
export struct LoginForm {
  onSignedIn: () => void = () => {};
  @State private countryCode: string = '+86';
  @State private phone: string = '';
  @State private password: string = '';
  @State private busy: boolean = false;
  @State private notice: string = '';
  @State private mode: string = 'qr';
  @State private tabLocked: boolean = false;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  private readonly store: AppStore = AppStore.get();

  private context(): common.UIAbilityContext | undefined {
    return this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
  }

  private openPolicy(uri: string): void {
    const ctx = this.context();
    if (ctx !== undefined) openLegalPage(ctx, uri);
  }

  private async doLogin(): Promise<void> {
    if (this.busy || this.phone.trim().length === 0 || this.password.length === 0) {
      return;
    }
    const ctx = this.context();
    if (ctx === undefined) {
      this.notice = '无法获取应用上下文';
      return;
    }
    this.store.bind(ctx);
    this.busy = true;
    this.notice = '正在登录 Oopz';
    try {
      const deviceId = await this.store.loadDeviceId();
      const cred = await this.store.login(this.phone.trim(), this.password, deviceId);
      this.password = '';
      hilog.info(0x0, TAG, 'login ok uid=%{public}s', cred.personUid);
      try {
        await this.store.loadSelfProfile();
      } catch (profileError) {
        hilog.warn(0x0, TAG, 'load self profile after login failed: %{public}s', (profileError as Error).message);
      }
      this.onSignedIn();
    } catch (error) {
      this.notice = (error as Error).message;
      hilog.error(0x0, TAG, 'login failed: %{public}s', (error as Error).message);
    } finally {
      this.busy = false;
    }
  }

  @Builder
  private field(label: string, value: string, placeholder: string, changed: (v: string) => void, type: InputType) {
    Column({ space: 6 }) {
      Text(label).fontSize(13).fontColor(getTheme(this.isDark).textSecondary)
      TextInput({ text: value, placeholder: placeholder })
        .type(type)
        .fontColor(getTheme(this.isDark).text)
        .placeholderColor(getTheme(this.isDark).textMuted)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .height(46)
        .borderRadius(12)
        .border({ width: 1, color: getTheme(this.isDark).border })
        .onChange(changed)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private modeTab(label: string, target: string) {
    Text(label)
      .layoutWeight(1)
      .height(36)
      .textAlign(TextAlign.Center)
      .fontSize(14)
      .fontWeight(this.mode === target ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(this.mode === target ? getTheme(this.isDark).accentText : getTheme(this.isDark).textSecondary)
      .backgroundColor(this.mode === target ? getTheme(this.isDark).accent : Color.Transparent)
      .borderRadius(10)
      .accessibilityText(label)
      .onClick(() => {
        if (!this.tabLocked) {
          this.mode = target;
        }
      })
  }

  build() {
    Scroll() {
      Column() {
        Column({ space: 16 }) {
          Row({ space: 12 }) {
            Image($r('app.media.app_icon')).width(52).height(52)

            Column({ space: 2 }) {
              Text($r('app.string.app_name')).fontSize(24).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).text)
              Text('鸿蒙语音与域社区').fontSize(12).fontColor(getTheme(this.isDark).textMuted)
            }
            .alignItems(HorizontalAlign.Start)
          }

          Text('同步你的域、文字频道与实时语音')
            .fontSize(13)
            .fontColor(getTheme(this.isDark).textSecondary)

          Row({ space: 4 }) {
            this.modeTab('扫码登录', 'qr')
            this.modeTab('验证码登录', 'sms')
            this.modeTab('密码登录', 'password')
          }
            .width('100%')
            .padding(3)
            .borderRadius(12)
            .backgroundColor(getTheme(this.isDark).surfaceAlt)
            .enabled(!this.tabLocked)

          if (this.mode === 'qr') {
            QrLoginPanel({
              onSignedIn: this.onSignedIn,
              onLockChange: (locked: boolean) => { this.tabLocked = locked; }
            })
          } else if (this.mode === 'sms') {
            SmsLoginPanel({
              countryCode: $countryCode,
              phone: $phone,
              onSignedIn: this.onSignedIn,
              onLockChange: (locked: boolean) => { this.tabLocked = locked; }
            })
          } else {
            this.field('手机号', this.phone, '请输入手机号', (v: string) => {
              this.phone = v;
              if (this.notice.length > 0 && !this.busy) {
                this.notice = '';
              }
            }, InputType.PhoneNumber)
            this.field('密码', this.password, '请输入密码', (v: string) => {
              this.password = v;
              if (this.notice.length > 0 && !this.busy) {
                this.notice = '';
              }
            }, InputType.Password)

            Button(this.busy ? '登录中…' : '登录')
              .width('100%')
              .height(46)
              .borderRadius(12)
              .backgroundColor(getTheme(this.isDark).accent)
              .fontColor(getTheme(this.isDark).accentText)
              .fontWeight(FontWeight.Medium)
              .shadow({ radius: 16, color: getTheme(this.isDark).accentSoft, offsetY: 4 })
              .enabled(!this.busy && this.phone.trim().length > 0 && this.password.length > 0)
              .onClick(() => { this.doLogin(); })

            if (this.notice.length > 0) {
              Text(this.notice)
                .width('100%')
                .fontSize(13)
                .fontColor(getTheme(this.isDark).dangerForeground)
                .textAlign(TextAlign.Center)
            }
          }

          Text('会话凭据采用系统 Asset Store 加密保存于本机。')
            .fontSize(11)
            .fontColor(getTheme(this.isDark).textMuted)

          Row({ space: 6 }) {
            Text('隐私政策')
              .fontSize(12)
              .fontColor(getTheme(this.isDark).accent)
              .decoration({ type: TextDecorationType.Underline, color: getTheme(this.isDark).accent })
              .accessibilityText('打开隐私政策')
              .onClick(() => { this.openPolicy(PRIVACY_POLICY_URL); })
            Text('·').fontSize(12).fontColor(getTheme(this.isDark).textMuted)
            Text('用户协议')
              .fontSize(12)
              .fontColor(getTheme(this.isDark).accent)
              .decoration({ type: TextDecorationType.Underline, color: getTheme(this.isDark).accent })
              .accessibilityText('打开用户协议')
              .onClick(() => { this.openPolicy(USER_AGREEMENT_URL); })
          }
          .width('100%')

          Text('OopzHM 由 LEONEAST 开发，是第三方客户端，非 Oopz 官方出品。')
            .fontSize(11)
            .fontColor(getTheme(this.isDark).textMuted)
        }
        .width('100%')
        .constraintSize({ maxWidth: 410 })
        .padding(AppSpacing.page)
        .backgroundColor(getTheme(this.isDark).surfaceSolid)
        .borderRadius(22)
        .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
        .shadow({ radius: 28, color: getTheme(this.isDark).shadowColor, offsetY: 12 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .padding({
        left: 16 + this.safeArea.contentLeft,
        right: 16 + this.safeArea.contentRight,
        top: 28 + Math.max(0, this.safeArea.cutout.top - this.safeArea.layoutTop),
        bottom: 24 + Math.max(0, this.safeArea.cutout.bottom - this.safeArea.layoutBottom)
      })
      .justifyContent(FlexAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
  }
}
