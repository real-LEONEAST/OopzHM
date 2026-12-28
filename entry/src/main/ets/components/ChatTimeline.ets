import { getTheme } from '../common/Theme';
import type { OopzChatAttachment } from '../oopz/OopzSession';
import type { ChatReactionView } from '../oopz/OopzReactions';
import { ChatMessageDataSource, ChatMessageItem } from './ChatMessageDataSource';
import { ChatMessageRow } from './ChatMessageRow';
import { PageNotice } from './PageNotice';

@Component
export struct ChatTimeline {
  @Link notice: string;
  @Prop count: number = 0;
  @Prop loading: boolean = false;
  @Prop atEnd: boolean = true;
  @Prop initialIndex: number = 0;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzIsPc') private isDesktop: boolean = false;
  messages: ChatMessageDataSource = new ChatMessageDataSource();
  scroller: Scroller = new Scroller();
  onListAppear: () => void = () => {};
  onListDisappear: () => void = () => {};
  onRangeChange: (first: number, last: number) => void = () => {};
  onUserScroll: () => void = () => {};
  onScroll: (offset: number) => void = () => {};
  onHistory: () => void = () => {};
  onJumpToEnd: () => void = () => {};
  onMessageMenu: (item: ChatMessageItem, x: number, y: number) => void = () => {};
  onPreview: (item: ChatMessageItem, image: OopzChatAttachment) => void = () => {};
  onSaveAttachment: (item: ChatMessageItem, attachment: OopzChatAttachment) => void = () => {};
  onReactionTap: (item: ChatMessageItem, reaction: ChatReactionView) => void = () => {};
  private userScrolling: boolean = false;

  @Builder
  private timeline() {
    if (this.count === 0) {
      Column() {
        Text(this.loading ? '正在拉取频道消息…' : '暂时还没有聊天消息')
          .fontSize(13)
          .fontColor(getTheme(this.isDark).textMuted)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      Stack({ alignContent: Alignment.BottomEnd }) {
        List({ scroller: this.scroller, space: 8, initialIndex: this.initialIndex }) {
          LazyForEach(this.messages, (message: ChatMessageItem) => {
            ListItem() {
              ChatMessageRow({
                item: message, isDesktop: this.isDesktop,
                onMessageMenu: this.onMessageMenu, onPreview: this.onPreview,
                onSaveAttachment: this.onSaveAttachment, onReactionTap: this.onReactionTap
              })
            }
          }, (message: ChatMessageItem) => message.key)
        }
        .width('100%')
        .height('100%')
        .id('chat-timeline')
        .cachedCount(5)
        .maintainVisibleContentPosition(true)
        .onAppear(() => { this.onListAppear(); })
        .onDisAppear(() => { this.userScrolling = false; this.onListDisappear(); })
        .onScrollIndex((first: number, last: number) => { this.onRangeChange(first, last); })
        .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource) => {
          if (offset !== 0 && (source === ScrollSource.DRAG || source === ScrollSource.OTHER_USER_INPUT ||
            source === ScrollSource.SCROLL_BAR || source === ScrollSource.FLING || source === ScrollSource.SCROLL_BAR_FLING)) {
            this.userScrolling = true;
            this.onUserScroll();
          }
        })
        .onDidScroll((offset: number) => { this.onScroll(offset); })
        .onReachStart(() => {
          if (this.userScrolling) {
            this.userScrolling = false;
            this.onHistory();
          }
        })
        .onScrollStop(() => { this.userScrolling = false; })
        .padding(4)
        if (!this.atEnd) {
          Button('回到最底部').height(40).fontSize(13).padding({ left: 14, right: 14 })
            .fontColor(getTheme(this.isDark).accent).backgroundColor(getTheme(this.isDark).surfaceSolid)
            .border({ width: 1, color: getTheme(this.isDark).border }).margin({ right: 8, bottom: 8 })
            .onClick(() => { this.onJumpToEnd(); })
        }
      }.width('100%').height('100%')
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      this.timeline()
      if (!this.isDesktop && this.notice.length > 0) {
        PageNotice({ message: $notice })
      }
    }.width('100%').height('100%').clip(true)
  }
}
