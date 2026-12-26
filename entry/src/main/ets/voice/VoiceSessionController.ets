import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import type { audio } from '@kit.AudioKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import type { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { IS_MATE90_EMULATOR } from '../common/BuildFlags';
import { CallContinuationCoordinator, ContinuationPayload, isContinuationPayloadExpired } from '../common/CallContinuation';
import { supportsApi, supportsHarmonyVersion } from '../common/PlatformCompat';
import { DEFAULT_VOICE_MODE, resolveVoiceMode, VoiceMode } from '../common/VoiceMode';
import { PcTrayManager, TrayCallAction } from '../desktop/PcTrayManager';
import type { OopzArea, OopzCred, OopzRoom, OopzVoiceChannel } from '../oopz/OopzSession';
import type { VoicePresenceChange } from '../oopz/OopzWs';
import { isVoiceJoinBusy, isVoiceTakeover } from '../oopz/VoiceConflict';
import { AppStore, DEFAULT_MIC_GAIN } from '../store/AppStore';
import { CallLiveView } from './CallLiveView';
import type { AudioVolumeInfo, NativeRtcCall, RtcCallEvents, RtcRoom } from './NativeRtcCall';
import { VoiceAudioRoute, VoiceFocusChange, VoiceRouteStatus, volumeLabel } from './VoiceAudioRoute';
import { VoiceBackgroundTest, VoiceTaskState } from './VoiceBackgroundTest';

const TAG = 'OopzNativeVoice';
const CONTINUOUS_TASK_CAPABILITY = 'SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask';
const MIC_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';
const KEEP_ALIVE_MS = 20000;
const RTC_JOIN_TIMEOUT_MS = 20000;
const SOURCE_RELEASE_TIMEOUT_MS = 2500;
const HANDOFF_SETTLE_MS = 900;
const HANDOFF_RETRY_MS: number[] = [600, 1400];
const STABLE_CONNECTION_MS = 30000;
const SPEAK_HOLD_MS = 440;
const REMOTE_SPEECH_MIN_VOLUME = 24;
const REMOTE_SPEECH_SAMPLE_WINDOW_MS = 360;
const INITIAL_PEER_SYNC_MS = 1600;
const AUDIO_INTERRUPTED = '系统音频暂时中断';
// Agora 4.4.2 ConnectionChangedReason and ErrorCode are distinct number spaces.
// Keep the SDK dynamically loaded (the emulator has no RTC library).
const SAME_UID_LOGIN = 19;
const BANNED_BY_SERVER = 3;
const REJECTED_BY_SERVER = 10;
const ERR_JOIN_CHANNEL_REJECTED = 17;
const ERR_CLIENT_IS_BANNED_BY_SERVER = 123;
const OTHER_DEVICE = '通话已切换至其他设备';

export enum CallState {
  IDLE,
  JOINING,
  CONNECTED,
  RECONNECTING,
  LEAVING,
  HANDING_OFF
}

export interface VoiceSessionSnapshot {
  state: CallState;
  areaId: string;
  channelId: string;
  title: string;
  notice: string;
  peers: number;
  muted: boolean;
  speakerMuted: boolean;
  rates: string;
  routes: VoiceRouteStatus;
  memberRevision: number;
}

export interface MemberAudioState {
  muted: boolean;
  speaking: boolean;
  volume: number;
  localMuted: boolean;
}

interface VoiceAttempt {
  generation: number;
  cred: OopzCred;
  area: OopzArea;
  channel: OopzVoiceChannel;
  entering: boolean;
  renewing: boolean;
  continuation?: ContinuationPayload;
  retries: number;
  reconnects: number;
  connectedAt: number;
  room?: OopzRoom;
}

type CallListener = (snapshot: VoiceSessionSnapshot) => void;
type SpeakingListener = (pid: number, speaking: boolean) => void;

export class VoiceSessionController {
  private static instance?: VoiceSessionController;

  static get(): VoiceSessionController {
    if (VoiceSessionController.instance === undefined) VoiceSessionController.instance = new VoiceSessionController();
    return VoiceSessionController.instance;
  }

  private readonly store: AppStore = AppStore.get();
  private readonly listeners = new Set<CallListener>();
  private readonly speakingListeners = new Set<SpeakingListener>();
  private readonly voiceTask = new VoiceBackgroundTest();
  private readonly route = new VoiceAudioRoute();
  private readonly peerPids = new Set<number>();
  private readonly remoteMutedPids = new Set<number>();
  private readonly speakingHoldUntil = new Map<number, number>();
  private readonly lastRemoteSpeechSample = new Map<number, number>();
  private readonly memberVolume = new Map<number, number>();
  private readonly localMutedPids = new Set<number>();
  private context?: common.UIAbilityContext;
  private rtc?: NativeRtcCall;
  private loadingRtc?: Promise<void>;
  private unsubscribeLogout?: () => void;
  private unsubscribeRevoked?: () => void;
  private unsubscribeMicGain?: () => void;
  private observingCancellation: boolean = false;

  private state: CallState = CallState.IDLE;
  private call?: VoiceAttempt;
  private notice: string = '';
  private rates: string = '';
  private mode: VoiceMode = DEFAULT_VOICE_MODE;
  private routes = new VoiceRouteStatus();
  private peers: number = 0;
  private memberRevision: number = 0;
  private capturing: boolean = false;
  private muted: boolean = false;
  private speakerMuted: boolean = false;
  private liveViewSpeakingName: string = '';
  private lastLiveViewUpdateAt: number = 0;
  private foreground: boolean = false;
  private audioInterrupted: boolean = false;
  private audioResumePending: boolean = false;
  private timeoutRecoveryAttempted: boolean = false;
  private audioEpoch: number = 0;
  private requestedAudioResume: number = -1;
  private resumingAudio: Promise<void> = Promise.resolve();
  private hiddenAt: number = 0;
  private lastStatsAt: number = 0;
  private peerCuesAfter: number = Number.POSITIVE_INFINITY;

  private joinGeneration: number = 0;
  private joinTimer: number = -1;
  private retryTimer: number = -1;
  private keepAliveTimer: number = -1;
  private speakDecayTimer: number = -1;
  private taskAttempted: boolean = false;
  private startingTask?: Promise<void>;
  private membershipWork: Promise<void> = Promise.resolve();
  private audioCleanup?: Promise<void>;
  private audioCloseFailed: boolean = false;
  private leaving?: Promise<void>;

  private constructor() {}

  attach(context: common.UIAbilityContext): void {
    if (this.context === context) return;
    this.context = context;
    this.unsubscribeLogout = this.store.subscribeBeforeLogout(() => this.leave());
    this.unsubscribeRevoked = this.store.subscribeVoiceRevoked((event?: VoicePresenceChange) => {
      const call = this.call;
      if (!call || !this.isCurrent(call)) {
        if (!event) {
          // An account replacement may arrive while a page is preparing or a room switch is draining.
          this.joinGeneration++;
          CallContinuationCoordinator.get().cancelPendingCall();
          this.setNotice(OTHER_DEVICE);
        }
        return;
      }
      if (event && (!this.canControlAudio() || event.areaId !== call.area.areaId ||
        event.channelId !== call.channel.channelId)) return;
      this.leaveLocalOnly(event ? '已被移出语音频道' : OTHER_DEVICE);
    });
    this.unsubscribeMicGain = this.store.subscribeMicGain((gain: number) => { this.applyMicGain(gain); });
    PcTrayManager.get().setCallActionHandler((action: TrayCallAction) => { this.handleTrayAction(action); });
    if (!IS_MATE90_EMULATOR) this.loadingRtc = this.loadRtc(context);
    if (supportsApi(15, CONTINUOUS_TASK_CAPABILITY)) {
      try {
        backgroundTaskManager.on('continuousTaskCancel', this.onTaskCancelled);
        this.observingCancellation = true;
      } catch {
        hilog.warn(0x0, TAG, 'Unable to observe task cancellation');
      }
    }
  }

  async destroy(context: common.UIAbilityContext): Promise<void> {
    if (this.context !== context) return;
    const cleanup = this.leave();
    this.context = undefined;
    this.unsubscribeLogout?.();
    this.unsubscribeLogout = undefined;
    this.unsubscribeRevoked?.();
    this.unsubscribeRevoked = undefined;
    this.unsubscribeMicGain?.();
    this.unsubscribeMicGain = undefined;
    PcTrayManager.get().setCallActionHandler(undefined);
    if (this.observingCancellation && supportsApi(15, CONTINUOUS_TASK_CAPABILITY)) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', this.onTaskCancelled);
      } catch {
        hilog.warn(0x0, TAG, 'Unable to remove task cancellation observer');
      }
    }
    this.observingCancellation = false;
    await cleanup;
    await this.membershipWork;
    if (this.context === undefined) this.rtc = undefined;
  }

  setForeground(foreground: boolean): void {
    if (this.foreground === foreground) return;
    this.foreground = foreground;
    this.lastStatsAt = 0;
    if (!foreground) {
      this.hiddenAt = Date.now();
      hilog.info(0x0, TAG, 'Native app background, state=%{public}d task=%{public}d',
        this.state, this.voiceTask.isRunning() ? 1 : 0);
      return;
    }
    if (this.hiddenAt > 0) {
      const seconds = Math.round((Date.now() - this.hiddenAt) / 1000);
      this.hiddenAt = 0;
      hilog.info(0x0, TAG, 'Native app foreground after %{public}d seconds, state=%{public}d', seconds, this.state);
      this.resumeCallAudio();
    }
  }

  subscribe(listener: CallListener): () => void {
    this.listeners.add(listener);
    listener(this.snapshot());
    return (): void => { this.listeners.delete(listener); };
  }

  subscribeSpeaking(listener: SpeakingListener): () => void {
    this.speakingListeners.add(listener);
    return (): void => { this.speakingListeners.delete(listener); };
  }

  getPeerPids(): number[] {
    return Array.from(this.peerPids);
  }

  getMemberAudio(pid: number, isSelf: boolean): MemberAudioState {
    const muted = isSelf ? this.muted : this.remoteMutedPids.has(pid);
    return {
      muted: muted,
      speaking: (isSelf || pid > 0) && !muted && (this.speakingHoldUntil.get(isSelf ? 0 : pid) ?? 0) > Date.now(),
      volume: this.memberVolume.get(pid) ?? 100,
      localMuted: this.localMutedPids.has(pid)
    };
  }

  refreshRoute(): void {
    this.route.refresh();
  }

  async switchBuiltInOutput(): Promise<string> {
    if (!this.canControlAudio() || this.mode !== 'native-voip') return '';
    return this.route.switchBuiltInOutput();
  }

  getMediaInputs(): audio.AudioDeviceDescriptors {
    return this.route.getMediaInputs();
  }

  async selectMediaInput(device?: audio.AudioDeviceDescriptor): Promise<void> {
    await this.route.selectMediaInput(device);
  }

  isTransitioning(): boolean {
    return this.state === CallState.JOINING || this.state === CallState.HANDING_OFF || this.leaving !== undefined;
  }

  async readyForContinuation(): Promise<boolean> {
    await this.loadingRtc;
    await this.leaving;
    return this.context !== undefined && this.rtc !== undefined && !this.store.isLoggingOut();
  }

  async switchRoom(area?: OopzArea, channel?: OopzVoiceChannel, continuation?: ContinuationPayload): Promise<void> {
    if (this.state === CallState.HANDING_OFF || area === undefined || channel === undefined || channel.type === 'TEXT') return;
    const cleanup = this.leave('正在切换语音频道');
    const generation = this.joinGeneration;
    await cleanup;
    if (generation === this.joinGeneration) await this.join(area, channel, continuation);
  }

  async join(area?: OopzArea, channel?: OopzVoiceChannel, continuation?: ContinuationPayload): Promise<void> {
    if (this.state !== CallState.IDLE || this.leaving !== undefined || this.store.isLoggingOut()) {
      if (continuation) this.setNotice('通话状态已变化，请稍后手动加入');
      return;
    }
    const context = this.context;
    const rtc = this.rtc;
    if (context === undefined || rtc === undefined) {
      this.setNotice('语音引擎尚未就绪');
      return;
    }
    const cred = this.store.session.getCred();
    if (cred === undefined || area === undefined || channel === undefined || channel.type === 'TEXT') {
      this.setNotice('请先选择一个语音频道');
      return;
    }

    const call: VoiceAttempt = {
      generation: ++this.joinGeneration, cred: cred, area: area, channel: channel, entering: false, renewing: false,
      continuation: continuation, retries: 0, reconnects: 0, connectedAt: 0
    };
    this.call = call;
    this.state = CallState.JOINING;
    this.notice = '正在申请麦克风权限';
    this.syncCallStore();
    this.publish();
    try {
      await this.store.loadUiPrefs(context);
      if (!this.isCurrent(call)) return;
      const auth = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, [MIC_PERMISSION]);
      if (!this.isCurrent(call)) return;
      if (auth.authResults[0] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        if (continuation) hilog.warn(0x0, TAG, 'Continuation failed: microphone permission denied');
        await this.leave('请允许麦克风权限后再加入语音频道');
        return;
      }

      if (continuation && isContinuationPayloadExpired(continuation)) {
        await this.leave('接续已过期，请手动加入语音频道');
        return;
      }
      // One deadline covers settle time, all HTTP/RTC attempts and their backoff.
      const timer = setTimeout(() => {
        if (this.joinTimer === timer && this.state === CallState.JOINING) this.leave('进房超时，请检查网络连接后手动加入');
      }, RTC_JOIN_TIMEOUT_MS);
      this.joinTimer = timer;
      if (continuation) {
        this.setNotice('正在等待原设备释放通话');
        this.retryTimer = setTimeout(() => { this.connect(call); }, HANDOFF_SETTLE_MS);
      } else {
        await this.connect(call);
      }
    } catch {
      if (this.isCurrent(call)) await this.leave('无法加入语音频道');
    }
  }

  private async connect(call: VoiceAttempt): Promise<void> {
    if (!this.isCurrent(call)) return;
    const context = this.context;
    const rtc = this.rtc;
    if (!context || !rtc) {
      await this.leave('语音引擎尚未就绪');
      return;
    }
    try {
      if (call.continuation && isContinuationPayloadExpired(call.continuation)) {
        await this.leave('接续已过期，请手动加入语音频道');
        return;
      }
      const mode = resolveVoiceMode(AppStorage.get<VoiceMode>('oopzVoiceMode'));
      this.setNotice('正在进入语音频道');
      const room = call.room ?? await this.enterRoom(call);
      if (room === undefined || !this.isCurrent(call)) return;
      call.room = room;
      this.setNotice('正在连接语音服务');
      const started = await this.startCallAudio(context, rtc, room, mode, call);
      if (started || !this.isCurrent(call)) return;
      if (mode !== 'native-voip') {
        await this.leave('语音初始化失败，请重试');
        return;
      }
      await this.closeCallAudio();
      if (!this.isCurrent(call)) return;
      this.audioInterrupted = false;
      this.audioResumePending = false;
      this.timeoutRecoveryAttempted = false;
      this.updateVoiceRoute(new VoiceRouteStatus());
      this.setNotice('原生 VoIP 初始化失败，本次使用标准语音');
      if (!await this.startCallAudio(context, rtc, room, 'standard', call) && this.isCurrent(call)) {
        await this.leave('语音初始化失败，请重试');
      }
    } catch (error) {
      if (!this.isCurrent(call)) return;
      const message = (error as Error).message;
      const known = /^(启用原生音频失败|原生 SDK 拒绝进房)（-?\d+）$/.test(message);
      await this.leave(known ? message : '无法加入语音频道');
    }
  }

  private joinRejected(call: VoiceAttempt): void {
    if (!this.isCurrent(call)) return;
    if (!call.continuation || this.state !== CallState.JOINING || call.retries >= HANDOFF_RETRY_MS.length) {
      this.leaveLocalOnly('语音连接冲突，请稍后手动加入');
      return;
    }
    // Invalidate every callback from this engine before releasing it. Reuse a valid
    // room on RTC-only rejection, so retries do not register the same account again.
    const next: VoiceAttempt = {
      generation: ++this.joinGeneration, cred: call.cred, area: call.area, channel: call.channel,
      entering: call.entering, renewing: false, continuation: call.continuation, retries: call.retries + 1,
      reconnects: 0, connectedAt: 0, room: call.room
    };
    this.call = next;
    this.setNotice('原设备连接尚未释放，正在重试');
    hilog.warn(0x0, TAG, 'Continuation retry=%{public}d', next.retries);
    Promise.resolve().then(() => this.closeCallAudio()).then(() => {
      if (!this.isCurrent(next)) return;
      if (this.audioCloseFailed) {
        this.leaveLocalOnly('语音资源释放失败，请稍后手动加入');
        return;
      }
      this.retryTimer = setTimeout(() => { this.connect(next); }, HANDOFF_RETRY_MS[call.retries]);
    });
  }

  private async enterRoom(call: VoiceAttempt): Promise<OopzRoom | undefined> {
    const request = this.membershipWork.then(async (): Promise<OopzRoom | undefined> => {
      if (!this.isCurrent(call)) return undefined;
      if (call.continuation && isContinuationPayloadExpired(call.continuation)) {
        throw new Error('接续已过期，请手动加入语音频道');
      }
      call.entering = true;
      if (call.continuation) hilog.info(0x0, TAG, 'Continuation join');
      return await this.store.session.enter(call.area.areaId, call.channel.channelId);
    });
    this.membershipWork = request.then(() => {}, () => {});
    try {
      return await request;
    } catch (error) {
      if (!this.isCurrent(call)) return undefined;
      const message = (error as Error).message;
      if (isVoiceTakeover(message)) this.leaveLocalOnly(OTHER_DEVICE);
      else if (isVoiceJoinBusy(message)) this.joinRejected(call);
      else await this.leave(message);
      return undefined;
    }
  }

  private isCurrent(call: VoiceAttempt): boolean {
    return this.state !== CallState.HANDING_OFF && call.generation === this.joinGeneration &&
      this.store.session.getCred() === call.cred;
  }

  private scheduleKeepAlive(call: VoiceAttempt): void {
    if (!this.isCurrent(call) || this.state !== CallState.CONNECTED) return;
    clearTimeout(this.keepAliveTimer);
    this.keepAliveTimer = setTimeout(() => { this.renew(call); }, KEEP_ALIVE_MS);
  }

  private renew(call: VoiceAttempt): void {
    if (!this.isCurrent(call) || this.state !== CallState.CONNECTED || call.renewing) return;
    clearTimeout(this.keepAliveTimer);
    call.renewing = true;
    this.membershipWork = this.membershipWork.then(async (): Promise<void> => {
      if (!this.isCurrent(call) || this.state !== CallState.CONNECTED) return;
      const token = await this.store.session.refresh(call.area.areaId, call.channel.channelId);
      if (this.isCurrent(call) && this.canControlAudio() && this.rtc?.renewToken(token) !== 0) {
        this.setNotice('语音令牌续期失败');
      }
    }).catch((error: Error) => {
      if (!this.isCurrent(call)) return;
      if (isVoiceTakeover(error.message) || isVoiceJoinBusy(error.message)) this.leaveLocalOnly(OTHER_DEVICE);
      else hilog.warn(0x0, TAG, 'Oopz keep-alive failed');
    }).finally(() => {
      call.renewing = false;
      if (this.isCurrent(call)) this.scheduleKeepAlive(call);
    });
  }

  async handOff(): Promise<boolean> {
    if (!this.canControlAudio() || this.leaving || !this.call) return false;
    let timer = -1;
    const timeout = new Promise<boolean>((resolve) => {
      timer = setTimeout(() => {
        this.setNotice('接续未完成，本机已退出语音，可手动重新加入');
        resolve(false);
      }, SOURCE_RELEASE_TIMEOUT_MS);
    });
    // Even though refresh cannot be cancelled, the async onContinue result must not
    // allow another device to enter until that last account mutation has settled.
    const drain = Promise.race([this.membershipWork.then(() => true), timeout]);
    this.call.entering = false;
    const cleanup = this.endCall('通话已流转至其他设备，若接续未完成可手动重新加入', drain);
    const ready = await Promise.race([cleanup.then(() => true), timeout]).catch(() => false);
    clearTimeout(timer);
    return ready && !this.audioCloseFailed && this.state === CallState.IDLE && !this.store.isLoggingOut();
  }

  private leaveLocalOnly(status: string): Promise<void> {
    // removeFromChannel targets a person, not a device. A late DELETE would evict the new owner.
    CallContinuationCoordinator.get().cancelPendingCall();
    if (this.call) this.call.entering = false;
    return this.leave(status);
  }

  leave(status: string = ''): Promise<void> {
    return this.endCall(status);
  }

  private endCall(status: string, handoffDrain?: Promise<boolean>): Promise<void> {
    this.joinGeneration++;
    if (this.leaving !== undefined) return this.leaving;
    if (this.state === CallState.IDLE) return Promise.resolve();
    const call = this.call;
    if (call !== undefined) {
      if (call.continuation) {
        hilog.warn(0x0, TAG, 'Continuation failed before RTC joined, enterRequested=%{public}d', call.entering ? 1 : 0);
        // removeFromChannel targets the account, not this device. The source may still be in the room.
        call.entering = false;
      }
      // Refresh uses the enter endpoint too. Cancel timers and audio now, then drain any
      // dispatched mutation before deleting membership or letting a newer room enter.
      if (call.entering) this.membershipWork = this.membershipWork.then(() => this.removeMembership(call));
    }
    this.state = handoffDrain ? CallState.HANDING_OFF : CallState.LEAVING;
    this.syncCallStore();
    this.notice = status;
    this.audioEpoch++;
    clearTimeout(this.joinTimer);
    clearTimeout(this.retryTimer);
    clearTimeout(this.keepAliveTimer);
    this.clearSpeaking();
    const context = this.context;
    // onContinue must dispatch leave even on synchronous API levels. For SDK callbacks
    // defer destruction until we have unwound the callback stack.
    const cleanup = handoffDrain ? this.finishLeave(context, handoffDrain) :
      Promise.resolve().then(() => this.finishLeave(context));
    this.leaving = cleanup.finally(() => {
      this.leaving = undefined;
    });
    this.publish();
    return this.leaving;
  }

  private async removeMembership(call: VoiceAttempt): Promise<void> {
    if (!call.entering) return;
    try {
      await this.store.session.leave(call.area.areaId, call.channel.channelId, call.cred);
      if (this.store.session.getCred() === call.cred && !this.store.isLoggingOut()) this.refreshPresence(call);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Oopz leave failed: %{public}s', (error as Error).message);
    }
  }

  private closeCallAudio(): Promise<void> {
    if (this.audioCleanup !== undefined) return this.audioCleanup;
    this.audioCloseFailed = false;
    const routeCleanup = this.route.close().catch(() => {
      this.audioCloseFailed = true;
      hilog.warn(0x0, TAG, 'System audio cleanup failed');
    });
    this.audioCleanup = (async (): Promise<void> => {
      try {
        await this.rtc?.close();
      } catch {
        this.audioCloseFailed = true;
        hilog.warn(0x0, TAG, 'Native RTC cleanup failed');
      } finally {
        await routeCleanup;
      }
    })().finally(() => { this.audioCleanup = undefined; });
    return this.audioCleanup;
  }

  private async finishLeave(context: common.UIAbilityContext | undefined, handoffDrain?: Promise<boolean>): Promise<void> {
    await this.closeCallAudio();
    await this.startingTask;
    if (context !== undefined && this.voiceTask.isRunning()) {
      try {
        await this.voiceTask.stop(context);
      } catch (error) {
        hilog.warn(0x0, TAG, 'Unable to stop native background task, code=%{public}d', (error as BusinessError).code);
        await this.voiceTask.taskEnded();
      }
    }
    this.call = undefined;
    this.peers = 0;
    this.capturing = false;
    this.muted = false;
    this.speakerMuted = false;
    this.liveViewSpeakingName = '';
    this.lastLiveViewUpdateAt = 0;
    await CallLiveView.get().stop().catch(() => false);
    await handoffDrain;
    this.rates = '';
    this.routes = new VoiceRouteStatus();
    this.audioInterrupted = false;
    this.audioResumePending = false;
    this.timeoutRecoveryAttempted = false;
    this.taskAttempted = false;
    this.peerPids.clear();
    this.remoteMutedPids.clear();
    this.memberVolume.clear();
    this.localMutedPids.clear();
    this.lastStatsAt = 0;
    if (this.audioCloseFailed) this.notice = '语音释放失败，请重新打开应用后再试';
    this.state = CallState.IDLE;
    AppStorage.setOrCreate<string>('oopzTaskStatus', '');
    this.syncCallStore();
    this.publishMembers();
    hilog.info(0x0, TAG, 'Native RTC call ended');
  }

  private async loadRtc(context: common.UIAbilityContext): Promise<void> {
    try {
      const sdk = await import('./NativeRtcCall');
      if (this.context !== context) return;
      const version = sdk.NativeRtcCall.sdkVersion();
      AppStorage.setOrCreate<string>('oopzSdkVersion', version);
      this.rtc = new sdk.NativeRtcCall();
      hilog.info(0x0, TAG, 'Native RTC SDK loaded %{public}s', version);
    } catch {
      if (this.context === context) this.setNotice('语音引擎加载失败');
      hilog.error(0x0, TAG, 'Native RTC SDK load failed');
    }
  }

  private async startCallAudio(context: common.UIAbilityContext, rtc: NativeRtcCall, room: OopzRoom,
    mode: VoiceMode, call: VoiceAttempt): Promise<boolean> {
    this.mode = mode;
    this.route.begin(context, (status: VoiceRouteStatus) => {
      if (this.isCurrent(call)) this.updateVoiceRoute(status);
    }, mode, (change: VoiceFocusChange) => {
      if (this.isCurrent(call)) this.handleFocusChange(change);
    });
    await this.route.activateMixing();
    if (!this.isCurrent(call)) return false;
    if (call.continuation && isContinuationPayloadExpired(call.continuation)) {
      this.leave('接续已过期，请手动加入语音频道');
      return false;
    }
    const rtcRoom: RtcRoom = {
      appId: room.appId, channel: room.channel, uid: room.uid, token: room.token,
      muted: call.continuation?.muted ?? false, speakerMuted: call.continuation?.speakerMuted ?? false
    };
    return rtc.start(context, rtcRoom, this.callEvents(call), true, this.micGain(), mode);
  }

  private callEvents(call: VoiceAttempt): RtcCallEvents {
    return {
      joinRejected: () => { this.joinRejected(call); },
      connected: () => {
        if (!this.isCurrent(call) || this.state === CallState.CONNECTED) return;
        const reconnecting = this.state === CallState.RECONNECTING;
        clearTimeout(this.joinTimer);
        call.room = undefined;
        if (call.continuation) {
          this.muted = call.continuation.muted;
          this.speakerMuted = call.continuation.speakerMuted;
          call.continuation = undefined;
          hilog.info(0x0, TAG, 'Continuation joined');
        }
        this.state = CallState.CONNECTED;
        call.connectedAt = Date.now();
        this.scheduleKeepAlive(call);
        this.peerCuesAfter = Date.now() + INITIAL_PEER_SYNC_MS;
        this.notice = this.audioInterrupted ? AUDIO_INTERRUPTED : '';
        hilog.info(0x0, TAG, 'Native RTC joined');
        if (reconnecting) {
          this.taskAttempted = false;
          if (this.muted) this.rtc?.setMicrophone(false);
          if (this.speakerMuted) this.rtc?.setSpeakerMuted(true);
        }
        this.applyMicGain(this.micGain());
        this.startSystemCallSession(call);
        this.route.refresh();
        this.syncCallStore();
        this.liveViewSpeakingName = '';
        this.lastLiveViewUpdateAt = Date.now();
        CallLiveView.get().start(call.channel.name, this.muted).catch(() => {});
        this.publish();
        this.maybeStartTask();
        this.refreshPresence(call);
        if (this.audioResumePending) this.resumeCallAudio();
      },
      reconnecting: (reason: number) => {
        if (!this.isCurrent(call) || this.state !== CallState.CONNECTED) return;
        // Brief rejoin callbacks must not continuously reset the budget.
        if (Date.now() - call.connectedAt >= STABLE_CONNECTION_MS) call.reconnects = 0;
        call.reconnects++;
        hilog.warn(0x0, TAG, 'Native RTC reconnecting reason=%{public}d count=%{public}d', reason, call.reconnects);
        if (call.reconnects >= 3) {
          this.leaveLocalOnly('语音反复断开，请确认其他设备已退出后手动加入');
          return;
        }
        this.state = CallState.RECONNECTING;
        clearTimeout(this.keepAliveTimer);
        this.joinTimer = setTimeout(() => {
          if (this.isCurrent(call) && this.state === CallState.RECONNECTING) {
            this.leaveLocalOnly('语音重连超时，请检查网络后手动加入');
          }
        }, RTC_JOIN_TIMEOUT_MS);
        this.peerCuesAfter = Number.POSITIVE_INFINITY;
        this.clearSpeaking();
        this.setNotice('语音正在重新连接');
      },
      connectionFailed: (reason: number) => {
        if (!this.isCurrent(call)) return;
        hilog.warn(0x0, TAG, 'Native RTC failed reason=%{public}d', reason);
        if (reason === SAME_UID_LOGIN || reason === BANNED_BY_SERVER) {
          this.leaveLocalOnly(reason === SAME_UID_LOGIN ? OTHER_DEVICE : '已被移出语音频道');
          return;
        }
        if (reason === REJECTED_BY_SERVER) {
          this.joinRejected(call);
          return;
        }
        const status = reason === 8 || reason === 9 ? '语音会话已过期' : `语音连接中断（${reason}）`;
        this.leave(status);
      },
      microphoneChanged: (capturing: boolean, reason: number) => {
        if (!this.isCurrent(call)) return;
        this.capturing = capturing;
        hilog.info(0x0, TAG, 'Native mic active=%{public}d reason=%{public}d', capturing ? 1 : 0, reason);
        if (capturing && !this.muted) this.applyMicGain(this.micGain());
        if (capturing && this.audioInterrupted && this.mode === 'standard') this.resumeCallAudio();
        this.route.refresh();
        this.syncCallAudioStatus();
        this.maybeStartTask();
      },
      systemStreams: (captureId: number, playbackId: number) => {
        if (this.isCurrent(call)) this.route.identifySystemStreams(captureId, playbackId);
      },
      systemAudio: (renderer: audio.AudioRenderer, capturer?: audio.AudioCapturer) => {
        if (this.isCurrent(call)) this.route.observeCallStreams(renderer, capturer);
      },
      peerCountChanged: (count: number) => {
        if (!this.isCurrent(call)) return;
        this.peers = count;
        this.syncCallStore();
        this.publish();
        hilog.info(0x0, TAG, 'Native RTC remote peers=%{public}d', count);
      },
      peerJoined: (pid: number) => {
        if (!this.isCurrent(call)) return;
        if (!this.peerPids.has(pid)) this.playPeerCue(true);
        this.peerPids.add(pid);
        if (this.store.getPersonByPid(pid) === undefined) this.refreshPresence(call);
        this.publishMembers();
      },
      peerOffline: (pid: number) => {
        if (!this.isCurrent(call)) return;
        if (this.peerPids.delete(pid)) this.playPeerCue(false);
        this.remoteMutedPids.delete(pid);
        this.endSpeaking(pid);
        this.publishMembers();
      },
      volumeIndication: (speakers: AudioVolumeInfo[], _totalVolume: number) => {
        if (this.isCurrent(call)) this.updateSpeakers(speakers);
      },
      userMuteAudio: (pid: number, muted: boolean) => {
        if (!this.isCurrent(call)) return;
        if (muted) {
          this.remoteMutedPids.add(pid);
          this.endSpeaking(pid);
        } else {
          this.remoteMutedPids.delete(pid);
        }
        this.publishMembers();
      },
      audioStats: (sent: number, received: number) => {
        if (!this.isCurrent(call) || Date.now() - this.lastStatsAt < 5000) return;
        this.lastStatsAt = Date.now();
        this.rates = `发送 ${sent} kbps · 接收 ${received} kbps`;
        this.route.refresh();
        this.syncCallStore();
        this.publish();
        hilog.info(0x0, TAG, 'Native audio kbps tx=%{public}d rx=%{public}d background=%{public}d',
          sent, received, this.foreground ? 0 : 1);
      },
      tokenExpiring: () => { this.renew(call); },
      error: (code: number) => {
        if (!this.isCurrent(call)) return;
        hilog.warn(0x0, TAG, 'Native RTC error code=%{public}d', code);
        if (Math.abs(code) === ERR_CLIENT_IS_BANNED_BY_SERVER) this.leaveLocalOnly('已被移出语音频道');
        else if (Math.abs(code) === ERR_JOIN_CHANNEL_REJECTED) this.joinRejected(call);
      }
    };
  }

  private refreshPresence(call: VoiceAttempt): void {
    this.store.loadAreaPresence(call.area.areaId, [call.channel], true).catch(() => {});
  }

  private updateSpeakers(speakers: AudioVolumeInfo[]): void {
    if (this.state !== CallState.CONNECTED || this.audioInterrupted) return;
    const now = Date.now();
    for (const speaker of speakers) {
      const active = speaker.uid === 0 ? (!this.muted && speaker.vad === 1 && speaker.volume > 0) :
        this.hasRemoteSpeech(speaker.uid, speaker.volume, now);
      if (active) {
        const changed = !this.speakingHoldUntil.has(speaker.uid);
        this.speakingHoldUntil.set(speaker.uid, now + SPEAK_HOLD_MS);
        if (changed) this.notifySpeaking(speaker.uid, true);
      }
    }
    if (this.speakingHoldUntil.size > 0 && this.speakDecayTimer === -1) {
      this.speakDecayTimer = setInterval(() => {
        const now = Date.now();
        this.speakingHoldUntil.forEach((until: number, pid: number) => {
          if (until <= now) {
            this.speakingHoldUntil.delete(pid);
            this.notifySpeaking(pid, false);
          }
        });
        if (this.speakingHoldUntil.size === 0) this.clearSpeakingTimer();
      }, 300);
    }
  }

  private hasRemoteSpeech(pid: number, volume: number, now: number): boolean {
    // Remote audio has no VAD. Require two above-threshold samples to reject short noise spikes.
    if (this.remoteMutedPids.has(pid) || volume < REMOTE_SPEECH_MIN_VOLUME) {
      this.lastRemoteSpeechSample.delete(pid);
      return false;
    }
    const previous = this.lastRemoteSpeechSample.get(pid) ?? 0;
    this.lastRemoteSpeechSample.set(pid, now);
    return previous > 0 && now - previous <= REMOTE_SPEECH_SAMPLE_WINDOW_MS;
  }

  private clearSpeakingTimer(): void {
    if (this.speakDecayTimer < 0) return;
    clearInterval(this.speakDecayTimer);
    this.speakDecayTimer = -1;
  }

  private clearSpeaking(): void {
    this.clearSpeakingTimer();
    this.speakingHoldUntil.forEach((_until: number, pid: number) => { this.notifySpeaking(pid, false); });
    this.speakingHoldUntil.clear();
    this.lastRemoteSpeechSample.clear();
  }

  private endSpeaking(pid: number): void {
    if (this.speakingHoldUntil.delete(pid)) this.notifySpeaking(pid, false);
    this.lastRemoteSpeechSample.delete(pid);
  }

  private canControlAudio(): boolean {
    return this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING;
  }

  toggleMicrophone(): void {
    if (!this.canControlAudio()) return;
    const next = !this.muted;
    if ((!this.audioInterrupted || next) && this.rtc?.setMicrophone(!next) !== 0) {
      this.setNotice('切换麦克风失败');
      return;
    }
    this.muted = next;
    if (next) {
      this.capturing = false;
      this.endSpeaking(0);
    }
    if (!this.audioInterrupted && !this.speakerMuted && AppStorage.get<boolean>('oopzMicCue') === true) {
      this.rtc?.playRoomCue(!next);
    }
    this.route.updateMute(next);
    if (!next && !this.audioInterrupted) this.applyMicGain(this.micGain());
    if (this.call !== undefined && this.state === CallState.CONNECTED) {
      this.lastLiveViewUpdateAt = Date.now();
      CallLiveView.get().update(this.call.channel.name, next, next ? '' : this.liveViewSpeakingName).catch(() => {});
    }
    this.syncCallStore();
    this.publishMembers();
    this.maybeStartTask();
  }

  toggleSpeaker(): void {
    if (!this.canControlAudio()) return;
    const next = !this.speakerMuted;
    if (this.rtc?.setSpeakerMuted(next) === 0) {
      this.speakerMuted = next;
      this.syncCallStore();
      this.publish();
    } else {
      this.setNotice('切换扬声器静音失败');
    }
  }

  setMemberVolume(pid: number, volume: number): void {
    if (!this.canControlAudio()) return;
    if (this.rtc?.setUserVolume(pid, volume) === 0) {
      this.memberVolume.set(pid, volume);
      this.publishMembers();
    } else {
      this.setNotice('调节成员音量失败');
    }
  }

  toggleMemberLocalMute(pid: number): void {
    if (!this.canControlAudio()) return;
    const next = !this.localMutedPids.has(pid);
    if (this.rtc?.muteRemoteUser(pid, next) === 0) {
      if (next) this.localMutedPids.add(pid);
      else this.localMutedPids.delete(pid);
      this.publishMembers();
    } else {
      this.setNotice('屏蔽成员音频失败');
    }
  }

  private playPeerCue(joined: boolean): void {
    if (AppStorage.get<boolean>('oopzPeerCue') !== false && !this.audioInterrupted && !this.speakerMuted &&
      this.state === CallState.CONNECTED && Date.now() >= this.peerCuesAfter) this.rtc?.playRoomCue(joined);
  }

  private micGain(): number {
    return AppStorage.get<number>('oopzMicGain') ?? DEFAULT_MIC_GAIN;
  }

  private applyMicGain(gain: number): void {
    if (this.state === CallState.CONNECTED && this.rtc?.setRecordingVolume(gain) !== 0) {
      this.setNotice('调整麦克风发送音量失败');
    }
  }

  private handleFocusChange(change: VoiceFocusChange): void {
    if (change === 'resumed') {
      if (this.audioInterrupted) {
        this.audioResumePending = true;
        this.resumeCallAudio();
      }
      return;
    }
    this.audioInterrupted = true;
    this.audioResumePending = false;
    this.audioEpoch++;
    this.capturing = false;
    this.clearSpeaking();
    this.syncCallAudioStatus();
    this.setNotice(AUDIO_INTERRUPTED);
    if (change === 'timed-out' && !this.timeoutRecoveryAttempted && this.foreground) {
      this.timeoutRecoveryAttempted = true;
      this.audioResumePending = true;
      this.resumeCallAudio();
    }
  }

  private resumeCallAudio(): void {
    const call = this.call;
    const context = this.context;
    const epoch = this.audioEpoch;
    if (call === undefined || context === undefined || this.state !== CallState.CONNECTED ||
      this.requestedAudioResume === epoch) return;
    this.requestedAudioResume = epoch;
    this.resumingAudio = this.resumingAudio.then(() => this.restoreCallAudio(context, call, epoch)).catch(() => {
      hilog.warn(0x0, TAG, 'Audio resume unavailable');
    }).finally(() => { if (this.requestedAudioResume === epoch) this.requestedAudioResume = -1; });
  }

  private async restoreCallAudio(context: common.UIAbilityContext, call: VoiceAttempt, epoch: number): Promise<void> {
    const canResume = (): boolean => this.isCurrent(call) && epoch === this.audioEpoch &&
      this.state === CallState.CONNECTED;
    if (!canResume()) return;
    await this.route.activateMixing();
    if (!canResume()) return;
    await this.rtc?.resumePlayback();
    if (!canResume()) return;
    if (!this.muted && !this.capturing && this.rtc?.setMicrophone(true) !== 0) return;
    this.audioInterrupted = false;
    this.audioResumePending = false;
    this.timeoutRecoveryAttempted = false;
    if (this.notice === AUDIO_INTERRUPTED) this.notice = '';
    this.applyMicGain(this.micGain());
    this.startSystemCallSession(call);
    this.route.refresh();
    this.syncCallAudioStatus();
    this.publish();
    if (!this.foreground) return;

    await this.startingTask;
    if (!canResume() || !this.foreground) return;
    if (this.voiceTask.isRunning()) {
      try {
        const status = await this.voiceTask.inspect(context);
        if (!canResume() || !this.foreground) return;
        if (status === VoiceTaskState.SUSPENDED) {
          this.reportTask('后台任务已被系统挂起');
        } else if (status === VoiceTaskState.ABSENT) {
          await this.voiceTask.taskEnded();
        } else {
          this.reportTask('后台语音保活已开启');
        }
      } catch {
        hilog.debug(0x0, TAG, 'Background task inspection unavailable');
      }
    }
    if (!canResume()) return;
    this.taskAttempted = false;
    this.maybeStartTask();
  }

  private maybeStartTask(): void {
    const call = this.call;
    const context = this.context;
    if (call === undefined || context === undefined || this.state !== CallState.CONNECTED || !this.foreground ||
      this.audioInterrupted || this.taskAttempted || this.startingTask !== undefined || this.voiceTask.isRunning() ||
      (!this.capturing && this.routes.usage === undefined) ||
      (!this.muted && !this.capturing && this.routes.source === undefined)) return;
    this.taskAttempted = true;
    this.reportTask('正在开启后台保活');
    this.startingTask = this.voiceTask.startCall(context, this.routes, this.capturing || this.routes.source !== undefined,
      () => this.isCurrent(call) && this.foreground && !this.audioInterrupted).then(() => {
      if (this.isCurrent(call) && this.voiceTask.isRunning()) this.reportTask('后台语音保活已开启');
    }).catch((error: BusinessError) => {
      if (this.isCurrent(call)) this.reportTask(`后台保活未开启（${error.code}）`);
    }).finally(() => { this.startingTask = undefined; });
  }

  private readonly onTaskCancelled = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    if (!this.voiceTask.matchesTask(info.id)) return;
    this.voiceTask.taskEnded();
    if (info.reason === backgroundTaskManager.ContinuousTaskCancelReason.USER_CANCEL ||
      info.reason === backgroundTaskManager.ContinuousTaskCancelReason.USER_CANCEL_REMOVE_NOTIFICATION) {
      this.leave('已从系统通知结束语音');
      return;
    }
    if (supportsHarmonyVersion('26.0.0', CONTINUOUS_TASK_CAPABILITY)) {
      // @SuppressWarnings compatibility
      if (info.detailedReason === backgroundTaskManager.ContinuousTaskDetailedCancelReason.SYSTEM_CANCEL_VOIP_NOT_RUNNING) {
        this.reportTask('系统未检测到通话音频流，已结束后台任务');
        return;
      }
    }
    this.reportTask(`系统已结束后台任务（${info.reason}）`);
  };

  private reportTask(status: string): void {
    AppStorage.setOrCreate<string>('oopzTaskStatus', status);
    hilog.info(0x0, TAG, '%{public}s', status);
  }

  private startSystemCallSession(call: VoiceAttempt): void {
    this.route.activate(this.muted, () => {
      if (this.isCurrent(call)) this.leave();
    }, () => { if (this.isCurrent(call)) this.toggleMicrophone(); }, {
      title: call.channel.name, domain: call.area.name, avatar: call.area.avatar
    });
  }

  private async handleTrayAction(action: TrayCallAction): Promise<void> {
    if (action === 'toggle_mute') this.toggleMicrophone();
    else if (action === 'leave_call') await this.leave('已从系统托盘退出语音');
    else if (action === 'quit_app') {
      await this.leave('正在退出应用');
      await this.membershipWork;
      await PcTrayManager.get().quitApp();
    }
  }

  private updateVoiceRoute(status: VoiceRouteStatus): void {
    this.routes = status;
    this.syncCallAudioStatus();
    this.publish();
    this.maybeStartTask();
  }

  private syncCallStore(): void {
    const inCall = this.canControlAudio();
    const call = inCall ? this.call : undefined;
    const channelName = call?.channel.name ?? '';
    this.store.updateCallStorage(inCall, call?.area.areaId ?? '', call?.channel.channelId ?? '',
      call?.area.name ?? '', channelName, this.muted, this.peers, this.rates);
    AppStorage.setOrCreate<boolean>('oopzCallSpeakerMuted', this.speakerMuted);
    this.syncCallAudioStatus();
    PcTrayManager.get().updateTrayState(inCall, channelName, this.muted);
  }

  private syncCallAudioStatus(): void {
    const mode = this.canControlAudio() ? this.mode : '';
    AppStorage.setOrCreate<VoiceMode | ''>('oopzActiveVoiceMode', mode);
    let processing = '';
    if (mode !== '') {
      if (this.muted) processing = '麦克风已关闭';
      else if (this.audioInterrupted) processing = AUDIO_INTERRUPTED;
      else if (this.capturing && this.routes.voipStreams) processing = 'VoIP 已接入 · 系统自动';
      else processing = mode === 'native-voip' ? '等待通话采播确认' : '普通媒体采播';
    }
    AppStorage.setOrCreate<string>('oopzCallProcessing', processing);
    const supportsAec = this.routes.acousticEchoCancelerSupported;
    AppStorage.setOrCreate<string>('oopzCallAecSupport',
      supportsAec === undefined ? '未查询到' : (supportsAec ? '通话音源支持' : '通话音源不支持'));
    AppStorage.setOrCreate<string>('oopzCallInput',
      this.muted ? '已关闭' : (this.audioInterrupted ? '系统暂停' : this.routes.input));
    AppStorage.setOrCreate<string>('oopzCallOutput', this.routes.output);
    AppStorage.setOrCreate<string>('oopzCallVolumeType', this.state === CallState.IDLE ? '' : volumeLabel(this.routes.usage));
  }

  private snapshot(): VoiceSessionSnapshot {
    const call = this.call;
    return {
      state: this.state, areaId: call?.area.areaId ?? '', channelId: call?.channel.channelId ?? '',
      title: call === undefined ? '' : `${call.area.name} / ${call.channel.name}`, notice: this.notice,
      peers: this.peers, muted: this.muted, speakerMuted: this.speakerMuted, rates: this.rates,
      routes: this.routes, memberRevision: this.memberRevision
    };
  }

  private setNotice(notice: string): void {
    this.notice = notice;
    this.publish();
  }

  private publish(): void {
    const snapshot = this.snapshot();
    this.listeners.forEach((listener: CallListener): void => listener(snapshot));
  }

  private publishMembers(): void {
    this.memberRevision++;
    this.publish();
  }

  private notifySpeaking(pid: number, speaking: boolean): void {
    this.speakingListeners.forEach((listener: SpeakingListener): void => listener(pid, speaking));
    const call = this.call;
    if (call === undefined || this.state !== CallState.CONNECTED) return;
    const name = speaking
      ? (pid === 0 ? (this.store.selfProfile?.name || '我') : (this.store.getPersonByPid(pid)?.name || ''))
      : '';
    if (name === this.liveViewSpeakingName) return;
    const now = Date.now();
    if (name.length > 0 && now - this.lastLiveViewUpdateAt < 1000) return;
    this.liveViewSpeakingName = name;
    this.lastLiveViewUpdateAt = now;
    CallLiveView.get().update(call.channel.name, this.muted, name).catch(() => {});
  }
}
