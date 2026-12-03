import { audio } from '@kit.AudioKit';
import { AVInputCastPicker, AVCastPickerState } from '@kit.AVSessionKit';
import { LengthMetrics } from '@kit.ArkUI';
import { supportsApi } from '../common/PlatformCompat';
import { AppSpacing, getTheme, nativePopupMaterial } from '../common/Theme';
import { AppStore } from '../store/AppStore';
import { voiceDeviceName, VoiceRouteStatus } from '../voice/VoiceAudioRoute';
import { CallState, VoiceSessionController } from '../voice/VoiceSessionController';
import { VoiceOutputPicker } from './VoiceDevices';

export const MIC_GAIN_BUTTON_ID = 'voice-mic-gain';

@Component
export struct VoiceCallControls {
  @Prop compact: boolean = false;
  @Prop state: CallState = CallState.IDLE;
  @Prop muted: boolean = false;
  @Prop speakerMuted: boolean = false;
  @Prop routes: VoiceRouteStatus = new VoiceRouteStatus();
  @Link showMicGain: boolean;
  @Link mediaInputMenuOpen: boolean;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzIsPc') private isPc: boolean = false;
  private readonly voice = VoiceSessionController.get();
  private readonly store = AppStore.get();

  aboutToDisappear(): void {
    this.mediaInputMenuOpen = false;
    this.store.setGripInteractionActive('voice-input-picker', false);
    this.store.setGripInteractionActive('voice-output-picker', false);
  }

  @Builder
  private inputPickerGlyph() {
    Row() {
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontColor([getTheme(this.isDark).textSecondary])
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  private deviceMenuState(source: string, open: boolean): void {
    this.store.setGripInteractionActive(source, open);
    if (!open) this.voice.refreshRoute();
  }

  private async selectMediaInput(device?: audio.AudioDeviceDescriptor): Promise<void> {
    this.mediaInputMenuOpen = false;
    try {
      await this.voice.selectMediaInput(device);
    } catch {
      this.getUIContext().getPromptAction().showToast({ message: '系统未能切换麦克风设备' });
    }
  }

  @Builder
  private mediaInputMenu() {
    Menu() {
      MenuItem({ content: '由系统选择' }).onClick(() => { this.selectMediaInput(); })
      ForEach(this.voice.getMediaInputs(), (device: audio.AudioDeviceDescriptor) => {
        MenuItem({ content: voiceDeviceName(device) || '系统麦克风' })
          .onClick(() => { this.selectMediaInput(device); })
      }, (device: audio.AudioDeviceDescriptor) => String(device.id))
    }
  }

  @Builder
  private inputDevicePicker() {
    if (this.routes.independentInput && supportsApi(20, 'SystemCapability.Multimedia.AVSession.AVInputCast')) {
      AVInputCastPicker({
        customPicker: () => this.inputPickerGlyph(),
        onStateChange: (state: AVCastPickerState) => {
          this.deviceMenuState('voice-input-picker', state === AVCastPickerState.STATE_APPEARING);
        }
      })
        .width(39)
        .height(42)
        .accessibilityText(this.routes.input ? '选择麦克风，当前' + this.routes.input : '选择麦克风设备')
    } else {
      Button({ type: ButtonType.Normal }) {
        this.inputPickerGlyph()
      }
      .width(39)
      .height(42)
      .padding(0)
      .borderRadius(AppSpacing.radiusSm)
      .backgroundColor(Color.Transparent)
      .enabled(this.routes.mediaInput)
      .opacity(this.routes.mediaInput ? 1 : 0.42)
      .accessibilityText(this.routes.mediaInput ? '选择麦克风设备' : '麦克风由系统选择')
      .onClick(() => { this.mediaInputMenuOpen = !this.mediaInputMenuOpen; })
      .bindMenu(this.mediaInputMenuOpen, this.mediaInputMenu, {
        systemMaterial: nativePopupMaterial(),
        onDisappear: () => { this.mediaInputMenuOpen = false; }
      })
    }
  }

  build() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: this.isPc ? FlexAlign.End : FlexAlign.Center,
      space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) } }) {
      Row() {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.muted ? $r('sys.symbol.mic_slash') : $r('sys.symbol.mic'))
            .fontSize(18)
            .fontColor([this.muted ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
        }
        .width(this.isPc ? 35 : 50)
        .height(42)
        .padding(0)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.muted ? '麦克风已闭麦，点击打开' : '麦克风，点击闭麦')
        .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { this.voice.toggleMicrophone(); })
        if (this.isPc) {
          Divider().vertical(true).height(15).color(getTheme(this.isDark).borderSubtle)
          this.inputDevicePicker()
        }
      }
      .height(42)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.muted ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)

      Row() {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.speakerMuted ? $r('sys.symbol.speaker_slash') : $r('sys.symbol.speaker'))
            .fontSize(18)
            .fontColor([this.speakerMuted ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
        }
        .width(35)
        .height(42)
        .padding(0)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.speakerMuted ? '扬声器已静音，点击恢复' : '扬声器，点击静音')
        .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { this.voice.toggleSpeaker(); })
        Divider().vertical(true).height(15).color(getTheme(this.isDark).borderSubtle)
        VoiceOutputPicker({
          label: this.routes.output,
          isDark: this.isDark,
          split: true,
          sessionType: this.state !== CallState.LEAVING ? (this.routes.pickerType ?? '') : '',
          onOpenChange: (open: boolean) => { this.deviceMenuState('voice-output-picker', open); }
        })
      }
      .height(42)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.speakerMuted ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)

      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.waveform')).fontSize(17)
          .fontColor([this.showMicGain ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
      }
      .id(MIC_GAIN_BUTTON_ID)
      .width(40)
      .height(42)
      .padding(0)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.showMicGain ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
      .accessibilityText('调节麦克风发送音量')
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.showMicGain = !this.showMicGain; })

      Button({ type: ButtonType.Capsule }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.phone_down_fill')).fontSize(17).fontColor([getTheme(this.isDark).dangerText])
          if (!this.compact) {
            Text(this.state === CallState.JOINING ? '取消' : '离开').fontSize(12)
              .fontColor(getTheme(this.isDark).dangerText)
          }
        }
      }
      .height(42)
      .padding({ left: 12, right: 12 })
      .backgroundColor(getTheme(this.isDark).dangerFill)
      .accessibilityText(this.state === CallState.JOINING ? '取消加入语音' : '离开语音频道')
      .enabled(this.state !== CallState.IDLE && this.state !== CallState.LEAVING)
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.voice.leave(); })
    }
    .width('100%')
    .constraintSize({ maxWidth: this.compact ? (this.isPc ? 256 : 232) : 286 })
  }
}
