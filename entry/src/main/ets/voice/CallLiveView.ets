// Safe HarmonyOS Live View Kit wrapper for ongoing voice calls.
// Uses runtime SysCap + liveViewManager presence + isLiveViewEnabled() checks and try/catch
// so unsupported devices or missing entitlements never crash.

import { BusinessError } from '@kit.BasicServicesKit';
import { liveViewManager } from '@kit.LiveViewKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { hasSystemCapability } from '../common/PlatformCompat';

const TAG = 'OopzLiveView';
const LIVE_VIEW_CAPABILITY = 'SystemCapability.LiveView.LiveViewService';
const CALL_LIVE_VIEW_ID = 600101;
// Official scenario name verified in @hms.core.liveview.liveViewManager.d.ts.
// Requires corresponding AGC Live View entitlement on production/release apps.
const CALL_LIVE_VIEW_EVENT = 'TIMER';
const ERR_LIVE_VIEW_DISABLED = 1003500004;
const ERR_LIVE_VIEW_RIGHT_NOT_ENABLED = 1003500005;
const ERR_LIVE_VIEW_NOT_EXISTS = 1003500009;
const ERR_LIVE_VIEW_ENDED = 1003500010;
const DISABLED_RETRY_COOLDOWN_MS = 30 * 1000;
const MAX_SEQUENCE = 2147483647;
const MAX_TITLE_LENGTH = 64;

function truncateLabel(text: string, fallback: string): string {
  const cleaned = text.trim();
  if (cleaned.length === 0) return fallback;
  return cleaned.length > MAX_TITLE_LENGTH ? cleaned.slice(0, MAX_TITLE_LENGTH) : cleaned;
}

function hasLiveViewRuntime(): boolean {
  try {
    return typeof liveViewManager.isLiveViewEnabled === 'function' &&
      typeof liveViewManager.startLiveView === 'function' &&
      typeof liveViewManager.updateLiveView === 'function' &&
      typeof liveViewManager.stopLiveView === 'function';
  } catch {
    return false;
  }
}

export class CallLiveView {
  private static instance?: CallLiveView;

  static get(): CallLiveView {
    if (CallLiveView.instance === undefined) {
      CallLiveView.instance = new CallLiveView();
    }
    return CallLiveView.instance;
  }

  private active: boolean = false;
  private sequence: number = 0;
  private lifecycleGen: number = 0;
  private startedAt: number = 0;
  private entitlementUnavailable: boolean = false;
  private disabledRetryAfter: number = 0;

  isActive(): boolean {
    return this.active;
  }

  isSupported(): boolean {
    return !this.entitlementUnavailable &&
      hasSystemCapability(LIVE_VIEW_CAPABILITY) &&
      hasLiveViewRuntime();
  }

  private nextSequence(): number {
    this.sequence = this.sequence >= MAX_SEQUENCE ? 1 : this.sequence + 1;
    return this.sequence;
  }

  private buildLiveView(
    channelName: string,
    muted: boolean,
    speakingName: string,
    capsuleStatus: number,
    keepTime: number
  ): liveViewManager.LiveView {
    const title = truncateLabel(channelName, '语音频道');
    const statusText = muted
      ? '已静音'
      : (speakingName.trim().length > 0 ? `${truncateLabel(speakingName, '')} 正在说话` : '通话中');
    const elapsed = Math.max(0, Date.now() - this.startedAt);
    return {
      id: CALL_LIVE_VIEW_ID,
      event: CALL_LIVE_VIEW_EVENT,
      sequence: this.nextSequence(),
      isMute: true,
      timer: {
        time: elapsed,
        isCountdown: false,
        isPaused: false
      },
      liveViewData: {
        primary: {
          title: title,
          content: [
            { text: statusText, textColor: '#CC000000' }
          ],
          keepTime: keepTime,
          layoutData: {
            layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_DEFAULT
          }
        },
        capsule: {
          type: liveViewManager.CapsuleType.CAPSULE_TYPE_TIMER,
          status: capsuleStatus,
          content: muted ? '已静音' : '通话中',
          time: elapsed,
          isCountdown: false,
          isPaused: false,
          backgroundColor: muted ? '#FF4B5563' : '#FF0F766E'
        }
      }
    };
  }

  private handleLiveViewError(action: string, error: Object): void {
    const be = error as BusinessError;
    const code = typeof be.code === 'number' ? be.code : -1;
    if (code === ERR_LIVE_VIEW_RIGHT_NOT_ENABLED) {
      this.entitlementUnavailable = true;
      this.active = false;
      hilog.info(0x0, TAG, 'LiveView %{public}s missing entitlement (code=%{public}d), degrading silently', action, code);
      return;
    }
    if (code === ERR_LIVE_VIEW_DISABLED) {
      // System switch may be re-enabled by the user later; back off temporarily instead of permanently disabling.
      this.disabledRetryAfter = Date.now() + DISABLED_RETRY_COOLDOWN_MS;
      this.active = false;
      hilog.info(0x0, TAG, 'LiveView %{public}s disabled by user/system (code=%{public}d)', action, code);
      return;
    }
    if (code === ERR_LIVE_VIEW_NOT_EXISTS || code === ERR_LIVE_VIEW_ENDED) {
      this.active = false;
      return;
    }
    hilog.warn(0x0, TAG, 'LiveView %{public}s failed code=%{public}d', action, code);
  }

  private async ensureEnabled(): Promise<boolean> {
    if (!this.isSupported()) return false;
    if (Date.now() < this.disabledRetryAfter) return false;
    try {
      const enabled = await liveViewManager.isLiveViewEnabled();
      if (!enabled) {
        this.disabledRetryAfter = Date.now() + DISABLED_RETRY_COOLDOWN_MS;
        return false;
      }
      this.disabledRetryAfter = 0;
      return true;
    } catch (error) {
      this.handleLiveViewError('check', error as Object);
      return false;
    }
  }

  async start(channelName: string, muted: boolean): Promise<boolean> {
    const gen = ++this.lifecycleGen;
    if (!await this.ensureEnabled()) return false;
    if (gen !== this.lifecycleGen) return false;
    if (this.active) {
      return await this.update(channelName, muted, '');
    }
    this.startedAt = Date.now();
    try {
      const view = this.buildLiveView(channelName, muted, '', 1, 0);
      await liveViewManager.startLiveView(view);
      if (gen !== this.lifecycleGen) {
        // A concurrent stop() or newer start() superseded this call; clean up immediately.
        const cancelView = this.buildLiveView('语音频道', true, '', -1, 0);
        await liveViewManager.stopLiveView(cancelView).catch(() => {});
        return false;
      }
      this.active = true;
      return true;
    } catch (error) {
      if (gen === this.lifecycleGen) {
        this.handleLiveViewError('start', error as Object);
      }
      return false;
    }
  }

  async update(channelName: string, muted: boolean, speakingName: string = ''): Promise<boolean> {
    if (!this.active || !this.isSupported()) return false;
    const gen = this.lifecycleGen;
    try {
      const view = this.buildLiveView(channelName, muted, speakingName, 1, 0);
      await liveViewManager.updateLiveView(view);
      return gen === this.lifecycleGen;
    } catch (error) {
      if (gen === this.lifecycleGen) {
        this.handleLiveViewError('update', error as Object);
      }
      return false;
    }
  }

  async stop(): Promise<boolean> {
    this.lifecycleGen++;
    if (!this.active) return false;
    this.active = false;
    if (!hasSystemCapability(LIVE_VIEW_CAPABILITY) || !hasLiveViewRuntime()) return false;
    try {
      const view = this.buildLiveView('语音频道', true, '', -1, 0);
      await liveViewManager.stopLiveView(view);
      return true;
    } catch (error) {
      this.handleLiveViewError('stop', error as Object);
      return false;
    }
  }
}
