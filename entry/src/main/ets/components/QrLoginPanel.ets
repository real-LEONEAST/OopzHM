import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { encodeQrCode, QR_SIZE } from '../common/QrCode';
import { getTheme } from '../common/Theme';
import { AppStore } from '../store/AppStore';
import type { OopzQrLoginStatus } from '../oopz/OopzSession';

const TAG: string = 'OopzQrLogin';
const POLL_INTERVAL_MS: number = 2500;
const FAST_POLL_INTERVAL_MS: number = 1200;
const MAX_POLL_FAILURES: number = 3;
const QR_QUIET_MODULES: number = 4;
const QR_MODULE_VP: number = 5;
const QR_CANVAS_VP: number = (QR_SIZE + QR_QUIET_MODULES * 2) * QR_MODULE_VP;

@Component
export struct QrLoginPanel {
  onSignedIn: () => void = () => {};
  onLockChange: (locked: boolean) => void = () => {};
  @State private phase: string = 'loading';
  @State private notice: string = '';
  @State private secondsLeft: number = 0;
  @State private hasQr: boolean = false;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzAppForeground') @Watch('onForegroundChanged') private appForeground: boolean = true;
  private readonly store: AppStore = AppStore.get();
  private readonly canvasContext: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private qrContext?: CanvasRenderingContext2D;
  private modules: boolean[][] = [];
  @State private mounted: boolean = false;
  private generation: number = 0;
  private deviceId: string = '';
  private activeCode: string = '';
  private deadlineMs: number = 0;
  private pollFailures: number = 0;
  private pollTimer: number = -1;
  private tickTimer: number = -1;
  @State private locked: boolean = false;

  aboutToDisappear(): void {
    this.mounted = false;
    this.generation++;
    this.stopTimers();
    this.releaseActiveCode();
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
    if (ctx === undefined) {
      this.phase = 'error';
      this.notice = '无法获取应用上下文';
      return;
    }
    this.store.bind(ctx);
    this.startSession();
  }

  private setLocked(locked: boolean): void {
    if (this.locked === locked) {
      return;
    }
    this.locked = locked;
    this.onLockChange(locked);
  }

  private stopPollTimer(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private stopTickTimer(): void {
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  private onForegroundChanged(): void {
    if (!this.mounted) {
      return;
    }
    if (!this.appForeground) {
      this.stopTimers();
      return;
    }
    if (this.isActivePhase() && this.activeCode.length > 0) {
      this.updateCountdown();
      if (this.isActivePhase() && this.activeCode.length > 0) {
        this.startTicker();
        this.schedulePoll(this.generation, this.activeCode, 0);
      }
    }
  }

  private stopTimers(): void {
    this.stopPollTimer();
    this.stopTickTimer();
  }

  private async cancelCode(deviceId: string, code: string): Promise<void> {
    try {
      await this.store.cancelQrLogin(deviceId, code);
    } catch (error) {
      hilog.warn(0x0, TAG, 'cancel qr failed: %{public}s', (error as Error).message);
    }
  }

  // 刷新、切换登录方式或离开页面时通知服务端作废当前二维码；不阻塞本地清理。
  private releaseActiveCode(): void {
    const code = this.activeCode;
    this.activeCode = '';
    if (code.length > 0 && this.deviceId.length > 0) {
      this.cancelCode(this.deviceId, code);
    }
  }

  private clearQr(): void {
    this.modules = [];
    this.hasQr = false;
    this.drawQr();
  }

  private drawQr(): void {
    const ctx = this.qrContext;
    if (ctx === undefined) {
      return;
    }
    ctx.clearRect(0, 0, QR_CANVAS_VP, QR_CANVAS_VP);
    if (!this.hasQr) {
      return;
    }
    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, QR_CANVAS_VP, QR_CANVAS_VP);
    ctx.fillStyle = '#000000';
    for (let r = 0; r < this.modules.length; r++) {
      const row = this.modules[r];
      for (let c = 0; c < row.length; c++) {
        if (row[c]) {
          ctx.fillRect((QR_QUIET_MODULES + c) * QR_MODULE_VP, (QR_QUIET_MODULES + r) * QR_MODULE_VP,
            QR_MODULE_VP, QR_MODULE_VP);
        }
      }
    }
  }

  private startSession(): void {
    this.generation++;
    this.stopTimers();
    this.releaseActiveCode();
    this.setLocked(false);
    this.pollFailures = 0;
    this.deadlineMs = 0;
    this.secondsLeft = 0;
    this.notice = '';
    this.phase = 'loading';
    this.clearQr();
    this.createTicket(this.generation);
  }

  private refresh(): void {
    if (!this.mounted || this.locked || this.phase === 'loading' || this.phase === 'success') {
      return;
    }
    this.startSession();
  }

  private isActivePhase(): boolean {
    return this.phase === 'waiting' || this.phase === 'scanned' || this.phase === 'confirming';
  }

  private isRefreshEnabled(): boolean {
    const idle = this.phase !== 'loading' && this.phase !== 'success';
    return idle && !this.locked && this.mounted;
  }

  private async createTicket(gen: number): Promise<void> {
    try {
      const deviceId = await this.store.loadDeviceId();
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      if (deviceId.length === 0) {
        throw new Error('无法获取设备标识');
      }
      const ticket = await this.store.createQrLogin(deviceId);
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      this.deviceId = deviceId;
      this.activeCode = ticket.code;
      this.deadlineMs = ticket.expireAt;
      try {
        this.modules = encodeQrCode(ticket.qrContent);
        this.hasQr = true;
        this.drawQr();
      } catch (error) {
        this.clearQr();
        throw new Error('二维码生成失败：' + (error as Error).message);
      }
      this.phase = 'waiting';
      this.notice = '请使用 Oopz App 扫码登录';
      this.updateCountdown();
      if (this.appForeground) {
        this.startTicker();
        this.schedulePoll(gen, ticket.code, POLL_INTERVAL_MS);
      }
      hilog.info(0x0, TAG, 'qr created bytes=%{public}d', ticket.qrContent.length);
    } catch (error) {
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      this.phase = 'error';
      this.notice = (error as Error).message;
      this.releaseActiveCode();
      this.clearQr();
      hilog.error(0x0, TAG, 'qr create failed: %{public}s', this.notice);
    }
  }

  private startTicker(): void {
    this.stopTickTimer();
    this.tickTimer = setInterval(() => {
      if (!this.mounted) {
        return;
      }
      this.updateCountdown();
    }, 1000);
  }

  private updateCountdown(): void {
    if (this.deadlineMs <= 0) {
      this.secondsLeft = 0;
      return;
    }
    const left = Math.max(0, Math.ceil((this.deadlineMs - Date.now()) / 1000));
    this.secondsLeft = left;
    if (left <= 0 && this.isActivePhase()) {
      this.generation++;
      this.stopTimers();
      this.activeCode = '';
      this.clearQr();
      this.phase = 'expired';
      this.notice = '二维码已过期，请刷新重试';
    }
  }

  private schedulePoll(gen: number, code: string, delayMs: number): void {
    if (!this.mounted || !this.appForeground || gen !== this.generation || this.activeCode !== code) {
      return;
    }
    this.stopPollTimer();
    this.pollTimer = setTimeout(() => {
      this.pollTimer = -1;
      this.pollOnce(gen, code);
    }, delayMs);
  }

  private async pollOnce(gen: number, code: string): Promise<void> {
    if (!this.mounted || !this.appForeground || gen !== this.generation || this.activeCode !== code) {
      return;
    }
    try {
      const status = await this.store.pollQrLogin(this.deviceId, code);
      if (!this.mounted || gen !== this.generation || this.activeCode !== code) {
        return;
      }
      this.pollFailures = 0;
      if (status.expireAt > 0) {
        this.deadlineMs = status.expireAt;
      }
      if (status.state === 'CONFIRMED') {
        await this.finishLogin(gen, status);
        return;
      }
      if (status.state === 'CANCELLED') {
        this.generation++;
        this.stopTimers();
        this.activeCode = '';
        this.clearQr();
        this.phase = 'cancelled';
        this.notice = '二维码已取消，请刷新重试';
        return;
      }
      if (status.state === 'EXPIRED') {
        this.generation++;
        this.stopTimers();
        this.activeCode = '';
        this.clearQr();
        this.phase = 'expired';
        this.notice = '二维码已过期，请刷新重试';
        return;
      }
      if (status.state === 'SCANNED') {
        this.phase = 'scanned';
        this.notice = '已扫码，请在 Oopz App 中确认登录';
        this.schedulePoll(gen, code, FAST_POLL_INTERVAL_MS);
      } else if (status.state === 'CONFIRMING') {
        this.phase = 'confirming';
        this.notice = '正在确认登录…';
        this.schedulePoll(gen, code, FAST_POLL_INTERVAL_MS);
      } else {
        this.phase = 'waiting';
        this.notice = '请使用 Oopz App 扫码登录';
        this.schedulePoll(gen, code, POLL_INTERVAL_MS);
      }
      this.updateCountdown();
    } catch (error) {
      if (!this.mounted || gen !== this.generation || this.activeCode !== code) {
        return;
      }
      this.pollFailures++;
      const message = (error as Error).message;
      if (this.pollFailures >= MAX_POLL_FAILURES) {
        this.generation++;
        this.stopTimers();
        this.activeCode = '';
        this.clearQr();
        this.phase = 'error';
        this.notice = message;
        hilog.error(0x0, TAG, 'qr poll failed: %{public}s', message);
        return;
      }
      this.notice = '网络波动，正在重试…';
      this.schedulePoll(gen, code, POLL_INTERVAL_MS);
    }
  }

  private async finishLogin(gen: number, status: OopzQrLoginStatus): Promise<void> {
    this.stopTimers();
    this.activeCode = '';
    this.setLocked(true);
    this.clearQr();
    this.phase = 'success';
    this.notice = '登录成功，正在同步账号…';
    try {
      const cred = await this.store.completeQrLogin(this.deviceId, status);
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      hilog.info(0x0, TAG, 'qr login ok uid=%{public}s', cred.personUid);
      try {
        await this.store.loadSelfProfile();
      } catch (profileError) {
        hilog.warn(0x0, TAG, 'load self profile after qr login failed: %{public}s', (profileError as Error).message);
      }
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      this.onSignedIn();
    } catch (error) {
      if (!this.mounted || gen !== this.generation) {
        return;
      }
      this.setLocked(false);
      this.phase = 'error';
      this.notice = (error as Error).message;
      hilog.error(0x0, TAG, 'qr login failed: %{public}s', this.notice);
    }
  }

  private overlayTitle(): string {
    if (this.phase === 'expired') {
      return '二维码已过期';
    }
    if (this.phase === 'cancelled') {
      return '二维码已取消';
    }
    if (this.phase === 'error') {
      return '暂时没有可用二维码';
    }
    return '';
  }

  build() {
    Column({ space: 14 }) {
      Stack({ alignContent: Alignment.Center }) {
        Canvas(this.canvasContext)
          .width(QR_CANVAS_VP)
          .height(QR_CANVAS_VP)
          .onReady(() => {
            this.qrContext = this.canvasContext;
            this.drawQr();
          })
        if (!this.hasQr) {
          if (this.phase === 'loading' || this.phase === 'success') {
            LoadingProgress()
              .width(32)
              .height(32)
              .color(getTheme(this.isDark).accent)
              .accessibilityText(this.phase === 'loading' ? '正在生成二维码' : '正在完成登录')
          } else {
            Column({ space: 8 }) {
              Text(this.overlayTitle())
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(getTheme(this.isDark).textSecondary)
              Text('点击下方按钮获取新的二维码')
                .fontSize(12)
                .fontColor(getTheme(this.isDark).textMuted)
            }
          }
        }
      }
      .width(QR_CANVAS_VP)
      .height(QR_CANVAS_VP)
      .borderRadius(16)
      .clip(true)
      .backgroundColor(this.hasQr ? '#FFFFFF' : getTheme(this.isDark).surfaceAlt)
      .border({ width: 1, color: getTheme(this.isDark).border })
      .accessibilityText(this.hasQr ? 'Oopz 登录二维码' : '二维码占位区')

      if (this.notice.length > 0) {
        Text(this.notice)
          .fontSize(13)
          .fontColor(this.phase === 'error' ? getTheme(this.isDark).dangerForeground :
            (this.isActivePhase() ? getTheme(this.isDark).text : getTheme(this.isDark).textSecondary))
          .textAlign(TextAlign.Center)
      }

      if (this.isActivePhase() && this.secondsLeft > 0) {
        Text('二维码 ' + this.secondsLeft + ' 秒后过期')
          .fontSize(12)
          .fontColor(getTheme(this.isDark).textMuted)
      }

      Button('刷新二维码')
        .width('100%')
        .height(42)
        .borderRadius(12)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .fontColor(getTheme(this.isDark).text)
        .fontSize(14)
        .border({ width: 1, color: getTheme(this.isDark).border })
        .enabled(this.isRefreshEnabled())
        .opacity(this.isRefreshEnabled() ? 1 : 0.55)
        .accessibilityText('刷新登录二维码')
        .onClick(() => { this.refresh(); })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .onAppear(() => { this.begin(); })
  }
}
