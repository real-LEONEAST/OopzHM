import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getTheme } from '../common/Theme';
import { AppStore } from '../store/AppStore';
import { TencentCaptchaWeb } from './TencentCaptchaWeb';

const TAG: string = 'OopzSmsLogin';
const RESEND_SECONDS: number = 60;

@Component
export struct SmsLoginPanel {
  onSignedIn: () => void = () => {};
  onLockChange: (locked: boolean) => void = () => {};
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @Link countryCode: string;
  @Link phone: string;
  @State private smsCode: string = '';
  @State private secondsLeft: number = 0;
  @State private sending: boolean = false;
  @State private loggingIn: boolean = false;
  @State private captchaVisible: boolean = false;
  @State private notice: string = '';
  @State private noticeError: boolean = false;
  @State private mounted: boolean = false;
  private readonly store: AppStore = AppStore.get();
  private locked: boolean = false;
  private countdownTimer: number = -1;

  aboutToDisappear(): void {
    this.mounted = false;
    this.stopCountdown();
    if (this.locked) {
      this.locked = false;
      this.onLockChange(false);
    }
  }

  private context(): common.UIAbilityContext | undefined {
    return this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
  }

  private begin(): void {
    if (this.mounted) {
      return;
    }
    this.mounted = true;
    const ctx = this.context();
    if (ctx !== undefined) {
      this.store.bind(ctx);
    }
  }

  private setLocked(locked: boolean): void {
    if (this.locked === locked) {
      return;
    }
    this.locked = locked;
    this.onLockChange(locked);
  }

  private stopCountdown(): void {
    if (this.countdownTimer >= 0) {
      clearInterval(this.countdownTimer);
      this.countdownTimer = -1;
    }
  }

  private startCountdown(): void {
    this.stopCountdown();
    this.secondsLeft = RESEND_SECONDS;
    this.countdownTimer = setInterval(() => {
      if (!this.mounted) {
        this.stopCountdown();
        return;
      }
      if (this.secondsLeft <= 1) {
        this.secondsLeft = 0;
        this.stopCountdown();
      } else {
        this.secondsLeft--;
      }
    }, 1000);
  }

  private normalizedCountryCode(): string {
    let code = this.countryCode.trim();
    if (code.length > 0 && !code.startsWith('+')) {
      code = '+' + code;
    }
    return code;
  }

  private isCountryCodeValid(): boolean {
    return /^\+\d{1,5}$/.test(this.normalizedCountryCode());
  }

  private isPhoneValid(): boolean {
    const digits = this.phone.trim();
    if (!/^\d+$/.test(digits)) {
      return false;
    }
    if (this.normalizedCountryCode() === '+86') {
      return /^1\d{10}$/.test(digits);
    }
    return digits.length >= 6 && digits.length <= 15;
  }

  private clearStaleNotice(): void {
    if (this.notice.length > 0 && !this.sending && !this.loggingIn) {
      this.setNotice('', false);
    }
  }

  private canRequestCode(): boolean {
    return this.mounted && !this.sending && !this.loggingIn && !this.captchaVisible &&
      this.secondsLeft === 0 && this.isCountryCodeValid() && this.isPhoneValid();
  }

  private canSubmit(): boolean {
    return this.mounted && !this.sending && !this.loggingIn && !this.captchaVisible &&
      this.isCountryCodeValid() && this.isPhoneValid() && this.smsCode.trim().length > 0;
  }

  private sendButtonLabel(): string {
    if (this.sending) {
      return '发送中…';
    }
    if (this.secondsLeft > 0) {
      return this.secondsLeft + ' 秒后重发';
    }
    return '获取验证码';
  }

  private setNotice(message: string, isError: boolean): void {
    this.notice = message;
    this.noticeError = isError;
  }

  private requestCode(): void {
    if (!this.canRequestCode()) {
      return;
    }
    this.setNotice('', false);
    this.captchaVisible = true;
    this.setLocked(true);
  }

  private handleCaptchaCancelled(): void {
    if (!this.mounted) {
      return;
    }
    this.captchaVisible = false;
    this.setNotice('已取消安全验证', false);
    this.setLocked(false);
  }

  private handleCaptchaFailed(message: string): void {
    if (!this.mounted) {
      return;
    }
    this.captchaVisible = false;
    this.setNotice(message, true);
    this.setLocked(false);
    hilog.warn(0x0, TAG, 'captcha failed');
  }

  private async handleCaptchaVerified(ticket: string, randStr: string): Promise<void> {
    if (!this.mounted) {
      return;
    }
    this.captchaVisible = false;
    this.sending = true;
    this.setNotice('正在发送验证码…', false);
    try {
      const deviceId = await this.store.loadDeviceId();
      if (deviceId.length === 0) {
        throw new Error('设备标识不可用，请稍后重试');
      }
      await this.store.sendSmsCode(deviceId, this.phone.trim(), this.normalizedCountryCode(), ticket, randStr);
      if (!this.mounted) {
        return;
      }
      this.setNotice('验证码已发送，请查收短信', false);
      hilog.info(0x0, TAG, 'sms code sent');
      this.startCountdown();
    } catch (error) {
      if (!this.mounted) {
        return;
      }
      const message = (error as Error).message;
      this.setNotice(message, true);
      hilog.error(0x0, TAG, 'send sms code failed: %{public}s', message);
    } finally {
      this.sending = false;
      if (this.mounted) {
        this.setLocked(false);
      }
    }
  }

  private async doSmsLogin(): Promise<void> {
    if (!this.canSubmit()) {
      return;
    }
    const phone = this.phone.trim();
    const smsCode = this.smsCode.trim();
    const countryCode = this.normalizedCountryCode();
    const ctx = this.context();
    if (ctx === undefined) {
      this.setNotice('无法获取应用上下文', true);
      return;
    }
    this.store.bind(ctx);
    this.loggingIn = true;
    this.setLocked(true);
    this.setNotice('正在登录 Oopz', false);
    let succeeded = false;
    try {
      const deviceId = await this.store.loadDeviceId();
      if (deviceId.length === 0) {
        throw new Error('设备标识不可用，请稍后重试');
      }
      const cred = await this.store.loginBySms(deviceId, phone, smsCode, countryCode);
      this.smsCode = '';
      hilog.info(0x0, TAG, 'sms login ok uid=%{public}s', cred.personUid);
      try {
        await this.store.loadSelfProfile();
      } catch (profileError) {
        hilog.warn(0x0, TAG, 'load self profile after sms login failed: %{public}s', (profileError as Error).message);
      }
      if (!this.mounted) {
        return;
      }
      this.onSignedIn();
      succeeded = true;
    } catch (error) {
      if (!this.mounted) {
        return;
      }
      const message = (error as Error).message;
      this.setNotice(message, true);
      hilog.error(0x0, TAG, 'sms login failed: %{public}s', message);
    } finally {
      this.loggingIn = false;
      if (this.mounted && !succeeded) {
        this.setLocked(false);
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.captchaVisible) {
        Row({ space: 8 }) {
          Text('安全验证')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text)
          Text('完成后将向 ' + this.normalizedCountryCode() + ' ' + this.phone.trim() + ' 发送验证码')
            .fontSize(12)
            .fontColor(getTheme(this.isDark).textMuted)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        TencentCaptchaWeb({
          onVerified: (ticket: string, randStr: string) => {
            this.handleCaptchaVerified(ticket, randStr);
          },
          onFailed: (message: string) => {
            this.handleCaptchaFailed(message);
          },
          onCancelled: () => {
            this.handleCaptchaCancelled();
          }
        })
      } else {
        Column({ space: 6 }) {
          Text('国家/地区码与手机号')
            .fontSize(13)
            .fontColor(getTheme(this.isDark).textSecondary)
          Row({ space: 8 }) {
            TextInput({ text: this.countryCode, placeholder: '+86' })
              .type(InputType.PhoneNumber)
              .constraintSize({ minWidth: 72, maxWidth: 96 })
              .height(46)
              .fontColor(getTheme(this.isDark).text)
              .placeholderColor(getTheme(this.isDark).textMuted)
              .backgroundColor(getTheme(this.isDark).surfaceAlt)
              .borderRadius(12)
              .border({ width: 1, color: getTheme(this.isDark).border })
              .maxLength(6)
              .enabled(!this.sending && !this.loggingIn)
              .accessibilityText('国家或地区码')
              .onChange((value: string) => {
                this.countryCode = value;
                this.clearStaleNotice();
              })

            TextInput({ text: this.phone, placeholder: '请输入手机号' })
              .type(InputType.PhoneNumber)
              .layoutWeight(1)
              .height(46)
              .fontColor(getTheme(this.isDark).text)
              .placeholderColor(getTheme(this.isDark).textMuted)
              .backgroundColor(getTheme(this.isDark).surfaceAlt)
              .borderRadius(12)
              .border({ width: 1, color: getTheme(this.isDark).border })
              .maxLength(20)
              .enabled(!this.sending && !this.loggingIn)
              .accessibilityText('手机号')
              .onChange((value: string) => {
                this.phone = value;
                this.clearStaleNotice();
              })
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text('短信验证码')
            .fontSize(13)
            .fontColor(getTheme(this.isDark).textSecondary)
          Row({ space: 8 }) {
            TextInput({ text: this.smsCode, placeholder: '请输入验证码' })
              .type(InputType.Number)
              .layoutWeight(1)
              .height(46)
              .fontColor(getTheme(this.isDark).text)
              .placeholderColor(getTheme(this.isDark).textMuted)
              .backgroundColor(getTheme(this.isDark).surfaceAlt)
              .borderRadius(12)
              .border({ width: 1, color: getTheme(this.isDark).border })
              .maxLength(8)
              .enabled(!this.sending && !this.loggingIn)
              .accessibilityText('短信验证码')
              .onChange((value: string) => {
                this.smsCode = value;
                this.clearStaleNotice();
              })

            Button(this.sendButtonLabel())
              .width(126)
              .height(46)
              .borderRadius(12)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(getTheme(this.isDark).accent)
              .backgroundColor(getTheme(this.isDark).accentSoft)
              .enabled(this.canRequestCode())
              .opacity(this.canRequestCode() ? 1 : 0.55)
              .accessibilityText(this.secondsLeft > 0 ? '重新获取验证码，' + this.secondsLeft + ' 秒后可重试' : '获取验证码')
              .onClick(() => { this.requestCode(); })
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Button(this.loggingIn ? '登录中…' : '登录')
          .width('100%')
          .height(46)
          .borderRadius(12)
          .backgroundColor(getTheme(this.isDark).accent)
          .fontColor(getTheme(this.isDark).accentText)
          .fontWeight(FontWeight.Medium)
          .shadow({ radius: 16, color: getTheme(this.isDark).accentSoft, offsetY: 4 })
          .enabled(this.canSubmit())
          .opacity(this.canSubmit() ? 1 : 0.55)
          .accessibilityText(this.loggingIn ? '正在登录' : '验证码登录')
          .onClick(() => { this.doSmsLogin(); })

        if (this.notice.length > 0) {
          Text(this.notice)
            .width('100%')
            .fontSize(13)
            .fontColor(this.noticeError ? getTheme(this.isDark).dangerForeground :
              getTheme(this.isDark).textSecondary)
            .textAlign(TextAlign.Center)
        }

        Text('验证码将发送至上方手机号，请勿向他人透露验证码。')
          .width('100%')
          .fontSize(11)
          .fontColor(getTheme(this.isDark).textMuted)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .onAppear(() => { this.begin(); })
  }
}
