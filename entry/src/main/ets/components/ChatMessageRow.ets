import { KeyCode } from '@kit.InputKit';
import { AppSpacing, DIALOG_SCRIM, getTheme, glassSurface, GlassSurfaceModifier } from '../common/Theme';
import { WindowSafeAreaState } from '../common/WindowSafeArea';
import { isContextMenuKey } from '../common/WorkspaceShortcuts';
import { OOPZ_EMOJI_FONT_FAMILY } from '../oopz/OopzEmojiFont';
import { OopzChatAttachment } from '../oopz/OopzSession';
import { WindowBackground } from './WindowBackground';

import { chatMessageExcerpt, ChatMessageItem, ChatReferenceView, ChatTextRun, isChatImage } from './ChatMessageDataSource';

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
  @State private hovered: boolean = false;
  @State private failedAttachmentUrls: string[] = [];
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

  private canShowImage(att: OopzChatAttachment): boolean {
    return isChatImage(att) && !this.attachmentFailed(att);
  }

  private handleMouse(event: MouseEvent): void {
    if (this.isDesktop && this.hasActions() && event.button === MouseButton.Right && event.action === MouseAction.Press) {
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
        Span(this.item.content.cleanText)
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
  private thumbnail(att: OopzChatAttachment) {
    Image(att.url)
      .constraintSize({ maxWidth: 260, maxHeight: 200 })
      .borderRadius(12)
      .objectFit(ImageFit.Cover)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .draggable(false)
      .onError(() => { this.markAttachmentFailed(att); })
      .accessibilityText(att.displayName || '图片附件')
  }

  @Builder
  private attachmentPlaceholder(att: OopzChatAttachment) {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.doc_text')).fontSize(18)
        .fontColor([getTheme(this.isDark).textSecondary])
      Column({ space: 2 }) {
        Text(att.displayName || (isChatImage(att) ? '图片附件' : '非图片附件'))
          .fontSize(13).fontColor(getTheme(this.isDark).text)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(isChatImage(att) ? '图片加载失败' : '暂不支持在消息内预览')
          .fontSize(11).fontColor(getTheme(this.isDark).textMuted)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }
      .constraintSize({ maxWidth: 260 })
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(getTheme(this.isDark).surface)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .accessibilityText(isChatImage(att) ? '图片加载失败' : '非图片附件，无法预览')
  }

  @Builder
  private attachmentBody(att: OopzChatAttachment) {
    if (this.canShowImage(att)) {
      this.thumbnail(att)
    } else {
      this.attachmentPlaceholder(att)
    }
  }

  @Builder
  private attachment(att: OopzChatAttachment) {
    if (!this.isDesktop && this.hasActions()) {
      Stack() { this.attachmentBody(att) }
        .gesture(GestureGroup(GestureMode.Exclusive,
          LongPressGesture({ duration: 470 }).onAction(() => { this.onMessageMenu(this.item, 0, 0); }),
          TapGesture().onAction(() => { if (this.canShowImage(att)) this.onPreview(this.item, att); })
        ))
    } else if (this.canShowImage(att)) {
      Stack() { this.thumbnail(att) }
        .focusable(true).borderRadius(12)
        .accessibilityText('查看大图：' + (att.displayName || '图片附件'))
        .hoverEffect(HoverEffect.Highlight)
        .onMouse((event: MouseEvent) => { this.handleMouse(event); })
        .onClick(() => { this.onPreview(this.item, att); })
    } else {
      this.attachmentPlaceholder(att)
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

        if (this.item.content.reference !== undefined) {
          ChatReferenceStrip({ reference: this.item.content.reference, isDark: this.isDark })
        }

        if (this.item.content.cleanText.length > 0) {
          if (!this.isDesktop && this.hasActions()) {
            Stack() { this.textBubble() }
              .gesture(LongPressGesture({ duration: 470 }).onAction(() => { this.onMessageMenu(this.item, 0, 0); }))
          } else {
            this.textBubble()
          }
        }

        if (this.item.content.attachments.length > 0) {
          Column({ space: 6 }) {
            ForEach(this.item.content.attachments, (att: OopzChatAttachment, idx: number) => {
              this.attachment(att)
            }, (att: OopzChatAttachment, idx: number) => `${att.fileKey}_${idx}_${att.url}`)
          }
          .alignItems(HorizontalAlign.Start)
        }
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
const MENU_SPACING: number = 4;
const MENU_PADDING: number = 6;
const MENU_EDGE: number = 6;
const MENU_REPLY = 'chat-action-reply';
const MENU_COPY = 'chat-action-copy';
const MENU_RECALL = 'chat-action-recall';
const MENU_CANCEL = 'chat-action-cancel';
const MENU_CONFIRM = 'chat-action-confirm';
const MENU_OVERLAY = 'chat-action-overlay';

@Component
export struct ChatMessageActions {
  @ObjectLink item: ChatMessageItem;
  @StorageProp('oopzGlassEnabled') private glassEnabled: boolean = true;
  @Prop isDark: boolean = true;
  @Prop isDesktop: boolean = false;
  @Prop windowX: number = 0;
  @Prop windowY: number = 0;
  @Prop @Watch('focusOverlay') confirming: boolean = false;
  @Prop @Watch('focusOverlay') busy: boolean = false;
  onDismiss: () => void = () => {};
  onReply: () => void = () => {};
  onCopy: () => void = () => {};
  onChooseRecall: () => void = () => {};
  onSubmit: () => void = () => {};

  @StorageProp('oopzWindowSafeArea') private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @State private viewportWidth: number = MENU_WIDTH + MENU_EDGE * 2;
  @State private viewportHeight: number = 200;
  @State private originX: number = 0;
  @State private originY: number = 0;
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
    const items = [MENU_REPLY];
    if (this.item.content.cleanText.trim()) items.push(MENU_COPY);
    if (this.item.content.isSelf) items.push(MENU_RECALL);
    items.push(MENU_CANCEL);
    return items;
  }

  private menuHeight(): number {
    const count = this.menuItems().length;
    return count * MENU_ROW_HEIGHT + (count - 1) * MENU_SPACING + MENU_PADDING * 2;
  }

  private menuTop(): number {
    return Math.max(this.safeArea.contentTop + MENU_EDGE, Math.min(this.windowY - this.originY,
      this.viewportHeight - this.safeArea.contentBottom - this.menuHeight() - MENU_EDGE));
  }

  private menuRightBoundary(): number {
    if (this.menuTop() + this.originY >= this.safeArea.captionBottom || this.safeArea.captionRight === 0) {
      return this.viewportWidth;
    }
    return Math.min(this.viewportWidth, this.safeArea.width - this.safeArea.captionRight - this.originX);
  }

  private menuWidth(): number {
    return Math.min(MENU_WIDTH, Math.max(1, this.menuRightBoundary() - MENU_EDGE * 2));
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
      .width('100%').height(MENU_ROW_HEIGHT).borderRadius(8).backgroundColor(Color.Transparent)
      .fontColor(key === MENU_RECALL ? getTheme(this.isDark).dangerForeground :
        getTheme(this.isDark).text)
      .hoverEffect(HoverEffect.Highlight)
      .onFocus(() => { this.focusedItem = key; }).onClick(action)
  }

  @Builder
  private menu() {
    Column({ space: MENU_SPACING }) {
      this.menuButton('引用回复', MENU_REPLY, () => { this.onReply(); })
      if (this.item.content.cleanText.trim()) {
        this.menuButton('复制文字', MENU_COPY, () => { this.onCopy(); })
      }
      if (this.item.content.isSelf) {
        this.menuButton('撤回消息…', MENU_RECALL, () => { this.onChooseRecall(); })
      }
      this.menuButton('取消', MENU_CANCEL, () => { this.onDismiss(); })
    }.width('100%').padding(MENU_PADDING).borderRadius(AppSpacing.radiusSm)
      .attributeModifier(new GlassSurfaceModifier(glassSurface('popup', this.isDark, this.glassEnabled)))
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
          .constraintSize({ maxHeight: Math.max(0, this.viewportHeight - this.safeArea.contentBottom - this.menuTop() - MENU_EDGE) })
          .position({
            x: Math.max(MENU_EDGE, Math.min(this.windowX - this.originX,
              this.menuRightBoundary() - this.menuWidth() - MENU_EDGE)),
            y: this.menuTop()
          })
      } else {
        Scroll() { this.menu() }.width('100%').constraintSize({ maxHeight: '100%' })
          .padding({ left: 10 + this.safeArea.contentLeft, right: 10 + this.safeArea.contentRight,
            top: this.safeArea.contentTop, bottom: 10 + this.safeArea.contentBottom })
      }
    }.width('100%').height('100%').id(MENU_OVERLAY).focusable(true)
      .onAreaChange((_previous: Area, area: Area) => {
        this.viewportWidth = Number(area.width);
        this.viewportHeight = Number(area.height);
        this.originX = Number(area.globalPosition.x ?? 0);
        this.originY = Number(area.globalPosition.y ?? 0);
      })
      .onKeyEvent((event: KeyEvent) => { this.onOverlayKey(event); })
  }
}
