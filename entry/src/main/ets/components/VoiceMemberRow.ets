import { getTheme } from '../common/Theme';
import { MAX_MEMBER_GAIN } from '../store/AppStore';
import { VoiceGainSlider } from './VoiceGainSlider';

@Observed
export class RoomMemberModel {
  uid: string;
  pid: number;
  name: string;
  avatar: string;
  isSelf: boolean;
  speaking: boolean;
  muted: boolean;
  screenSharing: boolean;
  volume: number;
  localMuted: boolean;
  expanded: boolean;

  constructor(uid: string, pid: number, name: string, avatar: string, isSelf: boolean, speaking: boolean,
    muted: boolean, screenSharing: boolean, volume: number, localMuted: boolean, expanded: boolean) {
    this.uid = uid;
    this.pid = pid;
    this.name = name;
    this.avatar = avatar;
    this.isSelf = isSelf;
    this.speaking = speaking;
    this.muted = muted;
    this.screenSharing = screenSharing;
    this.volume = volume;
    this.localMuted = localMuted;
    this.expanded = expanded;
  }
}

@Component
export struct VoiceMemberRow {
  @ObjectLink item: RoomMemberModel;
  @Prop inCurrentCall: boolean = false;
  @Prop isDark: boolean = true;
  @Prop compact: boolean = false;
  onToggleExpand: (uid: string) => void = () => {};
  onSelectVolume: (pid: number, vol: number) => void = () => {};
  onToggleLocalMute: (pid: number) => void = () => {};

  build() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Stack() {
          Column() {
            Text(this.item.name.length > 0 ? this.item.name.slice(0, 1).toUpperCase() : 'U')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(getTheme(this.isDark).accent)
          }
          .width(38)
          .height(38)
          .borderRadius(19)
          .backgroundColor(getTheme(this.isDark).surfaceAlt)
          .justifyContent(FlexAlign.Center)

          if (this.item.avatar.length > 0) {
            Image(this.item.avatar)
              .width(38)
              .height(38)
              .borderRadius(19)
              .objectFit(ImageFit.Cover)
          }
        }
        .width(38)
        .height(38)
        .border({
          width: this.item.speaking ? 2 : 0,
          color: getTheme(this.isDark).speaking
        })
        .shadow(this.item.speaking
          ? { radius: 12, color: getTheme(this.isDark).speakingSoft }
          : { radius: 0, color: Color.Transparent })
        .borderRadius(19)

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(this.item.isSelf ? `${this.item.name}（我）` : this.item.name)
              .fontSize(14)
              .fontWeight(this.item.speaking ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(getTheme(this.isDark).text)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.item.localMuted && !this.item.isSelf) {
              Text('已屏蔽')
                .fontSize(10)
                .fontColor(getTheme(this.isDark).warn)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor(getTheme(this.isDark).warnSoft)
            } else if (this.item.volume !== 100 && !this.item.isSelf) {
              Text(`${this.item.volume}%`)
                .fontSize(10)
                .fontColor(getTheme(this.isDark).accent)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(8)
                .backgroundColor(getTheme(this.isDark).accentSoft)
            }
          }

          if (!this.compact && this.item.pid > 0 && !this.item.isSelf && this.inCurrentCall) {
            Text('点击调节音量或单独屏蔽')
              .fontSize(11)
              .fontColor(getTheme(this.isDark).textMuted)
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Row({ space: 5 }) {
          if (this.item.muted) {
            SymbolGlyph($r('sys.symbol.mic_slash'))
              .fontSize(16)
              .fontColor([getTheme(this.isDark).textMuted])
              .accessibilityText('已闭麦')
          } else if (this.item.speaking) {
            Row()
              .width(7)
              .height(7)
              .borderRadius(4)
              .backgroundColor(getTheme(this.isDark).speaking)
            Text('正在说话').fontSize(12).fontWeight(FontWeight.Medium)
              .fontColor(getTheme(this.isDark).speaking)
          } else if (this.item.screenSharing) {
            Text('共享屏幕中').fontSize(12).fontColor(getTheme(this.isDark).textMuted)
          }
        }
      }
      .width('100%')
      .onClick(() => {
        if (!this.item.isSelf && this.item.pid > 0 && this.inCurrentCall) {
          this.onToggleExpand(this.item.uid);
        }
      })

      if (this.item.expanded && !this.item.isSelf && this.item.pid > 0 && this.inCurrentCall) {
        Column({ space: 4 }) {
          VoiceGainSlider({
            label: '成员播放音量',
            value: this.item.volume,
            max: MAX_MEMBER_GAIN,
            isDark: this.isDark,
            onGainChange: (vol: number, _commit: boolean) => { this.onSelectVolume(this.item.pid, vol); }
          })
          Button(this.item.localMuted ? '取消屏蔽' : '屏蔽TA')
            .height(30)
            .fontSize(12)
            .borderRadius(8)
            .backgroundColor(this.item.localMuted ? getTheme(this.isDark).accent : getTheme(this.isDark).warnSoft)
            .fontColor(this.item.localMuted ? getTheme(this.isDark).accentText : getTheme(this.isDark).warn)
            .onClick(() => { this.onToggleLocalMute(this.item.pid); })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 48, top: 2 })
      }
    }
    .width('100%')
    .padding({ top: 9, bottom: 9, left: this.compact ? 10 : 4, right: this.compact ? 10 : 4 })
    .backgroundColor(this.compact ? getTheme(this.isDark).surface : Color.Transparent)
    .borderRadius(this.compact ? 9 : 0)
    .border({ width: this.compact ? 0 : { bottom: 1 }, color: getTheme(this.isDark).borderSubtle })
  }
}
