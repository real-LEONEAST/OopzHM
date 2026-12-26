import { common } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { avSession } from '@kit.AVSessionKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { supportsApi } from '../common/PlatformCompat';
import type { VoiceMode } from '../common/VoiceMode';

const AUDIO_DEVICE_CAPABILITY = 'SystemCapability.Multimedia.Audio.Device';
const AUDIO_CORE_CAPABILITY = 'SystemCapability.Multimedia.Audio.Core';
const AUDIO_CAPTURER_CAPABILITY = 'SystemCapability.Multimedia.Audio.Capturer';
const AUDIO_INTERRUPT_CAPABILITY = 'SystemCapability.Multimedia.Audio.Interrupt';
const TAG = 'OopzAudioRoute';
const OUTPUT_CONFIRM_MS = 900;
// HarmonyOS can report the separate NearLink microphone descriptor on a phone.
const NEARLINK_INPUT_TYPE = 32;

type VoiceDeviceKind = '听筒' | '扬声器' | '内置麦克风' | '蓝牙设备' | '有线耳机' | 'USB 音频设备' | '星闪音频设备' |
  '跨设备音频' | '系统音频设备' | '';

export class VoiceRouteStatus {
  input: string = '';
  output: string = '';
  outputType?: audio.DeviceType;
  phoneOutput?: VoiceDeviceKind;
  quickSwitch: boolean = false;
  usage?: audio.StreamUsage;
  source?: audio.SourceType;
  pickerType?: 'audio' | 'voice_call';
  independentInput: boolean = false;
  mediaInput: boolean = false;
  voipStreams: boolean = false;
  acousticEchoCancelerSupported?: boolean;
}

export interface VoiceCallCard {
  title: string;
  domain: string;
  avatar: string;
}

export type VoiceFocusChange = 'interrupted' | 'resumed' | 'timed-out';

export function isCallUsage(usage?: audio.StreamUsage): boolean {
  return usage === audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION ||
    usage === audio.StreamUsage.STREAM_USAGE_VIDEO_COMMUNICATION;
}

export function volumeLabel(usage?: audio.StreamUsage): string {
  if (usage === undefined || usage === audio.StreamUsage.STREAM_USAGE_UNKNOWN) return '等待播放流';
  return isCallUsage(usage) ? '通话音量' : '媒体音量';
}

// Classify by system type only. Accessory display names can be identical or user-defined.
function voiceDeviceKind(type?: audio.DeviceType): VoiceDeviceKind {
  if (type === undefined) return '';
  switch (type) {
    case audio.DeviceType.SPEAKER: return '扬声器';
    case audio.DeviceType.EARPIECE: return '听筒';
    case audio.DeviceType.MIC: return '内置麦克风';
    case audio.DeviceType.INVALID:
    case audio.DeviceType.DEFAULT: return '';
    case audio.DeviceType.BLUETOOTH_SCO:
    case audio.DeviceType.BLUETOOTH_A2DP: return '蓝牙设备';
    case audio.DeviceType.WIRED_HEADSET:
    case audio.DeviceType.WIRED_HEADPHONES: return '有线耳机';
    case audio.DeviceType.USB_HEADSET:
    case audio.DeviceType.USB_DEVICE: return 'USB 音频设备';
    case audio.DeviceType.NEARLINK: return '星闪音频设备';
    case audio.DeviceType.REMOTE_CAST:
    case audio.DeviceType.REMOTE_DAUDIO: return '跨设备音频';
    default: return '系统音频设备';
  }
}

export function voiceDeviceName(device: audio.AudioDeviceDescriptor | undefined): string {
  if (device === undefined) return '';
  const kind = voiceDeviceKind(device.deviceType);
  if (!kind || kind === '扬声器' || kind === '听筒' || kind === '内置麦克风') return kind;
  return device.displayName || device.name || kind;
}

function externalInputName(name: string): string {
  const trimmed = name.trim();
  return trimmed === deviceInfo.marketName || trimmed === deviceInfo.productModel ? '' : trimmed;
}

function voiceInputName(input: audio.AudioDeviceDescriptor | undefined, output: audio.AudioDeviceDescriptor | undefined,
  followsCallOutput: boolean): string {
  const kind = voiceDeviceKind(input?.deviceType);
  if (input === undefined || kind === '内置麦克风' || !kind) {
    return voiceDeviceName(input);
  }
  if (kind === '星闪音频设备' || Number(input.deviceType) === NEARLINK_INPUT_TYPE) {
    if (followsCallOutput && output && voiceDeviceKind(output.deviceType) === '星闪音频设备') {
      const headset = externalInputName(output.name || '') || externalInputName(output.displayName || '');
      if (headset.length > 0) return headset;
    }
    return externalInputName(input.name || '') || externalInputName(input.displayName || '') || '星闪耳机麦克风';
  }
  return externalInputName(input.name || '') || externalInputName(voiceDeviceName(input)) || '外接麦克风';
}

export class VoiceAudioRoute {
  private context?: common.UIAbilityContext;
  private manager?: audio.AudioSessionManager;
  private focusRenderer?: audio.AudioRenderer;
  private callRenderer?: audio.AudioRenderer;
  private rendererListener?: (devices: audio.AudioDeviceDescriptors) => void;
  private lastOutput?: audio.AudioDeviceDescriptor;
  private routing?: audio.AudioRoutingManager;
  private callOutputUsage?: audio.DeviceUsage;
  private builtIns: audio.DeviceType[] = [];
  private preferPicker: boolean = false;
  private switching: boolean = false;
  private focusCapturer?: audio.AudioCapturer;
  private observingDeactivation: boolean = false;
  private observingSessionFocus: boolean = false;
  private onFocus?: (change: VoiceFocusChange) => void;
  private mixing?: Promise<void>;
  private ownsMixSession: boolean = false;
  private mode: VoiceMode = 'standard';
  private acousticEchoCancelerSupported?: boolean;
  private streamManager?: audio.AudioStreamManager;
  private session?: avSession.AVSession;
  private pickerType?: 'audio' | 'voice_call';
  private failedPickerType?: 'audio' | 'voice_call';
  private onHangUp?: () => void;
  private onToggleMute?: () => void;
  private card?: VoiceCallCard;
  private opening?: Promise<void>;
  private updatingMute?: Promise<void>;
  private muted: boolean = false;
  private observingRenderers: boolean = false;
  private observingCapturers: boolean = false;
  private observingOutputDevice: boolean = false;
  private observingInputDevice: boolean = false;
  private selectedMediaInput: boolean = false;
  private selectingMediaInput?: Promise<void>;
  private renderersBefore?: Set<number>;
  private capturersBefore?: Set<number>;
  private rendererId?: number;
  private capturerId?: number;
  private lastUsage?: audio.StreamUsage;
  private lastInputSource?: audio.SourceType;
  private previous = new VoiceRouteStatus();
  private onChange?: (status: VoiceRouteStatus) => void;

  private readonly onRendererChange = (_infos: audio.AudioRendererChangeInfoArray): void => { this.refresh(); };
  private readonly onCapturerChange = (_infos: audio.AudioCapturerChangeInfoArray): void => { this.refresh(); };
  private readonly onOutputDeviceChange = (_event: audio.CurrentOutputDeviceChangedEvent): void => { this.refresh(); };
  private readonly onAvailableChange = (_event: audio.DeviceChangeAction): void => {
    this.builtIns = this.builtInPair();
    this.refresh();
  };
  private readonly onInputDeviceChange = (_event: audio.CurrentInputDeviceChangedEvent): void => { this.refresh(); };
  private readonly onSessionDeactivated = (event: audio.AudioSessionDeactivatedEvent): void => {
    this.ownsMixSession = false;
    this.onFocus?.(event.reason === audio.AudioSessionDeactivatedReason.DEACTIVATED_TIMEOUT ?
      'timed-out' : 'interrupted');
    this.refresh();
  };
  private readonly onSessionFocus = (event: audio.AudioSessionStateChangedEvent): void => {
    if (this.onFocus === undefined || !supportsApi(20, AUDIO_CORE_CAPABILITY)) return;
    switch (event.stateChangeHint) {
      case audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_PAUSE:
      case audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_STOP:
        this.onFocus?.('interrupted');
        break;
      case audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_TIME_OUT_STOP:
        this.onFocus?.('timed-out');
        break;
      case audio.AudioSessionStateChangeHint.AUDIO_SESSION_STATE_CHANGE_HINT_RESUME:
        this.onFocus?.('resumed');
        break;
    }
    this.refresh();
  };
  private readonly onStreamFocus = (event: audio.InterruptEvent): void => {
    if (this.onFocus === undefined) return;
    if (event.eventType === audio.InterruptType.INTERRUPT_TYPE_BEGIN &&
      (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
        event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP)) {
      this.onFocus?.('interrupted');
    } else if (event.eventType === audio.InterruptType.INTERRUPT_TYPE_END &&
      event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
      this.onFocus?.('resumed');
    }
    this.refresh();
  };

  begin(context: common.UIAbilityContext, onChange: (status: VoiceRouteStatus) => void,
    mode: VoiceMode = 'standard', onFocus?: (change: VoiceFocusChange) => void): void {
    this.context = context;
    this.onChange = onChange;
    this.mode = mode;
    this.onFocus = onFocus;
    try {
      const audioManager = audio.getAudioManager();
      if (mode === 'native-voip' && deviceInfo.deviceType === 'phone') this.observeCallDevices(audioManager);
      if (supportsApi(12, AUDIO_CORE_CAPABILITY)) {
        this.manager = audioManager.getSessionManager();
        if (onFocus !== undefined) this.observeSessionFocus(this.manager);
      }
      const streams = audioManager.getStreamManager();
      this.streamManager = streams;
      if (mode === 'native-voip' && supportsApi(20, AUDIO_CAPTURER_CAPABILITY)) {
        try {
          this.acousticEchoCancelerSupported =
            streams.isAcousticEchoCancelerSupported(audio.SourceType.SOURCE_TYPE_VOICE_COMMUNICATION);
        } catch {
          hilog.debug(0x0, TAG, 'Echo cancellation capability unavailable');
        }
      }
      // The public stream records have no owner ID. Exclude pre-existing streams and only
      // report a new stream when there is a unique match or a previously identified ID.
      try {
        this.renderersBefore = new Set<number>(
          streams.getCurrentAudioRendererInfoArraySync().map((info) => info.streamId));
        streams.on('audioRendererChange', this.onRendererChange);
        this.observingRenderers = true;
      } catch {
        hilog.info(0x0, TAG, 'Renderer monitoring unavailable');
      }
      try {
        this.capturersBefore = new Set<number>(
          streams.getCurrentAudioCapturerInfoArraySync().map((info) => info.streamId));
        streams.on('audioCapturerChange', this.onCapturerChange);
        this.observingCapturers = true;
      } catch {
        hilog.info(0x0, TAG, 'Capturer monitoring unavailable');
      }
      if (this.manager !== undefined && supportsApi(20, AUDIO_DEVICE_CAPABILITY)) {
        this.manager.on('currentOutputDeviceChanged', this.onOutputDeviceChange);
        this.observingOutputDevice = true;
      }
      if (this.manager !== undefined && supportsApi(21, AUDIO_DEVICE_CAPABILITY)) {
        this.manager.on('currentInputDeviceChanged', this.onInputDeviceChange);
        this.observingInputDevice = true;
      }
    } catch (error) {
      hilog.info(0x0, TAG, 'Audio route services unavailable, code=%{public}d', (error as BusinessError).code);
    }
  }

  private observeSessionFocus(manager: audio.AudioSessionManager): void {
    try {
      manager.on('audioSessionDeactivated', this.onSessionDeactivated);
      this.observingDeactivation = true;
    } catch {
      hilog.debug(0x0, TAG, 'Audio session deactivation monitoring unavailable');
    }
    if (supportsApi(20, AUDIO_CORE_CAPABILITY)) {
      try {
        manager.on('audioSessionStateChanged', this.onSessionFocus);
        this.observingSessionFocus = true;
      } catch {
        hilog.debug(0x0, TAG, 'Audio session focus monitoring unavailable');
      }
    }
  }

  observeCallStreams(renderer: audio.AudioRenderer, capturer?: audio.AudioCapturer): void {
    if (this.context === undefined) return;
    if (this.mode === 'native-voip' && this.callRenderer !== renderer) {
      this.unobserveRenderer();
      this.callRenderer = renderer;
      this.observeOutput(renderer);
    }
    if (this.onFocus === undefined) return;
    // The native VoIP pipeline owns these streams. The standard SDK exposes session focus instead.
    if (this.focusRenderer === undefined && supportsApi(9, AUDIO_INTERRUPT_CAPABILITY)) {
      try {
        renderer.on('audioInterrupt', this.onStreamFocus);
        this.focusRenderer = renderer;
      } catch {
        hilog.debug(0x0, TAG, 'Renderer focus monitoring unavailable');
      }
    }
    if (capturer !== undefined && this.focusCapturer === undefined && supportsApi(10, AUDIO_INTERRUPT_CAPABILITY)) {
      try {
        capturer.on('audioInterrupt', this.onStreamFocus);
        this.focusCapturer = capturer;
      } catch {
        hilog.debug(0x0, TAG, 'Capturer focus monitoring unavailable');
      }
    }
  }

  private observeOutput(renderer: audio.AudioRenderer): void {
    if (!supportsApi(10, AUDIO_DEVICE_CAPABILITY)) return;
    try {
      this.rendererListener = (devices: audio.AudioDeviceDescriptors): void => {
        if (renderer !== this.callRenderer) return;
        hilog.info(0x0, TAG, 'Renderer outputDeviceChange active=%{public}d', devices[0]?.deviceType ?? -1);
        this.lastOutput = devices[0];
        this.refresh(devices[0]);
      };
      renderer.on('outputDeviceChange', this.rendererListener);
    } catch (error) {
      this.rendererListener = undefined;
      hilog.warn(0x0, TAG, 'Output observer unavailable code=%{public}d', (error as BusinessError).code);
    }
  }

  private observeCallDevices(manager: audio.AudioManager): void {
    if (!supportsApi(12, AUDIO_DEVICE_CAPABILITY) || !supportsApi(12, AUDIO_CORE_CAPABILITY)) return;
    try {
      const routing = manager.getRoutingManager();
      // SDK 26 marks the audio namespace as "Core [since 12]". Both capabilities are checked above.
      // @SuppressWarnings syscap
      this.callOutputUsage = audio.DeviceUsage.CALL_OUTPUT_DEVICES;
      routing.on('availableDeviceChange', this.callOutputUsage, this.onAvailableChange);
      this.routing = routing;
      this.builtIns = this.builtInPair();
    } catch (error) {
      hilog.info(0x0, TAG, 'Call device list unavailable code=%{public}d', (error as BusinessError).code);
    }
  }

  private unobserveRenderer(): void {
    try {
      if (this.rendererListener) this.callRenderer?.off('outputDeviceChange', this.rendererListener);
    } catch {
      hilog.debug(0x0, TAG, 'Renderer already released');
    }
    this.callRenderer = undefined;
    this.rendererListener = undefined;
    this.lastOutput = undefined;
    this.preferPicker = false;
    this.switching = false;
  }

  private unobserveOutput(): void {
    this.unobserveRenderer();
    try {
      this.routing?.off('availableDeviceChange', this.onAvailableChange);
    } catch {
      hilog.debug(0x0, TAG, 'Call device observer already released');
    }
    this.routing = undefined;
    this.callOutputUsage = undefined;
    this.builtIns = [];
  }

  private builtInPair(): audio.DeviceType[] {
    if (!this.routing || this.callOutputUsage === undefined) return [];
    try {
      const devices = this.routing.getAvailableDevices(this.callOutputUsage);
      if (devices.length === 2 && devices.some((device) => voiceDeviceKind(device.deviceType) === '听筒') &&
        devices.some((device) => voiceDeviceKind(device.deviceType) === '扬声器')) {
        return devices.map((device) => device.deviceType);
      }
    } catch (error) {
      hilog.info(0x0, TAG, 'Call device query failed code=%{public}d', (error as BusinessError).code);
    }
    return [];
  }

  private currentOutput(): audio.AudioDeviceDescriptor | undefined {
    try {
      return this.callRenderer?.getCurrentOutputDevicesSync()[0];
    } catch (error) {
      hilog.debug(0x0, TAG, 'Renderer output unavailable code=%{public}d', (error as BusinessError).code);
      return undefined;
    }
  }

  async switchBuiltInOutput(): Promise<string> {
    const renderer = this.callRenderer;
    if (this.switching || this.previous.phoneOutput === undefined) return '';
    if (!renderer) return '通话播放尚未就绪';
    this.builtIns = this.builtInPair();
    this.refresh();
    const active = this.previous.outputType;
    const target = this.builtIns.find((type) => type !== active);
    if (!this.previous.quickSwitch || target === undefined || active === undefined) {
      return this.previous.pickerType ? '播放设备已变化，请重新选择' : '通话设备选择暂不可用，请使用系统声音面板';
    }
    // setDefaultOutputDevice cannot override a headset. Only request it for the built-in pair.
    this.switching = true;
    hilog.info(0x0, TAG, 'Switch output target=%{public}d active=%{public}d', target, active);
    try {
      await renderer.setDefaultOutputDevice(target);
      if (this.callRenderer !== renderer) return '';
      // The device callback can arrive either before or after the setter resolves.
      if (this.previous.outputType !== target) this.refresh();
      if (this.previous.outputType !== target) {
        await new Promise<void>((resolve) => { setTimeout(resolve, OUTPUT_CONFIRM_MS); });
        if (this.callRenderer !== renderer) return '';
        if (this.previous.outputType !== target) this.refresh();
      }
      hilog.info(0x0, TAG, 'Switch output target=%{public}d active=%{public}d code=0', target,
        this.previous.outputType ?? -1);
      if (this.previous.outputType === target) return '';
      // An accepted default can be deferred until an accessory disconnects. Undo it.
      hilog.warn(0x0, TAG, 'Unconfirmed output, restore target=%{public}d', active);
      await renderer.setDefaultOutputDevice(active);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Switch output target=%{public}d active=%{public}d code=%{public}d', target,
        this.previous.outputType ?? -1, (error as BusinessError).code);
    } finally {
      if (this.callRenderer === renderer) this.switching = false;
    }
    if (this.callRenderer !== renderer) return '';
    this.preferPicker = true;
    this.refresh();
    return this.previous.pickerType ? '未能切换播放设备，请再次点击选择' : '未能切换播放设备，请使用系统声音面板';
  }

  private unobserveFocus(): void {
    if (this.observingDeactivation) {
      try {
        this.manager?.off('audioSessionDeactivated', this.onSessionDeactivated);
      } catch {
        hilog.debug(0x0, TAG, 'Deactivation observer already released');
      }
    }
    if (this.observingSessionFocus && supportsApi(20, AUDIO_CORE_CAPABILITY)) {
      try {
        this.manager?.off('audioSessionStateChanged', this.onSessionFocus);
      } catch {
        hilog.debug(0x0, TAG, 'Session focus observer already released');
      }
    }
    // On API 13–17 the renderer unregisters this event when the VoIP engine releases the stream.
    if (supportsApi(18, AUDIO_INTERRUPT_CAPABILITY)) {
      try {
        this.focusRenderer?.off('audioInterrupt', this.onStreamFocus);
      } catch {
        hilog.debug(0x0, TAG, 'Renderer focus observer already released');
      }
    }
    try {
      this.focusCapturer?.off('audioInterrupt');
    } catch {
      hilog.debug(0x0, TAG, 'Capturer focus observer already released');
    }
    this.observingDeactivation = false;
    this.observingSessionFocus = false;
    this.focusRenderer = undefined;
    this.focusCapturer = undefined;
  }

  identifySystemStreams(captureId: number, playbackId: number): void {
    this.capturerId = captureId;
    this.rendererId = playbackId;
    this.refresh();
  }

  async activateMixing(): Promise<void> {
    const manager = this.manager;
    if (manager === undefined || this.context === undefined) return;
    if (this.mixing !== undefined) return this.mixing;
    this.mixing = (async (): Promise<void> => {
      try {
        if (manager.isAudioSessionActivated()) return;
        if (supportsApi(20, AUDIO_CORE_CAPABILITY)) {
          try {
            const scene = this.mode === 'native-voip' ?
              audio.AudioSessionScene.AUDIO_SESSION_SCENE_VOICE_COMMUNICATION :
              audio.AudioSessionScene.AUDIO_SESSION_SCENE_MEDIA;
            manager.setAudioSessionScene(scene);
          } catch (error) {
            hilog.info(0x0, TAG, 'Audio session scene unavailable, code=%{public}d', (error as BusinessError).code);
          }
        }
        await manager.activateAudioSession({ concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_MIX_WITH_OTHERS });
        this.ownsMixSession = true;
        hilog.info(0x0, TAG, 'Concurrent app audio session activated');
      } catch (error) {
        hilog.info(0x0, TAG, 'Concurrent app audio unavailable, code=%{public}d', (error as BusinessError).code);
      }
    })();
    try {
      await this.mixing;
    } finally {
      this.mixing = undefined;
    }
  }

  activate(muted: boolean, onHangUp: () => void, onToggleMute?: () => void, card?: VoiceCallCard): void {
    this.muted = muted;
    this.card = card ?? { title: '语音联调', domain: '', avatar: '' };
    this.onHangUp = onHangUp;
    this.onToggleMute = onToggleMute;
    this.failedPickerType = undefined;
    this.refresh();
  }

  private resolvePickerType(usage?: audio.StreamUsage, source?: audio.SourceType): 'audio' | 'voice_call' | undefined {
    // The native renderer is created for voice communication even when stream IDs are unavailable.
    if (this.mode === 'native-voip') return 'voice_call';
    const pickerType = usage !== undefined && usage !== audio.StreamUsage.STREAM_USAGE_UNKNOWN
      ? (isCallUsage(usage) ? 'voice_call' : 'audio')
      : (source === audio.SourceType.SOURCE_TYPE_VOICE_COMMUNICATION ? 'voice_call' :
        (source === audio.SourceType.SOURCE_TYPE_MIC ? 'audio' : this.pickerType));
    return pickerType;
  }

  private syncSession(usage?: audio.StreamUsage, source?: audio.SourceType): void {
    const context = this.context;
    const hangUp = this.onHangUp;
    const pickerType = this.resolvePickerType(usage, source);
    if (context === undefined || hangUp === undefined || pickerType === undefined || this.opening !== undefined ||
      this.pickerType === pickerType || this.failedPickerType === pickerType) return;
    this.opening = this.openSession(context, pickerType, hangUp).finally(() => {
      this.opening = undefined;
      this.refresh();
    });
  }

  private async openSession(context: common.UIAbilityContext, pickerType: 'audio' | 'voice_call',
    onHangUp: () => void): Promise<void> {
    try {
      await this.updatingMute;
      await this.destroySession();
      if (this.context === undefined) return;
      const session = await avSession.createAVSession(context, 'OopzHMCall', pickerType);
      this.session = session;
      if (this.context === undefined) return;
      if (pickerType === 'voice_call') {
        await session.setAVCallState({ state: avSession.CallState.CALL_STATE_ACTIVE, muted: this.muted });
        session.on('hangUp', onHangUp);
        if (this.onToggleMute !== undefined) session.on('toggleCallMute', this.onToggleMute);
      } else {
        await this.updateMediaCard(session, context);
        await session.setAVPlaybackState({ state: avSession.PlaybackState.PLAYBACK_STATE_PLAY });
        session.on('stop', onHangUp);
      }
      await session.activate();
      this.pickerType = pickerType;
      if (pickerType === 'audio') this.loadDomainArtwork(session);
      this.updateMute(this.muted);
      hilog.info(0x0, TAG, 'System AVSession activated, type=%{public}s', pickerType);
    } catch (error) {
      hilog.warn(0x0, TAG, 'Unable to activate call session, code=%{public}d', (error as BusinessError).code);
      this.failedPickerType = pickerType;
      await this.destroySession();
    }
  }

  private async updateMediaCard(session: avSession.AVSession, context: common.UIAbilityContext,
    bytes?: ArrayBuffer): Promise<void> {
    const card = this.card;
    if (card === undefined || this.session !== session) return;
    const metadata: avSession.AVMetadata = {
      assetId: 'oopzhm-voice', title: card.title, artist: card.domain, subtitle: card.domain
    };
    let source: image.ImageSource | undefined;
    let cover: image.PixelMap | undefined;
    try {
      const data = bytes ?? (await context.resourceManager.getMediaContent($r('app.media.app_icon').id)).buffer;
      source = image.createImageSource(data);
      cover = await source.createPixelMap({ desiredSize: { width: 144, height: 144 } });
      metadata.mediaImage = cover;
    } catch {
      // If domain artwork fails, the existing card already has the app icon.
      if (bytes !== undefined) return;
    } finally {
      await source?.release().catch(() => {});
    }
    try {
      if (this.session === session && this.context === context) await session.setAVMetadata(metadata);
    } finally {
      await cover?.release().catch(() => {});
    }
  }

  private async loadDomainArtwork(session: avSession.AVSession): Promise<void> {
    const context = this.context;
    const url = this.card?.avatar ?? '';
    if (context === undefined || !url.startsWith('https://')) return;
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 3500, readTimeout: 3500, maxLimit: 524288
      });
      if (response.responseCode === 200 && response.result instanceof ArrayBuffer) {
        await this.updateMediaCard(session, context, response.result);
      }
    } catch {
      // Leave the app icon in the media card when the domain image is unavailable.
    } finally {
      request.destroy();
    }
  }

  updateMute(muted: boolean): void {
    this.muted = muted;
    const session = this.session;
    if (session === undefined || this.pickerType !== 'voice_call' || this.context === undefined) return;
    const previous = this.updatingMute;
    this.updatingMute = (async (): Promise<void> => {
      await previous;
      if (this.context === undefined || muted !== this.muted) return;
      try {
        await session.setAVCallState({ state: avSession.CallState.CALL_STATE_ACTIVE, muted: muted });
      } catch (error) {
        hilog.info(0x0, TAG, 'Unable to update call mute, code=%{public}d', (error as BusinessError).code);
      }
    })();
  }

  refresh(changedOutput?: audio.AudioDeviceDescriptor): void {
    const streams = this.streamManager;
    if (this.context === undefined) return;
    const next = new VoiceRouteStatus();
    const isPc = deviceInfo.deviceType === '2in1';
    const nativeVoip = this.mode === 'native-voip';
    next.acousticEchoCancelerSupported = this.acousticEchoCancelerSupported;
    next.pickerType = !nativeVoip || supportsApi(12, 'SystemCapability.Multimedia.AVSession.AVCast') ?
      this.pickerType : undefined;
    next.independentInput = isPc && supportsApi(20, 'SystemCapability.Multimedia.AVSession.AVInputCast');
    let outputDevice = changedOutput ?? this.currentOutput();
    if (outputDevice && this.callRenderer) this.lastOutput = outputDevice;
    let activeUsage: audio.StreamUsage | undefined;
    try {
      if (streams !== undefined && (nativeVoip || this.renderersBefore !== undefined)) {
        const candidates = streams.getCurrentAudioRendererInfoArraySync().filter((info) =>
          nativeVoip ? info.streamId === this.rendererId : !this.renderersBefore?.has(info.streamId));
        const renderer = candidates.find((info) => info.streamId === this.rendererId) ??
          (candidates.length === 1 ? candidates[0] : undefined);
        if (!nativeVoip) this.rendererId = renderer?.streamId;
        activeUsage = renderer?.rendererInfo.usage;
        this.lastUsage = activeUsage ?? this.lastUsage;
        next.usage = this.lastUsage;
        outputDevice = outputDevice ?? renderer?.deviceDescriptors[0];
      }
      if (streams !== undefined && (nativeVoip || this.capturersBefore !== undefined)) {
        const candidates = streams.getCurrentAudioCapturerInfoArraySync().filter((info) =>
          nativeVoip ? info.streamId === this.capturerId : !this.capturersBefore?.has(info.streamId));
        const capturer = candidates.find((info) => info.streamId === this.capturerId) ??
          (candidates.length === 1 ? candidates[0] : undefined);
        if (!nativeVoip) this.capturerId = capturer?.streamId;
        this.lastInputSource = capturer?.capturerInfo.source ?? this.lastInputSource;
        next.source = this.lastInputSource;
        next.input = voiceInputName(capturer?.deviceDescriptors[0], outputDevice, !isPc && nativeVoip);
        next.voipStreams = isCallUsage(activeUsage) &&
          capturer?.capturerInfo.source === audio.SourceType.SOURCE_TYPE_VOICE_COMMUNICATION && capturer.muted !== true;
        next.mediaInput = isPc && !next.independentInput && next.source === audio.SourceType.SOURCE_TYPE_MIC &&
          this.manager !== undefined && supportsApi(21, AUDIO_DEVICE_CAPABILITY);
      }
    } catch (error) {
      hilog.debug(0x0, TAG, 'Audio route refresh unavailable, code=%{public}d', (error as BusinessError).code);
    }
    outputDevice = outputDevice ?? this.lastOutput;
    next.output = voiceDeviceName(outputDevice);
    next.outputType = outputDevice?.deviceType;
    if (nativeVoip && deviceInfo.deviceType === 'phone') {
      next.phoneOutput = voiceDeviceKind(next.outputType);
      next.quickSwitch = next.outputType !== undefined && this.builtIns.includes(next.outputType) &&
        (!this.preferPicker || !next.pickerType) && supportsApi(12, 'SystemCapability.Multimedia.Audio.Renderer');
    }
    this.publish(next);
    this.syncSession(next.usage, next.source);
  }

  private publish(next: VoiceRouteStatus): void {
    const previous = this.previous;
    if (next.usage === previous.usage && next.source === previous.source && next.input === previous.input &&
      next.output === previous.output && next.pickerType === previous.pickerType &&
      next.outputType === previous.outputType && next.phoneOutput === previous.phoneOutput &&
      next.quickSwitch === previous.quickSwitch &&
      next.independentInput === previous.independentInput && next.mediaInput === previous.mediaInput &&
      next.voipStreams === previous.voipStreams &&
      next.acousticEchoCancelerSupported === previous.acousticEchoCancelerSupported) return;
    this.previous = next;
    hilog.info(0x0, TAG, 'Route usage=%{public}d source=%{public}d active=%{public}d quick=%{public}d',
      next.usage ?? -1, next.source ?? -1, next.outputType ?? -1, next.quickSwitch ? 1 : 0);
    this.onChange?.(next);
  }

  getMediaInputs(): audio.AudioDeviceDescriptors {
    if (!supportsApi(21, AUDIO_DEVICE_CAPABILITY)) return [];
    try {
      return this.manager?.getAvailableDevices(audio.DeviceUsage.MEDIA_INPUT_DEVICES) ?? [];
    } catch {
      return [];
    }
  }

  async selectMediaInput(device?: audio.AudioDeviceDescriptor): Promise<void> {
    const manager = this.manager;
    if (manager === undefined || this.context === undefined || this.selectingMediaInput !== undefined ||
      !supportsApi(21, AUDIO_DEVICE_CAPABILITY)) return;
    this.selectingMediaInput = device === undefined ? manager.clearSelectedMediaInputDevice() :
      manager.selectMediaInputDevice(device);
    try {
      await this.selectingMediaInput;
      this.selectedMediaInput = device !== undefined;
      this.refresh();
    } finally {
      this.selectingMediaInput = undefined;
    }
  }

  async close(): Promise<void> {
    this.context = undefined;
    this.onChange = undefined;
    this.onFocus = undefined;
    this.unobserveOutput();
    this.unobserveFocus();
    this.onHangUp = undefined;
    this.onToggleMute = undefined;
    this.card = undefined;
    this.failedPickerType = undefined;
    const streams = this.streamManager;
    this.streamManager = undefined;
    try {
      if (this.observingRenderers) streams?.off('audioRendererChange', this.onRendererChange);
      if (this.observingCapturers) streams?.off('audioCapturerChange', this.onCapturerChange);
    } catch {
      hilog.debug(0x0, TAG, 'Audio stream observer already released');
    }
    this.observingRenderers = false;
    this.observingCapturers = false;
    if (this.observingOutputDevice) {
      try {
        this.manager?.off('currentOutputDeviceChanged', this.onOutputDeviceChange);
      } catch {
        hilog.debug(0x0, TAG, 'Output device observer already released');
      }
    }
    if (this.observingInputDevice) {
      try {
        this.manager?.off('currentInputDeviceChanged', this.onInputDeviceChange);
      } catch {
        hilog.debug(0x0, TAG, 'Input device observer already released');
      }
    }
    this.observingOutputDevice = false;
    this.observingInputDevice = false;
    this.renderersBefore = undefined;
    this.capturersBefore = undefined;
    this.rendererId = undefined;
    this.capturerId = undefined;
    this.lastUsage = undefined;
    this.lastInputSource = undefined;
    this.acousticEchoCancelerSupported = undefined;
    this.previous = new VoiceRouteStatus();
    await this.selectingMediaInput?.catch(() => {});
    if (this.selectedMediaInput && supportsApi(21, AUDIO_DEVICE_CAPABILITY)) {
      await this.manager?.clearSelectedMediaInputDevice().catch(() => {});
      this.selectedMediaInput = false;
    }
    await this.mixing;
    if (this.ownsMixSession) {
      this.ownsMixSession = false;
      await this.manager?.deactivateAudioSession().catch(() => {});
    }
    this.manager = undefined;
    await this.opening;
    await this.updatingMute;
    this.updatingMute = undefined;
    await this.destroySession();
  }

  private async destroySession(): Promise<void> {
    const session = this.session;
    this.session = undefined;
    this.pickerType = undefined;
    try {
      await session?.destroy();
    } catch (error) {
      hilog.debug(0x0, TAG, 'Call session reset, code=%{public}d', (error as BusinessError).code);
    }
  }
}
