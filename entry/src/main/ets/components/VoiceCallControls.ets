import { audio } from '@kit.AudioKit';
import { AVCastPicker, AVInputCastPicker, AVCastPickerState, AVCastPickerStyle } from '@kit.AVSessionKit';
import { LengthMetrics } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { supportsApi } from '../common/PlatformCompat';
import {
  AppSpacing, getTheme, glassSurface, GlassSurfaceModifier, nativeMenuOptions, nativePopupMaterial, nativeToastOptions
} from '../common/Theme';
import { AppStore } from '../store/AppStore';
import { voiceDeviceName, VoiceRouteStatus } from '../voice/VoiceAudioRoute';
import { CallState, VoiceSessionController } from '../voice/VoiceSessionController';
import { VoiceOutputPicker } from './VoiceDevices';

export const MIC_GAIN_BUTTON_ID = 'voice-mic-gain';

@Component
export struct VoiceCallControls {
  @Prop dock: boolean = false;
  @Prop compact: boolean = false;
  @Prop state: CallState = CallState.IDLE;
  @Prop muted: boolean = false;
  @Prop speakerMuted: boolean = false;
  @Prop routes: VoiceRouteStatus = new VoiceRouteStatus();
  @Link showMicGain: boolean;
  @Link mediaInputMenuOpen: boolean;
  @State private hoverHint: string = '';
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzGlassEnabled') private glassEnabled: boolean = true;
  @StorageProp('oopzIsPc') private isPc: boolean = false;
  private readonly voice = VoiceSessionController.get();
  private readonly store = AppStore.get();
  private hintTimer: number = -1;

  aboutToDisappear(): void {
    clearTimeout(this.hintTimer);
    this.mediaInputMenuOpen = false;
    this.store.setGripInteractionActive('voice-input-picker', false);
    this.store.setGripInteractionActive('voice-output-picker', false);
  }

  private showHint(hovering: boolean, label: string): void {
    if (!this.dock) return;
    clearTimeout(this.hintTimer);
    this.hoverHint = '';
    if (hovering) {
      this.hintTimer = setTimeout(() => { this.hoverHint = label; }, 550);
    }
  }

  private hintOptions(message: string): PopupOptions {
    return {
      message: message,
      placement: Placement.Top,
      systemMaterial: nativePopupMaterial(this.glassEnabled, 'default'),
      popupColor: this.glassEnabled ? undefined : getTheme(this.isDark).surfaceSolid,
      backgroundBlurStyle: this.glassEnabled ? undefined : BlurStyle.NONE
    };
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
    if (open) this.showHint(false, '');
    this.store.setGripInteractionActive(source, open);
    if (!open) this.voice.refreshRoute();
  }

  private outputIcon(): Resource {
    switch (this.routes.phoneOutput) {
      case '听筒': return $r('sys.symbol.phone');
      case '扬声器': return $r('sys.symbol.speaker_wave_3');
      case '蓝牙设备': return $r('sys.symbol.bluetooth');
      case '有线耳机':
      case 'USB 音频设备':
      case '星闪音频设备': return $r('sys.symbol.headphones');
      default: return $r('sys.symbol.speaker');
    }
  }

  private async switchOutput(): Promise<void> {
    const message = await this.voice.switchBuiltInOutput();
    if (message) this.showRouteNotice(message);
  }

  private showRouteNotice(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast(nativeToastOptions(message, this.isDark, this.glassEnabled));
    } catch {
      hilog.debug(0x0, 'OopzAudioRoute', 'Route prompt unavailable');
    }
  }

  @Builder
  private outputGlyph(picker: boolean) {
    Row({ space: 2 }) {
      SymbolGlyph(this.outputIcon()).fontSize(18).fontColor([getTheme(this.isDark).text])
      if (picker) {
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([getTheme(this.isDark).textSecondary])
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private phoneOutputButton() {
    if (!this.routes.quickSwitch && this.routes.pickerType === 'voice_call' &&
      (this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)) {
      AVCastPicker({
        sessionType: 'voice_call',
        pickerStyle: AVCastPickerStyle.STYLE_PANEL,
        customPicker: () => this.outputGlyph(true),
        onStateChange: (state: AVCastPickerState) => {
          const open = state === AVCastPickerState.STATE_APPEARING;
          hilog.info(0x0, 'OopzAudioRoute', 'Call picker open=%{public}d active=%{public}d',
            open ? 1 : 0, this.routes.outputType ?? -1);
          this.deviceMenuState('voice-output-picker', open);
        }
      })
        .width(this.dock ? 28 : 39)
        .height(this.dock ? 30 : 42)
        .accessibilityText(this.routes.output ? '选择播放设备，当前' + this.routes.output : '选择播放设备')
        .onDisAppear(() => { this.store.setGripInteractionActive('voice-output-picker', false); })
    } else {
      Button({ type: ButtonType.Normal }) {
        this.outputGlyph(false)
      }
      .width(this.dock ? 28 : 39)
      .height(this.dock ? 30 : 42)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
      .accessibilityText(this.routes.quickSwitch ? '切换听筒和扬声器，当前' + this.routes.output : '选择播放设备')
      .onClick(() => { this.switchOutput(); })
    }
  }

  @Builder
  private playbackMuteButton() {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph(this.routes.phoneOutput !== undefined ?
        (this.speakerMuted ? $r('sys.symbol.speaker_slash_fill') : $r('sys.symbol.speaker_slash')) :
        (this.speakerMuted ? $r('sys.symbol.speaker_slash') : $r('sys.symbol.speaker')))
        .fontSize(18)
        .fontColor([this.speakerMuted ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
    }
    .width(this.dock ? (this.routes.phoneOutput !== undefined ? 24 : 28) : 35)
    .height(this.dock ? 30 : 42)
    .padding(0)
    .borderRadius(AppSpacing.radiusSm)
    .backgroundColor(this.routes.phoneOutput !== undefined && this.speakerMuted ?
      getTheme(this.isDark).accentSoft : Color.Transparent)
    .accessibilityText(this.speakerMuted ? '播放已静音，点击恢复' : '播放声音，点击静音')
    .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
    .hoverEffect(HoverEffect.Highlight)
    .onHover((hovering: boolean) => { this.showHint(hovering, '扬声器'); })
    .bindPopup(this.hoverHint === '扬声器', this.hintOptions(this.speakerMuted ? '恢复播放' : '播放静音'))
    .onClick(() => { this.showHint(false, ''); this.voice.toggleSpeaker(); })
  }

  private async selectMediaInput(device?: audio.AudioDeviceDescriptor): Promise<void> {
    this.mediaInputMenuOpen = false;
    try {
      await this.voice.selectMediaInput(device);
    } catch {
      this.showRouteNotice('系统未能切换麦克风设备');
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
        .width(this.dock ? 24 : 39)
        .height(this.dock ? 30 : 42)
        .accessibilityText(this.routes.input ? '选择麦克风，当前' + this.routes.input : '选择麦克风设备')
    } else {
      Button({ type: ButtonType.Normal }) {
        this.inputPickerGlyph()
      }
      .width(this.dock ? 24 : 39)
      .height(this.dock ? 30 : 42)
      .padding(0)
      .borderRadius(AppSpacing.radiusSm)
      .backgroundColor(Color.Transparent)
      .enabled(this.routes.mediaInput)
      .opacity(this.routes.mediaInput ? 1 : 0.42)
      .hoverEffect(HoverEffect.Highlight)
      .accessibilityText(this.routes.mediaInput ? '选择麦克风设备' : '麦克风由系统选择')
      .onClick(() => { this.showHint(false, ''); this.mediaInputMenuOpen = !this.mediaInputMenuOpen; })
      .bindMenu(this.mediaInputMenuOpen, this.mediaInputMenu,
        nativeMenuOptions(this.isDark, this.glassEnabled, () => { this.mediaInputMenuOpen = false; }, 'thick'))
    }
  }

  build() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: this.isPc ? FlexAlign.End : FlexAlign.Center,
      space: { main: LengthMetrics.vp(this.dock ? 4 : 6), cross: LengthMetrics.vp(4) } }) {
      Row() {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.muted ? $r('sys.symbol.mic_slash') : $r('sys.symbol.mic'))
            .fontSize(18)
            .fontColor([this.muted ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
        }
        .width(this.dock ? 28 : (this.isPc ? 35 : 50))
        .height(this.dock ? 30 : 42)
        .padding(0)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.muted ? '麦克风已闭麦，点击打开' : '麦克风，点击闭麦')
        .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
        .hoverEffect(HoverEffect.Highlight)
        .onHover((hovering: boolean) => { this.showHint(hovering, '麦克风'); })
        .bindPopup(this.hoverHint === '麦克风', this.hintOptions(this.muted ? '打开麦克风' : '关闭麦克风'))
        .onClick(() => { this.showHint(false, ''); this.voice.toggleMicrophone(); })
        if (this.isPc) {
          Divider().vertical(true).height(15).color(getTheme(this.isDark).borderSubtle)
          Row() {
            this.inputDevicePicker()
          }
          .onHover((hovering: boolean) => { this.showHint(hovering, '输入设备'); })
          .bindPopup(this.hoverHint === '输入设备', this.hintOptions('输入设备'))
        }
      }
      .height(this.dock ? 30 : 42)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.muted ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)

      Row() {
        if (this.routes.phoneOutput !== undefined) {
          this.phoneOutputButton()
        } else {
          this.playbackMuteButton()
        }
        Divider().vertical(true).height(15).color(getTheme(this.isDark).borderSubtle)
        if (this.routes.phoneOutput !== undefined) {
          this.playbackMuteButton()
        } else {
          Row() {
            VoiceOutputPicker({
              label: this.routes.output,
              isDark: this.isDark,
              split: true,
              splitWidth: this.dock ? 24 : 39, heightVp: this.dock ? 30 : 42,
              sessionType: this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING ?
                (this.routes.pickerType ?? '') : '',
              onOpenChange: (open: boolean) => { this.deviceMenuState('voice-output-picker', open); }
            })
          }
          .onHover((hovering: boolean) => { this.showHint(hovering, '输出设备'); })
          .bindPopup(this.hoverHint === '输出设备', this.hintOptions('输出设备'))
        }
      }
      .height(this.dock ? 30 : 42)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.speakerMuted && this.routes.phoneOutput === undefined ?
        getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)

      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.waveform')).fontSize(17)
          .fontColor([this.showMicGain ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
      }
      .id(MIC_GAIN_BUTTON_ID)
      .width(this.dock ? 30 : 40)
      .height(this.dock ? 30 : 42)
      .padding(0)
      .borderRadius(AppSpacing.radius)
      .backgroundColor(this.showMicGain ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
      .accessibilityText('调节麦克风发送音量')
      .hoverEffect(HoverEffect.Highlight)
      .onHover((hovering: boolean) => { this.showHint(hovering, '麦克风增益'); })
      .bindPopup(this.hoverHint === '麦克风增益', this.hintOptions('麦克风增益'))
      .onClick(() => { this.showHint(false, ''); this.showMicGain = !this.showMicGain; })

      Button({ type: ButtonType.Capsule }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.phone_down_fill')).fontSize(17).fontColor([getTheme(this.isDark).dangerText])
          if (!this.compact) {
            Text(this.state === CallState.JOINING ? '取消' : '离开').fontSize(12)
              .fontColor(getTheme(this.isDark).dangerText)
          }
        }
      }
      .height(this.dock ? 30 : 42)
      .padding({ left: this.dock ? 7 : 12, right: this.dock ? 7 : 12 })
      .backgroundColor(getTheme(this.isDark).dangerFill)
      .accessibilityText(this.state === CallState.JOINING ? '取消加入语音' : '离开语音频道')
      .enabled(this.state !== CallState.IDLE && this.state !== CallState.LEAVING && this.state !== CallState.HANDING_OFF)
      .hoverEffect(HoverEffect.Highlight)
      .onHover((hovering: boolean) => { this.showHint(hovering, '离开语音'); })
      .bindPopup(this.hoverHint === '离开语音', this.hintOptions('离开语音'))
      .onClick(() => { this.showHint(false, ''); this.voice.leave(); })
    }
    .width('100%')
    // In split mode the entire sidebar dock owns one backdrop, including the gain slider.
    .constraintSize({ maxWidth: this.dock ? 188 : this.compact ? (this.isPc ? 268 : 244) : 298 })
    .padding(this.dock ? 0 : 5)
    .borderRadius(AppSpacing.radiusLg)
    .attributeModifier(new GlassSurfaceModifier(this.dock ? undefined :
      glassSurface('dock', this.isDark, this.glassEnabled && !this.isPc)))
  }
}
