import { common } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { UIObserver } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { chatReplyReference, newChatClientMessageId } from '../oopz/OopzSession';
import type {
  OopzArea, OopzChannelMember, OopzChatAttachment, OopzChatImage, OopzChatMessage, OopzChatReference, OopzPersonInfo,
  OopzUploadedChatImage, OopzVoiceChannel
} from '../oopz/OopzSession';
import { chatAttachmentView } from '../oopz/OopzAttachments';
import type { ChatReactionView } from '../oopz/OopzReactions';
import { hasOfficialStickerMarker } from '../oopz/OopzOfficialStickers';
import { rsaEncryptPassword, rsaSignBase64 } from '../oopz/OopzCrypto';
import { ensureOopzEmojiFont, OOPZ_EMOJI_FONT_FAMILY } from '../oopz/OopzEmojiFont';
import { extractAppId } from '../oopz/OopzToken';
import { OOPZ_TEST_TOKEN, OOPZ_TEST_APPID } from '../oopz/OopzKeyMaterial';
import { AppStore, DEFAULT_MIC_GAIN, MAX_MIC_GAIN } from '../store/AppStore';
import { AccountPanel } from '../components/AccountPanel';
import { AreaAdminPanel, canOpenAreaAdmin } from '../components/AreaAdminPanel';
import { BottomBar } from '../components/BottomBar';
import { DiscoveryPanel } from '../components/DiscoveryPanel';
import { DiscoveryArea, joinedArea } from '../oopz/OopzDiscovery';
import { ChatEmojiPicker } from '../components/ChatEmojiPicker';
import { ChatMentionPicker } from '../components/ChatMentionPicker';
import { OopzPrivilege } from '../oopz/OopzAreaAdmin';
import {
  CHAT_INPUT_LIMIT, detectMentionTrigger, editedCursor, MentionCandidate, MentionDraft, pickMention,
  editMentionDraft, startMention, trimMentionDraft
} from '../oopz/OopzMentions';
import { chatReferenceView, ChatMessageContext, ChatMessageDataSource, ChatMessageItem } from '../components/ChatMessageDataSource';
import { ChatMessageActions, ChatReferenceStrip } from '../components/ChatMessageRow';
import { ChatTimeline } from '../components/ChatTimeline';
import {
  ChatImageDraft, discardChatImage, pasteChatImage, pickChatImage, prepareChatImageFromUri
} from '../components/ChatImagePicker';
import { ChatImagePreview } from '../components/ChatImagePreview';
import { ChatVideoPreview } from '../components/ChatVideoPreview';
import { RoleGrantPanel } from '../components/RoleGrantPanel';
import { transferAttachment } from '../common/ChatAttachmentTransfer';
import { LoginForm } from '../components/LoginForm';
import { PageNotice } from '../components/PageNotice';
import { StartupCover } from '../components/StartupCover';
import { VoiceGainSlider } from '../components/VoiceGainSlider';
import { DESKTOP_BACK_TO_CHANNELS_ID, DesktopVoiceHeader } from '../components/DesktopVoiceHeader';
import { MIC_GAIN_BUTTON_ID, VoiceCallControls } from '../components/VoiceCallControls';
import { RoomMemberModel, VoiceMemberRow } from '../components/VoiceMemberRow';
import { WindowBackground } from '../components/WindowBackground';
import { IS_MATE90_EMULATOR } from '../common/BuildFlags';
import {
  CallContinuationCoordinator, ContinuationPayload, syncActiveContinuationContext
} from '../common/CallContinuation';
import { channelDraftKey, ChatDrafts } from '../common/ChatDrafts';
import { searchMessages } from '../oopz/MessageSearch';
import type { MessageSearchResult } from '../oopz/MessageSearch';
import { extractDroppedImageCandidates, FILE_URI_UTD, filterDroppedImages } from '../common/DropImageHelper';
import { BottomBarLayout, MOBILE_DOMAIN_RAIL_WIDTH, resolveWindowLayout, WindowLayout } from '../common/LayoutBreakpoints';
import {
  AppFont, AppSpacing, getTheme, nativeDialogOptions, nativeMenuOptions, nativeToastOptions, RoomCoverColors
} from '../common/Theme';
import { windowSafeArea, WindowSafeAreaState } from '../common/WindowSafeArea';
import { isContextMenuKey, WorkspaceShortcutKeys } from '../common/WorkspaceShortcuts';
import { VoiceRouteStatus } from '../voice/VoiceAudioRoute';
import { CallState, VoiceSessionController, VoiceSessionSnapshot } from '../voice/VoiceSessionController';

const TAG = 'OopzNativeVoice';
const MOBILE_CHANNEL_PADDING = 8;
const MOBILE_DOMAIN_TITLE_INDENT = 10;
const CHAT_COMPOSER_ID = 'chat-composer-input';
const CHANNEL_FOCUS_PREFIX = 'channel-entry-';
const AREA_SWITCHER_ID = 'channel-area-switcher';
const DISCOVERY_ENTRY_SIZE = 42;
const DESKTOP_DOMAIN_RAIL_SLOT_WIDTH = 54;
const DESKTOP_DOMAIN_RAIL_SLOT_HEIGHT = 45;
const DESKTOP_DOMAIN_AVATAR_SIZE = 36;
const DESKTOP_DOMAIN_INDICATOR_WIDTH = 3;
const DESKTOP_DOMAIN_INDICATOR_HEIGHT = 22;
const MOBILE_DOMAIN_RAIL_SLOT_SIZE = 44;
const MOBILE_DOMAIN_AVATAR_SIZE = 38;
const COMPACT_DISCOVERY_SIZE = 34;
const COMPACT_DISCOVERY_GAP = 8;
type MobilePane = 'channels' | 'room' | 'account' | 'discover';

interface MobileShellView {
  pane: MobilePane;
}

interface ChatAnchor {
  key: string;
  y: number;
}

interface ChatSearchItem {
  messageId: string;
  scrollIndex: number;
  senderName: string;
  excerpt: string;
  timeText: string;
}

interface ChatSendAttempt {
  text: string;
  mentionKey: string;
  referenceId: string;
  imagePath: string;
  clientMessageId: string;
}

interface ChannelMemberPreview {
  uid: string;
  name: string;
  avatar: string;
}

interface ChannelCard {
  channelId: string;
  name: string;
  group: string;
  type: string;
  isText: boolean;
  maxMember: number;
  voiceQuality: string;
  onlineCount: number;
  members: ChannelMemberPreview[];
  isSelected: boolean;
  inCall: boolean;
  isDark: boolean;
}

interface ChannelListItem {
  key: string;
  label: string;
  channel?: ChannelCard;
}

function isDomainHome(channel: ChannelCard): boolean {
  if (!channel.isText || channel.name !== '主页') {
    return false;
  }
  const group = channel.group.trim();
  return group === '' || group === '无分类' || group === '未分类';
}

function formatSearchTime(timestampMs: number): string {
  if (timestampMs <= 0) return '';
  const date = new Date(timestampMs);
  const pad = (value: number): string => value < 10 ? `0${value}` : String(value);
  return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

@Entry
@Component
struct NativeVoice {
  @State private checkingSession: boolean = true;
  @State private showLogin: boolean = false;
  private startupCoverEnabled: boolean = false;
  @State private mobilePane: MobilePane = 'channels';
  @State private desktopPane: 'room' | 'account' | 'settings' = 'room';

  // Oopz data states
  @State private signedIn: boolean = false;
  @State private areas: OopzArea[] = [];
  @State private areaMentions: Map<string, number> = new Map<string, number>();
  @State private quittingArea: boolean = false;
  private generatingInvite: boolean = false;
  private discoveryBack?: () => boolean;
  private discoveryVisit: number = 0;
  private paneBeforeDiscovery: MobilePane = 'channels';
  @State private selectedAreaId: string = '';
  @State private areaAdminOpen: boolean = false;
  @State private canManageArea: boolean = false;
  @State private adminRevision: number = 0;
  @State private selectedChannelId: string = '';
  @State private selectedAreaObj?: OopzArea = undefined;
  @State private selectedChannelObj?: OopzVoiceChannel = undefined;
  @State private channelCards: ChannelCard[] = [];
  @State private expandedChannels: string[] = [];
  @State private emojiPickerOpen: boolean = false;
  @State private chatToolsOpen: boolean = false;
  @State private domainMenuOpen: boolean = false;
  @State private channelMenuId: string = '';
  @State @Watch('onMediaInputMenuChange') private mediaInputMenuOpen: boolean = false;
  @State private roomMembers: RoomMemberModel[] = [];
  @State private chatMessageCount: number = 0;
  private readonly chatMessages = new ChatMessageDataSource();
  private chatCache?: OopzChatMessage[];
  @State private unreadChatChannelIds: string[] = [];
  @State private chatDraft: MentionDraft = { text: '', mentionList: [], isMentionAll: false };
  @State private mentionQuery?: string = undefined;
  @State private chatCursor: number = 0;
  @State private chatSearchOpen: boolean = false;
  @State private chatSearchQuery: string = '';
  @State private chatSearchResults: ChatSearchItem[] = [];
  private readonly chatDrafts: ChatDrafts = new ChatDrafts();
  private chatComposerFocused: boolean = false;
  @State private chatReply?: OopzChatReference = undefined;
  @State private chatImage?: ChatImageDraft = undefined;
  private chatImagePayload?: OopzChatImage;
  @State private pickingChatImage: boolean = false;
  @State private actionItem?: ChatMessageItem = undefined;
  private chatComposerVersion: number = 0;
  private uploadedChatImage?: OopzUploadedChatImage;
  private chatSendAttempt?: ChatSendAttempt;
  @State private previewImage?: OopzChatAttachment = undefined;
  @State private previewVideo?: OopzChatAttachment = undefined;
  @State private chatRobot: 'role' | 'lottery' | '' = '';
  private attachmentWork: boolean = false;
  @State private recallConfirming: boolean = false;
  @State private recallBusy: boolean = false;
  private menuX: number = 0;
  private menuY: number = 0;
  private actionMessageId: string = '';
  private actionSourceKey: string = '';
  private actionSelfUid: string = '';
  private actionComposerFocused: boolean = false;
  private actionChannel: string = '';
  private actionArea: string = '';
  private chatInteraction: number = 0;
  @State private chatAtEnd: boolean = true;
  private followChatEnd: boolean = false;
  private chatEndLayout: string = '';
  private chatLayoutObserver?: UIObserver;
  private readonly onChatDidLayout: () => void = () => { this.alignChatAfterLayout(); };
  private chatLoadVersion: number = 0;
  private chatFirstVisible: number = 0;
  private chatLastVisible: number = 0;
  private anchors: ChatAnchor[] = [];
  private historyAnchor?: ChatAnchor;
  private seekingHistoryAnchor: boolean = false;
  private exhaustedHistoryCursor: string = '';
  @StorageProp('oopzChatEmojiFontReady') private oopzEmojiFontReady: boolean = false;
  @State private oopzEmojiFontLoading: boolean = false;
  @State private loadingChat: boolean = false;
  @State private sendingChat: boolean = false;
  @State private readingRooms: boolean = false;

  // Call & diagnostics states
  @State private callAreaId: string = '';
  @State private callChannelId: string = '';
  @State private callTitle: string = '';
  @State private state: CallState = CallState.IDLE;
  @State private notice: string = '';
  @State private peers: number = 0;
  @State private callNotice: string = '';
  @State private muted: boolean = false;
  @State private speakerMuted: boolean = false;
  @State private rates: string = '';
  @State private routes: VoiceRouteStatus = new VoiceRouteStatus();
  @State private showMicGain: boolean = false;

  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzIsPc') private isPc: boolean = false;
  @StorageProp('oopzHandGrip') private handGrip: string = 'center';
  @StorageProp('oopzWindowSafeArea') @Watch('onWindowGeometryChange')
  private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @State private layout: WindowLayout = resolveWindowLayout(deviceInfo.deviceType, 0, 0);
  @StorageProp('oopzMicGain') private micGain: number = DEFAULT_MIC_GAIN;
  @StorageProp('oopzAppForeground') @Watch('updateForeground') private foreground: boolean = false;
  @StorageProp('oopzWsConnected') @Watch('onChatConnection') private chatConnected: boolean = false;
  @StorageProp('oopzSelfName') private selfName: string = '';
  @StorageProp('oopzSelfAvatar') private selfAvatar: string = '';
  @StorageProp('oopzCallChannelName') private activeCallName: string = '';
  private readonly store: AppStore = AppStore.get();
  private readonly voice: VoiceSessionController = VoiceSessionController.get();
  @StorageProp('oopzSdkVersion') private sdkVersion: string = '';
  private subscriptions: (() => void)[] = [];
  private memberRevision: number = -1;
  private readonly visibleMembersByPid = new Map<number, RoomMemberModel>();
  private readonly chatScroller: Scroller = new Scroller();
  private readonly channelScroller: Scroller = new Scroller();
  private readonly channelOffsets: Map<string, number> = new Map<string, number>();
  private paneBeforeAccount: MobilePane = 'channels';
  private readonly mobilePaths: NavPathStack = new NavPathStack();
  private readonly shortcutKeys = new WorkspaceShortcutKeys();
  private activePage: boolean = false;
  private adminPermissionRead: number = 0;
  private areaRead: number = 0;
  private navigationRevision: number = 0;
  private adminBack?: () => void;
  private lastPresenceChannelId: string = '';
  private lastPresenceFetchAt: number = 0;
  private readonly expandedUids: Set<string> = new Set<string>();
  private readonly continuation = CallContinuationCoordinator.get();
  private readonly handleContinuation = (payload: ContinuationPayload): void => {
    this.restoreFromContinuation(payload).catch(() => {
      this.failContinuation(payload, '接续未完成，请重新选择频道');
    });
  };

  aboutToAppear(): void {
    this.activePage = true;
    this.onWindowGeometryChange();
    this.startupCoverEnabled = AppStorage.get<boolean>('oopzStartupCoverPending') === true;
    if (this.startupCoverEnabled) AppStorage.setOrCreate<boolean>('oopzStartupCoverPending', false);
    const context = this.getAbilityContext();
    if (context !== undefined) {
      this.store.bind(context);
      this.store.loadUiPrefs(context);
    }
    this.subscriptions.push(this.store.subscribePresence((areaId: string, _channelId: string) => {
      if (areaId === this.selectedAreaId) {
        this.syncViewModels();
      }
    }));
    this.syncUnreadChatChannels();
    this.subscriptions.push(this.store.subscribeChat((channelId: string, change: string, messageId?: string,
      appended?: OopzChatMessage) => {
      this.syncUnreadChatChannels();
      if (channelId === this.selectedChannelId) {
        if (change === 'recall' && this.chatReply && this.chatReply.messageId === messageId) {
          this.chatReply = {
            messageId: this.chatReply.messageId, senderUid: this.chatReply.senderUid,
            content: '', attachments: [], recalled: true
          };
        }
        if (this.hasChatAction()) {
          if (change === 'recall' && messageId === this.actionMessageId) this.closeChatAction();
          return;
        }
        this.syncChatMessages(false, change === 'history', appended);
      }
    }));
    this.subscriptions.push(this.store.subscribeBeforeLogout(async () => {
      this.continuation.removeRestoreHandler(this.handleContinuation);
      this.continuation.setLoggedIn(false);
      this.continuation.clearPendingContinuation();
      syncActiveContinuationContext('', '', '', '');
      this.areaMentions = new Map<string, number>();
      this.discoveryBack = undefined;
      this.setMobilePane('channels', false);
      this.chatDrafts.clearAll();
      this.clearComposer();
      this.closeChatAction(false);
      this.resetChatAttachments();
      this.resetChatTimeline();
    }));
    this.subscriptions.push(this.store.subscribeAreaAdmin((areaId: string, reason: string) => {
      if (!this.activePage || areaId !== this.selectedAreaId) return;
      if (reason === 'area' || reason === 'role') {
        this.mentionQuery = undefined;
        this.chatRobot = '';
        this.adminPermissionRead++;
        this.canManageArea = canOpenAreaAdmin(this.store.getAreaDetail(areaId));
        if (!this.canManageArea) this.setAreaAdminOpen(false);
      } else if (reason.startsWith('group_') || reason.startsWith('channel_')) {
        this.syncAdminChannels(areaId);
      }
      if (this.areaAdminOpen) this.adminRevision++;
    }));
    this.subscriptions.push(this.voice.subscribe((snapshot: VoiceSessionSnapshot) => {
      this.syncVoiceSession(snapshot);
    }));
    this.subscriptions.push(this.voice.subscribeSpeaking((pid: number, speaking: boolean) => {
      const member = this.visibleMembersByPid.get(pid);
      if (member !== undefined && member.speaking !== speaking) member.speaking = speaking;
    }));
    this.bootstrap();
  }

  aboutToDisappear(): void {
    this.continuation.removeRestoreHandler(this.handleContinuation);
    this.closeChatAction(false);
    this.detachChatLayoutObserver();
    this.resetChatTimeline();
    this.resetChatAttachments();
    this.chatDrafts.clearAll();
    this.clearComposer();
    if (this.isPc) windowSafeArea.setMergedCaption(false);
    this.activePage = false;
    this.store.setGripInteractionActive('voice-input-menu', false);
    this.store.setGripInteractionActive('voice-input-picker', false);
    this.store.setGripInteractionActive('voice-output-picker', false);
    this.store.setGripInteractionActive('voice-emoji', false);
    for (const unsubscribe of this.subscriptions) unsubscribe();
    this.subscriptions = [];
    this.visibleMembersByPid.clear();
  }

  onPageHide(): void {
    this.shortcutKeys.reset();
    if (this.previewVideo !== undefined) this.closeChatAction();
    if (this.isPc) windowSafeArea.setMergedCaption(false);
  }

  onPageShow(): void {
    if (this.isPc && !this.checkingSession && !this.showLogin) windowSafeArea.setMergedCaption(true);
    if (AppStorage.get<boolean>('oopzRequestReturnRoom') === true) {
      AppStorage.setOrCreate<boolean>('oopzRequestReturnRoom', false);
      this.jumpToActiveRoom();
    }
  }

  onBackPress(): boolean {
    if (this.backToParent()) return true;
    if (this.state === CallState.IDLE) return false;
    this.getAbilityContext()?.moveAbilityToBackground().catch(() => {});
    return true;
  }

  private backToParent(): boolean {
    if (this.dismissTopLayer(false)) return true;
    if (this.isPc && this.desktopPane !== 'room') {
      this.desktopPane = 'room';
      return true;
    }
    if (this.mobilePane === 'account') {
      this.setMobilePane(this.paneBeforeAccount);
      return true;
    }
    if (this.mobilePane === 'room' && (!this.isPc || !this.layout.splitChannels)) {
      this.setMobilePane('channels');
      return true;
    }
    return false;
  }

  private workspaceLayerOpen(): boolean {
    return this.hasChatAction() || !!this.chatRobot || this.channelMenuId.length > 0 || this.domainMenuOpen ||
      this.emojiPickerOpen || this.chatToolsOpen || this.mentionQuery !== undefined || this.mediaInputMenuOpen ||
      this.areaAdminOpen || (this.mobilePane === 'discover' && this.desktopPane === 'room');
  }

  private micGainVisible(): boolean {
    return this.showMicGain && ((this.isPc && this.layout.splitChannels) ||
      (!this.areaAdminOpen && this.isViewingActiveRoom()));
  }

  private canCancelChatReply(): boolean {
    return this.chatReply !== undefined && !this.sendingChat && this.chatPaneVisible();
  }

  private dismissTopLayer(includeReply: boolean): boolean {
    if (this.chatRobot) {
      this.closeChatRobot();
      return true;
    }
    if (this.hasChatAction()) {
      if (!this.recallBusy) {
        if (this.recallConfirming) this.recallConfirming = false;
        else this.closeChatAction();
      }
      return true;
    }
    if (this.channelMenuId.length > 0) {
      const id = this.channelMenuId;
      this.channelMenuId = '';
      this.restoreChannelFocus(id);
      return true;
    }
    if (this.domainMenuOpen) {
      this.domainMenuOpen = false;
      this.restoreFocus(AREA_SWITCHER_ID);
      return true;
    }
    if (this.emojiPickerOpen) {
      this.emojiPickerOpen = false;
      return true;
    }
    if (this.mentionQuery !== undefined) {
      this.mentionQuery = undefined;
      return true;
    }
    if (this.chatToolsOpen) {
      this.chatToolsOpen = false;
      return true;
    }
    if (this.mediaInputMenuOpen) {
      this.mediaInputMenuOpen = false;
      return true;
    }
    if (this.areaAdminOpen) {
      if (this.adminBack !== undefined) this.adminBack();
      else this.closeAreaAdmin();
      return true;
    }
    if (this.mobilePane === 'discover' && this.desktopPane === 'room') return this.closeDiscovery();
    if (this.micGainVisible()) {
      this.showMicGain = false;
      if (includeReply && !this.chatComposerFocused) this.restoreFocus(MIC_GAIN_BUTTON_ID);
      return true;
    }
    if (includeReply && this.canCancelChatReply()) {
      this.cancelChatReply();
      return true;
    }
    return false;
  }

  private handleWorkspaceKey(event: KeyEvent): void {
    const layerOpen = this.workspaceLayerOpen();
    const action = this.shortcutKeys.read(event, {
      enabled: this.activePage && this.foreground && this.signedIn && !this.showLogin,
      editingText: this.chatComposerFocused,
      layerOpen: layerOpen,
      dismissible: layerOpen || this.micGainVisible() || this.canCancelChatReply(),
      callActive: this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING,
      canFocusChannels: this.mobilePane !== 'account' && this.desktopPane === 'room' && this.channelCards.length > 0
    });
    if (action === undefined) return;
    event.stopPropagation();
    switch (action) {
      case 'escape': this.dismissTopLayer(true); break;
      case 'microphone': this.voice.toggleMicrophone(); break;
      case 'speaker': this.voice.toggleSpeaker(); break;
      case 'channels': this.focusChannelList(); break;
      case 'held': break;
    }
  }

  private focusChannelList(): void {
    if (!this.layout.splitChannels) this.setMobilePane('channels', false);
    this.restoreChannelFocus(this.selectedChannelObj?.channelId ?? this.channelCards[0]?.channelId ?? '');
  }

  private restoreChannelFocus(channelId: string): void {
    const areaId = this.selectedAreaId;
    this.restoreFocus(CHANNEL_FOCUS_PREFIX + channelId, () => this.selectedAreaId === areaId);
  }

  private restoreFocus(id: string, available: () => boolean = () => true): void {
    setTimeout(() => {
      if (!this.activePage || !this.foreground || this.workspaceLayerOpen() || this.chatComposerFocused || !available()) return;
      this.requestFocus(id);
    }, 32);
  }

  private requestFocus(id: string): boolean {
    try {
      this.getUIContext().getFocusController().requestFocus(id);
      return true;
    } catch {
      // A destination or virtual list row can disappear before its focus is restored.
      return false;
    }
  }

  private setMobilePane(pane: MobilePane, animate: boolean = true): void {
    this.navigationRevision++;
    this.mentionQuery = undefined;
    if (pane === 'channels' || pane === 'room') {
      this.discoveryBack = undefined;
      this.paneBeforeAccount = pane;
    }
    if (pane !== 'room') {
      this.chatToolsOpen = false;
      this.chatRobot = '';
    }
    this.mobilePane = pane;
    this.syncMobileNavigation(animate);
  }

  private openDiscovery(): void {
    if (!this.store.session.getCred()) return;
    this.desktopPane = 'room';
    this.setAreaAdminOpen(false);
    if (this.mobilePane === 'discover') return;
    this.discoveryVisit++;
    this.paneBeforeDiscovery = this.mobilePane;
    this.emojiPickerOpen = false;
    this.rememberChannelPosition();
    this.setMobilePane('discover');
  }

  private toggleDiscovery(): void {
    if (this.mobilePane === 'discover' && this.desktopPane === 'room') {
      this.closeDiscovery();
      return;
    }
    this.openDiscovery();
  }

  private closeDiscovery(): boolean {
    if (this.discoveryBack?.()) return true;
    if (this.areas.length === 0) return false;
    const nextPane = this.paneBeforeDiscovery === 'discover' ? 'channels' : this.paneBeforeDiscovery;
    this.setMobilePane(nextPane);
    return true;
  }

  private async enterDiscoveredArea(area: DiscoveryArea): Promise<void> {
    const cred = this.store.session.getCred();
    const visit = this.discoveryVisit;
    const joined = joinedArea(area.areaId, this.store.areas);
    if (!joined) await this.store.enterArea(area);
    if (!this.activePage || this.store.session.getCred() !== cred) return;
    this.areas = this.store.areas;
    const browsing = this.mobilePane === 'discover' ||
      (this.mobilePane === 'account' && this.paneBeforeAccount === 'discover');
    if (!browsing || visit !== this.discoveryVisit) return;
    if (!joinedArea(area.areaId, this.areas)) throw new Error('暂未确认加入结果，请稍后重试');
    // Discard the entire discovery visit, including its preview, even across a layout change.
    this.paneBeforeDiscovery = 'channels';
    this.desktopPane = 'room';
    this.setMobilePane('channels', false);
    if (!this.isPc && this.layout.splitChannels) this.mobilePaths.clear(false);
    await this.selectArea(area.areaId, false, !joined);
  }

  private setAreaAdminOpen(open: boolean): void {
    if (this.areaAdminOpen === open) return;
    if (open) this.mentionQuery = undefined;
    this.areaAdminOpen = open;
    if (!open) this.adminBack = undefined;
    this.syncMobileNavigation();
  }

  private syncMobileNavigation(animate: boolean = true): void {
    if (this.isPc || this.layout.splitChannels) return;
    const desired: string[] = [];
    if (this.areas.length > 0 && (this.mobilePane === 'discover' ||
      (this.mobilePane === 'account' && this.paneBeforeAccount === 'discover'))) {
      desired.push('discover');
    }
    if (this.mobilePane === 'room' || (this.mobilePane === 'account' && this.paneBeforeAccount === 'room')) {
      desired.push('room');
    }
    if (this.mobilePane === 'account') desired.push('account');
    if (this.areaAdminOpen) desired.push('admin');
    const current = this.mobilePaths.getAllPathName();
    let shared = 0;
    while (shared < current.length && current[shared] === desired[shared]) shared++;
    if (shared < current.length) {
      const animateBack = animate && shared === desired.length;
      if (shared === 0) this.mobilePaths.clear(animateBack);
      else this.mobilePaths.popToIndex(shared - 1, animateBack);
    }
    for (let index = shared; index < desired.length; index++) {
      this.mobilePaths.pushPath({ name: desired[index] }, animate && index === desired.length - 1);
    }
  }

  private switchMobileTab(tab: string): void {
    if (tab === 'account' && this.mobilePane !== 'account') {
      this.paneBeforeAccount = this.mobilePane;
      this.emojiPickerOpen = false;
      this.setMobilePane('account');
    } else if (tab === 'voice') {
      this.emojiPickerOpen = false;
      this.setMobilePane(this.areas.length === 0 ? 'discover' : 'channels');
    }
  }

  private updateForeground(): void {
    if (!this.foreground) {
      this.shortcutKeys.reset();
      if (this.previewVideo !== undefined) this.closeChatAction();
    }
    if (this.activePage && this.foreground) {
      this.alignChatAfterLayout();
      this.refreshVisibleReactions();
    }
  }

  private onChatConnection(): void {
    if (this.chatConnected) this.refreshVisibleReactions();
  }

  private refreshVisibleReactions(): void {
    if (!this.activePage || !this.foreground || this.selectedChannelObj?.type !== 'TEXT' ||
      !this.chatMessageCount || !this.chatPaneVisible()) return;
    const atTail = this.followChatEnd || this.chatLastVisible < 0;
    const last = atTail ? this.chatMessageCount - 1 : Math.min(this.chatLastVisible, this.chatMessageCount - 1);
    const first = atTail ? Math.max(0, last - 29) : Math.max(0, this.chatFirstVisible);
    const ids: string[] = [];
    for (let i = first; i <= last; i++) ids.push(this.chatMessages.getData(i).content.messageId);
    this.store.refreshChatReactions(this.selectedAreaId, this.selectedChannelId, ids);
  }

  private getAbilityContext(): common.UIAbilityContext | undefined {
    return this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
  }

  private onWindowGeometryChange(): void {
    const width = this.safeArea.contentWidth;
    const height = this.safeArea.contentHeight;
    if (width <= 0) return;
    const next = resolveWindowLayout(deviceInfo.deviceType, width, height);
    const previous = this.layout;
    const splitChanged = next.splitChannels !== previous.splitChannels;
    if (!splitChanged && next.widthClass === previous.widthClass && next.compactHeight === previous.compactHeight &&
      next.compactChat === previous.compactChat &&
      next.hideChatNavigation === previous.hideChatNavigation) return;
    const restoreComposer = splitChanged && !this.isPc && this.chatComposerFocused;
    if (next.compactComposer !== previous.compactComposer) {
      this.chatToolsOpen = false;
      this.emojiPickerOpen = false;
    }
    if (splitChanged) {
      this.domainMenuOpen = false;
      this.channelMenuId = '';
      this.emojiPickerOpen = false;
      if (this.isPc && !next.splitChannels && this.desktopPane === 'room' && this.mobilePane !== 'discover' &&
        this.selectedChannelObj !== undefined) {
        this.mobilePane = 'room';
      }
      if (!this.isPc && this.chatLayoutObserver !== undefined && !this.followChatEnd) {
        this.historyAnchor = this.captureChatAnchors()[0] ?? this.historyAnchor;
        this.seekingHistoryAnchor = false;
      }
    }
    this.layout = next;
    if (splitChanged) {
      this.syncMobileNavigation(false);
      if (restoreComposer) {
        const channelId = this.selectedChannelId;
        this.restoreFocus(CHAT_COMPOSER_ID, () => this.mobilePane === 'room' && this.selectedChannelId === channelId);
      }
      if (this.isPc && next.splitChannels && this.desktopPane === 'room' && !this.areaAdminOpen &&
        this.selectedChannelObj?.type === 'TEXT' && this.chatMessageCount === 0) this.loadSelectedChat();
    }
  }

  private showsMobileBottomBar(pane: MobilePane): boolean {
    return pane !== 'room' || this.selectedChannelObj?.type !== 'TEXT';
  }

  private mobileDockVisible(pane: MobilePane): boolean {
    return !this.isPc && this.showsMobileBottomBar(pane) && this.safeArea.keyboard.bottom === 0;
  }

  private mobileDockHeight(pane: MobilePane): number {
    return this.mobileDockVisible(pane) ? BottomBarLayout.height(this.safeArea.contentBottom, false) : 0;
  }

  private mobilePaneInset(pane: MobilePane, sidebar: boolean = false): number {
    const height = this.mobileDockHeight(pane);
    // At both tablet breakpoints the centered capsule clears the sidebar.
    // Only a left grip places it there. The opposite pane still needs the system inset.
    if (height > 0 && this.layout.splitChannels && pane !== 'account' && sidebar !== (this.handGrip === 'left')) {
      return this.safeArea.contentBottom;
    }
    return height;
  }

  private callStateText(): string {
    switch (this.state) {
      case CallState.JOINING: return '正在加入';
      case CallState.CONNECTED: return '语音已连接';
      case CallState.RECONNECTING: return '重新连接中';
      case CallState.LEAVING: return '正在退出';
      case CallState.HANDING_OFF: return '正在流转通话';
      default: return '未连接语音';
    }
  }

  private desktopChannelItems(): ChannelListItem[] {
    const groups: Map<string, ChannelCard[]> = new Map<string, ChannelCard[]>();
    const items: ChannelListItem[] = [];
    for (const channel of this.channelCards) {
      if (isDomainHome(channel) && (!this.isPc || channel.group.length === 0)) {
        items.push(this.channelListItem(channel));
        continue;
      }
      const group = channel.group || '未分类';
      const existing = groups.get(group);
      if (existing !== undefined) {
        existing.push(channel);
      } else {
        groups.set(group, [channel]);
      }
    }
    groups.forEach((channels: ChannelCard[], title: string) => {
      items.push({ key: `group-${title}`, label: title });
      for (const channel of channels) {
        items.push(this.channelListItem(channel));
      }
    });
    return items;
  }

  private channelListItem(channel: ChannelCard): ChannelListItem {
    const members = channel.members.map((member: ChannelMemberPreview) => member.uid + member.name + member.avatar);
    return {
      key: `channel-${channel.channelId}-${channel.name}-${channel.onlineCount}-${channel.isSelected}-${channel.inCall}-${this.isDark}-${members.join('|')}`,
      label: channel.name,
      channel: channel
    };
  }

  private isInCall(): boolean {
    return this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING;
  }

  private isViewingActiveRoom(): boolean {
    if (!this.isInCall() || this.mobilePane === 'discover' || (this.isPc && this.desktopPane !== 'room')) {
      return false;
    }
    return this.callAreaId === this.selectedAreaId && this.callChannelId === this.selectedChannelId &&
      (this.mobilePane === 'room' || (this.isPc && this.layout.splitChannels));
  }

  private chatPaneVisible(): boolean {
    return !this.areaAdminOpen && this.mobilePane !== 'discover' && this.selectedChannelObj?.type === 'TEXT' &&
      (!this.isPc || this.desktopPane === 'room') && (this.mobilePane === 'room' ||
        (this.isPc && this.layout.splitChannels));
  }

  private selectedArea(): OopzArea | undefined {
    return this.areas.find((a: OopzArea): boolean => a.areaId === this.selectedAreaId);
  }

  private selectedChannel(): OopzVoiceChannel | undefined {
    return this.store.channelsByArea.get(this.selectedAreaId)?.find((c: OopzVoiceChannel): boolean =>
      c.channelId === this.selectedChannelId);
  }

  private async bootstrap(): Promise<void> {
    try {
      await this.restoreSession();
      if (!this.activePage) return;
      const selfTest = IS_MATE90_EMULATOR && AppStorage.get<boolean>('oopzNativeSelfTest') === true;
      const hasAutoCred = IS_MATE90_EMULATOR && ((AppStorage.get<string>('oopzAutoJwt') ?? '').length > 0 ||
        ((AppStorage.get<string>('oopzAutoPhone') ?? '').length > 0 &&
          (AppStorage.get<string>('oopzAutoPass') ?? '').length > 0));
      if (!this.signedIn && !selfTest && !hasAutoCred) {
        CallContinuationCoordinator.get().setLoggedIn(false);
        this.showLogin = true;
        return;
      }
      await this.applyLaunch();
      if (selfTest && this.activePage) this.runSelfTest();
    } catch (error) {
      if (this.activePage) this.notice = (error as Error).message;
    } finally {
      if (this.activePage) this.checkingSession = false;
    }
  }

  private openSignedIn(): void {
    if (!this.activePage) return;
    this.signedIn = true;
    this.showLogin = false;
    this.syncUnreadChatChannels();
    this.applyLaunch().catch((error: Error) => {
      if (this.activePage) this.notice = error.message;
    });
  }

  private async restoreSession(): Promise<void> {
    try {
      const cred = this.store.session.getCred() ?? await this.store.restore();
      if (cred === undefined || !this.activePage) return;
      this.signedIn = true;
      this.syncUnreadChatChannels();
      hilog.info(0x0, TAG, 'Restored Oopz session');
    } catch {
      hilog.warn(0x0, TAG, 'Unable to restore Oopz session');
    }
  }

  private async applyLaunch(): Promise<void> {
    if (!this.signedIn) {
      if (!IS_MATE90_EMULATOR) return;
      const jwt = AppStorage.get<string>('oopzAutoJwt') ?? '';
      if (jwt.length > 0) {
        const person = AppStorage.get<string>('oopzAutoPerson') ?? '';
        const device = AppStorage.get<string>('oopzAutoDevice') ?? '';
        const deviceId = device.length > 0 ? device : util.generateRandomUUID(true);
        await this.store.seedAndSaveCred(deviceId, person, jwt);
      } else {
        const phone = AppStorage.get<string>('oopzAutoPhone') ?? '';
        const pass = AppStorage.get<string>('oopzAutoPass') ?? '';
        if (phone.length === 0 || pass.length === 0) return;
        const deviceId = await this.store.loadDeviceId();
        await this.store.login(phone, pass, deviceId);
      }
      if (!this.activePage) return;
      this.signedIn = true;
      this.syncUnreadChatChannels();
    }
    this.checkingSession = false;
    const cred = this.store.session.getCred();
    if (this.store.selfProfile === undefined) this.store.loadSelfProfile();
    await this.loadAreas();
    if (!this.activePage || this.store.session.getCred() !== cred) return;
    const pending = this.continuation.peekPendingContinuation();
    this.continuation.setLoggedIn(true);
    this.continuation.setRestoreHandler(this.handleContinuation, () => {
      hilog.warn(0x0, TAG, 'Continuation failed: invalid or expired');
      this.showChatError('接续信息已失效，请重新发起接续');
    });
    if (!pending) await this.autoPickAndJoin();
  }

  private async autoPickAndJoin(): Promise<void> {
    if (!IS_MATE90_EMULATOR || !this.signedIn) return;
    const areaName = AppStorage.get<string>('oopzAutoArea');
    if (areaName === undefined || areaName.length === 0) return;
    const targetArea = this.areas.find((a: OopzArea): boolean => a.name === areaName || a.areaId === areaName);
    if (targetArea === undefined) {
      this.notice = '未找到域：' + areaName;
      return;
    }
    await this.selectArea(targetArea.areaId, false);
    const channelName = AppStorage.get<string>('oopzAutoChannel');
    if (channelName === undefined || channelName.length === 0) return;
    const targetChannel = this.store.channels.find((c: OopzVoiceChannel): boolean =>
      c.name === channelName || c.channelId === channelName);
    if (targetChannel === undefined) {
      this.notice = '未找到频道：' + channelName;
      return;
    }
    this.selectedChannelId = targetChannel.channelId;
    this.setMobilePane('room');
    this.syncViewModels();
    if (targetChannel.type === 'TEXT') {
      await this.loadSelectedChat();
      return;
    }
    await this.join();
  }

  private async runSelfTest(): Promise<void> {
    try {
      const sig = await rsaSignBase64('selftest' + String(Date.now()));
      const enc = await rsaEncryptPassword('probe-pass');
      const parsedAppId = extractAppId(OOPZ_TEST_TOKEN);
      const tokenOk = parsedAppId === OOPZ_TEST_APPID;
      hilog.info(0x0, TAG, 'SelfTest sign=%{public}d enc=%{public}d appid=%{public}s ok=%{public}d',
        sig.length, enc.length, parsedAppId, tokenOk ? 1 : 0);
      this.notice = `自检 签名=${sig.length} 加密=${enc.length} AppID=${tokenOk ? 'OK' : 'FAIL'}`;
    } catch (error) {
      this.notice = `自检失败: ${(error as Error).message}`;
    }
  }

  private async loadAreas(): Promise<void> {
    if (this.readingRooms || !this.signedIn) return;
    const cred = this.store.session.getCred();
    this.readingRooms = true;
    try {
      const areas = await this.store.loadAreas();
      if (!this.activePage || this.store.session.getCred() !== cred) return;
      this.areas = areas;
      this.areaMentions = new Map<string, number>();
      this.store.session.areasMentionUnread(areas.map((area: OopzArea): string => area.areaId)).then((counts) => {
        if (this.activePage && this.store.session.getCred() === cred && this.store.areas === areas) {
          this.areaMentions = counts;
        }
      }).catch(() => {});
      hilog.info(0x0, TAG, 'Oopz areas count=%{public}d', areas.length);
      if (areas.length === 0) {
        this.canManageArea = false;
        this.setAreaAdminOpen(false);
        this.selectedAreaId = '';
        this.selectedChannelId = '';
        this.selectedAreaObj = undefined;
        this.selectedChannelObj = undefined;
        this.syncContinuationState();
        this.channelCards = [];
        this.roomMembers = [];
        this.chatDrafts.clearAll();
        this.clearComposer();
        this.resetChatTimeline();
        this.resetChatAttachments();
        this.notice = '该账号没有已加入的域';
        this.openDiscovery();
        return;
      }
      const pending = this.continuation.peekPendingContinuation();
      if (pending && joinedArea(pending.areaId, areas)) return;
      // A new window can mount after the previous one already started the RTC attempt.
      if (!pending && !this.selectedAreaId && this.callChannelId && joinedArea(this.callAreaId, areas)) {
        const channelId = this.callChannelId;
        const loaded = await this.selectArea(this.callAreaId, false);
        if (loaded && channelId === this.callChannelId && this.selectedAreaId === this.callAreaId &&
          this.store.channelsByArea.get(this.callAreaId)?.some((ch: OopzVoiceChannel) => ch.channelId === channelId)) {
          this.selectChannel(channelId);
        }
        return;
      }
      const nextArea = areas.some((a: OopzArea): boolean => a.areaId === this.selectedAreaId)
        ? this.selectedAreaId : areas[0].areaId;
      await this.selectArea(nextArea, false);
    } catch (error) {
      this.notice = (error as Error).message;
    } finally {
      this.readingRooms = false;
    }
  }

  private pickDefaultChannel(channels: OopzVoiceChannel[]): string {
    const voice = channels.find((c: OopzVoiceChannel): boolean => c.type !== 'TEXT');
    if (voice !== undefined) {
      return voice.channelId;
    }
    return channels.length > 0 ? channels[0].channelId : '';
  }

  private async selectArea(areaId: string, advanceMobile: boolean = true, prepared: boolean = false): Promise<boolean> {
    const cred = this.store.session.getCred();
    if (areaId.length === 0 || !cred) return false;
    const read = ++this.areaRead;
    this.rememberChannelPosition();
    this.emojiPickerOpen = false;
    if (this.selectedAreaId !== areaId) this.canManageArea = false;
    this.closeChatAction(false);
    this.setAreaAdminOpen(false);
    this.chatRobot = '';
    if (advanceMobile) this.setMobilePane('channels');
    this.selectedAreaId = areaId;
    if (prepared && this.store.getAreaDetail(areaId)) {
      this.adminPermissionRead++;
      this.canManageArea = canOpenAreaAdmin(this.store.getAreaDetail(areaId));
    } else {
      this.refreshAdminPermission(areaId);
    }
    this.readingRooms = true;
    this.syncViewModels();
    try {
      const channels = await this.store.loadChannels(areaId, prepared);
      if (!this.activePage || this.store.session.getCred() !== cred || this.selectedAreaId !== areaId ||
        read !== this.areaRead) return false;
      hilog.info(0x0, TAG, 'Oopz channels count=%{public}d', channels.length);
      if (!channels.some((c: OopzVoiceChannel): boolean => c.channelId === this.selectedChannelId)) {
        this.selectedChannelId = this.pickDefaultChannel(channels);
      }
      this.lastPresenceChannelId = this.selectedChannelId;
      this.lastPresenceFetchAt = Date.now();
      this.notice = channels.length > 0 ? '' : '该域暂无可用频道';
      this.syncViewModels();
      this.restoreChannelPosition();
      if (this.selectedChannelObj?.type === 'TEXT' && this.isPc && this.layout.splitChannels) {
        await this.loadSelectedChat();
      }
      return true;
    } catch (error) {
      if (read === this.areaRead && this.store.session.getCred() === cred && this.selectedAreaId === areaId) {
        this.notice = (error as Error).message;
      }
      return false;
    } finally {
      if (read === this.areaRead && this.store.session.getCred() === cred && this.selectedAreaId === areaId) {
        this.readingRooms = false;
      }
    }
  }

  private selectChannel(channelId: string): void {
    this.closeChatAction(false);
    this.setAreaAdminOpen(false);
    this.chatRobot = '';
    this.rememberChannelPosition();
    this.emojiPickerOpen = false;
    this.selectedChannelId = channelId;
    this.setMobilePane('room');
    this.syncViewModels();
    if (this.selectedChannelObj === undefined) {
      return;
    }
    if (this.selectedChannelObj.type === 'TEXT') {
      this.syncChatMessages(true);
      this.loadSelectedChat();
      return;
    }
    const now = Date.now();
    if (this.selectedAreaId.length > 0 &&
      (this.lastPresenceChannelId !== channelId || now - this.lastPresenceFetchAt >= 5000)) {
      this.lastPresenceChannelId = channelId;
      this.lastPresenceFetchAt = now;
      this.store.loadAreaPresence(this.selectedAreaId, [this.selectedChannelObj]).then(() => {
        this.syncViewModels();
      }).catch(() => {});
    }
  }

  private async loadSelectedChat(before?: string): Promise<boolean> {
    const areaId = this.selectedAreaId;
    const channel = this.selectedChannelObj;
    if (areaId.length === 0 || channel?.type !== 'TEXT' || this.loadingChat) return false;
    const request = ++this.chatLoadVersion;
    this.loadingChat = true;
    if (before === undefined && this.chatMessageCount === 0) this.followChatEnd = true;
    try {
      await this.store.loadChannelMessages(areaId, channel.channelId, before);
      return request === this.chatLoadVersion && this.selectedChannelId === channel.channelId;
    } catch (error) {
      if (request === this.chatLoadVersion) this.notice = (error as Error).message;
      return false;
    } finally {
      if (request === this.chatLoadVersion) this.loadingChat = false;
    }
  }

  private oldestChatMessageId(): string {
    for (let index = 0; index < this.chatMessageCount; index++) {
      const id = this.chatMessages.getData(index).content.messageId;
      if (id) return id;
    }
    return '';
  }

  private async loadOlderMessages(automatic: boolean = false): Promise<void> {
    if (this.loadingChat || this.hasChatAction()) return;
    const oldest = this.oldestChatMessageId();
    if (!oldest) {
      if (!automatic && this.chatMessageCount === 0) await this.loadSelectedChat();
      return;
    }
    if (automatic && oldest === this.exhaustedHistoryCursor) return;
    this.followChatEnd = false;
    if (await this.loadSelectedChat(oldest) && this.oldestChatMessageId() === oldest) {
      this.exhaustedHistoryCursor = oldest;
    }
  }

  private clearChatImage(): void {
    const previous = this.chatImage;
    this.chatImage = undefined;
    this.chatImagePayload = undefined;
    this.uploadedChatImage = undefined;
    discardChatImage(previous);
  }

  private resetChatAttachments(): void {
    this.chatComposerVersion++;
    this.mentionQuery = undefined;
    this.chatToolsOpen = false;
    this.chatReply = undefined;
    this.chatSendAttempt = undefined;
    this.previewVideo = undefined;
    this.chatRobot = '';
    this.clearChatImage();
  }

  private requestOfficialStickersIfNeeded(messages: OopzChatMessage[]): void {
    if (!messages.some((message: OopzChatMessage): boolean => hasOfficialStickerMarker(message.content))) return;
    this.store.ensureOfficialStickers().then((loaded: boolean) => {
      if (loaded && this.activePage && this.selectedChannelId) this.syncChatMessages(false, true);
    });
  }

  private syncContinuationState(): void {
    const channel = this.selectedChannelObj;
    const voice = channel !== undefined && channel.type !== 'TEXT';
    syncActiveContinuationContext(this.selectedAreaId, voice ? this.selectedChannelId : '',
      voice ? channel.name : '', channel?.type === 'TEXT' ? this.selectedChannelId : '');
  }

  private failContinuation(payload: ContinuationPayload, message: string): void {
    if (!this.activePage || !this.continuation.consumePendingContinuation(payload.handoffId, this.handleContinuation)) return;
    hilog.warn(0x0, TAG, 'Continuation failed during preparation: %{public}s', message);
    this.showChatError(message);
  }

  private async restoreFromContinuation(payload: ContinuationPayload): Promise<void> {
    const cred = this.store.session.getCred();
    if (!this.activePage || !this.signedIn || !cred) return;
    const revision = this.navigationRevision;
    const current = (): boolean => this.activePage && this.store.session.getCred() === cred &&
      !this.store.isLoggingOut() && this.continuation.isPendingFor(payload.handoffId, this.handleContinuation);
    const areaId = payload.areaId || this.selectedAreaId;
    if (!joinedArea(areaId, this.areas)) {
      const areas = await this.store.loadAreas();
      if (!current()) return;
      this.areas = areas;
    }
    const area = joinedArea(areaId, this.areas);
    if (!area) {
      this.failContinuation(payload, '当前账号未加入接续的域');
      return;
    }
    const loaded = revision === this.navigationRevision && await this.selectArea(areaId, false);
    if (!current()) return;
    if (revision !== this.navigationRevision || this.quittingArea) {
      this.failContinuation(payload, '页面已切换，接续已取消');
      return;
    }
    const channelId = payload.inCall ? payload.channelId : payload.textChannelId || payload.channelId;
    const channel = this.store.channelsByArea.get(areaId)?.find((item: OopzVoiceChannel): boolean =>
      item.channelId === channelId && (!payload.inCall || item.type !== 'TEXT'));
    if (!loaded || !channel || this.selectedAreaId !== areaId) {
      this.failContinuation(payload, '未能打开接续的频道，请检查网络及频道权限');
      return;
    }
    this.desktopPane = 'room';
    this.selectChannel(channelId);
    const selected = this.navigationRevision;
    if (payload.inCall && !await this.voice.readyForContinuation()) {
      this.failContinuation(payload, '语音引擎未就绪，请稍后手动加入');
      return;
    }
    if (!current()) return;
    if (selected !== this.navigationRevision || this.selectedAreaId !== areaId || this.selectedChannelId !== channelId ||
      this.voice.isTransitioning() || this.quittingArea) {
      this.failContinuation(payload, '频道状态已变化，已取消接续');
      return;
    }
    if (!this.continuation.consumePendingContinuation(payload.handoffId, this.handleContinuation)) return;
    hilog.info(0x0, TAG, 'Continuation ready inCall=%{public}d', payload.inCall ? 1 : 0);
    if (!payload.inCall) return;
    if (this.isInCall() && this.callAreaId === areaId && this.callChannelId === channelId) {
      if (this.muted !== payload.muted) this.voice.toggleMicrophone();
      if (this.speakerMuted !== payload.speakerMuted) this.voice.toggleSpeaker();
      this.voice.refreshRoute();
      hilog.info(0x0, TAG, 'Continuation joined (existing RTC)');
    } else if (this.state === CallState.IDLE) {
      await this.voice.join(area, channel, payload);
    } else {
      await this.voice.switchRoom(area, channel, payload);
    }
  }

  private async handleDroppedImage(event: DragEvent): Promise<void> {
    const context = this.getAbilityContext();
    const cred = this.store.session.getCred();
    if (!this.isPc || context === undefined || !cred || !this.activePage || this.pickingChatImage ||
      this.sendingChat || this.selectedChannelObj?.type !== 'TEXT' || this.hasChatAction()) return;
    const filtered = filterDroppedImages(extractDroppedImageCandidates(event));
    if (filtered.accepted.length === 0) {
      if (filtered.rejected.length > 0) {
        this.notice = '仅支持拖入 32 MB 以内的常见图片文件';
      }
      return;
    }
    const candidate = filtered.accepted[0];
    const version = this.chatComposerVersion;
    this.pickingChatImage = true;
    let cachePath = '';
    try {
      const prepared = await prepareChatImageFromUri(candidate.uri, candidate.name);
      cachePath = context.cacheDir + '/chat-image-' + util.generateRandomUUID() + '.webp';
      const file = await fileIo.open(cachePath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        if (await fileIo.write(file.fd, prepared.bytes) !== prepared.bytes.byteLength) {
          throw new Error('图片预览暂存失败，请重试');
        }
      } finally {
        await fileIo.close(file);
      }
      const preview: ChatImageDraft = {
        name: prepared.name,
        path: cachePath,
        previewUri: fileUri.getUriFromPath(cachePath)
      };
      if (!this.activePage || version !== this.chatComposerVersion || this.store.session.getCred() !== cred) {
        discardChatImage(preview);
        return;
      }
      this.clearChatImage();
      this.chatImagePayload = prepared;
      this.chatImage = preview;
      this.notice = '';
    } catch (error) {
      if (cachePath.length > 0) fileIo.unlink(cachePath).catch(() => {});
      if (version === this.chatComposerVersion && this.activePage && this.store.session.getCred() === cred) {
        const reason = (error as Error).message;
        this.notice = reason ? '无法拖入图片：' + reason : '无法拖入图片，请重试';
      }
    } finally {
      this.pickingChatImage = false;
    }
  }

  private async chooseChatImage(): Promise<void> {
    const context = this.getAbilityContext();
    const cred = this.store.session.getCred();
    if (context === undefined || !cred || this.pickingChatImage || this.sendingChat ||
      this.selectedChannelObj?.type !== 'TEXT' || this.hasChatAction()) return;
    const version = this.chatComposerVersion;
    this.pickingChatImage = true;
    try {
      const selected = await pickChatImage(context, this.isPc);
      if (!selected) return;
      if (!this.activePage || version !== this.chatComposerVersion || this.store.session.getCred() !== cred) {
        discardChatImage(selected.preview);
        return;
      }
      this.clearChatImage();
      this.chatImagePayload = selected.image;
      this.chatImage = selected.preview;
      this.notice = '';
    } catch (error) {
      if (version === this.chatComposerVersion && this.activePage && this.store.session.getCred() === cred) {
        const reason = (error as Error).message;
        this.notice = reason ? '无法选用图片：' + reason : '无法选用图片，请重试';
      }
    } finally {
      this.pickingChatImage = false;
    }
  }

  private async pasteChatImageFromClipboard(): Promise<void> {
    const context = this.getAbilityContext();
    const cred = this.store.session.getCred();
    if (context === undefined || !cred || this.pickingChatImage || this.sendingChat ||
      this.selectedChannelObj?.type !== 'TEXT' || this.hasChatAction()) return;
    const version = this.chatComposerVersion;
    this.pickingChatImage = true;
    try {
      const board = pasteboard.getSystemPasteboard();
      if (!(await board.hasData()) || !board.hasDataType(pasteboard.MIMETYPE_PIXELMAP)) {
        this.notice = '剪贴板里没有可粘贴的图片';
        return;
      }
      // @SuppressWarnings permission
      const data = await board.getData();
      let pixels: image.PixelMap | undefined;
      if (data.getPrimaryMimeType() === pasteboard.MIMETYPE_PIXELMAP) {
        pixels = data.getPrimaryPixelMap();
      }
      if (pixels === undefined) {
        for (let index = 0; index < data.getRecordCount(); index++) {
          const record = data.getRecord(index);
          if (record.mimeType === pasteboard.MIMETYPE_PIXELMAP && record.pixelMap !== undefined) {
            pixels = record.pixelMap;
            break;
          }
        }
      }
      if (pixels === undefined) {
        this.notice = '剪贴板里没有可粘贴的图片';
        return;
      }
      const selected = await pasteChatImage(context, pixels);
      if (!this.activePage || version !== this.chatComposerVersion || this.store.session.getCred() !== cred) {
        discardChatImage(selected.preview);
        return;
      }
      this.clearChatImage();
      this.chatImagePayload = selected.image;
      this.chatImage = selected.preview;
      this.notice = '';
    } catch (error) {
      if (version === this.chatComposerVersion && this.activePage && this.store.session.getCred() === cred) {
        const code = (error as BusinessError).code;
        const reason = (error as Error).message;
        this.notice = code === 201 ? '无法读取剪贴板，请使用图片按钮选择图片'
          : (reason ? '无法粘贴图片：' + reason : '无法粘贴图片，请重试');
      }
    } finally {
      this.pickingChatImage = false;
    }
  }

  private clearComposer(): void {
    this.mentionQuery = undefined;
    this.chatCursor = 0;
    this.chatDraft = { text: '', mentionList: [], isMentionAll: false };
  }

  private updateComposer(text: string, cursor: number): void {
    if (text.length > CHAT_INPUT_LIMIT) {
      this.showChatError('消息过长，请先删减文字');
      return;
    }
    this.chatDraft = editMentionDraft(this.chatDraft, text, cursor);
    this.chatCursor = Math.max(0, Math.min(text.length, cursor));
    this.mentionQuery = detectMentionTrigger(text, this.chatCursor)?.query;
    if (this.mentionQuery !== undefined) {
      this.chatToolsOpen = false;
      this.emojiPickerOpen = false;
    }
  }

  private positionComposer(cursor: number): void {
    const version = this.chatComposerVersion;
    const draft = this.chatDraft.text;
    this.chatCursor = cursor;
    setTimeout(() => {
      if (!this.activePage || version !== this.chatComposerVersion || !this.chatPaneVisible() ||
        draft !== this.chatDraft.text) return;
      this.requestFocus(CHAT_COMPOSER_ID);
      this.chatCursor = cursor;
    }, 16);
  }

  private openMentionTool(): void {
    this.chatToolsOpen = false;
    this.emojiPickerOpen = false;
    const trigger = detectMentionTrigger(this.chatDraft.text, this.chatCursor);
    if (!trigger) {
      const next = startMention(this.chatDraft.text, this.chatCursor);
      this.updateComposer(next.text, next.cursor);
    } else {
      this.mentionQuery = trigger.query;
    }
    this.positionComposer(this.chatCursor);
  }

  private insertCandidate(candidate: MentionCandidate, confirmed: boolean): void {
    const trigger = detectMentionTrigger(this.chatDraft.text, this.chatCursor);
    if (!trigger || trigger.query !== this.mentionQuery || !this.chatPaneVisible()) return;
    const next = pickMention(this.chatDraft, candidate, this.chatCursor,
      this.store.hasAreaPrivilege(this.selectedAreaId, OopzPrivilege.MENTION_ALL), confirmed);
    this.mentionQuery = undefined;
    if (!next) {
      this.showChatError('无法插入提及，请检查权限或消息长度');
      return;
    }
    this.chatDraft = next;
    this.positionComposer(next.cursor);
  }

  private async sendChatMessage(): Promise<void> {
    const ch = this.selectedChannelObj;
    const areaId = this.selectedAreaId;
    const cred = this.store.session.getCred();
    const draft = this.chatDraft.text;
    const text = draft.trim();
    const image = this.chatImage;
    const payload = this.chatImagePayload;
    const reference = this.chatReply;
    if (this.sendingChat || this.pickingChatImage || this.hasChatAction() || (!text && !payload) ||
      !cred || !areaId || ch?.type !== 'TEXT') {
      return;
    }
    if (reference && this.store.isChatMessageRecalled(ch.channelId, reference.messageId)) {
      this.notice = '引用的消息已撤回，请取消引用后再发送';
      return;
    }
    this.mentionQuery = undefined;
    const mentions = trimMentionDraft(this.chatDraft);
    const mentionKey = JSON.stringify(mentions.spans);
    const version = this.chatComposerVersion;
    const referenceId = reference?.messageId ?? '';
    const imagePath = image?.path ?? '';
    const previousAttempt = this.chatSendAttempt;
    const sameAttempt = previousAttempt?.text === text && previousAttempt.mentionKey === mentionKey &&
      previousAttempt.referenceId === referenceId &&
      previousAttempt.imagePath === imagePath;
    const clientMessageId = sameAttempt ? previousAttempt.clientMessageId : newChatClientMessageId();
    this.chatSendAttempt = { text: text, mentionKey: mentionKey, referenceId: referenceId,
      imagePath: imagePath, clientMessageId: clientMessageId };
    this.sendingChat = true;
    const interaction = this.chatInteraction;
    this.notice = '';
    try {
      let attachment = this.uploadedChatImage;
      if (image && payload && !attachment) {
        attachment = await this.store.session.uploadChatImage(payload);
        if (version === this.chatComposerVersion && image.path === this.chatImage?.path) {
          this.uploadedChatImage = attachment;
        }
      }
      if (this.store.session.getCred() !== cred) return;
      await this.store.sendChannelMessage(areaId, ch.channelId, text, {
        clientMessageId: clientMessageId,
        reference: reference,
        mentions: mentions,
        image: attachment
      });
      if (this.store.session.getCred() !== cred) return;
      this.chatDrafts.clear(channelDraftKey(areaId, ch.channelId), draft);
      if (version !== this.chatComposerVersion || !this.activePage) return;
      if (this.selectedChannelId === ch.channelId && this.chatDraft.text === draft) this.clearComposer();
      if (this.chatReply?.messageId === referenceId) this.chatReply = undefined;
      if (image && this.chatImage?.path === imagePath) this.clearChatImage();
      this.chatSendAttempt = undefined;
      if (interaction === this.chatInteraction) this.jumpToChatEnd();
    } catch (error) {
      if (version === this.chatComposerVersion && this.store.session.getCred() === cred && this.activePage) {
        this.notice = (error as Error).message || '消息发送失败，请重试';
      }
    } finally {
      this.sendingChat = false;
    }
  }

  private chatPerson(uid: string): OopzPersonInfo | undefined {
    return this.store.getPersonByUid(uid) ??
      (this.store.session.getCred()?.personUid === uid ? this.store.selfProfile : undefined);
  }

  private syncChatMessages(scrollToBottom: boolean = false, preserveVisible: boolean = false,
    appended?: OopzChatMessage): void {
    if (this.hasChatAction()) return;
    const channel = this.selectedChannelId;
    if (!channel) {
      this.resetChatTimeline();
      return;
    }
    const saved = !scrollToBottom && preserveVisible && !this.followChatEnd ? this.captureChatAnchors() : [];
    if (scrollToBottom) {
      this.followChatEnd = true;
      this.chatEndLayout = '';
      this.historyAnchor = undefined;
    }
    const firstKey = this.chatMessages.getData(0)?.key;
    const messages = this.store.messagesByChannel.get(channel) ?? [];
    const context: ChatMessageContext = {
      selfUid: this.store.session.getCred()?.personUid ?? '',
      findPerson: (uid: string): OopzPersonInfo | undefined => this.chatPerson(uid),
      isRecalled: (messageId: string): boolean => this.store.isChatMessageRecalled(channel, messageId),
      stickerUrl: (id: string): string => this.store.getOfficialStickerUrl(id)
    };
    this.requestOfficialStickersIfNeeded(appended ? [appended] : messages);
    const atTail = appended !== undefined && messages[messages.length - 1] === appended &&
      messages.length === this.chatMessages.totalCount() + 1 && (messages === this.chatCache || messages.length === 1);
    const added = atTail && appended !== undefined ? this.chatMessages.append(appended, context) : undefined;
    const hasEmoji = added ?? this.chatMessages.update(messages, context);
    this.chatCache = messages;
    this.chatMessageCount = this.chatMessages.totalCount();
    if (saved.length > 0 && this.chatMessages.getData(0)?.key !== firstKey) {
      this.historyAnchor = saved.find((anchor: ChatAnchor): boolean => this.chatMessages.indexOf(anchor.key) >= 0);
      this.seekingHistoryAnchor = false;
    }
    if (hasEmoji) this.loadOopzEmojiFont();
    if (this.chatSearchOpen) this.refreshChatSearch();
  }

  private resetChatTimeline(): void {
    this.closeChatSearch();
    this.chatMessages.reset();
    this.chatCache = undefined;
    this.chatMessageCount = 0;
    this.chatAtEnd = true;
    this.followChatEnd = false;
    this.chatEndLayout = '';
    this.chatFirstVisible = 0;
    this.chatLastVisible = 0;
    this.historyAnchor = undefined;
    this.seekingHistoryAnchor = false;
    this.exhaustedHistoryCursor = '';
  }

  private syncUnreadChatChannels(): void {
    const unread = this.store.unreadChatChannels();
    if (unread.length !== this.unreadChatChannelIds.length ||
      unread.some((id: string, index: number): boolean => id !== this.unreadChatChannelIds[index])) {
      this.unreadChatChannelIds = unread;
    }
  }

  private hasUnreadChat(channel: ChannelCard): boolean {
    return channel.isText && this.unreadChatChannelIds.includes(channel.channelId);
  }

  private toggleChatSearch(): void {
    if (this.chatSearchOpen) {
      this.closeChatSearch();
      return;
    }
    this.chatSearchOpen = true;
    this.chatSearchQuery = '';
    this.chatSearchResults = [];
    if (this.chatMessageCount === 0 && this.selectedChannelObj?.type === 'TEXT') this.loadSelectedChat();
  }

  private closeChatSearch(): void {
    this.chatSearchOpen = false;
    this.chatSearchQuery = '';
    this.chatSearchResults = [];
  }

  private refreshChatSearch(): void {
    const keyword = this.chatSearchQuery.trim();
    if (!this.chatSearchOpen || keyword.length === 0 || this.selectedChannelId.length === 0) {
      this.chatSearchResults = [];
      return;
    }
    const messages = this.store.messagesByChannel.get(this.selectedChannelId) ?? [];
    if (messages.length === 0) {
      this.chatSearchResults = [];
      return;
    }
    const selfUid = this.store.session.getCred()?.personUid ?? '';
    const found = searchMessages(messages, { keyword: keyword }, selfUid,
      (uid: string): string | undefined => this.chatPerson(uid)?.name);
    const items: ChatSearchItem[] = [];
    for (let index = 0; index < found.length && items.length < 50; index++) {
      const result: MessageSearchResult = found[index];
      const person = this.chatPerson(result.senderUid);
      const text = result.content.replace(/\s+/gu, ' ').trim();
      items.push({
        messageId: result.messageId,
        scrollIndex: result.scrollIndex,
        senderName: person?.name || result.senderUid.slice(0, 6) || '成员',
        excerpt: text.length > 0 ? text : '[附件/图片]',
        timeText: formatSearchTime(result.timestampMs)
      });
    }
    this.chatSearchResults = items;
  }

  private jumpToSearchResult(item: ChatSearchItem): void {
    if (this.selectedChannelId.length === 0 || this.chatMessageCount === 0) return;
    let index = -1;
    for (let cursor = 0; cursor < this.chatMessageCount; cursor++) {
      const data = this.chatMessages.getData(cursor);
      if (data !== undefined && (data.content.messageId === item.messageId || data.key === item.messageId ||
        data.key === 'server/' + item.messageId)) {
        index = cursor;
        break;
      }
    }
    if (index < 0 && item.scrollIndex >= 0 && item.scrollIndex < this.chatMessageCount) index = item.scrollIndex;
    if (index < 0) {
      this.notice = '该消息不在当前已加载的消息列表中';
      return;
    }
    this.chatInteraction++;
    this.followChatEnd = false;
    this.historyAnchor = undefined;
    this.chatAtEnd = false;
    this.notice = '';
    this.closeChatSearch();
    this.chatScroller.scrollToIndex(index, false, ScrollAlign.CENTER);
  }

  private attachChatLayoutObserver(): void {
    if (this.chatLayoutObserver !== undefined) return;
    const observer = this.getUIContext().getUIObserver();
    this.chatLayoutObserver = observer;
    observer.on('didLayout', this.onChatDidLayout);
    this.alignChatAfterLayout();
  }

  private detachChatLayoutObserver(): void {
    this.chatLayoutObserver?.off('didLayout', this.onChatDidLayout);
    this.chatLayoutObserver = undefined;
    this.chatEndLayout = '';
  }

  private alignChatAfterLayout(): void {
    if (!this.activePage || !this.chatLayoutObserver || this.hasChatAction() || !this.chatPaneVisible() ||
      this.chatMessageCount === 0) return;
    if (this.restoreHistoryAnchor()) return;
    const lastIndex = this.chatMessageCount - 1;
    const lastRect = this.chatScroller.getItemRect(lastIndex);
    const firstRect = this.chatScroller.getItemRect(this.chatFirstVisible);
    if (lastRect.height <= 0 && firstRect.height <= 0) return;
    this.updateChatEnd();
    if (this.chatAtEnd) {
      if (this.foreground && lastRect.height > 0 && this.store.markChatRead(this.selectedChannelId)) {
        this.syncUnreadChatChannels();
      }
    } else if (this.followChatEnd) {
      // A later image decode can change the layout again. Skip repeated attempts on the same geometry.
      const layout = `${this.chatMessages.getData(lastIndex).key}/${this.chatFirstVisible}/${this.chatLastVisible}/` +
        `${firstRect.y}/${firstRect.height}/${lastRect.y}/${lastRect.height}`;
      if (layout !== this.chatEndLayout) {
        this.chatEndLayout = layout;
        this.chatScroller.scrollToIndex(lastIndex, false, ScrollAlign.END);
      }
    }
  }

  private restoreHistoryAnchor(): boolean {
    const anchor = this.historyAnchor;
    if (anchor === undefined) return false;
    const index = this.chatMessages.indexOf(anchor.key);
    if (index < 0) {
      this.historyAnchor = undefined;
      return false;
    }
    const rect = this.chatScroller.getItemRect(index);
    if (rect.height > 0) {
      this.historyAnchor = undefined;
      if (Math.abs(rect.y - anchor.y) > 0.5) {
        this.chatScroller.scrollBy(0, rect.y - anchor.y);
        return true;
      }
    } else if (!this.seekingHistoryAnchor) {
      this.seekingHistoryAnchor = true;
      this.chatScroller.scrollToIndex(index, false, ScrollAlign.START);
      return true;
    }
    return false;
  }

  private updateChatEnd(): void {
    this.chatAtEnd = this.chatMessageCount === 0 ||
      (this.chatLastVisible >= this.chatMessageCount - 1 && this.chatScroller.isAtEnd());
    if (this.chatAtEnd) this.chatEndLayout = '';
  }

  private jumpToChatEnd(): void {
    if (!this.chatMessageCount || this.hasChatAction()) return;
    this.chatInteraction++;
    this.followChatEnd = true;
    this.chatEndLayout = '';
    this.historyAnchor = undefined;
    this.alignChatAfterLayout();
  }

  private hasChatAction(): boolean {
    return this.actionItem !== undefined || this.previewImage !== undefined || this.previewVideo !== undefined;
  }

  private beginChatAction(msg: ChatMessageItem): void {
    this.chatInteraction++;
    this.followChatEnd = false;
    this.historyAnchor = undefined;
    this.actionArea = this.selectedAreaId;
    this.actionChannel = this.selectedChannelId;
    this.actionMessageId = msg.content.messageId;
    this.actionSourceKey = msg.key;
    this.actionSelfUid = this.store.session.getCred()?.personUid ?? '';
    this.actionComposerFocused = this.chatComposerFocused;
    this.anchors = this.captureChatAnchors();
  }

  private captureChatAnchors(): ChatAnchor[] {
    const anchors: ChatAnchor[] = [];
    for (let index = this.chatFirstVisible; index >= 0 && index <= this.chatLastVisible &&
      index < this.chatMessageCount; index++) {
      const rect = this.chatScroller.getItemRect(index);
      if (rect.height > 0) anchors.push({ key: this.chatMessages.getData(index).key, y: rect.y });
    }
    return anchors;
  }

  private openMessageMenu(msg: ChatMessageItem, x: number, y: number): void {
    if (this.hasChatAction() || !msg.content.messageId) return;
    this.beginChatAction(msg);
    this.menuX = x;
    this.menuY = y;
    this.actionItem = msg;
  }

  private chooseChatReply(): void {
    const item = this.actionItem;
    if (!item) return;
    if (this.actionArea !== this.selectedAreaId || this.actionChannel !== this.selectedChannelId) {
      this.closeChatAction(false);
      return;
    }
    const original = this.store.getChatMessage(this.actionChannel, item.content.messageId);
    if (!original || this.actionSelfUid !== (this.store.session.getCred()?.personUid ?? '')) {
      this.closeChatAction(false);
      return;
    }
    const reference = chatReplyReference(original);
    if (reference !== undefined) {
      this.chatReply = reference;
      this.closeChatAction(true, true);
    } else {
      this.closeChatAction();
    }
  }

  private async copyChatMessage(): Promise<void> {
    const text = this.actionItem?.content.cleanText;
    this.closeChatAction();
    if (!text) return;
    await this.copyText(text);
  }

  private reactToActionItem(emoji: string): void {
    const item = this.actionItem;
    if (!item || this.actionArea !== this.selectedAreaId || this.actionChannel !== this.selectedChannelId ||
      this.actionMessageId !== item.content.messageId || this.actionSelfUid !== this.store.session.getCred()?.personUid) return;
    this.reactToMessage(item, emoji);
  }

  private reactToMessageCapsule(item: ChatMessageItem, reaction: ChatReactionView): void {
    this.reactToMessage(item, reaction.emoji);
  }

  private reactToMessage(item: ChatMessageItem, emoji: string): void {
    const area = this.selectedAreaId;
    const channel = this.selectedChannelId;
    const cred = this.store.session.getCred();
    const messageId = item.content.messageId;
    const current = (): boolean => this.activePage && this.foreground && this.chatPaneVisible() &&
      this.store.session.getCred() === cred && this.selectedAreaId === area && this.selectedChannelId === channel &&
      this.selectedChannelObj?.channelId === channel && this.chatMessages.getData(this.chatMessages.indexOf(item.key)) === item &&
      item.content.messageId === messageId;
    if (!cred || !area || !channel || !current()) return;
    if (!messageId || !this.store.canReactToMessage(channel, messageId)) {
      this.showChatError('这条消息已无法回应');
      return;
    }
    this.store.toggleChatReaction(area, channel, messageId, emoji).then(() => {
      if (current()) this.showChatToast('已添加表情回应');
    }).catch((error: Error) => {
      if (current()) this.showChatError(error.message || '回应失败');
    });
  }

  private async copyText(text: string): Promise<void> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
    } catch {
      this.showChatError('复制失败，请重试');
    }
  }

  private showChatToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast(nativeToastOptions(message, this.isDark));
    } catch {
      this.notice = message;
    }
  }

  private showChatError(message: string): void {
    if (this.isPc || this.mobilePane === 'discover') {
      try {
        this.getUIContext().getPromptAction().showToast(nativeToastOptions(message, this.isDark));
        return;
      } catch {
        // Fall back to the desktop inline error if the prompt window isn't available.
      }
    }
    this.notice = message;
  }

  private openChatAttachment(msg: ChatMessageItem, attachment: OopzChatAttachment): void {
    if (this.hasChatAction() || this.chatRobot || !this.foreground) return;
    const view = chatAttachmentView(attachment);
    if (!view.actionable) {
      this.showChatError(view.subtitle);
      return;
    }
    if (view.kind === 'image') {
      this.beginChatAction(msg);
      this.previewImage = attachment;
    } else if (view.kind === 'video') {
      if (this.state !== CallState.IDLE) {
        this.showChatError('通话中暂不支持播放视频附件');
        return;
      }
      this.beginChatAction(msg);
      this.previewVideo = attachment;
    } else {
      this.transferChatAttachment(msg, attachment, false);
    }
  }

  private async transferChatAttachment(msg: ChatMessageItem, attachment: OopzChatAttachment,
    saveOnly: boolean): Promise<void> {
    const context = this.getAbilityContext();
    const cred = this.store.session.getCred();
    const channel = this.selectedChannelId;
    const area = this.selectedAreaId;
    if (!context || !cred || this.attachmentWork) return;
    const current = (): boolean => this.activePage && this.store.session.getCred() === cred &&
      this.selectedChannelId === channel && this.selectedAreaId === area &&
      !this.store.isChatMessageRecalled(channel, msg.content.messageId);
    this.attachmentWork = true;
    try {
      const status = await transferAttachment(context, attachment, saveOnly, current);
      if (status && current()) this.showChatError(status);
    } catch {
      if (current()) this.showChatError('附件处理失败');
    } finally {
      this.attachmentWork = false;
    }
  }

  private openChatRobot(role: boolean): void {
    this.chatToolsOpen = false;
    if (!this.selectedAreaId || !this.selectedChannelId || this.selectedChannelObj?.type !== 'TEXT' ||
      this.selectedChannelObj.channelId !== this.selectedChannelId) {
      this.showChatError('请先选择文字频道');
      return;
    }
    this.mentionQuery = undefined;
    this.emojiPickerOpen = false;
    this.chatRobot = role ? 'role' : 'lottery';
  }

  private closeChatRobot(): void {
    this.chatRobot = '';
    if (this.isPc) {
      const area = this.selectedAreaId;
      const channel = this.selectedChannelId;
      this.restoreFocus(CHAT_COMPOSER_ID, () => this.chatPaneVisible() &&
        this.selectedAreaId === area && this.selectedChannelId === channel);
    }
  }

  private chatRobotSent(): void {
    const message = this.chatRobot === 'role' ? '身份组卡片已发送' : '抽奖已发起';
    this.closeChatRobot();
    this.showChatToast(message);
  }

  private closeChatAction(restore: boolean = true, focusComposer: boolean = false): void {
    const interaction = ++this.chatInteraction;
    if (!this.hasChatAction()) return;
    const channelId = this.actionChannel;
    const sourceKey = this.actionSourceKey;
    this.actionItem = undefined;
    this.recallConfirming = false;
    this.recallBusy = false;
    this.previewImage = undefined;
    this.previewVideo = undefined;
    if (!restore || channelId !== this.selectedChannelId || this.actionArea !== this.selectedAreaId) return;
    const saved = this.anchors;
    this.syncChatMessages();
    // The list stays mounted. Correct only an actual displacement (for example,
    // if a visible row was recalled while a newer page of history arrived).
    setTimeout(() => {
      if (interaction !== this.chatInteraction || channelId !== this.selectedChannelId || !this.activePage) return;
      let adjusted = false;
      const anchor = saved.find((savedAnchor: ChatAnchor): boolean => this.chatMessages.indexOf(savedAnchor.key) >= 0);
      if (anchor !== undefined) {
        const index = this.chatMessages.indexOf(anchor.key);
        const rect = this.chatScroller.getItemRect(index);
        if (rect.height > 0) {
          if (Math.abs(rect.y - anchor.y) > 0.5) {
            this.chatScroller.scrollBy(0, rect.y - anchor.y);
            adjusted = true;
          }
        } else {
          this.chatScroller.scrollToIndex(index, false, ScrollAlign.START);
          this.chatScroller.scrollBy(0, -anchor.y);
          adjusted = true;
        }
      }
      this.updateChatEnd();
      if (!adjusted && this.chatAtEnd) this.followChatEnd = true;
      if (this.foreground) {
        if (focusComposer || this.actionComposerFocused) {
          this.requestFocus(CHAT_COMPOSER_ID);
        } else {
          const index = this.chatMessages.indexOf(sourceKey);
          const key = index >= 0 && this.chatScroller.getItemRect(index).height > 0 ? sourceKey : anchor?.key;
          if (!key || !this.requestFocus('chat-message-' + key)) this.requestFocus('chat-timeline');
        }
      }
    }, 32);
  }

  private async submitChatRecall(): Promise<void> {
    const msg = this.actionItem;
    if (!msg?.content.isSelf || !this.recallConfirming || this.recallBusy) return;
    if (this.actionSelfUid !== this.store.session.getCred()?.personUid || this.actionArea !== this.selectedAreaId ||
      this.actionChannel !== this.selectedChannelId) {
      this.closeChatAction(false);
      return;
    }
    const interaction = this.chatInteraction;
    this.recallBusy = true;
    try {
      await this.store.recallChannelMessage(this.actionArea, this.actionChannel, msg.content.messageId);
      if (interaction === this.chatInteraction) this.closeChatAction();
    } catch (error) {
      if (interaction === this.chatInteraction) {
        this.closeChatAction();
        this.showChatError((error as Error).message);
      }
    }
  }

  private async loadOopzEmojiFont(): Promise<void> {
    const context = this.getAbilityContext();
    if (context === undefined || this.oopzEmojiFontReady || this.oopzEmojiFontLoading) return;
    this.oopzEmojiFontLoading = true;
    try {
      const ready = await ensureOopzEmojiFont(context).catch(() => false);
      if (ready) AppStorage.setOrCreate<boolean>('oopzChatEmojiFontReady', true);
    } finally {
      this.oopzEmojiFontLoading = false;
    }
  }

  private async jumpToActiveRoom(): Promise<void> {
    if (!this.isInCall() || this.callAreaId.length === 0 || this.callChannelId.length === 0) {
      return;
    }
    this.setAreaAdminOpen(false);
    if (this.isPc) this.desktopPane = 'room';
    if (this.selectedAreaId !== this.callAreaId) {
      await this.selectArea(this.callAreaId, false);
    }
    this.selectedChannelId = this.callChannelId;
    this.setMobilePane('room');
    this.syncViewModels();
  }

  private async refreshAdminPermission(areaId: string): Promise<void> {
    const read = ++this.adminPermissionRead;
    let allowed = false;
    try {
      const detail = await this.store.loadAreaDetail(areaId, true);
      allowed = detail.areaId === areaId && canOpenAreaAdmin(detail);
    } catch {
      // Browsing the area remains available when its management permissions cannot be read.
    }
    if (this.activePage && this.selectedAreaId === areaId && read === this.adminPermissionRead) {
      this.canManageArea = allowed;
      if (!allowed) this.setAreaAdminOpen(false);
    }
  }

  private syncAdminChannels(areaId: string): void {
    if (areaId !== this.selectedAreaId) return;
    const channels = this.store.channelsByArea.get(areaId);
    if (channels === undefined) return;
    const selectionChanged = !channels.some((ch: OopzVoiceChannel): boolean => ch.channelId === this.selectedChannelId);
    if (selectionChanged) {
      this.closeChatAction(false);
      this.selectedChannelId = this.pickDefaultChannel(channels);
    }
    this.syncViewModels();
    if (selectionChanged) {
      this.syncChatMessages();
      if (this.selectedChannelObj?.type === 'TEXT') this.loadSelectedChat();
    }
  }

  private syncViewModels(): void {
    const previousChannel = this.selectedChannelObj?.channelId;
    const previousArea = this.selectedAreaObj?.areaId;
    this.selectedAreaObj = this.areas.find((a: OopzArea): boolean => a.areaId === this.selectedAreaId);
    const channels = this.store.channelsByArea.get(this.selectedAreaId) ?? [];
    this.selectedChannelObj = channels.find((c: OopzVoiceChannel): boolean => c.channelId === this.selectedChannelId);
    const nextChannel = this.selectedChannelObj?.channelId;
    if (previousArea !== this.selectedAreaObj?.areaId || previousChannel !== nextChannel) {
      this.chatDrafts.saveDraft(channelDraftKey(previousArea ?? '', previousChannel ?? ''), this.chatDraft);
      this.chatDraft = this.chatDrafts.restoreDraft(channelDraftKey(this.selectedAreaId, nextChannel ?? ''));
      this.chatCursor = this.chatDraft.text.length;
      this.resetChatAttachments();
      this.chatInteraction++;
      this.chatLoadVersion++;
      this.loadingChat = false;
      this.resetChatTimeline();
    }

    const cards: ChannelCard[] = [];
    const darkFlag = this.isDark;
    for (const ch of channels) {
      const isText = ch.type === 'TEXT';
      const inThisRoom = !isText && this.isInCall() && this.callAreaId === this.selectedAreaId &&
        this.callChannelId === ch.channelId;
      let count = 0;
      const previews: ChannelMemberPreview[] = [];
      if (!isText) {
        const members = this.store.visibleVoiceMembers(ch.channelId, inThisRoom);
        for (const m of members) {
          const p = this.store.getPersonByUid(m.uid);
          previews.push({ uid: m.uid, name: p?.name || '成员', avatar: p?.avatar ?? '' });
        }
        if (inThisRoom && this.store.selfProfile !== undefined &&
          !previews.some((member: ChannelMemberPreview) => member.uid === this.store.selfProfile?.uid)) {
          const self = this.store.selfProfile;
          previews.push({ uid: self.uid, name: self.name, avatar: self.avatar });
        }
        count = inThisRoom ? Math.max(members.length, this.peers + 1) : members.length;
      }
      const card: ChannelCard = {
        channelId: ch.channelId,
        name: ch.name,
        group: ch.group,
        type: ch.type,
        isText: isText,
        maxMember: ch.maxMember,
        voiceQuality: ch.voiceQuality,
        onlineCount: count,
        members: previews,
        isSelected: ch.channelId === this.selectedChannelId,
        inCall: inThisRoom,
        isDark: darkFlag
      };
      cards.push(card);
    }
    this.channelCards = cards;
    this.syncRoomMembers();
    this.syncContinuationState();
  }

  private syncRoomMembers(): void {
    const chId = this.selectedChannelId;
    this.visibleMembersByPid.clear();
    if (chId.length === 0 || this.selectedChannelObj?.type === 'TEXT') {
      this.roomMembers = [];
      return;
    }
    const selfUid = this.store.session.getCred()?.personUid ?? '';
    const inThisCall = this.isInCall() && this.callAreaId === this.selectedAreaId && this.callChannelId === chId;
    const rawMembers = this.store.visibleVoiceMembers(chId, inThisCall);

    if (inThisCall && selfUid.length > 0 && !rawMembers.some((m: OopzChannelMember): boolean => m.uid === selfUid)) {
      rawMembers.push({
        uid: selfUid, enterTime: '', sort: 99, peopleLimit: 0, screenSharing: false, isBot: false
      });
    }

    const seenUids = new Set<string>();
    const nextModels: RoomMemberModel[] = [];
    const previousByUid = new Map<string, RoomMemberModel>();
    for (const model of this.roomMembers) previousByUid.set(model.uid, model);

    for (const m of rawMembers) {
      seenUids.add(m.uid);
      const person: OopzPersonInfo | undefined = this.store.getPersonByUid(m.uid) ??
        (m.uid === selfUid ? this.store.selfProfile : undefined);
      const pid = person !== undefined ? person.pid : 0;
      const isSelf = m.uid === selfUid;
      const audioState = inThisCall ? this.voice.getMemberAudio(pid, isSelf) : undefined;
      const expanded = this.expandedUids.has(m.uid);
      const name = person !== undefined ? person.name : m.uid.slice(0, 6);
      const avatar = person !== undefined ? person.avatar : '';

      const model = this.reuseOrCreateMember(previousByUid.get(m.uid), m.uid, pid, name, avatar, isSelf,
        audioState?.speaking ?? false, audioState?.muted ?? false, m.screenSharing,
        audioState?.volume ?? 100, audioState?.localMuted ?? false, expanded);
      nextModels.push(model);
      if (inThisCall && (isSelf || pid > 0)) this.visibleMembersByPid.set(isSelf ? 0 : pid, model);
    }

    if (inThisCall) {
      for (const pid of this.voice.getPeerPids()) {
        const person = this.store.getPersonByPid(pid);
        const synthUid = person !== undefined ? person.uid : `pid:${pid}`;
        if (seenUids.has(synthUid)) continue;
        seenUids.add(synthUid);
        const audioState = this.voice.getMemberAudio(pid, false);
        const expanded = this.expandedUids.has(synthUid);
        const name = person !== undefined ? person.name : `成员 ${pid}`;
        const avatar = person !== undefined ? person.avatar : '';
        const model = this.reuseOrCreateMember(previousByUid.get(synthUid), synthUid, pid, name, avatar, false,
          audioState.speaking, audioState.muted, false, audioState.volume, audioState.localMuted, expanded);
        nextModels.push(model);
        this.visibleMembersByPid.set(pid, model);
      }
    }

    const sameOrder = nextModels.length === this.roomMembers.length &&
      nextModels.every((m: RoomMemberModel, idx: number): boolean => m === this.roomMembers[idx]);
    if (!sameOrder) {
      this.roomMembers = nextModels;
    }
  }

  private reuseOrCreateMember(existing: RoomMemberModel | undefined, uid: string, pid: number, name: string,
    avatar: string, isSelf: boolean,
    speaking: boolean, muted: boolean, screenSharing: boolean, volume: number, localMuted: boolean,
    expanded: boolean): RoomMemberModel {
    if (existing !== undefined) {
      if (existing.pid !== pid) existing.pid = pid;
      if (existing.name !== name) existing.name = name;
      if (existing.avatar !== avatar) existing.avatar = avatar;
      if (existing.isSelf !== isSelf) existing.isSelf = isSelf;
      if (existing.speaking !== speaking) existing.speaking = speaking;
      if (existing.muted !== muted) existing.muted = muted;
      if (existing.screenSharing !== screenSharing) existing.screenSharing = screenSharing;
      if (existing.volume !== volume) existing.volume = volume;
      if (existing.localMuted !== localMuted) existing.localMuted = localMuted;
      if (existing.expanded !== expanded) existing.expanded = expanded;
      return existing;
    }
    return new RoomMemberModel(uid, pid, name, avatar, isSelf, speaking, muted, screenSharing,
      volume, localMuted, expanded);
  }

  private syncVoiceSession(snapshot: VoiceSessionSnapshot): void {
    const roomChanged = this.callAreaId !== snapshot.areaId || this.callChannelId !== snapshot.channelId;
    const refreshChannels = roomChanged || this.state !== snapshot.state || this.peers !== snapshot.peers;
    if (roomChanged) this.expandedUids.clear();
    if ((roomChanged || snapshot.state !== CallState.IDLE) && this.previewVideo !== undefined) {
      this.closeChatAction();
    }
    if (snapshot.state === CallState.IDLE && this.state !== CallState.IDLE) {
      this.showMicGain = false;
      this.mediaInputMenuOpen = false;
      if (snapshot.notice && snapshot.notice !== '正在切换语音频道') {
        try {
          this.getUIContext().getPromptAction().showToast(
            nativeToastOptions(snapshot.notice, this.isDark));
        } catch {
          // The system may have already closed the source window. Keep the inline notice below.
        }
      }
    }
    this.state = snapshot.state;
    this.callAreaId = snapshot.areaId;
    this.callChannelId = snapshot.channelId;
    this.callTitle = snapshot.title;
    this.peers = snapshot.peers;
    this.muted = snapshot.muted;
    this.speakerMuted = snapshot.speakerMuted;
    this.rates = snapshot.rates;
    this.routes = snapshot.routes;
    this.callNotice = snapshot.notice;
    if (refreshChannels) this.syncViewModels();
    else if (this.memberRevision !== snapshot.memberRevision && this.callAreaId === this.selectedAreaId &&
      this.callChannelId === this.selectedChannelId) this.syncRoomMembers();
    this.memberRevision = snapshot.memberRevision;
  }

  private async join(): Promise<void> {
    if (!this.readingRooms) await this.voice.join(this.selectedArea(), this.selectedChannel());
  }

  private async switchToSelectedRoom(): Promise<void> {
    if (!this.readingRooms) await this.voice.switchRoom(this.selectedArea(), this.selectedChannel());
  }

  private toggleMemberExpand(uid: string): void {
    const member = this.roomMembers.find((item: RoomMemberModel): boolean => item.uid === uid);
    if (member === undefined) return;
    if (this.expandedUids.has(uid)) this.expandedUids.delete(uid);
    else this.expandedUids.add(uid);
    member.expanded = this.expandedUids.has(uid);
  }

  @Builder
  private desktopUserButton(settings: boolean, compact: boolean = false) {
    Button({ type: ButtonType.Circle }) {
      if (!settings && this.selfAvatar.length > 0) {
        Image(this.selfAvatar).width(compact ? 24 : 30).height(compact ? 24 : 30).borderRadius(15).objectFit(ImageFit.Cover)
      } else {
        SymbolGlyph(settings ? $r('sys.symbol.gearshape') : $r('sys.symbol.person'))
          .fontSize(18)
          .fontColor([getTheme(this.isDark).textSecondary])
      }
    }
    .width(compact ? 28 : 36)
    .height(compact ? 28 : 36)
    .padding(0)
    .backgroundColor(this.desktopPane === (settings ? 'settings' : 'account')
      ? getTheme(this.isDark).accentSoft : Color.Transparent)
    .accessibilityText(settings ? '设置' : (this.selfName.length > 0 ? `我的，${this.selfName}` : '我的'))
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => {
      this.setAreaAdminOpen(false);
      this.mentionQuery = undefined;
      this.navigationRevision++;
      this.desktopPane = settings ? 'settings' : 'account';
    })
  }

  @Builder
  private discoveryEntry(compact: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph($r('sys.symbol.plus')).fontSize(compact ? 18 : 23)
        .fontColor([getTheme(this.isDark).accent])
    }.width(compact ? COMPACT_DISCOVERY_SIZE : DISCOVERY_ENTRY_SIZE)
      .height(compact ? COMPACT_DISCOVERY_SIZE : DISCOVERY_ENTRY_SIZE)
      .padding(0).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(this.mobilePane === 'discover' ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
      .accessibilityText(this.mobilePane === 'discover' && this.areas.length > 0 ? '返回浏览的域' : '发现或加入域')
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.toggleDiscovery(); })
  }

  @Builder
  private discoveryPanel() {
    DiscoveryPanel({
      subscriptions: this.areas, showTitle: this.isPc || this.layout.splitChannels,
      bottomInset: this.mobilePaneInset('discover'),
      onBackHandler: (handler: () => boolean) => { this.discoveryBack = handler; },
      onEnter: (area: DiscoveryArea): Promise<void> => this.enterDiscoveredArea(area)
    })
  }

  @Builder
  private mentionBadge(id: string) {
    if (this.areaMentions.has(id)) {
      Text((this.areaMentions.get(id) ?? 0) > 99 ? '@99+' : '@' + this.areaMentions.get(id))
        .fontSize(10).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).dangerText)
        .padding({ left: 4, right: 4 }).height(16).borderRadius(8)
        .backgroundColor(getTheme(this.isDark).dangerFill).hitTestBehavior(HitTestMode.None)
    }
  }

  private areaLabel(area: OopzArea): string {
    const selected = area.areaId === this.selectedAreaId && this.mobilePane !== 'discover';
    const count = this.areaMentions.get(area.areaId) ?? 0;
    return area.name + (selected ? '，当前域' : '') + (count > 0 ? `，${count} 条未读提及` : '');
  }

  @Builder
  private desktopDomainRail() {
    Column({ space: 6 }) {
      Scroll() {
        Column({ space: 6 }) {
          ForEach(this.areas, (area: OopzArea) => {
            Button({ type: ButtonType.Normal }) {
              Stack({ alignContent: Alignment.Center }) {
                Row()
                  .width(DESKTOP_DOMAIN_INDICATOR_WIDTH)
                  .height(DESKTOP_DOMAIN_INDICATOR_HEIGHT)
                  .borderRadius(2)
                  .backgroundColor(area.areaId === this.selectedAreaId && this.mobilePane !== 'discover' ?
                    getTheme(this.isDark).accent : Color.Transparent)
                  .position({
                    x: 0,
                    y: (DESKTOP_DOMAIN_RAIL_SLOT_HEIGHT - DESKTOP_DOMAIN_INDICATOR_HEIGHT) / 2
                  })
                  .hitTestBehavior(HitTestMode.None)
                Stack({ alignContent: Alignment.TopEnd }) {
                  Stack() {
                    Text(area.name.slice(0, 1).toUpperCase()).fontSize(15).fontColor(getTheme(this.isDark).accent)
                    if (area.avatar.length > 0) {
                      Image(area.avatar).width(DESKTOP_DOMAIN_AVATAR_SIZE).height(DESKTOP_DOMAIN_AVATAR_SIZE)
                        .objectFit(ImageFit.Cover)
                    }
                  }
                  .width(DESKTOP_DOMAIN_AVATAR_SIZE)
                  .height(DESKTOP_DOMAIN_AVATAR_SIZE)
                  .backgroundColor(getTheme(this.isDark).surfaceAlt)
                  .borderRadius(10)
                  .clip(true)
                  this.mentionBadge(area.areaId)
                }
                .width(DESKTOP_DOMAIN_AVATAR_SIZE)
                .height(DESKTOP_DOMAIN_AVATAR_SIZE)
              }
              .width('100%')
              .height('100%')
            }
            .width(DESKTOP_DOMAIN_RAIL_SLOT_WIDTH)
            .height(DESKTOP_DOMAIN_RAIL_SLOT_HEIGHT)
            .padding(0)
            .borderRadius(9)
            .backgroundColor(Color.Transparent)
            .accessibilityText(this.areaLabel(area))
            .hoverEffect(HoverEffect.Highlight)
            .onClick(() => { this.desktopPane = 'room'; this.selectArea(area.areaId, true); })
          }, (area: OopzArea) => `${area.areaId}-${area.areaId === this.selectedAreaId}`)
          this.discoveryEntry()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)

      this.desktopUserButton(false)
      this.desktopUserButton(true)
    }
    .width(this.layout.domainRailWidth)
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: this.layout.compactHeight ? 4 : 10, bottom: this.layout.compactHeight ? 4 : 12 })
    .backgroundColor(getTheme(this.isDark).rail)
    .border({ width: { right: 1 }, color: getTheme(this.isDark).borderSubtle })
  }

  private async inviteOthers(): Promise<void> {
    const area = this.selectedAreaObj;
    const cred = this.store.session.getCred();
    if (!cred || !area || this.generatingInvite || this.quittingArea) return;
    this.generatingInvite = true;
    try {
      const link = await this.store.session.generateInvite(area.areaId);
      if (!this.activePage || this.store.session.getCred() !== cred || this.selectedAreaId !== area.areaId) return;
      this.getUIContext().showAlertDialog(nativeDialogOptions(this.isDark, {
        title: '邀请其他人', message: '邀请加入「' + area.name + '」\n' + link,
        primaryButton: { value: '关闭', action: () => {} },
        secondaryButton: { value: '复制链接', action: () => {
          if (this.store.session.getCred() === cred) this.copyText(link);
        } }
      }));
    } catch (error) {
      if (this.activePage && this.store.session.getCred() === cred) {
        this.showChatError((error as Error).message || '暂时无法生成邀请链接');
      }
    } finally {
      this.generatingInvite = false;
    }
  }

  private confirmQuit(): void {
    const area = this.selectedAreaObj;
    const cred = this.store.session.getCred();
    if (!area || !cred || this.quittingArea) return;
    if (area.owner === cred.personUid || this.store.getAreaDetail(area.areaId)?.isOwner) {
      this.showChatError('域主无法直接退出域');
      return;
    }
    if (this.state !== CallState.IDLE && this.callAreaId === area.areaId) {
      this.showChatError('请先结束该域的语音通话');
      return;
    }
    this.getUIContext().showAlertDialog(nativeDialogOptions(this.isDark, {
      title: '退出域', message: '确认退出「' + area.name + '」？该域的草稿和未读记录将被清除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '退出域', fontColor: getTheme(this.isDark).dangerForeground, action: () => {
        if (this.activePage && this.store.session.getCred() === cred && this.selectedAreaId === area.areaId) {
          this.quitArea(area.areaId);
        }
      } }
    }));
  }

  private async quitArea(id: string): Promise<void> {
    const cred = this.store.session.getCred();
    if (!cred || this.quittingArea || (this.state !== CallState.IDLE && this.callAreaId === id)) return;
    this.quittingArea = true;
    const previous = this.areas.findIndex((item: OopzArea): boolean => item.areaId === id) - 1;
    try {
      await this.store.quitArea(id);
      if (!this.activePage || this.store.session.getCred() !== cred) return;
      this.areas = this.store.areas;
      this.areaMentions.delete(id);
      this.areaMentions = new Map<string, number>(this.areaMentions);
      this.unreadChatChannelIds = this.store.unreadChatChannels();
      this.chatDrafts.clearArea(id);
      this.channelOffsets.delete(id);
      if (this.selectedAreaId !== id) return;
      this.clearComposer();
      this.setAreaAdminOpen(false);
      this.selectedAreaId = '';
      this.selectedChannelId = '';
      this.canManageArea = false;
      this.readingRooms = false;
      this.syncViewModels();
      const next = this.areas[Math.max(0, previous)];
      if (next) {
        this.selectArea(next.areaId);
      } else {
        this.notice = '该账号没有已加入的域';
        this.setMobilePane('channels', false);
        this.openDiscovery();
      }
    } catch (error) {
      if (this.activePage && this.store.session.getCred() === cred) {
        this.showChatError((error as Error).message || '退出域失败，请重试');
      }
    } finally {
      this.quittingArea = false;
    }
  }

  @Builder
  private domainMenu() {
    Menu() {
      if (this.selectedAreaObj) {
        MenuItem({ content: '邀请其他人' }).onClick(() => {
          this.domainMenuOpen = false;
          this.inviteOthers();
        })
        MenuItem({ content: '退出域' }).onClick(() => {
          this.domainMenuOpen = false;
          this.confirmQuit();
        })
      }
      ForEach(this.layout.domainRailWidth === 0 && this.areas.length > 1 ? this.areas : [], (area: OopzArea) => {
        MenuItem({ content: area.name })
          .selected(area.areaId === this.selectedAreaId)
          .onClick(() => {
            this.domainMenuOpen = false;
            this.desktopPane = 'room';
            this.selectArea(area.areaId, true);
          })
      }, (area: OopzArea) => area.areaId)
    }
    .onKeyEvent((event: KeyEvent) => { this.handleWorkspaceKey(event); })
  }

  @Builder
  private channelContextMenu(channel: ChannelCard) {
    Menu() {
      MenuItem({ content: '打开频道' }).onClick(() => {
        this.channelMenuId = '';
        this.desktopPane = 'room';
        this.selectChannel(channel.channelId);
        if (this.layout.splitChannels) this.restoreChannelFocus(channel.channelId);
        else this.restoreFocus(DESKTOP_BACK_TO_CHANNELS_ID);
      })
      MenuItem({ content: '复制频道名称' }).onClick(() => {
        this.channelMenuId = '';
        this.restoreChannelFocus(channel.channelId);
        this.copyText(channel.name);
      })
    }
    .onKeyEvent((event: KeyEvent) => { this.handleWorkspaceKey(event); })
  }

  @Builder
  private desktopChannelRow(ch: ChannelCard) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        if (ch.isText) {
          Text('#').width(16).fontSize(15).fontColor(getTheme(this.isDark).textSecondary)
        } else {
          SymbolGlyph($r('sys.symbol.speaker')).fontSize(16).fontColor([getTheme(this.isDark).textSecondary])
        }
        Text(ch.name)
          .fontSize(13)
          .fontWeight(ch.isSelected ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (ch.inCall) {
          SymbolGlyph($r('sys.symbol.waveform')).fontSize(14).fontColor([getTheme(this.isDark).speaking])
        }
        if (this.hasUnreadChat(ch)) {
          Row().width(8).height(8).borderRadius(4).backgroundColor(getTheme(this.isDark).dangerFill)
        }
        if (ch.onlineCount > 0) {
          Text(String(ch.onlineCount)).fontSize(11).fontColor(getTheme(this.isDark).textSecondary)
        }
      }
      .width('100%')
      .padding({ left: 8, right: 8 })
    }
    .width('100%')
    .height(35)
    .padding(0)
    .id(CHANNEL_FOCUS_PREFIX + ch.channelId)
    .borderRadius(7)
    .backgroundColor(ch.isSelected ? getTheme(this.isDark).accentSoft : Color.Transparent)
    .accessibilityText(`${ch.name}${ch.inCall ? '，通话中' : ''}${ch.isSelected ? '，正在浏览' : ''}` +
      (this.hasUnreadChat(ch) ? '，有未读消息' : ''))
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => { this.desktopPane = 'room'; this.selectChannel(ch.channelId); })
    .onMouse((event: MouseEvent) => {
      if (event.button === MouseButton.Right && event.action === MouseAction.Release) {
        this.channelMenuId = ch.channelId;
        event.stopPropagation();
      }
    })
    .onKeyEvent((event: KeyEvent) => {
      if (isContextMenuKey(event)) {
        this.channelMenuId = ch.channelId;
        event.stopPropagation();
      }
    })
    .bindContextMenu(this.channelMenuId === ch.channelId, this.channelContextMenu(ch),
      nativeMenuOptions(this.isDark, () => {
        if (this.channelMenuId === ch.channelId) this.channelMenuId = '';
      }))
  }

  private closeAreaAdmin(): void {
    this.setAreaAdminOpen(false);
    this.adminBack = undefined;
    if (this.isPc && !this.layout.splitChannels && this.selectedChannelObj !== undefined) this.setMobilePane('room');
  }

  @Builder
  private adminEntry() {
    Button('域管理').fontSize(13).height(34).padding({ left: 10, right: 10 })
      .fontColor(getTheme(this.isDark).accent).backgroundColor(getTheme(this.isDark).accentSoft)
      .onClick(() => {
        if (!this.canManageArea || this.areaAdminOpen) return;
        if (!this.isPc) this.rememberChannelPosition();
        this.desktopPane = 'room';
        this.adminBack = undefined;
        this.setAreaAdminOpen(true);
      })
  }

  @Builder
  private adminPanel() {
    AreaAdminPanel({
      areaId: this.selectedAreaId,
      areaName: this.selectedAreaObj?.name ?? '',
      isDesktop: this.isPc,
      revision: this.adminRevision,
      onBackHandler: (handler: () => void) => { this.adminBack = handler; },
      onStructureChanged: (areaId: string) => { this.syncAdminChannels(areaId); },
      onClose: () => { this.closeAreaAdmin(); }
    }).padding({ bottom: this.isPc ? 0 : this.safeArea.contentBottom,
      left: this.isPc ? 0 : this.safeArea.contentLeft, right: this.isPc ? 0 : this.safeArea.contentRight })
  }

  @Builder
  private areaTitle() {
    if (!this.selectedAreaObj && this.areas.length === 0) {
      Text('频道')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(getTheme(this.isDark).text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 5, right: 5, top: 7, bottom: 5 })
    } else {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 6 }) {
          Text(this.selectedAreaObj?.name ?? '选择域')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(getTheme(this.isDark).text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(13).fontColor([getTheme(this.isDark).textMuted])
        }
        .width('100%')
        .padding({ left: 5, right: 5 })
      }
      .width('100%')
      .height(34)
      .padding(0)
      .id(AREA_SWITCHER_ID)
      .borderRadius(7)
      .backgroundColor(Color.Transparent)
      .accessibilityText(`${this.selectedAreaObj?.name ?? '频道'}，域操作与切换`)
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.domainMenuOpen = !this.domainMenuOpen; })
      .bindMenu(this.domainMenuOpen, this.domainMenu,
        nativeMenuOptions(this.isDark, () => { this.domainMenuOpen = false; }))
    }
  }

  @Builder
  private loadingChannels() {
    Row({ space: 8 }) {
      LoadingProgress()
        .width(16)
        .height(16)
        .color(getTheme(this.isDark).accent)
        .accessibilityLevel('no')
      Text('正在加载频道…').fontSize(13).fontColor(getTheme(this.isDark).textMuted)
    }
    .padding(8)
  }

  @Builder
  private desktopChannelPane() {
    Column({ space: this.layout.compactHeight ? 2 : 8 }) {
      Row({ space: 4 }) {
        Column() { this.areaTitle() }
          .alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.canManageArea) { this.adminEntry() }
      }.width('100%')
      if (this.channelCards.length === 0 && this.readingRooms) {
        this.loadingChannels()
      } else if (this.channelCards.length === 0) {
        Text(this.notice || '暂无可浏览的频道')
          .fontSize(12)
          .fontColor(getTheme(this.isDark).textMuted)
          .padding(5)
      } else {
        Scroll(this.channelScroller) {
          Column({ space: 2 }) {
            ForEach(this.desktopChannelItems(), (item: ChannelListItem) => {
              if (item.channel !== undefined) {
                this.desktopChannelRow(item.channel)
              } else {
                Text(item.label)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(getTheme(this.isDark).textMuted)
                  .padding({ left: 6, top: 9, bottom: 4 })
              }
            }, (item: ChannelListItem) => item.key)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.TopStart)
        .onAppear(() => { this.restoreChannelPosition(); })
        .onScrollStop(() => { this.rememberChannelPosition(); })
      }
      if (!this.layout.splitChannels) {
        if (this.channelCards.length === 0) { Blank() }
        this.discoveryEntry(true)
      }
    }
    .height('100%')
    .width('100%')
    .padding({ left: 8, right: 8, top: this.layout.compactHeight ? 3 : 8,
      bottom: this.layout.compactHeight ? 4 : 10 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(getTheme(this.isDark).canvasTint)
  }

  @Builder
  private returnToCallButton(label: string, dock: boolean) {
    Button({ type: dock ? ButtonType.Normal : ButtonType.Capsule }) {
      Row({ space: 5 }) {
        Circle().width(6).height(6)
          .fill(this.state === CallState.CONNECTED ? getTheme(this.isDark).speaking : getTheme(this.isDark).warn)
        Text(label)
          .fontSize(12)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(dock || this.isPc ? 1 : 0)
        if (dock) {
          Text(this.callStateText()).fontSize(11).fontColor(getTheme(this.isDark).textMuted).maxLines(1)
        }
      }
      .width(this.isPc ? '100%' : undefined)
    }
    .width(dock ? '100%' : undefined)
    .layoutWeight(this.isPc && !dock ? 1 : 0)
    .constraintSize({ maxWidth: this.isPc && !dock ? 104 : '100%' })
    .height(dock && !this.layout.compactHeight ? 30 : 26)
    .padding({ left: 6, right: 6 })
    .backgroundColor(dock ? Color.Transparent : getTheme(this.isDark).surfaceAlt)
    .accessibilityText('返回当前通话，' + (this.activeCallName || this.callTitle) + '，' + this.callStateText())
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => { this.jumpToActiveRoom(); })
  }

  @Builder
  private callActions(compact: boolean, dock: boolean = false) {
    VoiceCallControls({
      compact: compact, dock: dock, state: this.state, muted: this.muted, speakerMuted: this.speakerMuted, routes: this.routes,
      showMicGain: $showMicGain, mediaInputMenuOpen: $mediaInputMenuOpen
    })
  }

  private onMediaInputMenuChange(): void {
    this.store.setGripInteractionActive('voice-input-menu', this.mediaInputMenuOpen);
    if (!this.mediaInputMenuOpen) this.voice.refreshRoute();
  }

  @Builder
  private microphoneGainPanel() {
    VoiceGainSlider({
      label: '麦克风发送音量',
      value: this.micGain,
      max: MAX_MIC_GAIN,
      isDark: this.isDark,
      onGainChange: (gain: number, commit: boolean) => {
        this.store.setMicGain(this.getAbilityContext(), gain, commit);
      }
    })
  }

  @Builder
  private sidebarVoiceDock() {
    Column({ space: 2 }) {
      if (this.showMicGain) {
        this.microphoneGainPanel()
      }
      this.returnToCallButton(this.activeCallName || this.callTitle || '语音频道', true)
      this.callActions(true, true)
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 3, bottom: this.layout.compactHeight ? 3 : 6 })
    .border({ width: { top: 1 }, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private desktopHeaderActions() {
    if (!this.layout.splitChannels) {
      if (this.isInCall()) {
        Row({ space: 2 }) {
          this.returnToCallButton(this.activeCallName || this.callTitle || '通话中', false)
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.muted ? $r('sys.symbol.mic_slash') : $r('sys.symbol.mic'))
              .fontSize(15)
              .fontColor([this.muted ? getTheme(this.isDark).accent : getTheme(this.isDark).text])
          }
          .width(28)
          .height(28)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .accessibilityText(this.muted ? '打开麦克风' : '关闭麦克风')
          .enabled(this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING)
          .hoverEffect(HoverEffect.Highlight)
          .onClick(() => { this.voice.toggleMicrophone(); })
          Blank()
        }
        .layoutWeight(1)
      }
      this.desktopUserButton(false, true)
      this.desktopUserButton(true, true)
    }
  }

  private showsMobileCallCapsule(pane: MobilePane): boolean {
    return this.isInCall() && (pane !== 'room' || !this.isViewingActiveRoom());
  }

  @Builder
  private headerBar($$: MobileShellView) {
    Row({ space: 9 }) {
      if (($$.pane === 'room' || ($$.pane === 'discover' && this.areas.length > 0)) && !this.layout.splitChannels) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(17).fontColor([getTheme(this.isDark).text])
        }
        .width(40)
        .height(40)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .accessibilityText($$.pane === 'discover' ? '返回浏览的域' : '返回频道列表')
        .onClick(() => { this.backToParent(); })
      }
      if ($$.pane === 'discover' && !this.layout.splitChannels) {
        Text('发现域').layoutWeight(1).fontSize(18).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).text)
      } else if (($$.pane === 'channels' || this.layout.splitChannels) && this.areas.length > 0) {
        Column() { this.areaTitle() }.layoutWeight(1)
      } else {
        Text($$.pane === 'room' && !this.layout.splitChannels
          ? (this.selectedChannelObj?.name ?? '频道')
          : (this.selectedAreaObj?.name ?? '频道'))
          .layoutWeight(1)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.showsMobileCallCapsule($$.pane)) {
        this.returnToCallButton('通话中', false)
      }
      if (this.canManageArea && ($$.pane === 'channels' || this.layout.splitChannels)) { this.adminEntry() }
    }
    .width('100%')
    .height(50)
    .padding({
      left: this.safeArea.contentLeft + ($$.pane === 'channels' &&
        (!this.layout.splitChannels || this.layout.domainRailWidth > 0)
        ? MOBILE_DOMAIN_RAIL_WIDTH + MOBILE_CHANNEL_PADDING + MOBILE_DOMAIN_TITLE_INDENT : 12),
      right: 10 + this.safeArea.contentRight,
      top: 6,
      bottom: 6
    })
    .backgroundColor(getTheme(this.isDark).bg)
  }

  @Builder
  private mobileDomainRail($$: MobileShellView) {
    Column() {
      Scroll() {
        Column({ space: 8 }) {
          ForEach(this.areas, (area: OopzArea) => {
            Button({ type: ButtonType.Normal }) {
              Stack({ alignContent: Alignment.TopEnd }) {
                if (area.avatar.length > 0) {
                  Image(area.avatar).width(MOBILE_DOMAIN_AVATAR_SIZE).height(MOBILE_DOMAIN_AVATAR_SIZE)
                    .borderRadius(AppSpacing.radiusSm).clip(true).objectFit(ImageFit.Cover)
                } else {
                  Text(area.name.slice(0, 1))
                    .width(MOBILE_DOMAIN_AVATAR_SIZE).height(MOBILE_DOMAIN_AVATAR_SIZE)
                    .textAlign(TextAlign.Center)
                    .fontSize(17)
                    .fontColor(getTheme(this.isDark).text)
                    .backgroundColor(getTheme(this.isDark).surfaceAlt)
                    .borderRadius(AppSpacing.radiusSm)
                }
                this.mentionBadge(area.areaId)
              }
              .width(MOBILE_DOMAIN_AVATAR_SIZE)
              .height(MOBILE_DOMAIN_AVATAR_SIZE)
            }
            .width(MOBILE_DOMAIN_RAIL_SLOT_SIZE)
            .height(MOBILE_DOMAIN_RAIL_SLOT_SIZE)
            .padding(0)
            .backgroundColor(Color.Transparent)
            .border({ width: 1.5, color: area.areaId === this.selectedAreaId && this.mobilePane !== 'discover' ?
              getTheme(this.isDark).accent : Color.Transparent, radius: AppSpacing.radiusSm + 3 })
            .accessibilityText(this.areaLabel(area))
            .hoverEffect(HoverEffect.Highlight)
            .onClick(() => { this.selectArea(area.areaId); })
          }, (area: OopzArea) => area.areaId)
          this.discoveryEntry()
        }.width('100%').alignItems(HorizontalAlign.Center)
          .padding({ bottom: this.mobilePaneInset($$.pane, true) + 10 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 8 })
    .width(MOBILE_DOMAIN_RAIL_WIDTH)
    .height('100%')
  }

  private toggleChannelMembers(channelId: string): void {
    this.expandedChannels = this.expandedChannels.includes(channelId)
      ? this.expandedChannels.filter((id: string) => id !== channelId)
      : this.expandedChannels.concat([channelId]);
  }

  private rememberChannelPosition(): void {
    if (this.selectedAreaId.length === 0) return;
    try {
      this.channelOffsets.set(this.selectedAreaId, this.channelScroller.currentOffset().yOffset);
    } catch {
      // The list may already have left the view.
    }
  }

  private restoreChannelPosition(): void {
    const areaId = this.selectedAreaId;
    const yOffset = this.channelOffsets.get(areaId) ?? 0;
    setTimeout(() => {
      if (!this.activePage || this.selectedAreaId !== areaId) return;
      try {
        this.channelScroller.scrollTo({ xOffset: 0, yOffset: yOffset, animation: false });
      } catch {
        // The list has not appeared on this layout.
      }
    }, 0);
  }

  @Builder
  private mobileChannelRow(channel: ChannelCard) {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          SymbolGlyph(channel.isText ? $r('sys.symbol.message') : $r('sys.symbol.mic'))
            .fontSize(17)
            .fontColor([channel.inCall ? getTheme(this.isDark).accent : getTheme(this.isDark).textSecondary])
          Text(channel.name)
            .layoutWeight(1)
            .fontSize(14)
            .fontWeight(channel.inCall ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(getTheme(this.isDark).text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (!channel.isText) {
            Text(channel.maxMember > 0 ? channel.onlineCount + '/' + channel.maxMember : String(channel.onlineCount))
              .fontSize(11)
              .fontColor(getTheme(this.isDark).textMuted)
          } else if (this.hasUnreadChat(channel)) {
            Row().width(8).height(8).borderRadius(4).backgroundColor(getTheme(this.isDark).dangerFill)
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .height(40)
      .padding({ left: 8, right: 6 })
      .id(CHANNEL_FOCUS_PREFIX + channel.channelId)
      .borderRadius(AppSpacing.radiusSm)
      .backgroundColor(Color.Transparent)
      .accessibilityText(channel.name + (this.hasUnreadChat(channel) ? '，有未读消息' : ''))
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.selectChannel(channel.channelId); })
      if (!channel.isText && channel.members.length > 0) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.expandedChannels.includes(channel.channelId) ? $r('sys.symbol.chevron_up') :
            $r('sys.symbol.chevron_down')).fontSize(12).fontColor([getTheme(this.isDark).textSecondary])
        }
        .width(36)
        .height(40)
        .padding(0)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.expandedChannels.includes(channel.channelId) ? '收起 ' + channel.name + ' 的成员' :
          '展开 ' + channel.name + ' 的成员')
        .onClick(() => { this.toggleChannelMembers(channel.channelId); })
      }
    }
    .width('100%')
    .borderRadius(AppSpacing.radiusSm)
    .backgroundColor(channel.inCall || (this.mobilePane === 'room' && channel.isSelected)
      ? getTheme(this.isDark).accentSoft : Color.Transparent)

    if (this.expandedChannels.includes(channel.channelId) && channel.members.length > 0) {
      Column({ space: 4 }) {
        ForEach(channel.members, (member: ChannelMemberPreview) => {
          Row({ space: 8 }) {
            if (member.avatar.length > 0) {
              Image(member.avatar).width(24).height(24).borderRadius(12).objectFit(ImageFit.Cover)
            } else {
              SymbolGlyph($r('sys.symbol.person')).fontSize(24)
                .fontColor([getTheme(this.isDark).textMuted])
            }
            Text(member.name).fontSize(12).fontColor(getTheme(this.isDark).textSecondary)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .height(29)
        }, (member: ChannelMemberPreview) => member.uid + member.name + member.avatar)
      }
      .width('100%')
      .padding({ left: 25, right: 6, bottom: 4 })
    }
  }

  @Builder
  private mobileChannelBrowser($$: MobileShellView) {
    Scroll(this.channelScroller) {
      Column({ space: 3 }) {
        if ((this.selectedAreaObj?.banner ?? '').length > 0) {
          Image(this.selectedAreaObj?.banner ?? '')
            .width('100%')
            .aspectRatio(1.78)
            .constraintSize({ maxHeight: 188 })
            .objectFit(ImageFit.Cover)
            .borderRadius(AppSpacing.radius)
            .clip(true)
            .margin({ bottom: 5 })
            .accessibilityText('域封面')
        }
        ForEach(this.desktopChannelItems(), (item: ChannelListItem) => {
          if (item.channel === undefined) {
            Text(item.label)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(getTheme(this.isDark).textSecondary)
              .padding({ left: 8, top: 10, bottom: 2 })
              .maxLines(1)
          } else {
            this.mobileChannelRow(item.channel)
          }
        }, (item: ChannelListItem) => item.key)
        if (this.channelCards.length === 0 && this.readingRooms) {
          this.loadingChannels()
        } else if (this.channelCards.length === 0) {
          Text(this.notice || '暂无频道')
            .fontSize(13)
            .fontColor(getTheme(this.isDark).textMuted)
            .padding(10)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({
        left: MOBILE_CHANNEL_PADDING, right: MOBILE_CHANNEL_PADDING, top: 8,
        bottom: this.mobilePaneInset($$.pane, true) + (this.layout.splitChannels && this.layout.domainRailWidth === 0 ?
          COMPACT_DISCOVERY_SIZE + 2 * COMPACT_DISCOVERY_GAP : 12)
      })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
    .onAppear(() => { this.restoreChannelPosition(); })
    .onScrollStop(() => { this.rememberChannelPosition(); })
  }

  @Builder
  private mobileChannels($$: MobileShellView) {
    Row() {
      if (!this.layout.splitChannels || this.layout.domainRailWidth > 0) {
        this.mobileDomainRail({ pane: $$.pane })
      }
      Stack({ alignContent: Alignment.Bottom }) {
        this.mobileChannelBrowser({ pane: $$.pane })
        if (this.layout.splitChannels && this.layout.domainRailWidth === 0) {
          Row() { this.discoveryEntry(true) }
            .margin({ bottom: this.mobilePaneInset($$.pane, true) + COMPACT_DISCOVERY_GAP })
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .layoutWeight(1)
      .height('100%')
      .backgroundColor(this.layout.splitChannels ? getTheme(this.isDark).canvasTint : Color.Transparent)
      .border({ width: { right: this.layout.splitChannels ? 1 : 0 }, color: getTheme(this.isDark).borderSubtle })
    }
    .width(this.layout.splitChannels ? this.layout.domainRailWidth + this.layout.channelPaneWidth : '100%')
    .height('100%')
  }

  @Builder
  private domainHome() {
    Column({ space: 12 }) {
      if ((this.selectedAreaObj?.avatar ?? '').length > 0) {
        Image(this.selectedAreaObj?.avatar ?? '').width(62).height(62).borderRadius(AppSpacing.radius)
          .objectFit(ImageFit.Cover)
      }
      Text(this.selectedAreaObj?.name ?? '域主页').fontSize(21).fontWeight(FontWeight.Bold)
        .fontColor(getTheme(this.isDark).text).maxLines(2)
      Text(this.channelCards.length + ' 个频道').fontSize(13).fontColor(getTheme(this.isDark).textSecondary)
    }
    .width('100%')
    .height('100%')
    .padding({ top: 24, left: 24, right: 24, bottom: this.mobilePaneInset('channels') + 24 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private chatChannelHeader() {
    Row({ space: 10 }) {
      if (!this.layout.compactChat) {
        Column() {
          Text('#').fontSize(16).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).accent)
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .backgroundColor(getTheme(this.isDark).accentSoft)
        .justifyContent(FlexAlign.Center)
      }

      Column({ space: 2 }) {
        Text(this.selectedChannelObj?.name ?? '')
          .fontSize(this.layout.compactChat ? 14 : 17)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (!this.layout.compactChat) {
          Text(`${this.selectedAreaObj?.name ?? ''} · 文字聊天区`)
            .fontSize(11)
            .fontColor(getTheme(this.isDark).textMuted)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (!this.narrowChatTools()) { this.mentionTool() }
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(17)
          .fontColor([this.chatSearchOpen ? getTheme(this.isDark).accent : getTheme(this.isDark).textSecondary])
      }
      .width(34)
      .height(30)
      .padding(0)
      .borderRadius(10)
      .backgroundColor(this.chatSearchOpen ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
      .accessibilityText(this.chatSearchOpen ? '关闭消息搜索' : '搜索当前频道消息')
      .onClick(() => { this.toggleChatSearch(); })

      Button(this.loadingChat ? '加载中…' : '加载更早')
        .height(30)
        .padding({ left: 10, right: 10 })
        .fontSize(11)
        .borderRadius(10)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .fontColor(getTheme(this.isDark).textSecondary)
        .enabled(!this.loadingChat)
        .onClick(() => { this.loadOlderMessages(); })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: this.layout.compactChat ? 2 : 10, bottom: this.layout.compactChat ? 2 : 10 })
    .borderRadius(16)
    .backgroundColor(getTheme(this.isDark).surface)
    .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private chatSearchPanel() {
    Row({ space: 6 }) {
      TextInput({ placeholder: '搜索当前已加载消息', text: this.chatSearchQuery })
        .id('chat-search-input')
        .layoutWeight(1)
        .height(this.layout.compactChat ? 34 : 38)
        .fontSize(13)
        .borderRadius(10)
        .fontColor(getTheme(this.isDark).text)
        .placeholderColor(getTheme(this.isDark).textMuted)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .enterKeyType(EnterKeyType.Search)
        .onChange((value: string) => {
          this.chatSearchQuery = value;
          this.refreshChatSearch();
        })
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([getTheme(this.isDark).textSecondary])
      }
      .width(34)
      .height(34)
      .padding(0)
      .borderRadius(10)
      .backgroundColor(getTheme(this.isDark).surfaceAlt)
      .accessibilityText('关闭消息搜索')
      .onClick(() => { this.closeChatSearch(); })
    }
    .width('100%')
    .padding({ left: 10, right: 6, top: 4, bottom: 4 })
    .borderRadius(14)
    .backgroundColor(getTheme(this.isDark).surface)
    .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private chatSearchMatches() {
    if (this.chatSearchQuery.trim().length > 0) {
      if (this.chatSearchResults.length === 0) {
        Text('未在当前已加载消息中找到匹配内容')
          .width('100%')
          .fontSize(12)
          .fontColor(getTheme(this.isDark).textMuted)
          .padding({ left: 10, top: 2, bottom: 4 })
      } else {
        List({ space: 2 }) {
          ForEach(this.chatSearchResults, (item: ChatSearchItem, index: number) => {
            ListItem() {
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(item.senderName)
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(getTheme(this.isDark).text)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (item.timeText.length > 0) {
                    Text(item.timeText)
                      .fontSize(11)
                      .fontColor(getTheme(this.isDark).textMuted)
                  }
                }
                .width('100%')
                Text(item.excerpt)
                  .fontSize(13)
                  .fontColor(getTheme(this.isDark).textSecondary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .borderRadius(8)
              .backgroundColor(getTheme(this.isDark).surfaceAlt)
              .alignItems(HorizontalAlign.Start)
              .accessibilityText(`跳转到${item.senderName}的消息：${item.excerpt}`)
              .onClick(() => { this.jumpToSearchResult(item); })
            }
          }, (item: ChatSearchItem, index: number) => `${item.messageId}/${index}`)
        }
        .width('100%')
        .constraintSize({ maxHeight: this.layout.compactHeight ? '50%' : 190 })
        .scrollBar(BarState.Off)
      }
    }
  }

  @Builder
  private chatReplyDraft() {
    if (this.chatReply !== undefined) {
      ChatReferenceStrip({
        reference: chatReferenceView(this.chatReply, this.store.isChatMessageRecalled(this.selectedChannelId,
          this.chatReply.messageId), (uid: string): OopzPersonInfo | undefined => this.chatPerson(uid)),
        isDark: this.isDark, inComposer: true, canRemove: !this.sendingChat,
        onRemove: () => { this.cancelChatReply(); }
      })
    }
  }

  private cancelChatReply(): void {
    this.chatReply = undefined;
    this.notice = '';
  }

  @Builder
  private chatImageDraft() {
    if (this.chatImage !== undefined) {
      Row({ space: this.layout.compactChat ? 4 : 8 }) {
        Image(this.chatImage.previewUri)
          .width(this.layout.compactChat ? 30 : 46).height(this.layout.compactChat ? 30 : 46)
          .borderRadius(6).objectFit(ImageFit.Contain).draggable(false).accessibilityText('待发送图片预览')
        Text(this.chatImage.name).layoutWeight(1).fontSize(13).maxLines(1)
          .fontColor(getTheme(this.isDark).text).textOverflow({ overflow: TextOverflow.Ellipsis })
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([getTheme(this.isDark).textSecondary])
        }
        .width(34).height(34).padding(0).backgroundColor(Color.Transparent).accessibilityText('移除图片')
        .enabled(!this.sendingChat).onClick(() => { this.clearChatImage(); this.notice = ''; })
      }.width('100%').padding(6).borderRadius(8).backgroundColor(getTheme(this.isDark).surfaceAlt)
    }
  }

  @Builder
  private chatImageTools() {
    PasteButton({ icon: PasteIconStyle.LINES, buttonType: ButtonType.Normal })
      .width(this.layout.compactChat ? 38 : 46).height(42).padding(0).borderRadius(12)
      .backgroundColor(getTheme(this.isDark).surfaceAlt)
      .iconColor(getTheme(this.isDark).text)
      .iconSize(this.layout.compactChat ? 20 : 21)
      .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
        if (result === PasteButtonOnClickResult.SUCCESS) {
          this.pasteChatImageFromClipboard();
        } else {
          this.notice = '无法读取剪贴板，请使用图片按钮选择图片';
        }
      })

    Button({ type: ButtonType.Normal }) {
      if (this.pickingChatImage) {
        LoadingProgress().width(20).height(20).color(getTheme(this.isDark).accent)
      } else {
        SymbolGlyph($r('sys.symbol.picture')).fontSize(21).fontColor([getTheme(this.isDark).text])
      }
    }
    .width(this.layout.compactChat ? 36 : 46).height(42).padding(0).borderRadius(12)
    .backgroundColor(getTheme(this.isDark).surfaceAlt)
    .accessibilityText(this.pickingChatImage ? '正在选择图片' : '选择图片')
    .enabled(!this.sendingChat && !this.pickingChatImage)
    .onClick(() => { this.chooseChatImage(); })
  }

  @Builder
  private chatEmojiTool() {
    ChatEmojiPicker({
      isDark: this.isDark,
      isOpen: $emojiPickerOpen,
      fontReady: this.oopzEmojiFontReady,
      fontLoading: this.oopzEmojiFontLoading,
      compactPalette: this.layout.compactChat,
      onPick: (emoji: string) => {
        const text = this.chatDraft.text + emoji;
        this.updateComposer(text, text.length);
      },
      onOpenChange: (open: boolean) => {
        this.store.setGripInteractionActive('voice-emoji', open);
        if (open) {
          this.mentionQuery = undefined;
          this.loadOopzEmojiFont();
        }
      }
    })
  }

  @Builder
  private mentionTool() {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph($r('sys.symbol.at')).fontSize(20).fontColor([getTheme(this.isDark).text])
    }.width(36).height(this.layout.compactComposer ? 42 : 30).padding(0).borderRadius(12)
      .backgroundColor(getTheme(this.isDark).surfaceAlt)
      .accessibilityText('提及成员').onClick(() => { this.openMentionTool(); })
  }

  @Builder
  private chatActionTool(role: boolean) {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph(role ? $r('sys.symbol.person') : $r('sys.symbol.gift'))
        .fontSize(AppFont.icon).fontColor([getTheme(this.isDark).text])
    }.width(this.layout.compactChat ? 36 : 46).height(42).padding(0).borderRadius(AppSpacing.radiusSm)
      .backgroundColor(getTheme(this.isDark).surfaceAlt)
      .accessibilityText(role ? '自动发放身份组' : '发起抽奖')
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => { this.openChatRobot(role); })
  }

  private narrowChatTools(): boolean {
    return this.layout.compactComposer || this.safeArea.contentWidth - this.layout.domainRailWidth -
      this.layout.channelPaneWidth < 420;
  }

  @Builder
  private chatHistory() {
    Column({ space: this.layout.compactChat ? 4 : 10 }) {
      if (this.chatSearchOpen) {
        this.chatSearchMatches()
      }
      Stack({ alignContent: Alignment.BottomStart }) {
        ChatTimeline({
          notice: $notice,
          messages: this.chatMessages, scroller: this.chatScroller, count: this.chatMessageCount,
          loading: this.loadingChat, atEnd: this.chatAtEnd,
          initialIndex: this.followChatEnd ? Math.max(0, this.chatMessageCount - 1) : this.chatFirstVisible,
          onListAppear: () => { this.attachChatLayoutObserver(); },
          onListDisappear: () => { this.detachChatLayoutObserver(); },
          onRangeChange: (first: number, last: number) => {
            this.chatFirstVisible = first;
            this.chatLastVisible = last;
            this.updateChatEnd();
          },
          onUserScroll: () => {
            if (this.hasChatAction()) return;
            this.chatInteraction++;
            this.followChatEnd = false;
            this.historyAnchor = undefined;
          },
          onScroll: (offset: number) => {
            this.updateChatEnd();
            if (offset !== 0 && this.chatAtEnd && !this.hasChatAction() && this.historyAnchor === undefined) {
              this.followChatEnd = true;
            }
          },
          onHistory: () => { this.loadOlderMessages(true); },
          onJumpToEnd: () => { this.jumpToChatEnd(); },
          onMessageMenu: (item: ChatMessageItem, x: number, y: number) => { this.openMessageMenu(item, x, y); },
          onPreview: (item: ChatMessageItem, attachment: OopzChatAttachment) => { this.openChatAttachment(item, attachment); },
          onSaveAttachment: (item: ChatMessageItem, attachment: OopzChatAttachment) => {
            this.transferChatAttachment(item, attachment, true);
          },
          onReactionTap: (item: ChatMessageItem, reaction: ChatReactionView) => {
            this.reactToMessageCapsule(item, reaction);
          }
        }).width('100%').height('100%')
        if (this.mentionQuery !== undefined) {
          ChatMentionPicker({
            areaId: this.selectedAreaId, channelId: this.selectedChannelId, query: this.mentionQuery,
            onPick: (member: MentionCandidate, confirmed: boolean) => { this.insertCandidate(member, confirmed); },
            onClose: () => { this.mentionQuery = undefined; }
          })
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').layoutWeight(1).clip(true)
  }

  @Builder
  private textChatPane() {
    Column({ space: this.layout.compactChat ? 4 : 10 }) {
      if (!this.layout.compactChat || (this.isPc && !this.layout.hideChatNavigation)) {
        this.chatChannelHeader()
      }
      if (this.chatSearchOpen) {
        this.chatSearchPanel()
      }
      // Search matches and messages share the space left by the composer and its tools.
      this.chatHistory()
      if (this.isPc && this.notice.length > 0) {
        Text(this.notice).fontSize(12).fontColor(getTheme(this.isDark).warn)
          .maxLines(this.layout.compactChat ? 1 : 3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      if (this.layout.compactChat && this.chatReply !== undefined && this.chatImage !== undefined) {
        Row({ space: 6 }) {
          Column() { this.chatReplyDraft() }.layoutWeight(1)
          Column() { this.chatImageDraft() }.layoutWeight(1)
        }.width('100%')
      } else {
        this.chatReplyDraft()
        this.chatImageDraft()
      }

      if (this.chatToolsOpen) {
        Scroll() {
          Row({ space: AppSpacing.sm }) {
            if (this.narrowChatTools()) {
              this.chatImageTools()
              this.chatEmojiTool()
              this.mentionTool()
            }
            this.chatActionTool(true)
            this.chatActionTool(false)
          }.padding({ left: AppSpacing.sm, right: AppSpacing.sm })
        }
        .width('100%').height(42).align(Alignment.Start)
        .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      }

      Row({ space: this.layout.compactComposer || this.layout.compactChat ? 4 : 8 }) {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph(this.chatToolsOpen ? $r('sys.symbol.xmark') : $r('sys.symbol.plus'))
            .fontSize(AppFont.icon).fontColor([getTheme(this.isDark).text])
        }
        .width(42).height(42).padding(0).borderRadius(AppSpacing.radiusSm)
        .backgroundColor(this.chatToolsOpen ? getTheme(this.isDark).accentSoft : getTheme(this.isDark).surfaceAlt)
        .accessibilityText(this.chatToolsOpen ? '收起聊天工具' : '展开聊天工具')
        .onClick(() => {
          this.mentionQuery = undefined;
          this.emojiPickerOpen = false;
          this.chatToolsOpen = !this.chatToolsOpen;
        })
        if (!this.narrowChatTools()) {
          this.chatImageTools()
        }

        TextInput({
          placeholder: this.layout.compactComposer ? '发消息…' : `发消息到 #${this.selectedChannelObj?.name ?? '频道'}`,
          text: this.chatDraft.text
        })
          .id(CHAT_COMPOSER_ID)
          .maxLength(CHAT_INPUT_LIMIT)
          .caretPosition(this.chatCursor)
          .layoutWeight(1)
          .height(42)
          .borderRadius(14)
          .fontColor(getTheme(this.isDark).text)
          .fontFamily(this.oopzEmojiFontReady && /[\u{103200}-\u{10320f}]/u.test(this.chatDraft.text)
            ? OOPZ_EMOJI_FONT_FAMILY + ',sans-serif' : undefined)
          .placeholderColor(getTheme(this.isDark).textMuted)
          .backgroundColor(getTheme(this.isDark).surfaceAlt)
          .enterKeyType(EnterKeyType.Send)
          .onFocus(() => {
            this.chatComposerFocused = true;
            this.chatToolsOpen = false;
          })
          .onBlur(() => { this.chatComposerFocused = false; })
          .onDisAppear(() => { this.chatComposerFocused = false; })
          .onKeyPreIme((event: KeyEvent): boolean => {
            // Release the shortcut even when the input method consumes the key-up event.
            if (event.type === KeyType.Up) this.shortcutKeys.release(event.keyCode);
            return false;
          })
          .onTextSelectionChange((start: number, end: number) => {
            if (start === end) this.chatCursor = end;
            if (this.mentionQuery !== undefined) {
              this.mentionQuery = start === end ? detectMentionTrigger(this.chatDraft.text, end)?.query : undefined;
            }
          })
          .onChange((val: string) => {
            this.updateComposer(val, editedCursor(this.chatDraft.text, val, this.chatCursor));
          })
          .onSubmit(() => { this.sendChatMessage(); })

        if (!this.narrowChatTools()) {
          this.chatEmojiTool()
        }

        Button({ type: ButtonType.Normal }) {
          if (this.sendingChat) {
            LoadingProgress().width(20).height(20).color(getTheme(this.isDark).accentText)
          } else {
            SymbolGlyph($r('sys.symbol.paperplane_fill')).fontSize(21)
              .fontColor([getTheme(this.isDark).accentText])
          }
        }
        .width(this.layout.compactComposer || this.layout.compactChat ? 44 : 60).height(42).padding(0).borderRadius(14)
        .backgroundColor(getTheme(this.isDark).accent)
        .accessibilityText(this.sendingChat ? '正在发送' : '发送消息')
        .enabled(!this.sendingChat && !this.pickingChatImage &&
          (this.chatDraft.text.trim().length > 0 || this.chatImage !== undefined))
        .onClick(() => { this.sendChatMessage(); })
      }
      .width('100%')
      .padding(this.layout.compactComposer || this.layout.compactChat ? 4 : 8)
      .borderRadius(18)
      .backgroundColor(getTheme(this.isDark).surface)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
    }
    .width('100%')
    .height('100%')
    .padding({
      left: (this.layout.compactChat ? 8 : 16) + (this.isPc || this.layout.splitChannels ? 0 : this.safeArea.contentLeft),
      right: (this.layout.compactChat ? 8 : 16) + (this.isPc || this.layout.splitChannels ? 0 : this.safeArea.contentRight),
      top: this.layout.compactChat ? 2 : 14,
      bottom: (this.layout.compactChat ? 2 : 8) + (this.isPc || this.layout.splitChannels ? 0 : this.safeArea.contentBottom)
    })
    .linearGradient({ direction: GradientDirection.Bottom, colors: [
      [getTheme(this.isDark).bg, 0.88],
      [this.safeArea.immersive ? getTheme(this.isDark).surface : getTheme(this.isDark).bg, 1]
    ] })
    .allowDrop([
      uniformTypeDescriptor.UniformDataType.IMAGE,
      uniformTypeDescriptor.UniformDataType.FILE,
      FILE_URI_UTD
    ])
    .onDrop((event: DragEvent) => {
      if (this.isPc) this.handleDroppedImage(event);
    })
  }

  @Builder
  private desktopRoomHeader() {
    Stack({ alignContent: Alignment.Start }) {
      if (!this.layout.compactHeight && (this.selectedAreaObj?.banner ?? '').length > 0) {
        Image(this.selectedAreaObj?.banner ?? '')
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .hitTestBehavior(HitTestMode.None)
        Row()
          .width('100%')
          .height('100%')
          .linearGradient({
            direction: GradientDirection.Right,
            colors: [
              [getTheme(this.isDark).bg, 0],
              [getTheme(this.isDark).bg, 0.6],
              [Color.Transparent, 1]
            ]
          })
          .hitTestBehavior(HitTestMode.None)
      }

      Column({ space: 5 }) {
        Text(this.selectedChannelObj?.name ?? '')
          .fontSize(this.layout.compactHeight ? 18 : 26)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(this.layout.compactHeight ? 1 : 2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 7 }) {
          if (this.isViewingActiveRoom()) {
            Row().width(7).height(7).borderRadius(4)
              .backgroundColor(this.state === CallState.CONNECTED ? getTheme(this.isDark).speaking : getTheme(this.isDark).warn)
            Text(this.callStateText()).fontSize(12).fontColor(getTheme(this.isDark).textSecondary)
          }
          Text((this.selectedChannelObj?.maxMember ?? 0) > 0
            ? `${this.roomMembers.length} / ${this.selectedChannelObj?.maxMember} 人` : `${this.roomMembers.length} 人`)
            .fontSize(12)
            .fontColor(getTheme(this.isDark).textSecondary)
        }
      }
      .width(!this.layout.compactHeight && (this.selectedAreaObj?.banner ?? '').length > 0 ? '60%' : '100%')
      .padding({ left: 10, right: 10 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height(this.layout.compactHeight ? 58 : 116)
    .clip(true)
    .backgroundColor(getTheme(this.isDark).bg)
    .border({ width: { bottom: 1 }, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private voiceRoomPane() {
    Scroll() {
      Column({ space: this.layout.compactHeight ? 8 : 14 }) {
        if (this.isPc) {
          this.desktopRoomHeader()
        } else {
          Stack({ alignContent: Alignment.BottomStart }) {
            if ((this.selectedAreaObj?.banner || this.selectedAreaObj?.avatar || '').length > 0) {
              Image(this.selectedAreaObj?.banner || this.selectedAreaObj?.avatar || '')
                .width('100%').height('100%').objectFit(ImageFit.Cover)
              Column()
                .width('100%').height('100%')
                .linearGradient({
                  direction: GradientDirection.Top,
                  colors: [
                    [RoomCoverColors.scrimBottom, 0],
                    [RoomCoverColors.scrimMiddle, 0.72],
                    [RoomCoverColors.scrimTop, 1]
                  ]
                })
            }
            Column({ space: 4 }) {
              Text(`${this.selectedAreaObj?.name ?? ''} · ${this.selectedChannelObj?.group ?? '语音频道'}`)
                .fontSize(12)
                .fontColor(RoomCoverColors.detail)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.selectedChannelObj?.name ?? '')
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor(RoomCoverColors.title)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Row({ space: 6 }) {
                if (this.isViewingActiveRoom()) {
                  Row()
                    .width(8)
                    .height(8)
                    .borderRadius(4)
                    .backgroundColor(RoomCoverColors.speaking)
                  Text(this.callStateText())
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(RoomCoverColors.speaking)
                } else {
                  Text(`${this.roomMembers.length} / ${this.selectedChannelObj?.maxMember ?? 50} 人 · ${this.selectedChannelObj?.voiceQuality ?? '64k'}`)
                    .fontSize(12)
                    .fontColor(RoomCoverColors.detail)
                }
              }
            }
            .width('100%')
            .padding(this.layout.compactHeight ? 12 : 16)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .height(this.layout.compactHeight ? 110 : 152)
          .backgroundColor(RoomCoverColors.surface)
          .borderRadius(AppSpacing.radius)
          .clip(true)
        }

        if (this.isViewingActiveRoom()) {
          Text(this.rates || '发送 0 kbps · 接收 0 kbps')
            .width('100%')
            .fontSize(12)
            .fontColor(getTheme(this.isDark).textSecondary)
            .padding({ left: 14, right: 14, top: 9, bottom: 9 })
            .borderRadius(AppSpacing.radiusSm)
            .backgroundColor(getTheme(this.isDark).surface)
            .border({ width: 1, color: getTheme(this.isDark).borderSubtle })

          if (!this.isPc || !this.layout.splitChannels) {
            Row() {
              this.callActions(true)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            if (this.showMicGain) {
              this.microphoneGainPanel()
            }
          }
        }

        // Action Controls
        if (this.state === CallState.IDLE) {
          Row({ space: 10 }) {
            Button(IS_MATE90_EMULATOR ? '当前设备仅支持浏览' : '加入语音')
              .height(44)
              .padding({ left: 24, right: 24 })
              .borderRadius(14)
              .backgroundColor(getTheme(this.isDark).accent)
              .fontColor(getTheme(this.isDark).accentText)
              .fontWeight(FontWeight.Medium)
              .shadow({ radius: 16, color: getTheme(this.isDark).accentSoft, offsetY: 4 })
              .enabled(!IS_MATE90_EMULATOR && this.sdkVersion.length > 0 && !this.readingRooms)
              .onClick(() => { this.join(); })
          }
          .width('100%')
        } else if (this.state === CallState.JOINING) {
          Button('取消加入').height(44).backgroundColor(getTheme(this.isDark).surfaceAlt)
            .fontColor(getTheme(this.isDark).text).onClick(() => { this.voice.leave('已取消加入语音'); })
        } else if (this.isInCall() && !this.isViewingActiveRoom()) {
          Row({ space: 8 }) {
            Button('切换到此频道')
              .layoutWeight(1)
              .height(44)
              .borderRadius(14)
              .backgroundColor(getTheme(this.isDark).accent)
              .fontColor(getTheme(this.isDark).accentText)
              .enabled(!IS_MATE90_EMULATOR && (this.state === CallState.CONNECTED || this.state === CallState.RECONNECTING))
              .onClick(() => { this.switchToSelectedRoom(); })

            Button('回到当前通话')
              .height(44)
              .padding({ left: 14, right: 14 })
              .borderRadius(14)
              .backgroundColor(getTheme(this.isDark).surface)
              .fontColor(getTheme(this.isDark).text)
              .border({ width: 1, color: getTheme(this.isDark).border })
              .enabled(this.callAreaId.length > 0)
              .onClick(() => { this.jumpToActiveRoom(); })
          }
          .width('100%')
        }

        Column({ space: 6 }) {
          Row() {
            Text(`频道成员（${this.roomMembers.length}）`)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(getTheme(this.isDark).text)
            Blank()
            if (this.isViewingActiveRoom()) {
              Text('点击成员调音量').fontSize(11).fontColor(getTheme(this.isDark).textMuted)
            }
          }
          .width('100%')

          if (this.roomMembers.length === 0) {
            Text('现在还没有人在频道里')
              .fontSize(13)
              .fontColor(getTheme(this.isDark).textMuted)
              .padding({ top: 10, bottom: 10 })
          } else {
            ForEach(this.roomMembers, (member: RoomMemberModel) => {
              VoiceMemberRow({
                item: member,
                inCurrentCall: this.isViewingActiveRoom(),
                isDark: this.isDark,
                compact: this.isPc,
                onToggleExpand: (uid: string) => { this.toggleMemberExpand(uid); },
                onSelectVolume: (pid: number, vol: number) => { this.voice.setMemberVolume(pid, vol); },
                onToggleLocalMute: (pid: number) => { this.voice.toggleMemberLocalMute(pid); }
              })
            }, (member: RoomMemberModel) => member.uid)
          }
        }
        .width('100%')
        .padding(this.isPc ? 0 : 16)
        .backgroundColor(this.isPc ? getTheme(this.isDark).bg : getTheme(this.isDark).surface)
        .borderRadius(this.isPc ? 0 : 18)
        .border({ width: this.isPc ? 0 : 1, color: getTheme(this.isDark).borderSubtle })
        .alignItems(HorizontalAlign.Start)

        if (this.isPc && (this.callNotice.length > 0 || this.notice.length > 0)) {
          Text(this.callNotice || this.notice).fontSize(13).fontColor(getTheme(this.isDark).warn)
        }
      }
      .width('100%')
      .padding({
        left: 16, right: 16, top: this.isPc ? 0 : 16,
        bottom: this.mobilePaneInset('room') + 12
      })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }

  @Builder
  private roomDetailPane() {
    if (this.selectedChannelObj === undefined) {
      Column() {
        Text(this.readingRooms ? '正在加载频道信息…' : '请从左侧选择一个频道')
          .fontSize(14)
          .fontColor(getTheme(this.isDark).textMuted)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.selectedChannelObj.type === 'TEXT') {
      this.textChatPane()
    } else {
      this.voiceRoomPane()
    }
  }

  @Builder
  private desktopShell() {
    Column() {
      DesktopVoiceHeader({
        showBack: !this.layout.splitChannels && this.desktopPane === 'room' &&
          (this.mobilePane === 'room' || (this.mobilePane === 'discover' && this.areas.length > 0)),
        compactWidth: this.layout.widthClass === 'compact',
        showCall: !this.layout.splitChannels && this.isInCall(),
        actions: () => { this.desktopHeaderActions(); },
        onBack: () => {
          if (!this.dismissTopLayer(false)) this.focusChannelList();
        }
      })

      Row() {
        if (this.layout.domainRailWidth > 0) {
          this.desktopDomainRail()
        }
        if (this.layout.splitChannels) {
          Column() {
            Column() {
              this.desktopChannelPane()
            }
            .width('100%')
            .layoutWeight(1)
            if (this.layout.domainRailWidth === 0) {
              Row({ space: 3 }) {
                this.discoveryEntry(true)
                this.desktopUserButton(false, true)
                this.desktopUserButton(true, true)
              }
              .width('100%')
              .padding({ left: 8, bottom: 3 })
            }
            if (this.isInCall()) {
              this.sidebarVoiceDock()
            }
          }
          .backgroundColor(getTheme(this.isDark).canvasTint)
          .width(this.layout.channelPaneWidth)
          .height('100%')
          .border({ width: { right: 1 }, color: getTheme(this.isDark).borderSubtle })
        }

        Column() {
          Column() {
            if (this.areaAdminOpen) {
              this.adminPanel()
            } else if (this.desktopPane !== 'room') {
              AccountPanel({
                embedded: true,
                settingsFirst: this.desktopPane === 'settings',
                onClose: () => { this.desktopPane = 'room'; }
              })
            } else if (this.mobilePane === 'discover') {
              this.discoveryPanel()
            } else if (!this.layout.splitChannels && this.mobilePane !== 'room') {
              this.desktopChannelPane()
            } else {
              this.roomDetailPane()
            }
          }
          .width('100%')
          .layoutWeight(1)
        }
        .height('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: this.safeArea.contentBottom })
    .backgroundColor(getTheme(this.isDark).bg)
    .onAppear(() => { windowSafeArea.setMergedCaption(true); })
  }

  @Builder
  private mobileShell($$: MobileShellView) {
    Column() {
      if (this.showsMobileCallCapsule($$.pane) || ($$.pane !== 'account' &&
        (this.showsMobileBottomBar($$.pane) || !this.layout.hideChatNavigation))) {
        this.headerBar({ pane: $$.pane })
      }
      if ($$.pane === 'room' && this.showsMobileBottomBar($$.pane) && this.callNotice.length > 0) {
        Text(this.callNotice).fontSize(13).fontColor(getTheme(this.isDark).warn)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 16 + this.safeArea.contentLeft, right: 16 + this.safeArea.contentRight, bottom: 6 })
      }

      Stack({ alignContent: Alignment.Bottom }) {
        if ($$.pane === 'account') {
          AccountPanel({
            embedded: true,
            dockHeight: this.mobileDockHeight($$.pane),
            onClose: () => { this.backToParent(); }
          })
        } else if (this.layout.splitChannels) {
          Row() {
            this.mobileChannels({ pane: $$.pane })
            Column() {
              if ($$.pane === 'discover') {
                this.discoveryPanel()
              } else if ($$.pane === 'room') {
                this.roomDetailPane()
              } else {
                this.domainHome()
              }
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .height('100%')
        } else if ($$.pane === 'discover') {
          this.discoveryPanel()
        } else if ($$.pane === 'channels') {
          this.mobileChannels({ pane: $$.pane })
        } else {
          this.roomDetailPane()
        }
        if ($$.pane === this.mobilePane && $$.pane !== 'account' && $$.pane !== 'discover' &&
          this.showsMobileBottomBar($$.pane) &&
          ($$.pane === 'room' || this.channelCards.length > 0) && this.notice.length > 0) {
          PageNotice({ message: $notice, dockHeight: this.mobileDockHeight($$.pane) })
        }
        if (this.mobileDockVisible($$.pane)) {
          BottomBar({
            active: this.mobilePane === 'account' ? 'account' : 'voice',
            showMiniBar: false,
            onNavigate: (tab: string) => { this.switchMobileTab(tab); },
            onReturnRoom: () => { this.jumpToActiveRoom(); }
          })
        }
      }
      .width('100%')
      .layoutWeight(1)
      // With a dock the scroll content owns the inset. Otherwise protect split
      // panes together and let single-pane chat pad its own composer.
      .padding(this.layout.splitChannels || this.showsMobileBottomBar($$.pane)
        ? { left: this.safeArea.contentLeft, right: this.safeArea.contentRight,
          bottom: this.mobileDockVisible($$.pane) ? 0 : this.safeArea.contentBottom } : 0)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(getTheme(this.isDark).bg)
  }

  @Builder
  private mobileDestination(name: string) {
    NavDestination() {
      if (name === 'admin') {
        this.adminPanel()
      } else {
        this.mobileShell({ pane: name === 'account' ? 'account' : name === 'discover' ? 'discover' : 'room' })
      }
    }
    .hideTitleBar(true)
    .backgroundColor(getTheme(this.isDark).bg)
    .onBackPressed((): boolean => this.backToParent())
  }

  @Builder
  private mobileNavigation() {
    Navigation(this.mobilePaths) {
      this.mobileShell({ pane: this.areas.length === 0 && (this.mobilePane === 'discover' ||
        this.paneBeforeAccount === 'discover') ? 'discover' : 'channels' })
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .hideToolBar(true)
    .navDestination(this.mobileDestination)
    .onAppear(() => { this.syncMobileNavigation(false); })
  }

  @Builder
  private pageContent() {
    Stack() {
      WindowBackground({ color: getTheme(this.isDark).bg })
      Column() {
        if (!this.checkingSession) {
          if (this.showLogin) {
            LoginForm({ onSignedIn: () => { this.openSignedIn(); } })
          } else if (this.isPc) {
            this.desktopShell()
          } else if (!this.layout.splitChannels) {
            this.mobileNavigation()
          } else if (this.areaAdminOpen) {
            this.adminPanel()
          } else {
            this.mobileShell({ pane: this.mobilePane })
          }
        }
      }.width('100%').height('100%')
        .padding({ top: this.showLogin ? 0 : this.safeArea.contentTop,
          left: this.isPc && !this.showLogin ? this.safeArea.contentLeft : 0,
          right: this.isPc && !this.showLogin ? this.safeArea.contentRight : 0 })
        .enabled(!this.hasChatAction() && !this.chatRobot && !this.quittingArea)
        .accessibilityLevel(this.hasChatAction() || this.chatRobot ? 'no-hide-descendants' : 'auto')
      if (this.previewImage !== undefined) {
        ChatImagePreview({
          imageUrl: this.previewImage.url, imageName: chatAttachmentView(this.previewImage).title,
          isDesktop: this.isPc, compactWidth: this.layout.widthClass === 'compact',
          compactHeight: this.layout.compactHeight, onClose: () => { this.closeChatAction(); }
        })
      } else if (this.previewVideo !== undefined) {
        ChatVideoPreview({
          videoUrl: this.previewVideo.url, videoTitle: chatAttachmentView(this.previewVideo).title,
          isDesktop: this.isPc, compactWidth: this.layout.widthClass === 'compact',
          compactHeight: this.layout.compactHeight, onClose: () => { this.closeChatAction(); }
        })
      } else if (this.actionItem !== undefined) {
        ChatMessageActions({
          item: this.actionItem, isDark: this.isDark, isDesktop: this.isPc,
          windowX: this.menuX, windowY: this.menuY, confirming: this.recallConfirming, busy: this.recallBusy,
          onDismiss: () => { this.closeChatAction(); },
          onReply: () => { this.chooseChatReply(); },
          onChooseReaction: () => { this.loadOopzEmojiFont(); },
          onReact: (emoji: string) => { this.reactToActionItem(emoji); },
          onCopy: () => { this.copyChatMessage(); },
          onChooseRecall: () => { this.recallConfirming = true; },
          onSubmit: () => { this.submitChatRecall(); }
        })
      }
      if (this.chatRobot) {
        RoleGrantPanel({
          areaId: this.selectedAreaId, channelId: this.selectedChannelId, lottery: this.chatRobot === 'lottery',
          isDark: this.isDark, compactHeight: this.layout.compactHeight,
          isCurrent: (area: string, channel: string): boolean => this.activePage && !!this.chatRobot &&
            this.selectedAreaId === area && this.selectedChannelId === channel,
          onSent: () => { this.chatRobotSent(); },
          onClose: () => { this.closeChatRobot(); }
        })
      }
      if (this.startupCoverEnabled) {
        StartupCover({ ready: !this.checkingSession })
      }
    }
    .width('100%')
    .height('100%')
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => { this.handleWorkspaceKey(event); })
  }

  build() {
    WithTheme({ colorMode: this.isDark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT }) {
      this.pageContent()
    }
  }
}
