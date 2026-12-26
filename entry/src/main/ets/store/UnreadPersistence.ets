import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'oopz_unread_v1';
const KEY_PREFIX: string = 'person/';
const MAX_PERSON_UID_LENGTH: number = 128;
const MAX_CHANNEL_ID_LENGTH: number = 256;
const MAX_CHANNELS_PER_PERSON: number = 256;
const MAX_MESSAGE_ID_LENGTH: number = 256;

export interface UnreadChannelState {
  channelId: string;
  areaId?: string;
  unreadCount: number;
  lastReadTimestampMs: number;
  lastReadMessageId: string;
  latestMessageTimestampMs: number;
  latestMessageId: string;
  updatedAtMs: number;
}

export interface UnreadStorage {
  read(key: string): Promise<string | undefined>;
  write(key: string, value: string): Promise<void>;
  remove(key: string): Promise<void>;
  commit(): Promise<void>;
}

/** A deterministic storage implementation for tests and preview environments. */
export class MemoryUnreadStorage implements UnreadStorage {
  private readonly values: Map<string, string> = new Map<string, string>();

  async read(key: string): Promise<string | undefined> {
    return this.values.get(key);
  }

  async write(key: string, value: string): Promise<void> {
    this.values.set(key, value);
  }

  async remove(key: string): Promise<void> {
    this.values.delete(key);
  }

  async commit(): Promise<void> {
    return;
  }
}

class PreferencesUnreadStorage implements UnreadStorage {
  private readonly store: preferences.Preferences;

  constructor(store: preferences.Preferences) {
    this.store = store;
  }

  async read(key: string): Promise<string | undefined> {
    try {
      const value = await this.store.get(key, '');
      return typeof value === 'string' ? value : undefined;
    } catch {
      return undefined;
    }
  }

  async write(key: string, value: string): Promise<void> {
    try {
      await this.store.put(key, value);
    } catch {
      return;
    }
  }

  async remove(key: string): Promise<void> {
    try {
      await this.store.delete(key);
    } catch {
      return;
    }
  }

  async commit(): Promise<void> {
    try {
      await this.store.flush();
    } catch {
      return;
    }
  }
}

interface StoredUnreadState {
  channels: UnreadChannelState[];
}

function cleanId(value: string, maxLength: number): string {
  const trimmed = value.trim();
  if (trimmed.length === 0 || trimmed.length > maxLength) return '';
  if (/^[\u0000-\u001f\u007f]/u.test(trimmed) || /[\u0000-\u001f\u007f]/u.test(trimmed)) return '';
  return trimmed;
}

function cleanTimestamp(value: number): number {
  return isFinite(value) && value >= 0 ? Math.floor(value) : 0;
}

function emptyState(channelId: string, now: number): UnreadChannelState {
  return {
    channelId: channelId,
    unreadCount: 0,
    lastReadTimestampMs: 0,
    lastReadMessageId: '',
    latestMessageTimestampMs: 0,
    latestMessageId: '',
    updatedAtMs: now
  };
}

function snapshotState(state: UnreadChannelState): UnreadChannelState {
  return {
    channelId: state.channelId,
    areaId: state.areaId,
    unreadCount: state.unreadCount,
    lastReadTimestampMs: state.lastReadTimestampMs,
    lastReadMessageId: state.lastReadMessageId,
    latestMessageTimestampMs: state.latestMessageTimestampMs,
    latestMessageId: state.latestMessageId,
    updatedAtMs: state.updatedAtMs
  };
}

export class UnreadPersistence {
  private readonly storage: UnreadStorage;
  private readonly operations: Map<string, Promise<void>> = new Map<string, Promise<void>>();

  constructor(storage: UnreadStorage) {
    this.storage = storage;
  }

  static async fromContext(context: common.UIAbilityContext): Promise<UnreadPersistence> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      return new UnreadPersistence(new PreferencesUnreadStorage(store));
    } catch (error) {
      return Promise.reject(error as Error);
    }
  }

  private key(personUid: string): string {
    try {
      return KEY_PREFIX + encodeURIComponent(personUid);
    } catch {
      return '';
    }
  }

  private validPersonUid(personUid: string): string {
    const uid = cleanId(personUid, MAX_PERSON_UID_LENGTH);
    if (uid.length === 0) return '';
    const key = this.key(uid);
    return key.length > 0 && key.length <= 1024 ? uid : '';
  }

  private validChannelId(channelId: string): string {
    return cleanId(channelId, MAX_CHANNEL_ID_LENGTH);
  }

  private parse(raw: string | undefined): UnreadChannelState[] {
    if (raw === undefined || raw.length === 0) return [];
    try {
      const parsed = JSON.parse(raw) as StoredUnreadState;
      if (!Array.isArray(parsed.channels)) return [];
      const result: UnreadChannelState[] = [];
      for (const item of parsed.channels) {
        if (item === null || item === undefined || typeof item.channelId !== 'string') continue;
        const channelId = this.validChannelId(item.channelId);
        if (channelId.length === 0 || result.some((entry: UnreadChannelState): boolean => entry.channelId === channelId)) {
          continue;
        }
        result.push({
          channelId: channelId,
          areaId: typeof item.areaId === 'string' ? cleanId(item.areaId, MAX_CHANNEL_ID_LENGTH) : '',
          unreadCount: Math.max(0, Math.floor(Number(item.unreadCount) || 0)),
          lastReadTimestampMs: cleanTimestamp(Number(item.lastReadTimestampMs)),
          lastReadMessageId: cleanId(String(item.lastReadMessageId ?? ''), MAX_MESSAGE_ID_LENGTH),
          latestMessageTimestampMs: cleanTimestamp(Number(item.latestMessageTimestampMs)),
          latestMessageId: cleanId(String(item.latestMessageId ?? ''), MAX_MESSAGE_ID_LENGTH),
          updatedAtMs: cleanTimestamp(Number(item.updatedAtMs))
        });
      }
      return this.limit(result);
    } catch {
      return [];
    }
  }

  private limit(channels: UnreadChannelState[]): UnreadChannelState[] {
    channels.sort((left: UnreadChannelState, right: UnreadChannelState): number => {
      const leftRead = left.unreadCount === 0 ? 1 : 0;
      const rightRead = right.unreadCount === 0 ? 1 : 0;
      if (leftRead !== rightRead) return leftRead - rightRead;
      if (right.updatedAtMs !== left.updatedAtMs) return right.updatedAtMs - left.updatedAtMs;
      return left.channelId.localeCompare(right.channelId);
    });
    if (channels.length > MAX_CHANNELS_PER_PERSON) channels.splice(MAX_CHANNELS_PER_PERSON);
    return channels;
  }

  private async loadValid(personUid: string): Promise<UnreadChannelState[]> {
    const uid = this.validPersonUid(personUid);
    if (uid.length === 0) return [];
    return this.parse(await this.storage.read(this.key(uid)));
  }

  private async saveValid(personUid: string, channels: UnreadChannelState[]): Promise<void> {
    const uid = this.validPersonUid(personUid);
    if (uid.length === 0) return;
    const limited = this.limit(channels);
    if (limited.length === 0) {
      await this.storage.remove(this.key(uid));
    } else {
      const payload: StoredUnreadState = { channels: limited };
      await this.storage.write(this.key(uid), JSON.stringify(payload));
    }
    await this.storage.commit();
  }

  private serialize<T>(personUid: string, operation: () => Promise<T>): Promise<T> {
    const uid = this.validPersonUid(personUid);
    if (uid.length === 0) return operation();
    const previous = this.operations.get(uid) ?? Promise.resolve();
    const current = previous.then(operation);
    const settled = current.then((): void => {}, (): void => {});
    this.operations.set(uid, settled);
    settled.then((): void => {
      if (this.operations.get(uid) === settled) this.operations.delete(uid);
    }, (): void => {});
    return current;
  }

  async list(personUid: string): Promise<UnreadChannelState[]> {
    return this.serialize(personUid, async (): Promise<UnreadChannelState[]> =>
      (await this.loadValid(personUid)).map((state: UnreadChannelState): UnreadChannelState => snapshotState(state)));
  }

  async get(personUid: string, channelId: string): Promise<UnreadChannelState | undefined> {
    return this.serialize(personUid, async (): Promise<UnreadChannelState | undefined> => {
      const id = this.validChannelId(channelId);
      if (id.length === 0) return undefined;
      const state = (await this.loadValid(personUid)).find((entry: UnreadChannelState): boolean => entry.channelId === id);
      return state === undefined ? undefined : snapshotState(state);
    });
  }

  async recordUnread(personUid: string, channelId: string, messageId: string, timestampMs: number,
    areaId: string = ''): Promise<boolean> {
    return this.serialize(personUid, async (): Promise<boolean> => {
      const id = this.validChannelId(channelId);
      const message = cleanId(messageId, MAX_MESSAGE_ID_LENGTH);
      if (this.validPersonUid(personUid).length === 0 || id.length === 0 || message.length === 0) return false;
      const now = Date.now();
      const channels = await this.loadValid(personUid);
      const state = channels.find((entry: UnreadChannelState): boolean => entry.channelId === id);
      const target = state ?? emptyState(id, now);
      if (state === undefined) channels.push(target);
      if (message === target.lastReadMessageId || target.latestMessageId === message) return false;
      if (areaId) target.areaId = areaId;
      target.unreadCount = Math.min(Number.MAX_SAFE_INTEGER, target.unreadCount + 1);
      target.latestMessageId = message;
      target.latestMessageTimestampMs = cleanTimestamp(timestampMs);
      target.updatedAtMs = now;
      await this.saveValid(personUid, channels);
      return true;
    });
  }

  async markRead(personUid: string, channelId: string, timestampMs: number, messageId: string,
    areaId: string = ''): Promise<boolean> {
    return this.serialize(personUid, async (): Promise<boolean> => {
      const id = this.validChannelId(channelId);
      if (this.validPersonUid(personUid).length === 0 || id.length === 0) return false;
      const channels = await this.loadValid(personUid);
      const state = channels.find((entry: UnreadChannelState): boolean => entry.channelId === id);
      const readTimestamp = cleanTimestamp(timestampMs);
      const readMessage = cleanId(messageId, MAX_MESSAGE_ID_LENGTH);
      const target = state ?? emptyState(id, Date.now());
      const changed = target.unreadCount !== 0 || target.lastReadTimestampMs !== readTimestamp ||
        target.lastReadMessageId !== readMessage;
      if (!changed) return false;
      if (state === undefined) channels.push(target);
      if (areaId) target.areaId = areaId;
      target.unreadCount = 0;
      target.lastReadTimestampMs = readTimestamp;
      target.lastReadMessageId = readMessage;
      target.updatedAtMs = Date.now();
      await this.saveValid(personUid, channels);
      return true;
    });
  }

  async clearChannel(personUid: string, channelId: string): Promise<boolean> {
    return this.serialize(personUid, async (): Promise<boolean> => {
      const id = this.validChannelId(channelId);
      if (this.validPersonUid(personUid).length === 0 || id.length === 0) return false;
      const channels = await this.loadValid(personUid);
      const next = channels.filter((entry: UnreadChannelState): boolean => entry.channelId !== id);
      if (next.length === channels.length) return false;
      await this.saveValid(personUid, next);
      return true;
    });
  }

  async clearArea(personUid: string, areaId: string, knownChannels: Set<string>): Promise<string[]> {
    return this.serialize(personUid, async (): Promise<string[]> => {
      const channels = await this.loadValid(personUid);
      const removed: string[] = [];
      const next = channels.filter((entry: UnreadChannelState): boolean => {
        if (entry.areaId !== areaId && !knownChannels.has(entry.channelId)) return true;
        removed.push(entry.channelId);
        return false;
      });
      if (removed.length > 0) await this.saveValid(personUid, next);
      return removed;
    });
  }

  async clearPerson(personUid: string): Promise<void> {
    await this.serialize(personUid, async (): Promise<void> => {
      const uid = this.validPersonUid(personUid);
      if (uid.length === 0) return;
      await this.storage.remove(this.key(uid));
      await this.storage.commit();
    });
  }
}
