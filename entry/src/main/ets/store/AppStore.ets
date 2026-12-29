// AppStore: single source of truth for session, profiles, room presence, text chat, UI theme & diagnostics.

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { preferences } from '@kit.ArkData';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { motion } from '@kit.MultimodalAwarenessKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { supportsApi } from '../common/PlatformCompat';
import { resolveIsDark } from '../common/Theme';
import { DEFAULT_VOICE_MODE, resolveVoiceMode, VoiceMode } from '../common/VoiceMode';
import { chatClientMessageKey, OopzSession } from '../oopz/OopzSession';
import { mergeChatAttachments } from '../oopz/OopzAttachments';
import {
  addChatReactionLocal, canToggleChatReaction, ChannelReactionEvent, mergeChatReactions, OopzChatReaction,
  REACTION_REMOVE_PENDING_NOTICE, removeSelfReaction, sameChatReactions
} from '../oopz/OopzReactions';
import { OopzOfficialStickerCache } from '../oopz/OopzOfficialStickers';
import { DiscoveryArea, joinedArea } from '../oopz/OopzDiscovery';
import { OopzCredStore } from '../oopz/OopzCredStore';
import { UnreadPersistence } from './UnreadPersistence';
import {
  AreaOrRoleChangeEvent, ChannelStructureEvent, ModerationEvent, OopzWsClient, VoicePresenceChange
} from '../oopz/OopzWs';
import {
  CreateChannelOptions, CreateChannelResult, EditChannelOptions, hasAreaPrivilege, OopzAreaAdmin, OopzAreaDetail,
  GrantableRole, Lottery, OopzChannelGroup, OopzPrivilege, RoleCard
} from '../oopz/OopzAreaAdmin';
import type {
  OopzArea, OopzChannelMember, OopzChatMessage, OopzChatSendOptions, OopzCred, OopzPersonInfo, OopzQrLoginStatus,
  OopzQrLoginTicket, OopzVoiceChannel
} from '../oopz/OopzSession';

const TAG: string = 'OopzStore';
const UI_PREF_NAME: string = 'oopz_ui_prefs';
const GRIP_STABILITY_MS: number = 500;

export type PresenceListener = (areaId: string, channelId: string) => void;
type ChatChange = 'history' | 'append' | 'recall' | 'reaction';
export type ChatListener = (channelId: string, change: ChatChange, messageId?: string,
  appended?: OopzChatMessage) => void;
export type AreaAdminListener = (areaId: string, reason: string) => void;
type ChatAppendResult = 'appended' | 'merged' | 'known';
type ThemeListener = (isDark: boolean) => void;
type MicGainListener = (gain: number) => void;
type BeforeLogoutListener = () => Promise<void>;
type VoiceRevokedListener = (event?: VoicePresenceChange) => void;

function subscribe<T>(listeners: Set<T>, listener: T): () => void {
  listeners.add(listener);
  return (): void => { listeners.delete(listener); };
}

interface AreaChannels {
  groups: OopzChannelGroup[];
  channels: OopzVoiceChannel[];
}

export const DEFAULT_MIC_GAIN = 100;
export const MAX_MIC_GAIN = 150;
export const MAX_MEMBER_GAIN = 200;
export const VOICE_GAIN_STEP = 5;

export class AppStore {
  private static instance: AppStore | undefined = undefined;

  static get(): AppStore {
    if (AppStore.instance === undefined) {
      AppStore.instance = new AppStore();
    }
    return AppStore.instance;
  }

  readonly session: OopzSession = new OopzSession();
  readonly admin: OopzAreaAdmin = new OopzAreaAdmin(this.session);
  readonly ws: OopzWsClient = new OopzWsClient();
  selfProfile?: OopzPersonInfo;
  areas: OopzArea[] = [];
  readonly areaMemberIds = new Map<string, string[]>();
  private readonly departedAreas = new Set<string>();
  private membershipBusy: boolean = false;
  channels: OopzVoiceChannel[] = [];
  readonly channelsByArea: Map<string, OopzVoiceChannel[]> = new Map<string, OopzVoiceChannel[]>();
  readonly areaDetailById: Map<string, OopzAreaDetail> = new Map<string, OopzAreaDetail>();
  readonly channelGroupsByArea: Map<string, OopzChannelGroup[]> = new Map<string, OopzChannelGroup[]>();
  private selectedChannelArea: string = '';
  private channelReadSequence: number = 0;
  private readonly latestChannelRead: Map<string, number> = new Map<string, number>();
  readonly membersByChannel: Map<string, OopzChannelMember[]> = new Map<string, OopzChannelMember[]>();
  readonly messagesByChannel: Map<string, OopzChatMessage[]> = new Map<string, OopzChatMessage[]>();
  private readonly chatByIdentity = new Map<string, Map<string, OopzChatMessage>>();
  private readonly unreadChatByChannel: Map<string, Set<string>> = new Map<string, Set<string>>();
  private readonly recalledIds: Map<string, Set<string>> = new Map<string, Set<string>>();
  private readonly chatReactions: Map<string, Map<string, OopzChatReaction[]>> =
    new Map<string, Map<string, OopzChatReaction[]>>();
  private readonly pendingRecalls: Map<string, OopzCred> = new Map<string, OopzCred>();
  private readonly pendingRobots: Map<string, OopzCred> = new Map<string, OopzCred>();
  private readonly pendingReactions: Map<string, OopzCred> = new Map<string, OopzCred>();
  private readonly reactionReads = new Map<string, number>();
  private readonly reactionQueue = new Map<string, Set<string>>();
  private reactionSequence: number = 0;
  readonly personByUid: Map<string, OopzPersonInfo> = new Map<string, OopzPersonInfo>();
  readonly personByPid: Map<number, OopzPersonInfo> = new Map<number, OopzPersonInfo>();
  private readonly officialStickers: OopzOfficialStickerCache = new OopzOfficialStickerCache();
  private officialStickersRetryAt: number = 0;
  private officialStickersLoading?: Promise<boolean>;

  private credStore?: OopzCredStore;
  private unreadPersistence?: UnreadPersistence;
  private unreadReady?: Promise<void>;
  private sessionRevision: number = 0;
  private readonly presenceListeners: Set<PresenceListener> = new Set<PresenceListener>();
  private readonly chatListeners: Set<ChatListener> = new Set<ChatListener>();
  private readonly areaAdminListeners: Set<AreaAdminListener> = new Set<AreaAdminListener>();
  private readonly themeListeners: Set<ThemeListener> = new Set<ThemeListener>();
  private readonly micGainListeners: Set<MicGainListener> = new Set<MicGainListener>();
  private readonly beforeLogoutListeners: Set<BeforeLogoutListener> = new Set<BeforeLogoutListener>();
  private readonly voiceRevokedListeners = new Set<VoiceRevokedListener>();
  private logoutWork?: Promise<void>;
  private uiPrefs?: Promise<void>;
  private glassSave: Promise<void> = Promise.resolve();
  private voiceModeSave: Promise<void> = Promise.resolve();
  private foreground: boolean = false;
  private observingGrip: boolean = false;
  private gripUnavailable: boolean = false;
  private gripSubscriptionFailed: boolean = false;
  private gripCandidate?: string;
  private stableGrip: string = 'center';
  private gripTimer: number = -1;
  private readonly gripInteractions: Set<string> = new Set<string>();

  private readonly onGripChanged = (status: motion.HoldingHandStatus): void => {
    if (!this.observingGrip) return;
    if (status === motion.HoldingHandStatus.UNKNOWN_STATUS) {
      this.clearGripCandidate();
      return;
    }
    let side = 'center';
    if (status === motion.HoldingHandStatus.LEFT_HAND_HELD) side = 'left';
    if (status === motion.HoldingHandStatus.RIGHT_HAND_HELD) side = 'right';
    if (side === this.gripCandidate) return;
    this.clearGripCandidate();
    if (side === this.stableGrip) return;
    this.gripCandidate = side;
    this.gripTimer = setTimeout(() => {
      this.gripTimer = -1;
      this.gripCandidate = undefined;
      this.stableGrip = side;
      this.publishGrip();
    }, GRIP_STABILITY_MS);
  };

  private clearGripCandidate(): void {
    if (this.gripTimer >= 0) {
      clearTimeout(this.gripTimer);
      this.gripTimer = -1;
    }
    this.gripCandidate = undefined;
  }

  private publishGrip(): void {
    if (this.gripInteractions.size === 0) {
      AppStorage.setOrCreate<string>('oopzHandGrip', this.stableGrip);
    }
  }

  setGripInteractionActive(source: string, active: boolean): void {
    if (active) {
      this.gripInteractions.add(source);
    } else {
      this.gripInteractions.delete(source);
      this.publishGrip();
    }
  }

  private constructor() {
    this.initStorageDefaults();
    this.ws.setCallbacks({
      onStateChange: (connected: boolean) => {
        AppStorage.setOrCreate<boolean>('oopzWsConnected', connected);
      },
      onAccountReplaced: () => {
        this.voiceRevokedListeners.forEach((listener: VoiceRevokedListener) => listener());
      },
      onVoicePresence: (event: VoicePresenceChange) => {
        this.handleVoicePresence(event);
      },
      onChatMessage: (message: OopzChatMessage) => {
        this.handleIncomingMessage(message);
      },
      onReaction: (event: ChannelReactionEvent) => {
        this.handleReaction(event);
      },
      onMessageRecall: (areaId: string, channelId: string, messageId: string) => {
        this.handleMessageRecall(areaId, channelId, messageId);
      },
      onChannelStructureChange: (event: ChannelStructureEvent) => {
        this.handleChannelStructureChange(event);
      },
      onAreaOrRoleChange: (event: AreaOrRoleChangeEvent) => {
        this.handleAreaOrRoleChange(event);
      },
      onModerationChange: (event: ModerationEvent) => {
        this.handleModerationChange(event);
      }
    });
  }

  private initStorageDefaults(): void {
    AppStorage.setOrCreate<string>('oopzAccountUid', '');
    AppStorage.setOrCreate<string>('oopzDeviceId', '');
    AppStorage.setOrCreate<string>('oopzSelfName', '');
    AppStorage.setOrCreate<string>('oopzSelfAvatar', '');
    AppStorage.setOrCreate<string>('oopzSelfPid', '');
    AppStorage.setOrCreate<string>('oopzSelfGreeting', '');
    AppStorage.setOrCreate<boolean>('oopzWsConnected', false);
    AppStorage.setOrCreate<boolean>('oopzInCall', false);
    AppStorage.setOrCreate<string>('oopzCallAreaId', '');
    AppStorage.setOrCreate<string>('oopzCallChannelId', '');
    AppStorage.setOrCreate<string>('oopzCallAreaName', '');
    AppStorage.setOrCreate<string>('oopzCallChannelName', '');
    AppStorage.setOrCreate<boolean>('oopzCallMuted', false);
    AppStorage.setOrCreate<string>('oopzCallRates', '');
    AppStorage.setOrCreate<string>('oopzCallInput', '');
    AppStorage.setOrCreate<string>('oopzCallOutput', '');
    AppStorage.setOrCreate<string>('oopzCallVolumeType', '');
    AppStorage.setOrCreate<VoiceMode | ''>('oopzActiveVoiceMode', '');
    AppStorage.setOrCreate<string>('oopzCallProcessing', '');
    AppStorage.setOrCreate<string>('oopzCallAecSupport', '');
    AppStorage.setOrCreate<number>('oopzCallPeers', 0);
    AppStorage.setOrCreate<string>('oopzTaskStatus', '');
    AppStorage.setOrCreate<string>('oopzSdkVersion', '');
    AppStorage.setOrCreate<boolean>('oopzChatEmojiFontReady', false);
    AppStorage.setOrCreate<string>('oopzHandGrip', 'center');
    AppStorage.setOrCreate<boolean>('oopzGripEnabled', true);
    AppStorage.setOrCreate<boolean>('oopzGripSupported', false);
    AppStorage.setOrCreate<number>('oopzMicGain', DEFAULT_MIC_GAIN);
    AppStorage.setOrCreate<boolean>('oopzAppForeground', false);
    AppStorage.setOrCreate<boolean>('oopzRequestReturnRoom', false);
    if (!AppStorage.has('oopzThemeMode')) {
      AppStorage.setOrCreate<string>('oopzThemeMode', 'system');
    }
    AppStorage.setOrCreate<boolean>('oopzGlassEnabled', true);
    AppStorage.setOrCreate<VoiceMode>('oopzVoiceMode', DEFAULT_VOICE_MODE);
    AppStorage.setOrCreate<boolean>('oopzPeerCue', true);
    if (!AppStorage.has('oopzSystemIsDark')) {
      AppStorage.setOrCreate<boolean>('oopzSystemIsDark', true);
    }
    if (!AppStorage.has('oopzIsDark')) {
      AppStorage.setOrCreate<boolean>('oopzIsDark', true);
    }
    AppStorage.setOrCreate<boolean>('oopzTrayOnClose', true);
    if (!AppStorage.has('oopzIsPc')) {
      AppStorage.setOrCreate<boolean>('oopzIsPc', false);
    }
    AppStorage.setOrCreate<boolean>('oopzInTray', false);
  }

  bind(context: common.UIAbilityContext): void {
    if (this.credStore === undefined) {
      this.credStore = new OopzCredStore(context);
    }
    if (this.unreadReady === undefined) {
      this.unreadReady = UnreadPersistence.fromContext(context).then((persistence: UnreadPersistence): void => {
        this.unreadPersistence = persistence;
      }).catch(() => {});
    }
  }

  loadUiPrefs(context: common.UIAbilityContext): Promise<void> {
    if (this.uiPrefs === undefined) {
      this.uiPrefs = this.readUiPrefs(context);
    }
    return this.uiPrefs;
  }

  private async readUiPrefs(context: common.UIAbilityContext): Promise<void> {
    try {
      const pref = await preferences.getPreferences(context, UI_PREF_NAME);
      const glassEnabled = await pref.get('glassEnabled', true);
      AppStorage.setOrCreate<boolean>('oopzGlassEnabled', glassEnabled !== false);
      const themeMode = String(await pref.get('themeMode', 'system'));
      this.applyThemeMode(themeMode);
      const gripEnabled = Boolean(await pref.get('gripEnabled', true));
      const micGain = Number(await pref.get('micGain', DEFAULT_MIC_GAIN));
      const trayOnClose = Boolean(await pref.get('trayOnClose', true));
      const micCue = Boolean(await pref.get('micCue', false));
      const peerCue = Boolean(await pref.get('peerCue', true));
      const voiceMode = String(await pref.get('voiceMode', DEFAULT_VOICE_MODE));
      AppStorage.setOrCreate<boolean>('oopzGripEnabled', gripEnabled);
      this.setMicGain(undefined, micGain, false);
      AppStorage.setOrCreate<boolean>('oopzTrayOnClose', trayOnClose);
      AppStorage.setOrCreate<boolean>('oopzMicCue', micCue);
      AppStorage.setOrCreate<boolean>('oopzPeerCue', peerCue);
      AppStorage.setOrCreate<VoiceMode>('oopzVoiceMode', resolveVoiceMode(voiceMode));
      if (await pref.has('immersiveLight')) {
        await pref.delete('immersiveLight');
        await pref.flush();
      }
    } catch {
      hilog.warn(0x0, TAG, 'loadUiPrefs failed');
    }
    this.updateGripObserver();
  }

  private applyThemeMode(mode: string): void {
    const clean = mode === 'light' || mode === 'dark' ? mode : 'system';
    const sysDark = AppStorage.get<boolean>('oopzSystemIsDark') ?? true;
    const isDark = resolveIsDark(clean, sysDark);
    AppStorage.setOrCreate<string>('oopzThemeMode', clean);
    AppStorage.setOrCreate<boolean>('oopzIsDark', isDark);
    this.themeListeners.forEach((listener: ThemeListener): void => listener(isDark));
  }

  updateSystemTheme(isDark: boolean): void {
    AppStorage.setOrCreate<boolean>('oopzSystemIsDark', isDark);
    if ((AppStorage.get<string>('oopzThemeMode') ?? 'system') === 'system') {
      this.applyThemeMode('system');
    }
  }

  subscribeTheme(listener: ThemeListener): () => void {
    return subscribe(this.themeListeners, (isDark: boolean): void => listener(isDark));
  }

  setThemeMode(context: common.UIAbilityContext | undefined, mode: string): void {
    this.applyThemeMode(mode);
    if (context !== undefined) {
      this.saveUiPrefValue(context, 'themeMode', mode);
    }
  }

  async setVoiceMode(context: common.UIAbilityContext | undefined, mode: VoiceMode): Promise<void> {
    if (context !== undefined) await this.loadUiPrefs(context);
    AppStorage.setOrCreate<VoiceMode>('oopzVoiceMode', mode);
    if (context !== undefined) {
      this.voiceModeSave = this.voiceModeSave.then(() => this.saveUiPrefValue(context, 'voiceMode', mode));
      await this.voiceModeSave;
    }
  }

  setGlassEnabled(context: common.UIAbilityContext | undefined, enabled: boolean): Promise<void> {
    AppStorage.setOrCreate<boolean>('oopzGlassEnabled', enabled);
    if (context !== undefined) {
      this.glassSave = this.glassSave.then(() => this.saveUiPrefValue(context, 'glassEnabled', enabled));
    }
    return this.glassSave;
  }

  setGripEnabled(context: common.UIAbilityContext | undefined, enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('oopzGripEnabled', enabled);
    this.updateGripObserver();
    if (context !== undefined) {
      this.saveUiPrefValue(context, 'gripEnabled', enabled);
    }
  }

  setForeground(foreground: boolean): void {
    if (this.foreground === foreground) return;
    this.foreground = foreground;
    AppStorage.setOrCreate<boolean>('oopzAppForeground', foreground);
    this.updateGripObserver();
  }

  private updateGripObserver(): void {
    const supported = !this.gripUnavailable && deviceInfo.deviceType === 'phone' &&
      supportsApi(20, 'SystemCapability.MultimodalAwareness.Motion');
    const shouldObserve = supported && this.foreground &&
      (AppStorage.get<boolean>('oopzGripEnabled') ?? true);
    if (shouldObserve !== this.observingGrip) {
      this.observingGrip = shouldObserve;
      try {
        if (shouldObserve) {
          motion.on('holdingHandChanged', this.onGripChanged);
          this.gripSubscriptionFailed = false;
        } else {
          motion.off('holdingHandChanged', this.onGripChanged);
        }
      } catch (error) {
        this.observingGrip = false;
        const code = (error as BusinessError).code;
        this.gripUnavailable = code === 801 || code === 201;
        this.gripSubscriptionFailed = shouldObserve;
        hilog.info(0x0, TAG, 'Holding hand subscription unavailable, code=%{public}d', code);
      }
    }
    AppStorage.setOrCreate<boolean>('oopzGripSupported', supported && !this.gripSubscriptionFailed);
    if (!this.observingGrip) {
      this.clearGripCandidate();
      this.stableGrip = 'center';
      this.publishGrip();
    }
  }

  setMicGain(context: common.UIAbilityContext | undefined, value: number, commit: boolean): void {
    const gain = Number.isFinite(value) ? Math.max(0, Math.min(MAX_MIC_GAIN, value)) : DEFAULT_MIC_GAIN;
    const changed = AppStorage.get<number>('oopzMicGain') !== gain;
    AppStorage.setOrCreate<number>('oopzMicGain', gain);
    if (changed) this.micGainListeners.forEach((listener: MicGainListener): void => listener(gain));
    if (commit && context !== undefined) {
      this.saveUiPrefValue(context, 'micGain', gain);
    }
  }

  setTrayOnClose(context: common.UIAbilityContext | undefined, enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('oopzTrayOnClose', enabled);
    if (context !== undefined) {
      this.saveUiPrefValue(context, 'trayOnClose', enabled);
    }
  }

  setMicCue(context: common.UIAbilityContext | undefined, enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('oopzMicCue', enabled);
    if (context !== undefined) this.saveUiPrefValue(context, 'micCue', enabled);
  }

  setPeerCue(context: common.UIAbilityContext | undefined, enabled: boolean): void {
    AppStorage.setOrCreate<boolean>('oopzPeerCue', enabled);
    if (context !== undefined) this.saveUiPrefValue(context, 'peerCue', enabled);
  }

  private saveUiPrefValue(context: common.UIAbilityContext, key: string, value: preferences.ValueType): Promise<void> {
    return preferences.getPreferences(context, UI_PREF_NAME).then(async (pref) => {
      await pref.put(key, value);
      await pref.flush();
    }).catch(() => {});
  }

  subscribeMicGain(listener: MicGainListener): () => void {
    return subscribe(this.micGainListeners, (gain: number): void => listener(gain));
  }

  subscribePresence(listener: PresenceListener): () => void {
    return subscribe(this.presenceListeners, (areaId: string, channelId: string): void => listener(areaId, channelId));
  }

  subscribeChat(listener: ChatListener): () => void {
    return subscribe(this.chatListeners, (channelId: string, change: ChatChange, messageId?: string,
      appended?: OopzChatMessage): void => listener(channelId, change, messageId, appended));
  }

  subscribeBeforeLogout(listener: BeforeLogoutListener): () => void {
    return subscribe(this.beforeLogoutListeners, (): Promise<void> => listener());
  }

  isLoggingOut(): boolean {
    return this.logoutWork !== undefined;
  }

  private syncCredStorage(cred?: OopzCred): void {
    AppStorage.setOrCreate<string>('oopzAccountUid', cred !== undefined ? cred.personUid : '');
    AppStorage.setOrCreate<string>('oopzDeviceId', cred !== undefined ? cred.deviceId : '');
    this.resetOfficialStickers();
  }

  private resetOfficialStickers(): void {
    this.officialStickers.clear();
    this.officialStickersRetryAt = 0;
    this.officialStickersLoading = undefined;
  }

  getOfficialStickerUrl(id: string): string {
    return this.officialStickers.urlFor(id);
  }

  ensureOfficialStickers(): Promise<boolean> {
    if (this.officialStickersLoading !== undefined) return this.officialStickersLoading;
    const cred = this.session.getCred();
    if (!cred || this.logoutWork !== undefined || this.officialStickers.size() > 0 ||
      Date.now() < this.officialStickersRetryAt) return Promise.resolve(false);
    this.officialStickersLoading = this.loadOfficialStickers(cred);
    return this.officialStickersLoading;
  }

  private async loadOfficialStickers(cred: OopzCred): Promise<boolean> {
    try {
      const entries = await this.session.getOfficialStickers();
      if (this.session.getCred() !== cred || entries.length === 0) return false;
      this.officialStickers.replace(entries);
      return true;
    } catch {
      return false;
    } finally {
      if (this.session.getCred() === cred) {
        this.officialStickersRetryAt = Date.now() + 60000;
        this.officialStickersLoading = undefined;
      }
    }
  }

  private cachePerson(person: OopzPersonInfo): void {
    if (person.uid.length > 0) {
      this.personByUid.set(person.uid, person);
    }
    if (person.pid > 0) {
      this.personByPid.set(person.pid, person);
    }
  }

  getPersonByUid(uid: string): OopzPersonInfo | undefined {
    return this.personByUid.get(uid);
  }

  getPersonByPid(pid: number): OopzPersonInfo | undefined {
    return this.personByPid.get(pid);
  }

  async restore(): Promise<OopzCred | undefined> {
    if (this.logoutWork !== undefined) await this.logoutWork;
    if (this.credStore === undefined) {
      return undefined;
    }
    const revision = this.sessionRevision;
    const cred = await this.credStore.loadCred();
    if (revision !== this.sessionRevision) return this.session.getCred();
    if (cred !== undefined) {
      this.session.setCred(cred);
      this.syncCredStorage(cred);
      await this.restoreUnread(cred.personUid);
    }
    return cred;
  }

  async seedAndSaveCred(deviceId: string, personUid: string, jwt: string): Promise<OopzCred> {
    this.sessionRevision++;
    const cred = this.session.seedCred(deviceId, personUid, jwt);
    this.syncCredStorage(cred);
    if (this.credStore !== undefined) {
      try {
        await this.credStore.saveCred(cred);
      } catch {
        hilog.warn(0x0, TAG, 'Unable to persist seeded cred');
      }
    }
    await this.restoreUnread(cred.personUid);
    return cred;
  }

  async loadDeviceId(): Promise<string> {
    if (this.credStore === undefined) {
      return '';
    }
    let deviceId = await this.credStore.loadDeviceId();
    if (deviceId.length === 0) {
      deviceId = util.generateRandomUUID(true);
      await this.credStore.saveDeviceId(deviceId);
    }
    return deviceId;
  }

  async login(phone: string, password: string, deviceId: string): Promise<OopzCred> {
    const cred = await this.session.login(phone, password, deviceId);
    this.sessionRevision++;
    if (this.credStore !== undefined) {
      await this.credStore.saveCred(cred);
    }
    this.syncCredStorage(cred);
    await this.restoreUnread(cred.personUid);
    return cred;
  }

  async createQrLogin(deviceId: string): Promise<OopzQrLoginTicket> {
    return await this.session.createQrLogin(deviceId);
  }

  async pollQrLogin(deviceId: string, code: string): Promise<OopzQrLoginStatus> {
    return await this.session.pollQrLogin(deviceId, code);
  }

  async cancelQrLogin(deviceId: string, code: string): Promise<void> {
    await this.session.cancelQrLogin(deviceId, code);
  }

  async completeQrLogin(deviceId: string, status: OopzQrLoginStatus): Promise<OopzCred> {
    const cred = await this.session.acceptQrLogin(deviceId, status);
    this.sessionRevision++;
    if (this.credStore !== undefined) {
      await this.credStore.saveCred(cred);
    }
    this.syncCredStorage(cred);
    await this.restoreUnread(cred.personUid);
    return cred;
  }

  async sendSmsCode(deviceId: string, phone: string, countryCode: string, ticket: string,
    randStr: string): Promise<void> {
    await this.session.sendSmsCode(deviceId, phone, countryCode, ticket, randStr);
  }

  async loginBySms(deviceId: string, phone: string, smsCode: string, countryCode: string): Promise<OopzCred> {
    const cred = await this.session.loginBySms(deviceId, phone, smsCode, countryCode);
    this.sessionRevision++;
    if (this.credStore !== undefined) {
      await this.credStore.saveCred(cred);
    }
    this.syncCredStorage(cred);
    await this.restoreUnread(cred.personUid);
    return cred;
  }

  private async restoreUnread(personUid: string): Promise<void> {
    if (this.unreadReady !== undefined) await this.unreadReady;
    const currentUid = this.session.getCred()?.personUid ?? '';
    if (currentUid !== personUid) return;
    this.unreadChatByChannel.clear();
    if (this.unreadPersistence === undefined || personUid.length === 0) return;
    try {
      const states = await this.unreadPersistence.list(personUid);
      if ((this.session.getCred()?.personUid ?? '') !== personUid) return;
      for (const state of states) {
        if (state.unreadCount > 0) {
          const unread = new Set<string>();
          if (state.latestMessageId.length > 0) unread.add(state.latestMessageId);
          this.unreadChatByChannel.set(state.channelId, unread);
        }
      }
    } catch {
      hilog.warn(0x0, TAG, 'Unable to restore persisted unread state');
    }
  }

  private persistUnread(personUid: string, message: OopzChatMessage): void {
    const messageId = message.messageId || chatClientMessageKey(message);
    if (this.unreadPersistence === undefined || personUid.length === 0 || messageId.length === 0) return;
    this.unreadPersistence.recordUnread(personUid, message.channelId, messageId, message.timestampMs,
      message.areaId).catch(() => {});
  }

  private persistRead(personUid: string, channelId: string): void {
    if (this.unreadPersistence === undefined || personUid.length === 0 || channelId.length === 0) return;
    const messages = this.messagesByChannel.get(channelId) ?? [];
    const latest = messages[messages.length - 1];
    if (latest === undefined) return;
    const messageId = latest.messageId || chatClientMessageKey(latest);
    if (messageId.length === 0) return;
    this.unreadPersistence.markRead(personUid, channelId, latest.timestampMs, messageId, latest.areaId).catch(() => {});
  }

  logout(): Promise<void> {
    if (this.logoutWork === undefined) {
      this.logoutWork = this.finishLogout().finally(() => { this.logoutWork = undefined; });
    }
    return this.logoutWork;
  }

  private async finishLogout(): Promise<void> {
    this.sessionRevision++;
    await Promise.all(Array.from(this.beforeLogoutListeners, (listener: BeforeLogoutListener) => listener()));
    if (this.unreadReady !== undefined) await this.unreadReady;
    const oldPersonUid = this.session.getCred()?.personUid ?? '';
    if (this.unreadPersistence !== undefined && oldPersonUid.length > 0) {
      await this.unreadPersistence.clearPerson(oldPersonUid).catch(() => {});
    }
    this.ws.stop();
    this.session.clearCred();
    this.selfProfile = undefined;
    this.areas = [];
    this.areaMemberIds.clear();
    this.departedAreas.clear();
    this.channels = [];
    this.channelsByArea.clear();
    this.selectedChannelArea = '';
    this.latestChannelRead.clear();
    this.areaDetailById.clear();
    this.channelGroupsByArea.clear();
    this.membersByChannel.clear();
    this.messagesByChannel.clear();
    this.chatByIdentity.clear();
    this.unreadChatByChannel.clear();
    this.recalledIds.clear();
    this.chatReactions.clear();
    this.pendingRecalls.clear();
    this.pendingRobots.clear();
    this.pendingReactions.clear();
    this.reactionReads.clear();
    this.reactionQueue.clear();
    this.personByUid.clear();
    this.personByPid.clear();
    this.syncCredStorage(undefined);
    AppStorage.setOrCreate<string>('oopzSelfName', '');
    AppStorage.setOrCreate<string>('oopzSelfAvatar', '');
    AppStorage.setOrCreate<string>('oopzSelfPid', '');
    AppStorage.setOrCreate<string>('oopzSelfGreeting', '');
    AppStorage.setOrCreate<boolean>('oopzWsConnected', false);
    this.updateCallStorage(false, '', '', '', '', false, 0, '');
    if (this.credStore !== undefined) {
      await this.credStore.clearCred();
    }
  }

  updateCallStorage(inCall: boolean, areaId: string, channelId: string, areaName: string, channelName: string,
    muted: boolean, peers: number, rates: string): void {
    AppStorage.setOrCreate<boolean>('oopzInCall', inCall);
    AppStorage.setOrCreate<string>('oopzCallAreaId', areaId);
    AppStorage.setOrCreate<string>('oopzCallChannelId', channelId);
    AppStorage.setOrCreate<string>('oopzCallAreaName', areaName);
    AppStorage.setOrCreate<string>('oopzCallChannelName', channelName);
    AppStorage.setOrCreate<boolean>('oopzCallMuted', muted);
    AppStorage.setOrCreate<number>('oopzCallPeers', peers);
    AppStorage.setOrCreate<string>('oopzCallRates', rates);
  }

  async loadSelfProfile(): Promise<OopzPersonInfo | undefined> {
    const cred = this.session.getCred();
    if (cred === undefined) return undefined;
    try {
      const profile = await this.session.selfProfile();
      if (this.session.getCred() !== cred) return undefined;
      this.selfProfile = profile;
      this.cachePerson(profile);
      AppStorage.setOrCreate<string>('oopzSelfName', profile.name);
      AppStorage.setOrCreate<string>('oopzSelfAvatar', profile.avatar);
      AppStorage.setOrCreate<string>('oopzSelfPid', profile.pid > 0 ? String(profile.pid) : '');
      AppStorage.setOrCreate<string>('oopzSelfGreeting', profile.greeting);
      return profile;
    } catch {
      hilog.warn(0x0, TAG, 'loadSelfProfile failed');
      return undefined;
    }
  }

  async loadAreas(): Promise<OopzArea[]> {
    const cred = this.session.getCred();
    const previous = this.areas;
    const areas = await this.session.areas();
    if (this.session.getCred() !== cred) return [];
    if (cred && previous === this.areas) this.setAreas(cred, areas);
    return this.areas;
  }

  private setAreas(cred: OopzCred, areas: OopzArea[]): void {
    this.areas = areas;
    for (const area of areas) this.departedAreas.delete(area.areaId);
    this.ws.start(cred, areas.map((area: OopzArea): string => area.areaId));
  }

  private checkMembershipSession(cred: OopzCred): void {
    if (this.logoutWork || this.session.getCred() !== cred) throw new Error('Oopz 会话已切换');
  }

  async enterArea(area: DiscoveryArea): Promise<void> {
    const cred = this.session.getCred();
    if (!cred || this.logoutWork || this.membershipBusy) throw new Error('请稍后再试');
    this.membershipBusy = true;
    const id = area.areaId;
    try {
      await this.session.enterArea(id);
      this.checkMembershipSession(cred);
      this.departedAreas.delete(id);
      // Enter has committed. A failed secondary read should not require a second join.
      await this.readAreaChannels(id, false).catch(() => undefined);
      this.checkMembershipSession(cred);
      const detail = await this.loadAreaDetail(id, true).catch(() => undefined);
      this.checkMembershipSession(cred);
      const page = await this.admin.getAreaMembers(id, 0, 50).catch(() => undefined);
      this.checkMembershipSession(cred);
      const refreshed = await this.session.areas().catch(() => this.areas);
      this.checkMembershipSession(cred);
      const areas = refreshed.filter((item: OopzArea): boolean => !this.departedAreas.has(item.areaId));
      if (!joinedArea(id, areas)) {
        if (detail?.subscribed === false) throw new Error('尚未加入该域，请检查加入条件');
        // Subscription list replication can lag behind enter. Preserve the exact target ID.
        const fallback: OopzArea = { areaId: id, name: detail?.name || area.name, code: detail?.code || area.code,
          avatar: detail?.avatar || area.avatar, banner: detail?.banner || area.banner, owner: '', level: 0 };
        areas.push(joinedArea(id, this.areas) ?? fallback);
      }
      this.setAreas(cred, areas);
      if (page) {
        const ids = page.members.map((member): string => member.uid);
        this.areaMemberIds.set(id, ids);
        this.ensurePersons(ids).catch(() => {});
      }
    } finally {
      this.membershipBusy = false;
    }
  }

  async quitArea(id: string): Promise<void> {
    const cred = this.session.getCred();
    const area = joinedArea(id, this.areas);
    if (!cred || !area || this.logoutWork || this.membershipBusy) throw new Error('请稍后再试');
    if (area.owner === cred.personUid || this.getAreaDetail(id)?.isOwner) throw new Error('域主无法直接退出域');
    this.membershipBusy = true;
    try {
      await this.session.quitArea(id);
      if (this.session.getCred() !== cred) return;
      this.departedAreas.add(id);
      this.setAreas(cred, this.areas.filter((item: OopzArea): boolean => item.areaId !== id));
      const channels = new Set<string>();
      for (const channel of this.channelsByArea.get(id) ?? []) channels.add(channel.channelId);
      this.messagesByChannel.forEach((messages: OopzChatMessage[], channel: string): void => {
        if (messages.some((message: OopzChatMessage): boolean => message.areaId === id)) channels.add(channel);
      });
      this.latestChannelRead.delete(id);
      this.channelsByArea.delete(id);
      this.channelGroupsByArea.delete(id);
      this.areaDetailById.delete(id);
      this.areaMemberIds.delete(id);
      if (this.selectedChannelArea === id) {
        this.selectedChannelArea = '';
        this.channels = [];
      }
      for (const channel of channels) {
        this.membersByChannel.delete(channel);
        this.messagesByChannel.delete(channel);
        this.chatByIdentity.delete(channel);
        this.unreadChatByChannel.delete(channel);
        this.recalledIds.delete(channel);
        this.chatReactions.delete(channel);
      }
      if (this.unreadPersistence) {
        const removed = await this.unreadPersistence.clearArea(cred.personUid, id, channels).catch((): string[] => []);
        if (this.session.getCred() === cred) {
          for (const channel of removed) this.unreadChatByChannel.delete(channel);
        }
      }
    } finally {
      this.membershipBusy = false;
    }
  }

  async loadChannels(areaId: string, useCached: boolean = false): Promise<OopzVoiceChannel[]> {
    this.selectedChannelArea = areaId;
    const cached = this.channelsByArea.get(areaId);
    if (useCached && cached) {
      this.channels = cached;
      await this.loadAreaPresence(areaId, cached);
      return cached;
    }
    return (await this.readAreaChannels(areaId)).channels;
  }

  // Presence is account-wide. Keep the server cache intact, but only render "me" in the
  // channel confirmed by this device's RTC session. Callers may append a local preview.
  visibleVoiceMembers(channelId: string, locallyJoined: boolean): OopzChannelMember[] {
    const members = this.membersByChannel.get(channelId) ?? [];
    const self = this.session.getCred()?.personUid;
    return locallyJoined ? members.slice() : members.filter((member: OopzChannelMember) => member.uid !== self);
  }

  async loadAreaPresence(areaId: string, channels: OopzVoiceChannel[], notify: boolean = false): Promise<void> {
    const voiceOnly = channels.filter((c: OopzVoiceChannel): boolean =>
      c.type === 'VOICE' || c.type === 'AUDIO');
    if (areaId.length === 0 || voiceOnly.length === 0) {
      return;
    }
    const ids = voiceOnly.map((c: OopzVoiceChannel): string => c.channelId);
    const cred = this.session.getCred();
    try {
      const map = await this.session.channelMembers(areaId, ids);
      if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) return;
      const uids = new Set<string>();
      for (const cid of ids) {
        const list = map.get(cid) ?? [];
        this.membersByChannel.set(cid, list);
        for (const m of list) {
          uids.add(m.uid);
        }
      }
      await this.ensurePersons(Array.from(uids));
      if (notify && this.session.getCred() === cred) {
        for (const cid of ids) this.notifyPresence(areaId, cid);
      }
    } catch {
      hilog.warn(0x0, TAG, 'loadAreaPresence failed for area=%{public}s', areaId);
    }
  }

  async loadChannelMessages(areaId: string, channelId: string, before?: string): Promise<OopzChatMessage[]> {
    if (areaId.length === 0 || channelId.length === 0) {
      return [];
    }
    const cred = this.session.getCred();
    const previous = before ? undefined : new Set<OopzChatMessage>(this.messagesByChannel.get(channelId) ?? []);
    const fetched = await this.session.getChannelMessages(areaId, channelId, 30, before);
    if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) return [];
    const current = this.messagesByChannel.get(channelId) ?? [];
    const fetchedIds = new Set<string>(fetched.map((msg: OopzChatMessage): string => msg.messageId));
    const existing = previous === undefined ? current : current.filter((msg: OopzChatMessage): boolean =>
      !msg.messageId || fetchedIds.has(msg.messageId) || !previous.has(msg));
    const merged = this.updateChatCache(channelId, fetched.concat(existing));
    const senderUids: string[] = [];
    for (const msg of merged) {
      senderUids.push(msg.senderUid);
      if (msg.mentionList) senderUids.push(...msg.mentionList);
      if (msg.reference) senderUids.push(msg.reference.senderUid, ...(msg.reference.mentionList ?? []));
    }
    await this.ensurePersons(senderUids);
    if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) return [];
    this.chatListeners.forEach((listener: ChatListener): void => listener(channelId, 'history'));
    this.refreshChatReactions(areaId, channelId, Array.from(fetchedIds));
    return this.messagesByChannel.get(channelId) ?? [];
  }

  async sendChannelMessage(areaId: string, channelId: string, text: string,
    options?: OopzChatSendOptions): Promise<OopzChatMessage> {
    const cred = this.session.getCred();
    if (cred && options?.clientMessageId) {
      const clientKey = `client/${encodeURIComponent(cred.personUid)}/${options.clientMessageId}`;
      const acknowledged = this.chatByIdentity.get(channelId)?.get(clientKey);
      if (acknowledged?.messageId) return acknowledged;
    }
    if (options?.mentions?.isMentionAll) {
      await this.requireFreshPrivilege(areaId, OopzPrivilege.MENTION_ALL, '提及全体成员');
    }
    if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) throw new Error('当前会话或域已变更');
    if (options?.reference && this.isChatMessageRecalled(channelId, options.reference.messageId)) {
      throw new Error('引用的消息已撤回，请取消引用后再发送');
    }
    const sent = await this.session.sendChannelMessage(areaId, channelId, text, options);
    if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) return sent;
    const result = this.appendMessage(channelId, sent);
    this.notifyChatAppend(channelId, sent, result);
    return sent;
  }

  private appendMessage(channelId: string, msg: OopzChatMessage): ChatAppendResult {
    if (msg.reactions?.length && msg.messageId) this.reactionReads.delete(channelId + '/' + msg.messageId);
    const messages = this.messagesByChannel.get(channelId) ?? [];
    const index = this.chatByIdentity.get(channelId) ?? new Map<string, OopzChatMessage>();
    const known = (!!msg.messageId && index.has('server/' + msg.messageId)) || index.has(chatClientMessageKey(msg));
    const last = messages[messages.length - 1];
    if (known || this.chatReactions.get(channelId)?.has(msg.messageId) || this.isChatMessageRecalled(channelId, msg.messageId) ||
      this.isChatMessageRecalled(channelId, chatClientMessageKey(msg)) ||
      (last !== undefined && msg.timestampMs < last.timestampMs)) {
      this.updateChatCache(channelId, messages.concat([msg]), msg);
      return known ? 'known' : 'merged';
    }
    messages.push(msg);
    this.messagesByChannel.set(channelId, messages);
    this.indexChatMessage(index, msg);
    this.chatByIdentity.set(channelId, index);
    return 'appended';
  }

  private notifyChatAppend(channelId: string, message: OopzChatMessage, result: ChatAppendResult): void {
    const appended = result === 'appended' ? message : undefined;
    this.chatListeners.forEach((listener: ChatListener): void => listener(channelId, 'append', undefined, appended));
  }

  private indexChatMessage(index: Map<string, OopzChatMessage>, message: OopzChatMessage): void {
    if (message.messageId) index.set('server/' + message.messageId, message);
    const clientKey = chatClientMessageKey(message);
    if (clientKey) index.set(clientKey, message);
  }

  getChatMessage(channelId: string, messageId: string): OopzChatMessage | undefined {
    return this.chatByIdentity.get(channelId)?.get('server/' + messageId);
  }

  unreadChatChannels(): string[] {
    return Array.from(this.unreadChatByChannel.keys());
  }

  markChatRead(channelId: string): boolean {
    const changed = this.unreadChatByChannel.delete(channelId);
    this.persistRead(this.session.getCred()?.personUid ?? '', channelId);
    return changed;
  }

  isChatMessageRecalled(channelId: string, messageId: string): boolean {
    return this.recalledIds.get(channelId)?.has(messageId) ?? false;
  }

  private withChatReactions(msg: OopzChatMessage, reactions: OopzChatReaction[]): OopzChatMessage {
    if (sameChatReactions(msg.reactions, reactions)) return msg;
    return {
      messageId: msg.messageId, clientMessageId: msg.clientMessageId,
      areaId: msg.areaId, channelId: msg.channelId, senderUid: msg.senderUid, target: msg.target,
      content: msg.content, mentionList: msg.mentionList, isMentionAll: msg.isMentionAll,
      timestampMs: msg.timestampMs, attachments: msg.attachments,
      referenceMessageId: msg.referenceMessageId, reference: msg.reference, reactions: reactions
    };
  }

  private updateChatCache(channelId: string, messages: OopzChatMessage[],
    latest?: OopzChatMessage): OopzChatMessage[] {
    const recalled = this.recalledIds.get(channelId);
    const saved = this.chatReactions.get(channelId);
    const selfUid = this.session.getCred()?.personUid ?? '';
    const serverByClient = new Map<string, string>();
    // A recall can arrive before the send acknowledgement that links the two IDs.
    for (const msg of messages) {
      if (!msg.messageId || !msg.clientMessageId) continue;
      const clientKey = chatClientMessageKey(msg);
      serverByClient.set(clientKey, msg.messageId);
      if (recalled?.has(msg.messageId)) recalled.add(clientKey);
    }
    const merged: OopzChatMessage[] = [];
    const positions = new Map<string, number>();
    for (const msg of messages) {
      const clientKey = chatClientMessageKey(msg);
      const serverId = msg.messageId || serverByClient.get(clientKey) || '';
      const key = serverId ? 'server/' + serverId : clientKey;
      if (recalled?.has(serverId) || recalled?.has(clientKey)) continue;
      const index = positions.get(key);
      if (index === undefined) {
        if (key) positions.set(key, merged.length);
        const stored = saved?.get(serverId);
        merged.push(stored === undefined ? msg :
          this.withChatReactions(msg, mergeChatReactions(msg.reactions ?? [], stored, selfUid)));
      } else {
        const cached = merged[index];
        const preferIncoming = !!msg.messageId && (!cached.messageId || (!cached.clientMessageId && !!msg.clientMessageId));
        const primary = preferIncoming ? msg : cached;
        const fallback = preferIncoming ? cached : msg;
        const referenceId = primary.referenceMessageId || fallback.referenceMessageId;
        const fallbackReference = fallback.reference?.messageId === referenceId ? fallback.reference : undefined;
        const reference = fallbackReference?.recalled ? fallbackReference : (primary.reference ?? fallbackReference);
        const content = primary.content || fallback.content;
        const sender = primary.senderUid || fallback.senderUid;
        const target = primary.target || fallback.target;
        const mentions = !primary.mentionList?.length && fallback.mentionList?.length ?
          fallback.mentionList : primary.mentionList;
        const all = fallback.isMentionAll === true ? true : primary.isMentionAll;
        // History is prepended, live echoes are appended. Prefer the fresh media URL even when
        // the other message has the more complete client/server identity.
        const attachments = msg === latest ? mergeChatAttachments(msg.attachments, cached.attachments) :
          mergeChatAttachments(cached.attachments, msg.attachments);
        const reactions = msg === latest ?
          mergeChatReactions(msg.reactions ?? [], cached.reactions ?? [], selfUid) :
          mergeChatReactions(cached.reactions ?? [], msg.reactions ?? [], selfUid);
        if (referenceId !== primary.referenceMessageId || reference !== primary.reference ||
          mentions !== primary.mentionList || all !== primary.isMentionAll ||
          sender !== primary.senderUid || target !== primary.target ||
          content !== primary.content || attachments !== primary.attachments ||
          !sameChatReactions(primary.reactions, reactions)) {
          merged[index] = {
            messageId: primary.messageId,
            clientMessageId: primary.clientMessageId,
            areaId: primary.areaId,
            channelId: primary.channelId,
            senderUid: sender,
            target: target,
            content: content,
            mentionList: mentions,
            isMentionAll: all,
            timestampMs: primary.timestampMs,
            attachments: attachments,
            referenceMessageId: referenceId,
            reference: reference,
            reactions: reactions
          };
        } else {
          merged[index] = primary;
        }
      }
    }
    merged.sort((a: OopzChatMessage, b: OopzChatMessage): number => a.timestampMs - b.timestampMs);
    const index = new Map<string, OopzChatMessage>();
    for (const message of merged) {
      this.indexChatMessage(index, message);
      if (saved?.has(message.messageId)) saved.set(message.messageId, message.reactions ?? []);
    }
    this.chatByIdentity.set(channelId, index);
    this.messagesByChannel.set(channelId, merged);
    return merged;
  }

  getChatReactions(channelId: string, messageId: string): OopzChatReaction[] {
    return this.getChatMessage(channelId, messageId)?.reactions ?? this.chatReactions.get(channelId)?.get(messageId) ?? [];
  }

  canReactToMessage(channelId: string, messageId: string): boolean {
    const cred = this.session.getCred();
    const message = this.getChatMessage(channelId, messageId);
    if (!message?.senderUid || message.areaId && this.departedAreas.has(message.areaId)) return false;
    return canToggleChatReaction(messageId, this.isChatMessageRecalled(channelId, messageId),
      cred !== undefined && cred.personUid.length > 0);
  }

  // Fetch separately so a slow or unavailable reactions service cannot hide the history page.
  async refreshChatReactions(areaId: string, channelId: string, ids: string[]): Promise<void> {
    const cred = this.session.getCred();
    if (!cred || !areaId || !channelId || this.departedAreas.has(areaId)) return;
    const requested = Array.from(new Set<string>(ids)).filter((id: string): boolean => {
      const message = this.getChatMessage(channelId, id);
      return !!id && id !== '0' && message !== undefined && message.areaId === areaId &&
        !this.isChatMessageRecalled(channelId, id);
    });
    const prefix = channelId + '/';
    const sequence = ++this.reactionSequence;
    for (const id of requested) this.reactionReads.set(prefix + id, sequence);
    for (let start = 0; start < requested.length; start += 30) {
      const page = requested.slice(start, start + 30);
      try {
        if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) continue;
        const snapshots = await this.session.getChannelReactions(page);
        if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) continue;
        let changed = false;
        for (const id of page) {
          const next = snapshots.get(id);
          if (next === undefined || this.reactionReads.get(prefix + id) !== sequence ||
            this.getChatMessage(channelId, id)?.areaId !== areaId ||
            sameChatReactions(this.getChatReactions(channelId, id), next)) continue;
          if (this.applyChatReactions(channelId, id, next, true, false)) changed = true;
        }
        if (changed) this.chatListeners.forEach((listener: ChatListener): void => listener(channelId, 'reaction'));
      } catch {
        // A failed lookup is not an empty snapshot. Retain the last known state.
        hilog.warn(0x0, TAG, 'Reaction refresh unavailable');
      } finally {
        for (const id of page) {
          if (this.reactionReads.get(prefix + id) === sequence) this.reactionReads.delete(prefix + id);
        }
      }
    }
  }

  private handleReaction(event: ChannelReactionEvent): void {
    const cred = this.session.getCred();
    const channel = event.channel;
    const id = event.messageId;
    if (!cred || this.departedAreas.has(event.area) || this.getChatMessage(channel, id)?.areaId !== event.area ||
      this.isChatMessageRecalled(channel, id)) return;
    this.reactionReads.delete(channel + '/' + id);
    // An echo from our own device and a second signed-in device are indistinguishable.
    // Use idempotent self updates. Peer events need an authoritative count, since
    // a batch contains no participant list and repeated delivery is possible.
    if (event.person === cred.personUid) {
      const current = this.getChatReactions(channel, id);
      const next = event.type === 'REPLY' ? addChatReactionLocal(current, event.emoji, cred.personUid) :
        removeSelfReaction(current, event.emoji, cred.personUid);
      this.applyChatReactions(channel, id, next);
    }
    const queued = this.reactionQueue.get(channel);
    if (queued !== undefined) {
      queued.add(id);
      return;
    }
    const ids = new Set<string>([id]);
    this.reactionQueue.set(channel, ids);
    setTimeout(() => {
      if (this.reactionQueue.get(channel) !== ids) return;
      this.reactionQueue.delete(channel);
      if (this.session.getCred() === cred) this.refreshChatReactions(event.area, channel, Array.from(ids));
    }, 120);
  }

  applyChatReactions(channelId: string, messageId: string, reactions: OopzChatReaction[],
    replace: boolean = true, notify: boolean = true): boolean {
    if (!channelId || !messageId || this.isChatMessageRecalled(channelId, messageId)) return false;
    const messages = this.messagesByChannel.get(channelId);
    const index = this.chatByIdentity.get(channelId);
    if (messages === undefined || index === undefined) return false;
    const position = messages.findIndex((msg: OopzChatMessage): boolean => msg.messageId === messageId);
    if (position < 0) return false;
    const message = messages[position];
    const next = replace ? reactions.slice() :
      mergeChatReactions(reactions, message.reactions ?? [], this.session.getCred()?.personUid ?? '');
    this.reactionReads.delete(channelId + '/' + messageId);
    if (sameChatReactions(message.reactions, next)) return true;
    const byMessage = this.chatReactions.get(channelId) ?? new Map<string, OopzChatReaction[]>();
    byMessage.set(messageId, next);
    this.chatReactions.set(channelId, byMessage);
    messages[position] = this.withChatReactions(message, next);
    this.indexChatMessage(index, messages[position]);
    if (notify) this.chatListeners.forEach((listener: ChatListener): void => listener(channelId, 'reaction', messageId));
    return true;
  }

  // Adds a reaction through the verified gimReaction request. Local state and
  // success feedback run only after HTTP 200 with status !== false. Removing a
  // reaction is still unverified, so toggling off a self reaction stays explicit.
  async toggleChatReaction(areaId: string, channelId: string, messageId: string, emoji: string): Promise<void> {
    const cred = this.session.getCred();
    const message = this.getChatMessage(channelId, messageId);
    if (!cred || !cred.personUid || !areaId || !channelId || !messageId || message === undefined ||
      message.channelId !== channelId || (message.areaId && message.areaId !== areaId) || this.departedAreas.has(areaId) ||
      !this.canReactToMessage(channelId, messageId)) {
      throw new Error('这条消息已无法回应');
    }
    if (emoji.trim().length === 0) throw new Error('请选择表情');
    const existing = this.getChatReactions(channelId, messageId);
    if (existing.some((reaction: OopzChatReaction): boolean =>
      reaction.emoji === emoji && (reaction.reactedBySelf || reaction.personUids.indexOf(cred.personUid) >= 0))) {
      throw new Error(REACTION_REMOVE_PENDING_NOTICE);
    }
    const key = channelId + '/' + messageId;
    if (this.pendingReactions.get(key) === cred) throw new Error('正在提交回应，请勿重复点击');
    this.pendingReactions.set(key, cred);
    try {
      const anchor = message.senderUid === cred.personUid ? (message.target ?? '') : message.senderUid;
      await this.session.addChannelReaction(areaId, channelId, messageId, emoji, anchor);
      if (this.session.getCred() !== cred || this.departedAreas.has(areaId)) {
        throw new Error('Oopz 会话已切换');
      }
      const next = addChatReactionLocal(this.getChatReactions(channelId, messageId), emoji, cred.personUid);
      if (!this.applyChatReactions(channelId, messageId, next, true)) {
        throw new Error('这条消息已无法回应');
      }
    } finally {
      if (this.pendingReactions.get(key) === cred) this.pendingReactions.delete(key);
    }
  }

  private async handleIncomingMessage(message: OopzChatMessage): Promise<void> {
    const cred = this.session.getCred();
    if (this.departedAreas.has(message.areaId)) return;
    await this.ensurePersons([message.senderUid].concat(message.mentionList ?? []));
    if (this.session.getCred() !== cred || this.departedAreas.has(message.areaId)) return;
    const channelId = message.channelId;
    const clientKey = chatClientMessageKey(message);
    const unreadKey = message.messageId || clientKey;
    const result = this.appendMessage(channelId, message);
    if (cred && message.senderUid && message.senderUid !== cred.personUid && unreadKey && result !== 'known' &&
      !this.isChatMessageRecalled(channelId, unreadKey) && !this.isChatMessageRecalled(channelId, clientKey)) {
      const unread = this.unreadChatByChannel.get(channelId) ?? new Set<string>();
      unread.add(unreadKey);
      this.unreadChatByChannel.set(channelId, unread);
      this.persistUnread(cred.personUid, message);
    }
    this.notifyChatAppend(channelId, message, result);
  }

  private handleMessageRecall(areaId: string, channelId: string, messageId: string): void {
    if (!channelId || !messageId || this.departedAreas.has(areaId)) return;
    const ids = this.recalledIds.get(channelId) ?? new Set<string>();
    if (ids.has(messageId)) return;
    ids.add(messageId);
    this.recalledIds.set(channelId, ids);
    this.chatReactions.get(channelId)?.delete(messageId);
    const current = this.messagesByChannel.get(channelId);
    if (current === undefined) {
      return;
    }
    this.updateChatCache(channelId, current);
    const unread = this.unreadChatByChannel.get(channelId);
    if (unread !== undefined) {
      for (const key of unread) {
        if (ids.has(key)) unread.delete(key);
      }
      if (unread.size === 0) this.unreadChatByChannel.delete(channelId);
    }
    this.chatListeners.forEach((listener: ChatListener): void => listener(channelId, 'recall', messageId));
  }

  async ensurePersons(uids: string[]): Promise<void> {
    const missing = new Set<string>();
    for (const u of uids) {
      if (u.length > 0 && !this.personByUid.has(u)) missing.add(u);
    }
    if (missing.size === 0) {
      return;
    }
    const cred = this.session.getCred();
    try {
      const infos = await this.session.personInfos(Array.from(missing));
      if (this.session.getCred() !== cred) return;
      for (const p of infos) {
        this.cachePerson(p);
      }
    } catch {
      hilog.warn(0x0, TAG, 'ensurePersons failed');
    }
  }

  subscribeVoiceRevoked(listener: VoiceRevokedListener): () => void {
    return subscribe(this.voiceRevokedListeners, listener);
  }

  private async handleVoicePresence(event: VoicePresenceChange): Promise<void> {
    if (this.departedAreas.has(event.areaId)) return;
    const cred = this.session.getCred();
    if (!event.entered && cred && event.persons.includes(cred.personUid)) {
      this.voiceRevokedListeners.forEach((listener: VoiceRevokedListener) => listener(event));
    }
    const existing = (this.membersByChannel.get(event.channelId) ?? []).slice();
    if (event.entered) {
      for (const uid of event.persons) {
        if (!existing.some((m: OopzChannelMember): boolean => m.uid === uid)) {
          existing.push({
            uid: uid,
            enterTime: String(Date.now()),
            sort: 0,
            peopleLimit: 0,
            screenSharing: false,
            isBot: false
          });
        }
      }
    } else {
      const filtered = existing.filter((m: OopzChannelMember): boolean => event.persons.indexOf(m.uid) < 0);
      this.membersByChannel.set(event.channelId, filtered);
    }
    if (event.entered) {
      this.membersByChannel.set(event.channelId, existing);
    }
    await this.ensurePersons(event.persons);
    if (this.session.getCred() !== cred) return;
    this.notifyPresence(event.areaId, event.channelId);

    try {
      const map = await this.session.channelMembers(event.areaId, [event.channelId]);
      if (this.session.getCred() !== cred || this.departedAreas.has(event.areaId)) return;
      const fresh = map.get(event.channelId);
      if (fresh !== undefined) {
        this.membersByChannel.set(event.channelId, fresh);
        await this.ensurePersons(fresh.map((m: OopzChannelMember): string => m.uid));
        if (this.session.getCred() === cred) this.notifyPresence(event.areaId, event.channelId);
      }
    } catch {
      // keep optimistic update
    }
  }

  private notifyPresence(areaId: string, channelId: string): void {
    this.presenceListeners.forEach((listener: PresenceListener): void => listener(areaId, channelId));
  }

  subscribeAreaAdmin(listener: AreaAdminListener): () => void {
    return subscribe(this.areaAdminListeners, (areaId: string, reason: string): void => listener(areaId, reason));
  }

  private notifyAreaAdmin(areaId: string, reason: string): void {
    this.areaAdminListeners.forEach((listener: AreaAdminListener): void => listener(areaId, reason));
  }

  getAreaDetail(areaId: string): OopzAreaDetail | undefined {
    return this.areaDetailById.get(areaId);
  }

  hasAreaPrivilege(areaId: string, privilege: string): boolean {
    return hasAreaPrivilege(this.areaDetailById.get(areaId), privilege);
  }

  private assertAreaPrivilege(areaId: string, privilege: string, label: string): void {
    const detail = this.areaDetailById.get(areaId);
    if (detail !== undefined && !hasAreaPrivilege(detail, privilege)) {
      throw new Error('缺少域权限：' + label + '（' + privilege + '）');
    }
  }

  async loadAreaDetail(areaId: string, forceRefresh: boolean = false): Promise<OopzAreaDetail> {
    if (!forceRefresh) {
      const cached = this.areaDetailById.get(areaId);
      if (cached !== undefined) {
        return cached;
      }
    }
    const cred = this.session.getCred();
    const detail = await this.admin.getAreaDetail(areaId);
    if (this.session.getCred() !== cred || this.departedAreas.has(areaId) || detail.areaId !== areaId) {
      throw new Error('Oopz 会话已切换');
    }
    this.areaDetailById.set(areaId, detail);
    return detail;
  }

  async loadChannelGroups(areaId: string): Promise<OopzChannelGroup[]> {
    return (await this.readAreaChannels(areaId)).groups;
  }

  private async readAreaChannels(areaId: string, presence: boolean = true): Promise<AreaChannels> {
    const sequence = ++this.channelReadSequence;
    this.latestChannelRead.set(areaId, sequence);
    const groups = await this.admin.getChannelGroups(areaId);
    const flat: OopzVoiceChannel[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      for (let j = 0; j < g.channels.length; j++) {
        const ch = g.channels[j];
        if (ch.type === 'VOICE' || ch.type === 'AUDIO' || ch.type === 'TEXT') {
          flat.push(ch);
        }
      }
    }
    if (this.latestChannelRead.get(areaId) === sequence) {
      this.channelGroupsByArea.set(areaId, groups);
      this.channelsByArea.set(areaId, flat);
      if (areaId === this.selectedChannelArea) this.channels = flat;
      if (presence) await this.loadAreaPresence(areaId, flat);
    }
    return { groups: groups, channels: flat };
  }

  private async requireFreshPrivilege(areaId: string, privilege: string, label: string): Promise<void> {
    const detail = await this.loadAreaDetail(areaId, true);
    if (detail.areaId !== areaId || !hasAreaPrivilege(detail, privilege)) {
      throw new Error('缺少域权限：' + label + '（' + privilege + '）');
    }
  }

  private async refreshAfterStructureChange(areaId: string, reason: string): Promise<void> {
    this.channelGroupsByArea.delete(areaId);
    this.channelsByArea.delete(areaId);
    try {
      await this.loadChannelGroups(areaId);
    } catch {
      // The write already succeeded. A later list read can retry without repeating it.
      hilog.warn(0x0, TAG, 'Unable to reload groups after %{public}s', reason);
    }
    this.notifyAreaAdmin(areaId, reason);
  }

  async createChannelGroup(areaId: string, name: string): Promise<void> {
    await this.requireFreshPrivilege(areaId, OopzPrivilege.MANAGE_GROUP, '管理分类');
    await this.admin.createChannelGroup(areaId, name);
    await this.refreshAfterStructureChange(areaId, 'group_create');
  }

  async renameChannelGroup(areaId: string, groupId: string, name: string): Promise<void> {
    await this.requireFreshPrivilege(areaId, OopzPrivilege.MANAGE_GROUP, '管理分类');
    await this.admin.renameChannelGroup(areaId, groupId, name);
    await this.refreshAfterStructureChange(areaId, 'group_update');
  }

  async deleteChannelGroup(areaId: string, groupId: string): Promise<void> {
    await this.requireFreshPrivilege(areaId, OopzPrivilege.MANAGE_GROUP, '管理分类');
    await this.admin.deleteChannelGroup(areaId, groupId);
    await this.refreshAfterStructureChange(areaId, 'group_delete');
  }

  async createChannel(options: CreateChannelOptions): Promise<CreateChannelResult> {
    await this.requireFreshPrivilege(options.areaId, OopzPrivilege.MANAGE_CHANNEL, '管理频道');
    const created = await this.admin.createChannel(options);
    await this.refreshAfterStructureChange(options.areaId, 'channel_create');
    return created;
  }

  async editChannel(options: EditChannelOptions): Promise<void> {
    await this.requireFreshPrivilege(options.areaId, OopzPrivilege.MANAGE_CHANNEL, '管理频道');
    await this.admin.editChannel(options);
    await this.refreshAfterStructureChange(options.areaId, 'channel_update');
  }

  async deleteChannel(areaId: string, channelId: string): Promise<void> {
    await this.requireFreshPrivilege(areaId, OopzPrivilege.MANAGE_CHANNEL, '管理频道');
    await this.admin.deleteChannel(areaId, channelId);
    this.messagesByChannel.delete(channelId);
    this.chatByIdentity.delete(channelId);
    this.chatReactions.delete(channelId);
    this.unreadChatByChannel.delete(channelId);
    this.membersByChannel.delete(channelId);
    await this.refreshAfterStructureChange(areaId, 'channel_delete');
  }

  private requireRobotTarget(areaId: string, channelId: string, current: () => boolean): OopzCred {
    const cred = this.session.getCred();
    if (!cred || !current() || !areaId.trim() || !channelId.trim() || this.departedAreas.has(areaId) ||
      !this.channelsByArea.get(areaId)?.some((ch: OopzVoiceChannel): boolean =>
        ch.channelId === channelId && ch.type === 'TEXT')) {
      throw new Error('请重新选择文字频道');
    }
    return cred;
  }

  private async requireRobotPrivilege(areaId: string, lottery: boolean): Promise<void> {
    await this.requireFreshPrivilege(areaId,
      lottery ? OopzPrivilege.ORGANIZE_LOTTERY : OopzPrivilege.MANAGE_ROLE_MEMBER,
      lottery ? '发起抽奖' : '管理成员身份');
  }

  async loadChatRobot(areaId: string, channelId: string, lottery: boolean,
    current: () => boolean): Promise<GrantableRole[]> {
    const cred = this.requireRobotTarget(areaId, channelId, current);
    await this.requireRobotPrivilege(areaId, lottery);
    if (this.requireRobotTarget(areaId, channelId, current) !== cred) throw new Error('Oopz 会话已切换');
    if (lottery) return [];
    const roles = await this.admin.getGrantableRoles(areaId);
    if (this.requireRobotTarget(areaId, channelId, current) !== cred) throw new Error('Oopz 会话已切换');
    return roles;
  }

  async sendChatRobot(areaId: string, channelId: string, request: RoleCard | Lottery,
    current: () => boolean): Promise<void> {
    const cred = this.requireRobotTarget(areaId, channelId, current);
    const lottery = request instanceof Lottery;
    const key = channelId + (lottery ? '/lottery' : '/role');
    if (this.pendingRobots.has(key)) throw new Error('正在发送，请勿重复提交');
    this.pendingRobots.set(key, cred);
    try {
      await this.requireRobotPrivilege(areaId, lottery);
      if (this.requireRobotTarget(areaId, channelId, current) !== cred) throw new Error('Oopz 会话已切换');
      await this.admin.sendChatRobot(areaId, channelId, request);
    } finally {
      if (this.pendingRobots.get(key) === cred) this.pendingRobots.delete(key);
    }
  }

  async recallChannelMessage(areaId: string, channelId: string, messageId: string): Promise<void> {
    const cred = this.session.getCred();
    const msg = this.getChatMessage(channelId, messageId);
    if (!cred || !cred.personUid || !messageId || !msg || (msg.areaId && msg.areaId !== areaId)) {
      throw new Error('这条消息已不可撤回');
    }
    if (msg.senderUid !== cred.personUid) throw new Error('只能撤回自己发送的消息');
    const key = channelId + '/' + messageId;
    if (this.pendingRecalls.has(key)) throw new Error('正在撤回消息');
    this.pendingRecalls.set(key, cred);
    try {
      if (this.recalledIds.get(channelId)?.has(messageId)) return;
      await this.admin.recallMessage(areaId, channelId, messageId);
      if (this.session.getCred() === cred) this.handleMessageRecall(areaId, channelId, messageId);
    } finally {
      if (this.pendingRecalls.get(key) === cred) this.pendingRecalls.delete(key);
    }
  }

  async kickFromVoiceChannel(areaId: string, channelId: string, targetUid: string): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.MOVE_VOICE, '移出语音频道');
    await this.admin.kickFromVoiceChannel(areaId, channelId, targetUid);
    try {
      const map = await this.session.channelMembers(areaId, [channelId]);
      const fresh = map.get(channelId);
      if (fresh !== undefined) {
        this.membersByChannel.set(channelId, fresh);
        await this.ensurePersons(fresh.map((m: OopzChannelMember): string => m.uid));
        this.notifyPresence(areaId, channelId);
      }
    } catch {
      // ignore optimistic refresh error
    }
  }

  async kickFromArea(areaId: string, targetUid: string): Promise<void> {
    const detail = this.areaDetailById.get(areaId);
    if (detail !== undefined && !hasAreaPrivilege(detail, OopzPrivilege.MOVE_MEMBER) &&
      !hasAreaPrivilege(detail, OopzPrivilege.BLOCK_MEMBER)) {
      throw new Error('缺少域权限：移出域（MOVE_MEMBER / BLOCK_MEMBER）');
    }
    await this.admin.kickFromArea(areaId, targetUid);
  }

  async banMember(areaId: string, targetUid: string): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.BLOCK_MEMBER, '封禁成员');
    await this.admin.banMember(areaId, targetUid);
  }

  async unbanMember(areaId: string, targetUid: string): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.BLOCK_MEMBER, '解除封禁');
    await this.admin.unbanMember(areaId, targetUid);
  }

  async muteText(areaId: string, targetUid: string, durationSeconds: number = 300): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.DISABLE_TEXT, '文字禁言');
    await this.admin.muteText(areaId, targetUid, durationSeconds);
  }

  async unmuteText(areaId: string, targetUid: string): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.DISABLE_TEXT, '解除文字禁言');
    await this.admin.unmuteText(areaId, targetUid);
  }

  async muteVoice(areaId: string, targetUid: string, durationSeconds: number = 300): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.DISABLE_VOICE, '语音禁言');
    await this.admin.muteVoice(areaId, targetUid, durationSeconds);
  }

  async unmuteVoice(areaId: string, targetUid: string): Promise<void> {
    this.assertAreaPrivilege(areaId, OopzPrivilege.DISABLE_VOICE, '解除语音禁言');
    await this.admin.unmuteVoice(areaId, targetUid);
  }

  private handleChannelStructureChange(event: ChannelStructureEvent): void {
    if (event.areaId.length === 0 || this.departedAreas.has(event.areaId)) {
      return;
    }
    this.loadChannelGroups(event.areaId).then(() => {
      this.notifyAreaAdmin(event.areaId, 'channel_' + event.action);
    }).catch(() => {
      this.notifyAreaAdmin(event.areaId, 'channel_' + event.action);
    });
  }

  private handleAreaOrRoleChange(event: AreaOrRoleChangeEvent): void {
    if (event.areaId.length === 0 || this.departedAreas.has(event.areaId)) {
      return;
    }
    this.areaDetailById.delete(event.areaId);
    this.loadAreaDetail(event.areaId, true).then(() => {
      this.notifyAreaAdmin(event.areaId, event.kind);
    }).catch(() => {
      this.notifyAreaAdmin(event.areaId, event.kind);
    });
  }

  private handleModerationChange(event: ModerationEvent): void {
    if (event.areaId.length > 0) {
      this.notifyAreaAdmin(event.areaId, event.kind);
    }
  }
}
