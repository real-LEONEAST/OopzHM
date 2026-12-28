import { KeyCode } from '@kit.InputKit';
import { AppFont, AppSpacing, DIALOG_SCRIM, getTheme } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { isContextMenuKey } from '../common/WorkspaceShortcuts';
import { OOPZ_EMOJI_FONT_FAMILY } from '../oopz/OopzEmojiFont';
import { OopzChatAttachment } from '../oopz/OopzSession';
import { chatAttachmentView, ChatAttachmentView } from '../oopz/OopzAttachments';
import {
  ChatReactionView, isOopzReactionEmoji, REACTION_PROTOCOL_VERIFIED
} from '../oopz/OopzReactions';
import { CHAT_EMOJIS, ChatEmoji, STANDARD_REACTIONS } from './ChatEmojiPicker';
import { WindowBackground } from './WindowBackground';

import {
  chatMessageExcerpt, ChatMessageItem, ChatReferenceView, ChatStickerView, ChatTextRun, isChatImage
} from './ChatMessageDataSource';

@Component
export struct ChatReferenceStrip {
  @Prop reference: ChatReferenceView;
  @Prop isDark: boolean = true;
  @Prop inComposer: boolean = false;
  @Prop canRemove: boolean = false;
  onRemove: () => void = () => {};

  build() {
    Row({ space: 8 }) {
      Column()
        .width(3).height(26).borderRadius(2).backgroundColor(getTheme(this.isDark).accent)
      Column({ space: 2 }) {
        if (this.reference.author) {
          Text(this.reference.author).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Text(this.reference.excerpt).fontSize(12).fontColor(getTheme(this.isDark).textSecondary)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.inComposer) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([getTheme(this.isDark).textSecondary])
        }
          .width(34).height(34).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText('取消引用').hoverEffect(HoverEffect.Highlight)
          .enabled(this.canRemove).onClick(() => { this.onRemove(); })
      }
    }.width('100%').constraintSize(this.inComposer ? {} : { maxWidth: 260 })
      .padding({ left: 9, right: 8, top: 4, bottom: 4 })
      .borderRadius(8).backgroundColor(getTheme(this.isDark).surfaceAlt)
  }
}

@Component
export struct ChatMessageRow {
  @ObjectLink item: ChatMessageItem;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzChatEmojiFontReady') private oopzEmojiFontReady: boolean = false;
  @Prop isDesktop: boolean = false;
  onMessageMenu: (item: ChatMessageItem, windowX: number, windowY: number) => void = () => {};
  onPreview: (item: ChatMessageItem, att: OopzChatAttachment) => void = () => {};
  onSaveAttachment: (item: ChatMessageItem, att: OopzChatAttachment) => void = () => {};
  onReactionTap: (item: ChatMessageItem, reaction: ChatReactionView) => void = () => {};
  @State private hovered: boolean = false;
  @State private failedAttachmentUrls: string[] = [];
  @State private failedStickerKeys: string[] = [];
  private readonly textController: TextController = new TextController();
  private selectionMenuTimer: number = -1;

  aboutToDisappear(): void { clearTimeout(this.selectionMenuTimer); }

  private hasActions(): boolean {
    return this.item.content.messageId.length > 0;
  }

  private readonly textMenu: EditMenuOptions = {
    onCreateMenu: (items: TextMenuItem[]): TextMenuItem[] => {
      if (!this.isDesktop || !this.hasActions()) return items;
      // ArkUI creates a dismissible selection overlay even for an empty item list.
      // Release it after creation so the first click reaches the message action.
      clearTimeout(this.selectionMenuTimer);
      this.selectionMenuTimer = setTimeout(() => { this.textController.closeSelectionMenu(); }, 0);
      return [];
    },
    onMenuItemClick: (_item: TextMenuItem, _range: TextRange): boolean => false
  };

  private attachmentFailed(att: OopzChatAttachment): boolean {
    return this.failedAttachmentUrls.includes(att.url);
  }

  private markAttachmentFailed(att: OopzChatAttachment): void {
    if (!this.failedAttachmentUrls.includes(att.url)) {
      this.failedAttachmentUrls = this.failedAttachmentUrls.concat(att.url);
    }
  }

  private retryAttachment(att: OopzChatAttachment): void {
    this.failedAttachmentUrls = this.failedAttachmentUrls.filter((url: string): boolean => url !== att.url);
  }

  private stickerKey(sticker: ChatStickerView): string {
    return sticker.id + '|' + sticker.url;
  }

  private stickerFailed(sticker: ChatStickerView): boolean {
    return this.failedStickerKeys.includes(this.stickerKey(sticker));
  }

  private markStickerFailed(sticker: ChatStickerView): void {
    const key = this.stickerKey(sticker);
    if (!this.failedStickerKeys.includes(key)) {
      this.failedStickerKeys = this.failedStickerKeys.concat(key);
    }
  }

  private canShowSticker(sticker: ChatStickerView): boolean {
    return sticker.url.length > 0 && !this.stickerFailed(sticker);
  }

  private handleMouse(event: MouseEvent): void {
    if (this.hasActions() && event.button === MouseButton.Right && event.action === MouseAction.Press) {
      event.stopPropagation();
      this.onMessageMenu(this.item, event.windowX, event.windowY);
    }
  }

  private handleContextKey(event: KeyEvent): void {
    if (!this.hasActions() || !isContextMenuKey(event)) return;
    const ui = this.getUIContext();
    const rect = ui.getComponentUtils().getRectangleById('chat-message-' + this.item.key);
    this.onMessageMenu(this.item, ui.px2vp(rect.windowOffset.x), ui.px2vp(rect.windowOffset.y + rect.size.height));
    event.stopPropagation();
  }

  @Builder
  private textBubble() {
    Text(undefined, { controller: this.textController }) {
      if (this.item.content.textRuns.length === 0) {
        Span(this.item.content.bodyText)
      } else {
        ForEach(this.item.content.textRuns, (run: ChatTextRun) => {
          if (run.isMention) {
            Span(run.text).fontSize(14).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).accent)
          } else if (run.oopzEmoji && this.oopzEmojiFontReady) {
            Span(run.text).fontFamily(OOPZ_EMOJI_FONT_FAMILY).fontSize(21)
          } else {
            Span(run.oopzEmoji ? '[表情]' : run.text).fontSize(14)
          }
        }, (run: ChatTextRun, index: number) => `${index}-${run.isMention}-${run.text}`)
      }
    }
      .fontSize(14)
      .fontColor(getTheme(this.isDark).text)
      .lineHeight(this.item.content.textRuns.length > 0 ? 27 : 20)
      .copyOption(!this.isDesktop && this.hasActions() ? CopyOptions.None : CopyOptions.InApp)
      .enableDataDetector(true)
      .dataDetectorConfig({ types: [TextDataDetectorType.URL], color: getTheme(this.isDark).accent })
      .editMenuOptions(this.textMenu)
      .onMouse((event: MouseEvent) => { this.handleMouse(event); })
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(AppSpacing.radiusSm)
      .backgroundColor(this.item.content.isSelf ? getTheme(this.isDark).tint : getTheme(this.isDark).surface)
      .border({ width: 1, color: this.hovered ? getTheme(this.isDark).border : getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private sticker(sticker: ChatStickerView) {
    if (this.canShowSticker(sticker)) {
      Image(sticker.url)
        .constraintSize({ maxWidth: 150, maxHeight: 150 })
        .objectFit(ImageFit.Contain).borderRadius(AppSpacing.radiusSm).draggable(false)
        .onError(() => { this.markStickerFailed(sticker); })
        .accessibilityText(sticker.fallback)
    } else {
      Text(sticker.fallback)
        .fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
        .padding(AppSpacing.sm).borderRadius(AppSpacing.radiusSm)
        .backgroundColor(getTheme(this.isDark).surface)
    }
  }

  @Builder
  private thumbnail(att: OopzChatAttachment) {
    Image(att.url)
      .constraintSize({ maxWidth: 260, maxHeight: 200 })
      .borderRadius(AppSpacing.radiusSm)
      .objectFit(ImageFit.Cover)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .draggable(false)
      .onError(() => { this.markAttachmentFailed(att); })
      .accessibilityText(chatAttachmentView(att).title)
  }

  @Builder
  private attachmentPlaceholder(att: OopzChatAttachment) {
    Row({ space: AppSpacing.sm }) {
      Text('图片加载失败').fontSize(AppFont.body).fontColor(getTheme(this.isDark).textSecondary)
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(AppFont.icon)
          .fontColor([getTheme(this.isDark).text])
      }
        .width(36).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .accessibilityText('重新加载图片')
        .onClick(() => { this.retryAttachment(att); })
    }
      .padding(AppSpacing.sm).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(getTheme(this.isDark).surface)
  }

  @Builder
  private attachmentSummary(view: ChatAttachmentView) {
    Row({ space: AppSpacing.sm }) {
      if (view.kind === 'file' && view.extension) {
        Text(view.extension.toUpperCase().slice(0, 4))
          .fontSize(AppFont.caption).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).accent)
          .width(40).height(36).textAlign(TextAlign.Center)
          .backgroundColor(getTheme(this.isDark).surfaceAlt).borderRadius(AppSpacing.radiusSm)
      } else {
        SymbolGlyph(view.kind === 'video' ? $r('sys.symbol.play_circle') :
          (view.kind === 'audio' ? $r('sys.symbol.music') : $r('sys.symbol.doc_text')))
          .fontSize(AppFont.icon).fontColor([getTheme(this.isDark).textSecondary])
      }
      Column({ space: AppSpacing.xs }) {
        Text(view.title).fontSize(AppFont.body).fontColor(getTheme(this.isDark).text)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (view.subtitle) {
          Text(view.subtitle).fontSize(AppFont.caption).fontColor(getTheme(this.isDark).textSecondary)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%')
  }

  @Builder
  private attachmentOpenTarget(att: OopzChatAttachment, view: ChatAttachmentView) {
    if (!this.isDesktop && this.hasActions()) {
      Stack() { this.attachmentSummary(view) }
        .layoutWeight(1)
        .gesture(GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ duration: 470 }).onAction(() => { this.onMessageMenu(this.item, 0, 0); }),
          TapGesture().onAction(() => { if (view.actionable) this.onPreview(this.item, att); })
        ))
    } else if (view.actionable) {
      Stack() { this.attachmentSummary(view) }
        .layoutWeight(1).focusable(true).borderRadius(AppSpacing.radiusSm)
        .accessibilityText('打开附件 ' + view.title)
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { this.onPreview(this.item, att); })
    } else {
      Stack() { this.attachmentSummary(view) }.layoutWeight(1)
    }
  }

  @Builder
  private attachmentCard(att: OopzChatAttachment, view: ChatAttachmentView) {
    // Keep the save button outside both the touch gesture group and the desktop click target.
    Row({ space: AppSpacing.sm }) {
      this.attachmentOpenTarget(att, view)
      if (view.actionable && (view.kind === 'audio' || view.kind === 'file')) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.download')).fontSize(AppFont.icon)
            .fontColor([getTheme(this.isDark).textSecondary])
        }
          .width(36).height(36).padding(0).borderRadius(AppSpacing.radiusSm)
          .backgroundColor(getTheme(this.isDark).surfaceAlt)
          .accessibilityText('保存附件 ' + view.title)
          .hoverEffect(HoverEffect.Highlight)
          .onClick(() => { this.onSaveAttachment(this.item, att); })
      }
    }
      .width('100%').constraintSize({ maxWidth: 280 })
      .padding(AppSpacing.sm).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(getTheme(this.isDark).surface)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private reactionCapsules() {
    if (this.item.content.reactions.length > 0) {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.item.content.reactions, (reaction: ChatReactionView) => {
          Row({ space: AppSpacing.xs }) {
            if (isOopzReactionEmoji(reaction.emoji) && this.oopzEmojiFontReady) {
              Text(reaction.emoji)
                .fontFamily(OOPZ_EMOJI_FONT_FAMILY)
                .fontSize(AppFont.title).fontColor(getTheme(this.isDark).text)
                .maxLines(1).constraintSize({ maxWidth: REACTION_EMOJI_SIZE })
            } else {
              Text(isOopzReactionEmoji(reaction.emoji) ? '表情' : reaction.emoji)
                .fontSize(AppFont.title).fontColor(getTheme(this.isDark).text)
                .maxLines(1).constraintSize({ maxWidth: REACTION_EMOJI_SIZE })
            }
            Text(reaction.count > 99 ? '99+' : String(reaction.count))
              .fontSize(AppFont.caption)
              .fontWeight(FontWeight.Medium)
              .fontColor(reaction.reactedBySelf ? getTheme(this.isDark).accent : getTheme(this.isDark).textSecondary)
          }
          .padding({ left: AppSpacing.sm, right: AppSpacing.sm, top: AppSpacing.xs, bottom: AppSpacing.xs })
          .borderRadius(AppSpacing.radiusSm)
          .backgroundColor(reaction.reactedBySelf ?
            getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
          .margin({ right: AppSpacing.xs, bottom: AppSpacing.xs })
          .focusable(true)
          .accessibilityText('表情回应 ' + reaction.emoji + ' ' + reaction.count + ' 人' +
            (reaction.reactedBySelf ? '，已回应' : ''))
          .onClick(() => { this.onReactionTap(this.item, reaction); })
        }, (reaction: ChatReactionView, index: number) =>
          this.item.content.reactionRevision + '_' + index + '_' + reaction.emoji + '_' +
          reaction.count + '_' + reaction.reactedBySelf)
      }
      .width('100%')
      .hitTestBehavior(HitTestMode.Default)
    }
  }

  @Builder
  private attachment(att: OopzChatAttachment) {
    if (!isChatImage(att) || !chatAttachmentView(att).hasValidUrl) {
      this.attachmentCard(att, chatAttachmentView(att))
    } else if (this.attachmentFailed(att)) {
      this.attachmentPlaceholder(att)
    } else if (!this.isDesktop && this.hasActions()) {
      Stack() { this.thumbnail(att) }
        .gesture(GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ duration: 470 }).onAction(() => { this.onMessageMenu(this.item, 0, 0); }),
          TapGesture().onAction(() => { this.onPreview(this.item, att); })
        ))
    } else {
      Stack() { this.thumbnail(att) }
        .focusable(true).borderRadius(AppSpacing.radiusSm)
        .accessibilityText('查看大图 ' + chatAttachmentView(att).title)
        .hoverEffect(HoverEffect.Highlight)
        .onClick(() => { this.onPreview(this.item, att); })
    }
  }

  build() {
    Row({ space: 10 }) {
      Stack() {
        Column() {
          Text(this.item.content.senderName.length > 0 ? this.item.content.senderName.slice(0, 1).toUpperCase() : 'U')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).accent)
        }
        .width(34)
        .height(34)
        .borderRadius(17)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .justifyContent(FlexAlign.Center)

        if (this.item.content.senderAvatar.length > 0) {
          Image(this.item.content.senderAvatar)
            .width(34)
            .height(34)
            .borderRadius(17)
            .objectFit(ImageFit.Cover)
        }
      }
      .width(34)
      .height(34)

      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Text(this.item.content.senderName)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.item.content.isSelf ? getTheme(this.isDark).accent : getTheme(this.isDark).text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.item.content.timeText)
            .fontSize(11)
            .fontColor(getTheme(this.isDark).textMuted)
        }
        // The sender line also works for bot cards without a text bubble.
        .gesture(LongPressGesture({ duration: 470 }).onAction(() => {
          if (this.hasActions()) this.onMessageMenu(this.item, 0, 0);
        }))

        if (this.item.content.reference !== undefined) {
          ChatReferenceStrip({ reference: this.item.content.reference, isDark: this.isDark })
        }

        if (this.item.content.bodyText.length > 0) {
          if (!this.isDesktop && this.hasActions()) {
            Stack() { this.textBubble() }
              .gesture(LongPressGesture({ duration: 470 }).onAction(() => { this.onMessageMenu(this.item, 0, 0); }))
          } else {
            this.textBubble()
          }
        }

        if (this.item.content.stickers.length > 0) {
          Column({ space: AppSpacing.sm }) {
            ForEach(this.item.content.stickers, (sticker: ChatStickerView) => {
              this.sticker(sticker)
            }, (sticker: ChatStickerView, idx: number) => this.item.content.mediaRevision + '_s' + idx)
          }
          .alignItems(HorizontalAlign.Start)
          .gesture(LongPressGesture({ duration: 470 }).onAction(() => {
            if (!this.isDesktop && this.hasActions()) this.onMessageMenu(this.item, 0, 0);
          }))
        }

        if (this.item.content.attachments.length > 0) {
          Column({ space: AppSpacing.sm }) {
            ForEach(this.item.content.attachments, (att: OopzChatAttachment, idx: number) => {
              this.attachment(att)
            }, (att: OopzChatAttachment, idx: number) => this.item.content.mediaRevision + '_a' + idx)
          }
          .alignItems(HorizontalAlign.Start)
        }

        this.reactionCapsules()
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 4, bottom: 4 })
    .id('chat-message-' + this.item.key).focusable(true)
    .onHover((hovered: boolean) => { this.hovered = hovered; })
    .onMouse((event: MouseEvent) => { this.handleMouse(event); })
    .onKeyEvent((event: KeyEvent) => { this.handleContextKey(event); })
  }
}

const MENU_WIDTH: number = 178;
const MENU_ROW_HEIGHT: number = 42;
const MENU_SPACING: number = AppSpacing.xs;
const MENU_PADDING: number = AppSpacing.sm;
const MENU_EDGE: number = AppSpacing.sm;
const MENU_REPLY = 'chat-action-reply';
const MENU_REACT = 'chat-action-react';
const MENU_COPY = 'chat-action-copy';
const MENU_RECALL = 'chat-action-recall';
const MENU_CANCEL = 'chat-action-cancel';
const MENU_CONFIRM = 'chat-action-confirm';
const MENU_OVERLAY = 'chat-action-overlay';
const REACTION_EMOJI_SIZE: number = 40;
const REACTION_COLUMNS: number = 5;

@Component
export struct ChatMessageActions {
  @ObjectLink item: ChatMessageItem;
  @Prop isDark: boolean = true;
  @Prop isDesktop: boolean = false;
  @Prop windowX: number = 0;
  @Prop windowY: number = 0;
  @Prop @Watch('focusOverlay') confirming: boolean = false;
  @Prop @Watch('focusOverlay') busy: boolean = false;
  onDismiss: () => void = () => {};
  onReply: () => void = () => {};
  onChooseReaction: () => void = () => {};
  onReact: (emoji: string) => void = () => {};
  onCopy: () => void = () => {};
  onChooseRecall: () => void = () => {};
  onSubmit: () => void = () => {};

  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @StorageProp('oopzChatEmojiFontReady') private emojiFontReady: boolean = false;
  @State private viewportWidth: number = MENU_WIDTH + MENU_EDGE * 2;
  @State private viewportHeight: number = 200;
  @State private originX: number = 0;
  @State private originY: number = 0;
  @State @Watch('focusOverlay') private choosingReaction: boolean = false;
  @State private reactionNotice: string = '';
  private focusTimer: number = -1;
  private focusedItem: string = '';

  aboutToAppear(): void { this.focusOverlay(); }

  aboutToDisappear(): void { clearTimeout(this.focusTimer); }

  private focusOverlay(): void {
    clearTimeout(this.focusTimer);
    this.focusTimer = setTimeout(() => {
      const first = this.busy ? MENU_OVERLAY : this.menuItems()[0];
      this.getUIContext().getFocusController().requestFocus(first);
    }, 0);
  }

  private menuItems(): string[] {
    if (this.confirming) return [MENU_CANCEL, MENU_CONFIRM];
    if (this.choosingReaction) {
      const keys = [MENU_CANCEL];
      for (const item of this.reactionOptions()) keys.push(MENU_REACT + item.value);
      return keys;
    }
    const items = [MENU_REPLY, MENU_REACT];
    if (this.item.content.cleanText.trim()) items.push(MENU_COPY);
    if (this.item.content.isSelf) items.push(MENU_RECALL);
    items.push(MENU_CANCEL);
    return items;
  }

  private reactionOptions(): ChatEmoji[] {
    return this.emojiFontReady ? STANDARD_REACTIONS.concat(CHAT_EMOJIS) : STANDARD_REACTIONS;
  }

  private menuHeight(): number {
    if (this.choosingReaction) {
      const rows = Math.ceil(this.reactionOptions().length / REACTION_COLUMNS);
      return (rows + 1) * REACTION_EMOJI_SIZE + MENU_SPACING + MENU_PADDING * 2 + 2;
    }
    const count = this.menuItems().length;
    return count * MENU_ROW_HEIGHT + (count - 1) * MENU_SPACING + MENU_PADDING * 2 + 2;
  }

  private pickReaction(emoji: string): void {
    if (!REACTION_PROTOCOL_VERIFIED) {
      this.reactionNotice = '待核实协议';
      return;
    }
    this.reactionNotice = '';
    this.onReact(emoji);
    this.onDismiss();
  }

  private menuTop(): number {
    return Math.max(this.safeArea.contentTop + MENU_EDGE, Math.min(this.windowY - this.originY,
      this.viewportHeight - this.safeArea.contentBottom - this.menuHeight() - MENU_EDGE));
  }

  private menuRightBoundary(): number {
    if (this.menuTop() + this.originY >= this.safeArea.captionBottom || this.safeArea.captionRight === 0) {
      return this.viewportWidth - this.safeArea.contentRight;
    }
    return Math.min(this.viewportWidth - this.safeArea.contentRight,
      this.safeArea.width - this.safeArea.captionRight - this.originX);
  }

  private menuWidth(): number {
    const width = this.choosingReaction ? REACTION_COLUMNS * REACTION_EMOJI_SIZE + MENU_PADDING * 2 + 2 : MENU_WIDTH;
    return Math.min(width, Math.max(1, this.menuRightBoundary() - this.safeArea.contentLeft - MENU_EDGE * 2));
  }

  private onOverlayKey(event: KeyEvent): void {
    if (event.type !== KeyType.Down || event.keyCode !== KeyCode.KEYCODE_TAB) return;
    if (!this.busy) {
      const items = this.menuItems();
      const index = items.indexOf(this.focusedItem);
      const direction = event.getModifierKeyState?.(['Shift']) ? -1 : 1;
      const next = index < 0 ? 0 : (index + direction + items.length) % items.length;
      this.getUIContext().getFocusController().requestFocus(items[next]);
    }
    event.stopPropagation();
  }

  @Builder
  private menuButton(label: string, key: string, action: () => void) {
    Button(label, { type: ButtonType.Normal }).id(key)
      .width('100%').height(MENU_ROW_HEIGHT).borderRadius(AppSpacing.radiusSm).backgroundColor(Color.Transparent)
      .fontSize(AppFont.title)
      .fontColor(key === MENU_RECALL ? getTheme(this.isDark).dangerForeground :
        getTheme(this.isDark).text)
      .hoverEffect(HoverEffect.Highlight)
      .onFocus(() => { this.focusedItem = key; }).onClick(action)
  }

  @Builder
  private reactionPalette() {
    Row({ space: AppSpacing.sm }) {
      Text('添加回应').fontSize(AppFont.title).fontWeight(FontWeight.Medium)
        .fontColor(getTheme(this.isDark).text).layoutWeight(1)
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(AppFont.title)
          .fontColor([getTheme(this.isDark).textSecondary])
      }
      .id(MENU_CANCEL).onFocus(() => { this.focusedItem = MENU_CANCEL; })
      .width(REACTION_EMOJI_SIZE).height(REACTION_EMOJI_SIZE).padding(0)
      .borderRadius(AppSpacing.radiusSm).backgroundColor(getTheme(this.isDark).surfaceAlt)
      .accessibilityText('关闭').onClick(() => { this.onDismiss(); })
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(this.reactionOptions(), (item: ChatEmoji) => {
        Button({ type: ButtonType.Normal }) {
          if (isOopzReactionEmoji(item.value)) {
            Text(item.value).fontFamily(OOPZ_EMOJI_FONT_FAMILY)
              .fontSize(AppFont.icon).fontColor(getTheme(this.isDark).text)
          } else {
            Text(item.value).fontSize(AppFont.icon).fontColor(getTheme(this.isDark).text)
          }
        }
        .id(MENU_REACT + item.value).onFocus(() => { this.focusedItem = MENU_REACT + item.value; })
        .width(REACTION_EMOJI_SIZE).height(REACTION_EMOJI_SIZE).padding(0)
        .borderRadius(AppSpacing.radiusSm).backgroundColor(Color.Transparent)
        .accessibilityText('回应 ' + item.label)
        .onClick(() => { this.pickReaction(item.value); })
      }, (item: ChatEmoji) => item.value)
    }.width('100%').hitTestBehavior(HitTestMode.Default)
    if (this.reactionNotice.length > 0) {
      Text(this.reactionNotice).width('100%').fontSize(AppFont.caption)
        .fontColor(getTheme(this.isDark).warn).textAlign(TextAlign.Center)
    }
  }

  @Builder
  private menu() {
    Column({ space: MENU_SPACING }) {
      if (this.choosingReaction) {
        this.reactionPalette()
      } else {
        this.menuButton('引用回复', MENU_REPLY, () => { this.onReply(); })
        this.menuButton('添加回应', MENU_REACT, () => {
          this.choosingReaction = true;
          this.onChooseReaction();
        })
        if (this.item.content.cleanText.trim()) {
          this.menuButton('复制文字', MENU_COPY, () => { this.onCopy(); })
        }
        if (this.item.content.isSelf) {
          this.menuButton('撤回消息…', MENU_RECALL, () => { this.onChooseRecall(); })
        }
        this.menuButton('取消', MENU_CANCEL, () => { this.onDismiss(); })
      }
    }.width('100%').padding(MENU_PADDING).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(getTheme(this.isDark).surfaceSolid)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .onTouch(() => {})
      .hitTestBehavior(HitTestMode.Default)
  }

  @Builder
  private confirmation() {
    Column({ space: 12 }) {
      Text('撤回这条消息？').fontSize(18).fontWeight(FontWeight.Medium).fontColor(getTheme(this.isDark).text)
      Text(chatMessageExcerpt(this.item.content.cleanText, this.item.content.attachments)).width('100%')
        .fontSize(14).fontColor(getTheme(this.isDark).textSecondary)
        .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 8 }) {
        Button('取消').id(MENU_CANCEL).height(36).fontSize(14).enabled(!this.busy)
          .backgroundColor(getTheme(this.isDark).surfaceAlt).fontColor(getTheme(this.isDark).text)
          .onFocus(() => { this.focusedItem = MENU_CANCEL; }).onClick(() => { this.onDismiss(); })
        Button(this.busy ? '正在撤回…' : '确认撤回').id(MENU_CONFIRM).height(36).fontSize(14).enabled(!this.busy)
          .backgroundColor(getTheme(this.isDark).dangerFill).fontColor(getTheme(this.isDark).dangerText)
          .onFocus(() => { this.focusedItem = MENU_CONFIRM; }).onClick(() => { if (!this.busy) this.onSubmit(); })
      }.width('100%').justifyContent(FlexAlign.End)
    }.width('90%').constraintSize({ maxWidth: 340 }).padding(AppSpacing.card).borderRadius(AppSpacing.radius)
      .backgroundColor(getTheme(this.isDark).surfaceSolid).alignItems(HorizontalAlign.Start)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
  }

  build() {
    Stack({ alignContent: this.confirming ? Alignment.Center : (this.isDesktop ? Alignment.TopStart : Alignment.Bottom) }) {
      WindowBackground({ color: DIALOG_SCRIM })
      Column().width('100%').height('100%')
        .focusable(false).accessibilityLevel('no')
        .onClick(() => { if (!this.confirming && !this.busy) this.onDismiss(); })
      if (this.confirming) {
        Scroll() { this.confirmation() }
          .width('100%')
          .constraintSize({ maxHeight: '100%' })
          .padding({ left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
            top: this.safeArea.contentTop, bottom: this.safeArea.contentBottom })
      } else if (this.isDesktop) {
        Scroll() { this.menu() }
          .width(this.menuWidth())
          .scrollBar(BarState.Off).hitTestBehavior(HitTestMode.Default)
          .constraintSize({ maxHeight: Math.max(0, this.viewportHeight - this.safeArea.contentBottom - this.menuTop() - MENU_EDGE) })
          .position({
            x: Math.max(this.safeArea.contentLeft + MENU_EDGE, Math.min(this.windowX - this.originX,
              this.menuRightBoundary() - this.menuWidth() - MENU_EDGE)),
            y: this.menuTop()
          })
      } else {
        Scroll() { this.menu() }.width('100%').constraintSize({ maxWidth: 440, maxHeight: '100%' })
          .scrollBar(BarState.Off).hitTestBehavior(HitTestMode.Default)
          .padding({ left: 10 + this.safeArea.contentLeft, right: 10 + this.safeArea.contentRight,
            top: this.safeArea.contentTop, bottom: 10 + this.safeArea.contentBottom })
      }
    }.width('100%').height('100%').id(MENU_OVERLAY).focusable(true)
      .hitTestBehavior(HitTestMode.Default)
      .onAreaChange((_previous: Area, area: Area) => {
        this.viewportWidth = Number(area.width);
        this.viewportHeight = Number(area.height);
        this.originX = Number(area.globalPosition.x ?? 0);
        this.originY = Number(area.globalPosition.y ?? 0);
      })
      .onKeyEvent((event: KeyEvent) => { this.onOverlayKey(event); })
  }
}
