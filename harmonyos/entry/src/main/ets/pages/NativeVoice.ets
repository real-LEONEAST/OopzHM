import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { UIObserver } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { newChatClientMessageId, toChatReference } from '../oopz/OopzSession';
import type {
  OopzArea, OopzChannelMember, OopzChatAttachment, OopzChatImage, OopzChatMessage, OopzChatReference, OopzPersonInfo,
  OopzUploadedChatImage, OopzVoiceChannel
} from '../oopz/OopzSession';
import { rsaEncryptPassword, rsaSignBase64 } from '../oopz/OopzCrypto';
import { ensureOopzEmojiFont, OOPZ_EMOJI_FONT_FAMILY } from '../oopz/OopzEmojiFont';
import { extractAppId } from '../oopz/OopzToken';
import { OOPZ_TEST_TOKEN, OOPZ_TEST_APPID } from '../oopz/OopzKeyMaterial';
import { AppStore, DEFAULT_MIC_GAIN, MAX_MIC_GAIN } from '../store/AppStore';
import { AccountPanel } from '../components/AccountPanel';
import { AreaAdminPanel, canOpenAreaAdmin } from '../components/AreaAdminPanel';
import { BottomBar } from '../components/BottomBar';
import { ChatEmojiPicker } from '../components/ChatEmojiPicker';
import { chatReferenceView, ChatMessageContext, ChatMessageDataSource, ChatMessageItem } from '../components/ChatMessageDataSource';
import { ChatMessageActions, ChatReferenceStrip } from '../components/ChatMessageRow';
import { ChatTimeline } from '../components/ChatTimeline';
import { ChatImageDraft, discardChatImage, pickChatImage } from '../components/ChatImagePicker';
import { ChatImagePreview } from '../components/ChatImagePreview';
import { LoginForm } from '../components/LoginForm';
import { StartupCover } from '../components/StartupCover';
import { VoiceGainSlider } from '../components/VoiceGainSlider';
import { DesktopVoiceHeader } from '../components/DesktopVoiceHeader';
import { VoiceCallControls } from '../components/VoiceCallControls';
import { RoomMemberModel, VoiceMemberRow } from '../components/VoiceMemberRow';
import { WindowBackground } from '../components/WindowBackground';
import { IS_MATE90_EMULATOR } from '../common/BuildFlags';
import { AppSpacing, getTheme } from '../common/Theme';
import { windowSafeArea, WindowSafeAreaState } from '../common/WindowSafeArea';
import { VoiceRouteStatus } from '../voice/VoiceAudioRoute';
import { CallState, VoiceSessionController, VoiceSessionSnapshot } from '../voice/VoiceSessionController';

const TAG = 'OopzNativeVoice';
const WIDE_BREAKPOINT_VP = 680;
const PC_DOMAIN_BREAKPOINT_VP = 840;
const PC_CHANNEL_BREAKPOINT_VP = 600;
const PC_DOMAIN_RAIL_WIDTH = 64;
const PC_CHANNEL_PANE_WIDTH = 224;
const PC_CALL_BAR_COMPACT_VP = 506;
const MOBILE_DOMAIN_RAIL_WIDTH = 56;
const MOBILE_CHANNEL_PADDING = 8;
const MOBILE_DOMAIN_TITLE_INDENT = 10;
const COMPACT_CHAT_HEIGHT = 264;
const MIN_CHAT_NAVIGATION_HEIGHT = 168;
type MobilePane = 'channels' | 'room' | 'account';

interface MobileShellView {
  pane: MobilePane;
}

interface ChatAnchor {
  key: string;
  y: number;
}

interface ChatSendAttempt {
  text: string;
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
  @State @Watch('onMediaInputMenuChange') private mediaInputMenuOpen: boolean = false;
  @State private roomMembers: RoomMemberModel[] = [];
  @State private chatMessageCount: number = 0;
  private readonly chatMessages = new ChatMessageDataSource();
  private chatCache?: OopzChatMessage[];
  @State private unreadChatChannelIds: string[] = [];
  @State private chatInput: string = '';
  @State private chatReply?: OopzChatReference = undefined;
  @State private chatImage?: ChatImageDraft = undefined;
  private chatImagePayload?: OopzChatImage;
  @State private pickingChatImage: boolean = false;
  @State private actionItem?: ChatMessageItem = undefined;
  private chatComposerVersion: number = 0;
  private uploadedChatImage?: OopzUploadedChatImage;
  private chatSendAttempt?: ChatSendAttempt;
  @State private previewImage?: OopzChatAttachment = undefined;
  @State private recallConfirming: boolean = false;
  @State private recallBusy: boolean = false;
  private menuX: number = 0;
  private menuY: number = 0;
  private actionMessageId: string = '';
  private actionSourceKey: string = '';
  private actionSelfUid: string = '';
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
  @StorageProp('oopzWindowSafeArea') @Watch('onWindowGeometryChange')
  private safeArea: WindowSafeAreaState = new WindowSafeAreaState();
  @StorageProp('oopzMicGain') private micGain: number = DEFAULT_MIC_GAIN;
  @StorageProp('oopzAppForeground') @Watch('updateForeground') private foreground: boolean = false;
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
  private lastWindowContentWidth: number = 0;
  private activePage: boolean = false;
  private adminPermissionRead: number = 0;
  private adminBack?: () => void;
  private lastPresenceChannelId: string = '';
  private lastPresenceFetchAt: number = 0;
  private readonly expandedUids: Set<string> = new Set<string>();

  aboutToAppear(): void {
    this.activePage = true;
    this.lastWindowContentWidth = this.safeArea.contentWidth;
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
    this.subscriptions.push(this.store.subscribeAreaAdmin((areaId: string, reason: string) => {
      if (!this.activePage || areaId !== this.selectedAreaId) return;
      if (reason === 'area' || reason === 'role') {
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
    this.closeChatAction(false);
    this.detachChatLayoutObserver();
    this.resetChatTimeline();
    this.resetChatAttachments();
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
    if (!this.isInCall()) return false;
    this.getAbilityContext()?.moveAbilityToBackground().catch(() => {});
    return true;
  }

  private backToParent(): boolean {
    if (this.hasChatAction()) {
      if (!this.recallBusy) this.closeChatAction();
      return true;
    }
    if (this.areaAdminOpen) {
      if (this.adminBack !== undefined) this.adminBack();
      else this.closeAreaAdmin();
      return true;
    }
    if (this.emojiPickerOpen) {
      this.emojiPickerOpen = false;
      return true;
    }
    if (this.mediaInputMenuOpen) {
      this.mediaInputMenuOpen = false;
      return true;
    }
    if (this.showMicGain && (this.isPc || this.isViewingActiveRoom())) {
      this.showMicGain = false;
      return true;
    }
    if (this.isPc && this.desktopPane !== 'room') {
      this.desktopPane = 'room';
      return true;
    }
    if (this.mobilePane === 'account') {
      this.setMobilePane(this.paneBeforeAccount);
      return true;
    }
    if (this.mobilePane !== 'channels' && (!this.isPc || !this.isWide())) {
      this.setMobilePane('channels');
      return true;
    }
    return false;
  }

  private setMobilePane(pane: MobilePane): void {
    this.mobilePane = pane;
    this.syncMobileNavigation();
  }

  private setAreaAdminOpen(open: boolean): void {
    if (this.areaAdminOpen === open) return;
    this.areaAdminOpen = open;
    if (!open) this.adminBack = undefined;
    this.syncMobileNavigation();
  }

  private syncMobileNavigation(animate: boolean = true): void {
    if (this.isPc || this.isWide()) return;
    const desired: string[] = [];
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
      this.setMobilePane('channels');
    }
  }

  private updateForeground(): void {
    if (this.activePage && this.foreground) this.alignChatAfterLayout();
  }

  private getAbilityContext(): common.UIAbilityContext | undefined {
    return this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
  }

  private onWindowGeometryChange(): void {
    const width = this.safeArea.contentWidth;
    if (width <= 0) return;
    if (this.isPc && this.lastWindowContentWidth >= PC_CHANNEL_BREAKPOINT_VP && width < PC_CHANNEL_BREAKPOINT_VP) {
      this.setMobilePane(this.selectedChannelObj !== undefined ? 'room' : 'channels');
    }
    this.lastWindowContentWidth = width;
  }

  private isWide(): boolean {
    return this.safeArea.contentWidth >= (this.isPc ? PC_CHANNEL_BREAKPOINT_VP : WIDE_BREAKPOINT_VP);
  }

  private showsMobileBottomBar(pane: MobilePane): boolean {
    return pane !== 'room' || this.selectedChannelObj?.type !== 'TEXT';
  }

  private compactChatComposer(): boolean {
    return this.safeArea.keyboard.bottom > 0 && this.safeArea.contentHeight < COMPACT_CHAT_HEIGHT;
  }

  private showsDesktopDomainRail(): boolean {
    return this.safeArea.contentWidth >= PC_DOMAIN_BREAKPOINT_VP;
  }

  private isDesktopCallBarCompact(): boolean {
    const railWidth = this.showsDesktopDomainRail() ? PC_DOMAIN_RAIL_WIDTH : 0;
    const channelWidth = this.isWide() ? PC_CHANNEL_PANE_WIDTH : 0;
    return this.safeArea.contentWidth - railWidth - channelWidth < PC_CALL_BAR_COMPACT_VP;
  }

  private callStateText(): string {
    switch (this.state) {
      case CallState.JOINING: return '正在加入';
      case CallState.CONNECTED: return '语音已连接';
      case CallState.RECONNECTING: return '重新连接中';
      case CallState.LEAVING: return '正在退出';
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
    return this.state !== CallState.IDLE;
  }

  private isViewingActiveRoom(): boolean {
    if (!this.isInCall() || (this.isPc && this.desktopPane !== 'room')) {
      return false;
    }
    return this.callAreaId === this.selectedAreaId && this.callChannelId === this.selectedChannelId &&
      (this.mobilePane === 'room' || (this.isPc && this.isWide()));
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
    this.applyLaunch().catch((error: Error) => {
      if (this.activePage) this.notice = error.message;
    });
  }

  private async restoreSession(): Promise<void> {
    try {
      const cred = this.store.session.getCred() ?? await this.store.restore();
      if (cred === undefined || !this.activePage) return;
      this.signedIn = true;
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
    }
    this.checkingSession = false;
    const cred = this.store.session.getCred();
    const profile = this.store.selfProfile === undefined ? this.store.loadSelfProfile() : Promise.resolve();
    await this.loadAreas();
    await profile;
    if (this.activePage && this.store.session.getCred() === cred) await this.autoPickAndJoin();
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
      hilog.info(0x0, TAG, 'Oopz areas count=%{public}d', areas.length);
      if (areas.length === 0) {
        this.canManageArea = false;
        this.setAreaAdminOpen(false);
        this.selectedAreaId = '';
        this.selectedChannelId = '';
        this.selectedAreaObj = undefined;
        this.selectedChannelObj = undefined;
        this.channelCards = [];
        this.roomMembers = [];
        this.resetChatTimeline();
        this.notice = '该账号没有已加入的域';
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

  private async selectArea(areaId: string, advanceMobile: boolean = true): Promise<void> {
    if (areaId.length === 0) return;
    this.rememberChannelPosition();
    this.emojiPickerOpen = false;
    if (this.selectedAreaId !== areaId) this.canManageArea = false;
    this.closeChatAction(false);
    this.setAreaAdminOpen(false);
    if (advanceMobile) this.setMobilePane('channels');
    this.selectedAreaId = areaId;
    this.refreshAdminPermission(areaId);
    this.readingRooms = true;
    this.syncViewModels();
    try {
      const channels = await this.store.loadChannels(areaId);
      if (this.selectedAreaId !== areaId) return;
      hilog.info(0x0, TAG, 'Oopz channels count=%{public}d', channels.length);
      if (!channels.some((c: OopzVoiceChannel): boolean => c.channelId === this.selectedChannelId)) {
        this.selectedChannelId = this.pickDefaultChannel(channels);
      }
      this.lastPresenceChannelId = this.selectedChannelId;
      this.lastPresenceFetchAt = Date.now();
      this.notice = channels.length > 0 ? '' : '该域暂无可用频道';
      this.syncViewModels();
      this.restoreChannelPosition();
      if (this.selectedChannelObj?.type === 'TEXT' && this.isPc && this.isWide()) {
        await this.loadSelectedChat();
      }
    } catch (error) {
      if (this.selectedAreaId === areaId) this.notice = (error as Error).message;
    } finally {
      if (this.selectedAreaId === areaId) this.readingRooms = false;
    }
  }

  private selectChannel(channelId: string): void {
    this.closeChatAction(false);
    this.setAreaAdminOpen(false);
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
    this.chatReply = undefined;
    this.chatSendAttempt = undefined;
    this.clearChatImage();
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

  private async sendChatMessage(): Promise<void> {
    const ch = this.selectedChannelObj;
    const areaId = this.selectedAreaId;
    const cred = this.store.session.getCred();
    const draft = this.chatInput;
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
    const version = this.chatComposerVersion;
    const referenceId = reference?.messageId ?? '';
    const imagePath = image?.path ?? '';
    const previousAttempt = this.chatSendAttempt;
    const sameAttempt = previousAttempt?.text === text && previousAttempt.referenceId === referenceId &&
      previousAttempt.imagePath === imagePath;
    const clientMessageId = sameAttempt ? previousAttempt.clientMessageId : newChatClientMessageId();
    this.chatSendAttempt = { text: text, referenceId: referenceId, imagePath: imagePath, clientMessageId: clientMessageId };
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
        image: attachment
      });
      if (version !== this.chatComposerVersion || this.store.session.getCred() !== cred || !this.activePage) return;
      if (this.chatInput === draft) this.chatInput = '';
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
      isRecalled: (messageId: string): boolean => this.store.isChatMessageRecalled(channel, messageId)
    };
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
  }

  private resetChatTimeline(): void {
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
    if (!this.activePage || !this.chatLayoutObserver || this.hasChatAction() || this.areaAdminOpen ||
      this.selectedChannelObj?.type !== 'TEXT' || this.chatMessageCount === 0) return;
    if (this.isPc && this.desktopPane !== 'room') return;
    if (this.mobilePane !== 'room' && !(this.isPc && this.isWide())) return;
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
    return this.actionItem !== undefined || this.previewImage !== undefined;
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
    const original = this.store.getChatMessage(this.selectedChannelId, item.content.messageId);
    if (original && this.actionSelfUid === this.store.session.getCred()?.personUid) {
      this.chatReply = toChatReference(original);
      this.closeChatAction(true, true);
    } else {
      this.closeChatAction();
    }
  }

  private async copyChatMessage(): Promise<void> {
    const text = this.actionItem?.content.cleanText;
    this.closeChatAction();
    if (!text) return;
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
    } catch {
      this.getUIContext().getPromptAction().showToast({ message: '复制失败，请重试' });
    }
  }

  private openChatImage(msg: ChatMessageItem, image: OopzChatAttachment): void {
    if (this.hasChatAction() || !image.url) return;
    this.beginChatAction(msg);
    this.previewImage = image;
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
      if (this.isPc) {
        if (focusComposer) {
          focusControl.requestFocus('chat-composer-input');
        } else {
          const index = this.chatMessages.indexOf(sourceKey);
          const key = index >= 0 && this.chatScroller.getItemRect(index).height > 0 ? sourceKey : anchor?.key;
          if (key) focusControl.requestFocus('chat-message-' + key);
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
        this.getUIContext().getPromptAction().showToast({ message: (error as Error).message });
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
      this.chatInput = '';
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
    if (previousArea !== this.selectedAreaObj?.areaId || previousChannel !== this.selectedChannelObj?.channelId) {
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
        const members = this.store.membersByChannel.get(ch.channelId) ?? [];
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
  }

  private syncRoomMembers(): void {
    const chId = this.selectedChannelId;
    this.visibleMembersByPid.clear();
    if (chId.length === 0 || this.selectedChannelObj?.type === 'TEXT') {
      this.roomMembers = [];
      return;
    }
    const selfUid = this.store.session.getCred()?.personUid ?? '';
    const rawMembers: OopzChannelMember[] = (this.store.membersByChannel.get(chId) ?? []).slice();
    const inThisCall = this.isInCall() && this.callAreaId === this.selectedAreaId && this.callChannelId === chId;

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
    if (snapshot.state === CallState.IDLE && this.state !== CallState.IDLE) {
      this.showMicGain = false;
      this.mediaInputMenuOpen = false;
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
  private desktopUserButton(settings: boolean) {
    Button({ type: ButtonType.Circle }) {
      if (!settings && this.selfAvatar.length > 0) {
        Image(this.selfAvatar).width(30).height(30).borderRadius(15).objectFit(ImageFit.Cover)
      } else {
        SymbolGlyph(settings ? $r('sys.symbol.gearshape') : $r('sys.symbol.person'))
          .fontSize(18)
          .fontColor([getTheme(this.isDark).textSecondary])
      }
    }
    .width(36)
    .height(36)
    .backgroundColor(this.desktopPane === (settings ? 'settings' : 'account')
      ? getTheme(this.isDark).accentSoft : Color.Transparent)
    .accessibilityText(settings ? '设置' : (this.selfName.length > 0 ? `我的，${this.selfName}` : '我的'))
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => {
      this.setAreaAdminOpen(false);
      this.desktopPane = settings ? 'settings' : 'account';
    })
  }

  @Builder
  private desktopDomainRail() {
    Column({ space: 6 }) {
      Scroll() {
        Column({ space: 6 }) {
          ForEach(this.areas, (area: OopzArea) => {
            Button({ type: ButtonType.Normal }) {
              Row({ space: 5 }) {
                Row()
                  .width(3)
                  .height(22)
                  .borderRadius(2)
                  .backgroundColor(area.areaId === this.selectedAreaId ? getTheme(this.isDark).accent : Color.Transparent)
                Stack() {
                  Text(area.name.slice(0, 1).toUpperCase()).fontSize(15).fontColor(getTheme(this.isDark).accent)
                  if (area.avatar.length > 0) {
                    Image(area.avatar).width(36).height(36).objectFit(ImageFit.Cover)
                  }
                }
                .width(36)
                .height(36)
                .backgroundColor(getTheme(this.isDark).surfaceAlt)
                .borderRadius(10)
                .clip(true)
              }
            }
            .width(54)
            .height(45)
            .padding(0)
            .borderRadius(9)
            .backgroundColor(Color.Transparent)
            .accessibilityText(area.areaId === this.selectedAreaId ? `${area.name}，已选中` : area.name)
            .hoverEffect(HoverEffect.Highlight)
            .onClick(() => { this.desktopPane = 'room'; this.selectArea(area.areaId, true); })
          }, (area: OopzArea) => `${area.areaId}-${area.areaId === this.selectedAreaId}`)
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)

      this.desktopUserButton(false)
      this.desktopUserButton(true)
    }
    .width(PC_DOMAIN_RAIL_WIDTH)
    .height('100%')
    .padding({ top: 10, bottom: 12 })
    .backgroundColor(getTheme(this.isDark).rail)
    .border({ width: { right: 1 }, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private desktopDomainMenu() {
    Menu() {
      ForEach(this.areas, (area: OopzArea) => {
        MenuItem({ content: area.name })
          .selected(area.areaId === this.selectedAreaId)
          .onClick(() => { this.desktopPane = 'room'; this.selectArea(area.areaId, true); })
      }, (area: OopzArea) => area.areaId)
    }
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
          Circle().width(8).height(8).fill(getTheme(this.isDark).dangerFill)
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
    .borderRadius(7)
    .backgroundColor(ch.isSelected ? getTheme(this.isDark).accentSoft : Color.Transparent)
    .accessibilityText(`${ch.name}${ch.inCall ? '，通话中' : ''}${ch.isSelected ? '，正在浏览' : ''}` +
      (this.hasUnreadChat(ch) ? '，有未读消息' : ''))
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => { this.desktopPane = 'room'; this.selectChannel(ch.channelId); })
  }

  private closeAreaAdmin(): void {
    this.setAreaAdminOpen(false);
    this.adminBack = undefined;
    if (this.isPc && !this.isWide() && this.selectedChannelObj !== undefined) this.setMobilePane('room');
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
    })
  }

  @Builder
  private desktopAreaTitle() {
    if (this.showsDesktopDomainRail() || !this.isWide() || this.areas.length === 0) {
      Text(this.selectedAreaObj?.name ?? '频道')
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
      .borderRadius(7)
      .backgroundColor(Color.Transparent)
      .accessibilityText(`${this.selectedAreaObj?.name ?? '频道'}，切换域`)
      .hoverEffect(HoverEffect.Highlight)
      .bindMenu(this.desktopDomainMenu())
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
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        Column() { this.desktopAreaTitle() }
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
        Scroll() {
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
      }
    }
    .height('100%')
    .width('100%')
    .padding({ left: 8, right: 8, top: 8, bottom: 10 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(getTheme(this.isDark).canvasTint)
  }

  @Builder
  private desktopCallSummary() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.waveform'))
          .fontSize(19)
          .fontColor([this.isInCall() ? getTheme(this.isDark).accent : getTheme(this.isDark).textMuted])
        Column({ space: 2 }) {
          Text(this.isInCall() ? (this.activeCallName || this.callTitle || '语音频道') : '未连接语音')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(getTheme(this.isDark).text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.isInCall()) {
            Text(this.callStateText())
              .fontSize(11)
              .fontColor(this.state === CallState.CONNECTED ? getTheme(this.isDark).speaking : getTheme(this.isDark).textMuted)
              .maxLines(1)
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
    }
    .layoutWeight(1)
    .height(42)
    .padding({ left: 3, right: 3 })
    .borderRadius(8)
    .backgroundColor(Color.Transparent)
    .accessibilityText(this.callAreaId.length > 0 ? `返回当前通话，${this.activeCallName || this.callTitle}` : this.callStateText())
    .enabled(this.callAreaId.length > 0)
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => { this.desktopPane = 'room'; this.jumpToActiveRoom(); })
  }

  @Builder
  private callActions(compact: boolean) {
    VoiceCallControls({
      compact: compact, state: this.state, muted: this.muted, speakerMuted: this.speakerMuted, routes: this.routes,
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
  private desktopCallBar() {
    Column() {
      Column() {
        if (this.showMicGain && this.isInCall()) {
          Column() {
            this.microphoneGainPanel()
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 4 })
        }
        if (this.isDesktopCallBarCompact()) {
          Row({ space: 5 }) {
            if (!this.showsDesktopDomainRail()) {
              this.desktopUserButton(false)
              this.desktopUserButton(true)
            }
            this.desktopCallSummary()
          }
          .width('100%')
          .padding({ left: 8, right: 8, top: 2 })

          Row() {
            if (this.isInCall()) {
              this.callActions(this.isDesktopCallBarCompact())
            }
          }
          .width('100%')
          .padding({ left: 8, right: 8, bottom: 6 })
          .justifyContent(FlexAlign.End)
        } else {
          Row({ space: 8 }) {
            if (!this.showsDesktopDomainRail()) {
              this.desktopUserButton(false)
              this.desktopUserButton(true)
            }
            this.desktopCallSummary()
            if (this.isInCall()) {
              this.callActions(this.isDesktopCallBarCompact())
            }
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        }
      }
      .width('100%')
      .backgroundColor(getTheme(this.isDark).surfaceSolid)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
      .borderRadius(AppSpacing.radius)
      .clip(true)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 5, bottom: 10 })
  }

  @Builder
  private headerBar($$: MobileShellView) {
    Row({ space: 9 }) {
      if ($$.pane === 'room') {
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(17).fontColor([getTheme(this.isDark).text])
        }
        .width(40)
        .height(40)
        .borderRadius(AppSpacing.radiusSm)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .accessibilityText('返回频道列表')
        .onClick(() => { this.backToParent(); })
      }
      Text($$.pane === 'room' && !this.isWide()
        ? (this.selectedChannelObj?.name ?? '频道')
        : (this.selectedAreaObj?.name ?? '频道'))
        .layoutWeight(1)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(getTheme(this.isDark).text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if ($$.pane === 'channels' && this.canManageArea) { this.adminEntry() }
    }
    .width('100%')
    .height(50)
    .padding({
      left: $$.pane === 'channels'
        ? MOBILE_DOMAIN_RAIL_WIDTH + MOBILE_CHANNEL_PADDING + MOBILE_DOMAIN_TITLE_INDENT : 12,
      right: 10,
      top: 6,
      bottom: 6
    })
    .backgroundColor(getTheme(this.isDark).bg)
  }

  @Builder
  private mobileDomainRail() {
    Scroll() {
      Column({ space: 8 }) {
        ForEach(this.areas, (area: OopzArea) => {
          Button({ type: ButtonType.Normal }) {
            if (area.avatar.length > 0) {
              Image(area.avatar).width(38).height(38).borderRadius(AppSpacing.radiusSm)
                .clip(true).objectFit(ImageFit.Cover)
            } else {
              Text(area.name.slice(0, 1))
                .width(38).height(38)
                .textAlign(TextAlign.Center)
                .fontSize(17)
                .fontColor(getTheme(this.isDark).text)
                .backgroundColor(getTheme(this.isDark).surfaceAlt)
                .borderRadius(AppSpacing.radiusSm)
            }
          }
          .width(44)
          .height(44)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .border({ width: 1.5, color: area.areaId === this.selectedAreaId ? getTheme(this.isDark).accent :
            Color.Transparent, radius: AppSpacing.radiusSm + 3 })
          .accessibilityText(area.areaId === this.selectedAreaId ? `${area.name}，当前域` : area.name)
          .onClick(() => { this.selectArea(area.areaId); })
        }, (area: OopzArea) => area.areaId)
      }
      .width('100%')
      .padding({ top: 8, bottom: 10 })
    }
    .scrollBar(BarState.Off)
    .width(MOBILE_DOMAIN_RAIL_WIDTH)
    .height('100%')
    .align(Alignment.Top)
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
            Circle().width(8).height(8).fill(getTheme(this.isDark).dangerFill)
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .height(40)
      .padding({ left: 8, right: 6 })
      .borderRadius(AppSpacing.radiusSm)
      .backgroundColor(Color.Transparent)
      .accessibilityText(channel.name + (this.hasUnreadChat(channel) ? '，有未读消息' : ''))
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
  private mobileChannelBrowser() {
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
        left: MOBILE_CHANNEL_PADDING, right: MOBILE_CHANNEL_PADDING, top: 8, bottom: 12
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
    .padding(24)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private chatChannelHeader() {
    Row({ space: 10 }) {
      Column() {
        Text('#').fontSize(16).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).accent)
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(getTheme(this.isDark).accentSoft)
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(this.selectedChannelObj?.name ?? '')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${this.selectedAreaObj?.name ?? ''} · 文字聊天区`)
          .fontSize(11)
          .fontColor(getTheme(this.isDark).textMuted)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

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
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor(getTheme(this.isDark).surface)
    .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private chatReplyDraft() {
    if (this.chatReply !== undefined) {
      ChatReferenceStrip({
        reference: chatReferenceView(this.chatReply, this.store.isChatMessageRecalled(this.selectedChannelId,
          this.chatReply.messageId), (uid: string): OopzPersonInfo | undefined => this.chatPerson(uid)),
        isDark: this.isDark, inComposer: true, canRemove: !this.sendingChat,
        onRemove: () => { this.chatReply = undefined; this.notice = ''; }
      })
    }
  }

  @Builder
  private chatImageDraft() {
    if (this.chatImage !== undefined) {
      Row({ space: 8 }) {
        Image(this.chatImage.previewUri)
          .width(this.compactChatComposer() ? 30 : 46).height(this.compactChatComposer() ? 30 : 46)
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
  private textChatPane() {
    Column({ space: this.compactChatComposer() ? 4 : 10 }) {
      if (!this.compactChatComposer()) {
        this.chatChannelHeader()
      }
      ChatTimeline({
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
        onPreview: (item: ChatMessageItem, image: OopzChatAttachment) => { this.openChatImage(item, image); }
      }).width('100%').layoutWeight(1)

      if (this.notice.length > 0) {
        Text(this.notice).fontSize(12).fontColor(getTheme(this.isDark).warn)
          .maxLines(this.compactChatComposer() ? 1 : 3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      if (this.compactChatComposer() && this.chatReply !== undefined && this.chatImage !== undefined) {
        Row({ space: 6 }) {
          Column() { this.chatReplyDraft() }.layoutWeight(1)
          Column() { this.chatImageDraft() }.layoutWeight(1)
        }.width('100%')
      } else {
        this.chatReplyDraft()
        this.chatImageDraft()
      }

      Row({ space: 8 }) {
        Button({ type: ButtonType.Normal }) {
          if (this.pickingChatImage) {
            LoadingProgress().width(20).height(20).color(getTheme(this.isDark).accent)
          } else {
            SymbolGlyph($r('sys.symbol.picture')).fontSize(21).fontColor([getTheme(this.isDark).text])
          }
        }
        .width(46).height(42).padding(0).borderRadius(12)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .accessibilityText(this.pickingChatImage ? '正在选择图片' : '选择图片')
        .enabled(!this.sendingChat && !this.pickingChatImage)
        .onClick(() => { this.chooseChatImage(); })

        TextInput({
          placeholder: `发消息到 #${this.selectedChannelObj?.name ?? '频道'}`,
          text: this.chatInput
        })
          .id('chat-composer-input')
          .layoutWeight(1)
          .height(42)
          .borderRadius(14)
          .fontColor(getTheme(this.isDark).text)
          .fontFamily(this.oopzEmojiFontReady && /[\u{103200}-\u{10320f}]/u.test(this.chatInput)
            ? OOPZ_EMOJI_FONT_FAMILY + ',sans-serif' : undefined)
          .placeholderColor(getTheme(this.isDark).textMuted)
          .backgroundColor(getTheme(this.isDark).surfaceAlt)
          .enterKeyType(EnterKeyType.Send)
          .onChange((val: string) => { this.chatInput = val; })
          .onSubmit(() => { this.sendChatMessage(); })

        ChatEmojiPicker({
          isDark: this.isDark,
          isOpen: $emojiPickerOpen,
          fontReady: this.oopzEmojiFontReady,
          fontLoading: this.oopzEmojiFontLoading,
          compactPalette: this.compactChatComposer(),
          onPick: (emoji: string) => { this.chatInput += emoji; },
          onOpenChange: (open: boolean) => {
            this.store.setGripInteractionActive('voice-emoji', open);
            if (open) this.loadOopzEmojiFont();
          }
        })

        Button({ type: ButtonType.Normal }) {
          if (this.sendingChat) {
            LoadingProgress().width(20).height(20).color(getTheme(this.isDark).accentText)
          } else {
            SymbolGlyph($r('sys.symbol.paperplane_fill')).fontSize(21)
              .fontColor([getTheme(this.isDark).accentText])
          }
        }
        .width(60).height(42).padding(0).borderRadius(14)
        .backgroundColor(getTheme(this.isDark).accent)
        .accessibilityText(this.sendingChat ? '正在发送' : '发送消息')
        .enabled(!this.sendingChat && !this.pickingChatImage &&
          (this.chatInput.trim().length > 0 || this.chatImage !== undefined))
        .onClick(() => { this.sendChatMessage(); })
      }
      .width('100%')
      .padding(8)
      .borderRadius(18)
      .backgroundColor(getTheme(this.isDark).surface)
      .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
    }
    .width('100%')
    .height('100%')
    .padding({
      left: 16,
      right: 16,
      top: this.compactChatComposer() ? 2 : 14,
      bottom: this.compactChatComposer() ? 2 : 8
    })
  }

  @Builder
  private desktopRoomHeader() {
    Stack({ alignContent: Alignment.Start }) {
      if ((this.selectedAreaObj?.banner ?? '').length > 0) {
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
              [getTheme(this.isDark).bg, 0.24],
              [Color.Transparent, 0.92]
            ]
          })
          .hitTestBehavior(HitTestMode.None)
        Row()
          .width('100%')
          .height('100%')
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [[Color.Transparent, 0.25], [getTheme(this.isDark).bg, 1]]
          })
          .hitTestBehavior(HitTestMode.None)
      }

      Column({ space: 5 }) {
        Text(this.selectedChannelObj?.name ?? '')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(getTheme(this.isDark).text)
          .maxLines(2)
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
      .width('100%')
      .padding({ left: 10, right: 10 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height(116)
    .clip(true)
    .backgroundColor(getTheme(this.isDark).bg)
    .border({ width: { bottom: 1 }, color: getTheme(this.isDark).borderSubtle })
  }

  @Builder
  private voiceRoomPane() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.isPc) {
          this.desktopRoomHeader()
        } else {
          // Hero Cover Card with Area Banner + Directional Gradient Scrim
          Stack({ alignContent: Alignment.BottomStart }) {
            if ((this.selectedAreaObj?.banner ?? '').length > 0) {
              Image(this.selectedAreaObj?.banner ?? '')
                .width('100%')
                .height(152)
                .borderRadius(20)
                .objectFit(ImageFit.Cover)
            } else if ((this.selectedAreaObj?.avatar ?? '').length > 0) {
              Image(this.selectedAreaObj?.avatar ?? '')
                .width('100%')
                .height(152)
                .borderRadius(20)
                .objectFit(ImageFit.Cover)
            } else {
              Column()
                .width('100%')
                .height(152)
                .borderRadius(20)
                .linearGradient({
                  angle: 135,
                  colors: [[getTheme(this.isDark).tint, 0.0], [getTheme(this.isDark).surfaceSolid, 1.0]]
                })
            }

            Column()
              .width('100%')
              .height(152)
              .borderRadius(20)
              .linearGradient({
                direction: GradientDirection.Top,
                colors: [
                  [getTheme(this.isDark).scrimStart, 0.0],
                  [getTheme(this.isDark).scrimMid, 0.55],
                  [getTheme(this.isDark).scrimEnd, 1.0]
                ]
              })

            Column({ space: 4 }) {
              Text(`${this.selectedAreaObj?.name ?? ''} · ${this.selectedChannelObj?.group ?? '语音频道'}`)
                .fontSize(12)
                .fontColor('#DAE4F2')
              Text(this.selectedChannelObj?.name ?? '')
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor('#FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Row({ space: 6 }) {
                if (this.state !== CallState.IDLE && this.callChannelId === this.selectedChannelId) {
                  Row()
                    .width(8)
                    .height(8)
                    .borderRadius(4)
                    .backgroundColor(getTheme(this.isDark).speaking)
                  Text(this.state === CallState.CONNECTED ? '语音已连接' :
                    (this.state === CallState.JOINING ? '正在加入…' :
                      (this.state === CallState.RECONNECTING ? '重新连接中…' : '正在退出…')))
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(getTheme(this.isDark).speaking)
                } else {
                  Text(`${this.roomMembers.length} / ${this.selectedChannelObj?.maxMember ?? 50} 人 · ${this.selectedChannelObj?.voiceQuality ?? '64k'}`)
                    .fontSize(12)
                    .fontColor('#DAE4F2')
                }
              }
            }
            .width('100%')
            .padding(18)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .height(152)
          .border({ width: 1, color: getTheme(this.isDark).specularBorder })
          .borderRadius(20)
          .shadow({ radius: 22, color: getTheme(this.isDark).shadowColor, offsetY: 8 })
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

          if (!this.isPc) {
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
        } else if (!this.isViewingActiveRoom()) {
          Row({ space: 8 }) {
            Button(this.state === CallState.JOINING ? '正在加入语音' : '切换到此频道')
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
              .border({ width: 1, color: getTheme(this.isDark).specularBorder })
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

        if (this.callNotice.length > 0 || this.notice.length > 0) {
          Text(this.callNotice || this.notice).fontSize(13).fontColor(getTheme(this.isDark).warn)
        }
      }
      .width('100%')
      .padding({
        left: 16, right: 16, top: this.isPc ? 0 : 16, bottom: 12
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
        showBack: !this.isWide() && this.desktopPane === 'room' && this.mobilePane === 'room',
        onBack: () => { this.backToParent(); }
      })

      Row() {
        if (this.showsDesktopDomainRail()) {
          this.desktopDomainRail()
        }
        if (this.isWide()) {
          Column() {
            this.desktopChannelPane()
          }
          .width(PC_CHANNEL_PANE_WIDTH)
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
            } else if (!this.isWide() && this.mobilePane !== 'room') {
              this.desktopChannelPane()
            } else {
              this.roomDetailPane()
            }
          }
          .width('100%')
          .layoutWeight(1)

          this.desktopCallBar()
        }
        .height('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(getTheme(this.isDark).bg)
    .onAppear(() => { windowSafeArea.setMergedCaption(true); })
  }

  @Builder
  private mobileShell($$: MobileShellView) {
    Column() {
      if ($$.pane !== 'account' && (this.showsMobileBottomBar($$.pane) ||
        !this.compactChatComposer() || this.safeArea.contentHeight >= MIN_CHAT_NAVIGATION_HEIGHT)) {
        this.headerBar({ pane: $$.pane })
      }

      Column() {
        if ($$.pane === 'account') {
          AccountPanel({
            embedded: true,
            onClose: () => { this.backToParent(); }
          })
        } else if (this.isWide()) {
          Row() {
            this.mobileDomainRail()
            Column() {
              this.mobileChannelBrowser()
            }
            .width(226)
            .height('100%')
            Column() {
              if ($$.pane === 'room') {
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
        } else if ($$.pane === 'channels') {
          Row() {
            this.mobileDomainRail()
            Column() {
              this.mobileChannelBrowser()
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .height('100%')
        } else {
          this.roomDetailPane()
        }
      }
      .width('100%')
      .layoutWeight(1)

      if (this.showsMobileBottomBar($$.pane)) {
        BottomBar({
          active: $$.pane === 'account' ? 'account' : 'voice',
          showMiniBar: false,
          onNavigate: (tab: string) => { this.switchMobileTab(tab); },
          onReturnRoom: () => { this.jumpToActiveRoom(); }
        })
      }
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
        this.mobileShell({ pane: name === 'account' ? 'account' : 'room' })
      }
    }
    .hideTitleBar(true)
    .backgroundColor(getTheme(this.isDark).bg)
    .onBackPressed((): boolean => this.backToParent())
  }

  @Builder
  private mobileNavigation() {
    Navigation(this.mobilePaths) {
      this.mobileShell({ pane: 'channels' })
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
          } else if (!this.isWide()) {
            this.mobileNavigation()
          } else if (this.areaAdminOpen) {
            this.adminPanel()
          } else {
            this.mobileShell({ pane: this.mobilePane })
          }
        }
      }.width('100%').height('100%')
        .padding({ left: this.showLogin ? 0 : this.safeArea.contentLeft,
          right: this.showLogin ? 0 : this.safeArea.contentRight })
        .enabled(!this.hasChatAction())
        .accessibilityLevel(this.hasChatAction() ? 'no-hide-descendants' : 'auto')
      if (this.previewImage !== undefined) {
        ChatImagePreview({
          imageUrl: this.previewImage.url, imageName: this.previewImage.displayName || '图片',
          isDesktop: this.isPc, onClose: () => { this.closeChatAction(); }
        })
      } else if (this.actionItem !== undefined) {
        ChatMessageActions({
          item: this.actionItem, isDark: this.isDark, isDesktop: this.isPc,
          windowX: this.menuX, windowY: this.menuY, confirming: this.recallConfirming, busy: this.recallBusy,
          onDismiss: () => { this.closeChatAction(); },
          onReply: () => { this.chooseChatReply(); },
          onCopy: () => { this.copyChatMessage(); },
          onChooseRecall: () => { this.recallConfirming = true; },
          onSubmit: () => { this.submitChatRecall(); }
        })
      }
      if (this.startupCoverEnabled) {
        StartupCover({ ready: !this.checkingSession })
      }
    }
    .width('100%')
    .height('100%')
    .onKeyEvent((event: KeyEvent): boolean => {
      if (event.type !== KeyType.Down || event.keyCode !== KeyCode.KEYCODE_ESCAPE || !this.hasChatAction()) return false;
      if (!this.recallBusy) this.closeChatAction();
      return true;
    })
  }

  build() {
    WithTheme({ colorMode: this.isDark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT }) {
      this.pageContent()
    }
  }
}
