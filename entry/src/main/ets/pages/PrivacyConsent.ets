import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WindowBackground } from '../components/WindowBackground';
import { AppSpacing, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { openLegalPage } from '../common/LegalLinks';
import { AppStore } from '../store/AppStore';
import {
  CONTACT_EMAIL, PRIVACY_POLICY_URL, PRIVACY_POLICY_VERSION, USER_AGREEMENT_URL
} from '../common/PrivacyPolicy';
import { hasValidPrivacyConsent, loadPrivacyConsent, savePrivacyConsent } from '../common/PrivacyConsentStore';

const TAG = 'OopzPrivacyConsent';
const DEFAULT_NEXT_PAGE = 'pages/NativeVoice';

@Entry
@Component
struct PrivacyConsent {
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @State private busy: boolean = false;
  @State private notice: string = '';

  aboutToAppear(): void {
    this.skipWhenAlreadyAccepted();
  }

  private context(): common.UIAbilityContext | undefined {
    return this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
  }

  private nextPage(): string {
    const page = AppStorage.get<string>('oopzConsentNextPage');
    return page !== undefined && page.length > 0 ? page : DEFAULT_NEXT_PAGE;
  }

  private async skipWhenAlreadyAccepted(): Promise<void> {
    const context = this.context();
    if (context === undefined) return;
    const record = await loadPrivacyConsent(context);
    if (!hasValidPrivacyConsent(record)) return;
    AppStorage.setOrCreate<boolean>('oopzPrivacyConsentRequired', false);
    AppStore.get().setPrivacyConsentGranted(true);
    this.leave();
  }

  private leave(): void {
    const next = this.nextPage();
    if (next === DEFAULT_NEXT_PAGE) AppStorage.setOrCreate<boolean>('oopzStartupCoverPending', true);
    this.getUIContext().getRouter().replaceUrl({ url: next }).catch((error: Error) => {
      hilog.warn(0x0, TAG, 'Unable to continue after consent: %{public}s', error.message);
    });
  }

  private async accept(): Promise<void> {
    if (this.busy) return;
    const context = this.context();
    if (context === undefined) {
      this.notice = '暂时无法读取本机存储，请稍后重试';
      return;
    }
    this.busy = true;
    this.notice = '';
    try {
      await savePrivacyConsent(context);
      AppStorage.setOrCreate<boolean>('oopzPrivacyConsentRequired', false);
      AppStorage.setOrCreate<string>('oopzPrivacyConsentVersion', PRIVACY_POLICY_VERSION);
      AppStore.get().setPrivacyConsentGranted(true);
      this.leave();
    } catch (error) {
      this.notice = '无法保存同意状态，请检查本机存储后重试';
      hilog.warn(0x0, TAG, 'Unable to save consent state');
    } finally {
      this.busy = false;
    }
  }

  private reject(): void {
    if (this.busy) return;
    const context = this.context();
    if (context === undefined) {
      this.notice = '暂时无法退出应用，请从系统任务中关闭';
      return;
    }
    this.busy = true;
    this.notice = '';
    context.terminateSelf().catch(() => {
      this.busy = false;
      this.notice = '无法自动退出，请从系统任务中关闭应用';
    });
  }

  private openPolicy(uri: string): void {
    const context = this.context();
    if (context !== undefined) openLegalPage(context, uri);
  }

  @Builder
  private policyLink(label: string, uri: string) {
    Text(label)
      .fontSize(14)
      .fontColor(getTheme(this.isDark).accent)
      .decoration({ type: TextDecorationType.Underline, color: getTheme(this.isDark).accent })
      .padding({ top: 6, bottom: 6, right: 10 })
      .accessibilityText('打开' + label)
      .onClick(() => { this.openPolicy(uri); })
  }

  @Builder
  private fact(text: string) {
    Row({ space: 8 }) {
      Text('·').fontSize(15).fontColor(getTheme(this.isDark).accent)
      Text(text)
        .fontSize(14)
        .fontColor(getTheme(this.isDark).textSecondary)
        .lineHeight(21)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Stack() {
      WindowBackground({ color: getTheme(this.isDark).bg })
      Scroll() {
        Column({ space: AppSpacing.gap }) {
          Row({ space: 12 }) {
            Image($r('app.media.app_icon')).width(52).height(52).borderRadius(14)
            Column({ space: 2 }) {
              Text('OopzHM').fontSize(24).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).text)
              Text('第三方 Oopz 鸿蒙客户端 · LEONEAST')
                .fontSize(12)
                .fontColor(getTheme(this.isDark).textMuted)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          Column({ space: 10 }) {
            Text('欢迎使用 OopzHM')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(getTheme(this.isDark).text)
            Text('在继续前，请了解以下说明并选择是否同意。')
              .fontSize(14)
              .fontColor(getTheme(this.isDark).textSecondary)
            this.fact('OopzHM 由 LEONEAST 基于网页版开发，是第三方 Oopz 客户端，并非 Oopz 官方出品，与 Oopz、声网等不存在隶属或背书关系。')
            this.fact('登录、聊天和语音会使用你的 Oopz 账号、会话令牌、设备 ID、聊天与图片内容、域和频道信息以及麦克风音频。账号与业务数据实际由 Oopz 服务处理。')
            this.fact('麦克风只在你进入语音频道并主动使用通话或网页开麦时申请，用于实时通话；拒绝后仍可浏览和聊天。通话期间可能申请后台长时任务，以便切到后台或锁屏后继续。')
            this.fact('本机仅保存同意状态、登录会话、设备 ID、界面设置以及必要的临时缓存。未同意前不会恢复业务会话、连接 Oopz 服务、加载远端网页或初始化语音引擎。')
          }
          .width('100%')
          .padding(AppSpacing.card)
          .backgroundColor(getTheme(this.isDark).surfaceSolid)
          .borderRadius(AppSpacing.radiusLg)
          .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
          .alignItems(HorizontalAlign.Start)

          Column({ space: 6 }) {
            Text('完整文本')
              .fontSize(13)
              .fontColor(getTheme(this.isDark).textMuted)
            Row({ space: 6 }) {
              this.policyLink('《隐私政策》', PRIVACY_POLICY_URL)
              this.policyLink('《用户协议》', USER_AGREEMENT_URL)
            }
            Text('链接将在系统浏览器中打开，不影响你继续阅读本页。若无法打开，可复制以下地址：')
              .fontSize(12)
              .fontColor(getTheme(this.isDark).textSecondary)
            Text(PRIVACY_POLICY_URL)
              .fontSize(11)
              .fontColor(getTheme(this.isDark).textSecondary)
              .copyOption(CopyOptions.LocalDevice)
            Text(USER_AGREEMENT_URL)
              .fontSize(11)
              .fontColor(getTheme(this.isDark).textSecondary)
              .copyOption(CopyOptions.LocalDevice)
            Text('联系邮箱：' + CONTACT_EMAIL)
              .fontSize(12)
              .fontColor(getTheme(this.isDark).textSecondary)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 10 }) {
            Button(this.busy ? '正在保存…' : '同意并继续')
              .width('100%')
              .height(46)
              .borderRadius(AppSpacing.radiusSm)
              .backgroundColor(getTheme(this.isDark).accent)
              .fontColor(getTheme(this.isDark).accentText)
              .fontWeight(FontWeight.Medium)
              .enabled(!this.busy)
              .accessibilityText('同意隐私政策并继续使用 OopzHM')
              .onClick(() => { this.accept(); })
            Button('不同意并退出')
              .width('100%')
              .height(44)
              .borderRadius(AppSpacing.radiusSm)
              .backgroundColor(getTheme(this.isDark).surfaceAlt)
              .fontColor(getTheme(this.isDark).text)
              .enabled(!this.busy)
              .accessibilityText('不同意并退出应用')
              .onClick(() => { this.reject(); })
            if (this.notice.length > 0) {
              Text(this.notice)
                .fontSize(13)
                .fontColor(getTheme(this.isDark).dangerForeground)
            }
          }
          .width('100%')

          Text('点击“同意并继续”表示你已阅读并同意《隐私政策》和《用户协议》。同意状态仅保存在本机，政策版本更新后会再次征求同意。')
            .fontSize(12)
            .fontColor(getTheme(this.isDark).textMuted)
            .lineHeight(18)

          Text('生效及更新日期：' + PRIVACY_POLICY_VERSION)
            .fontSize(11)
            .fontColor(getTheme(this.isDark).textMuted)
        }
        .width('100%')
        .constraintSize({ maxWidth: 680 })
        .padding({
          left: AppSpacing.page + this.safeArea.contentLeft,
          right: AppSpacing.page + this.safeArea.contentRight,
          top: 28,
          bottom: 28
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(getTheme(this.isDark).bg)
  }
}
