import { chatClientMessageKey, toChatReference } from '../oopz/OopzSession';
import { MentionName, readableMentions, splitMentionRuns, wireMentionRuns } from '../oopz/OopzMentions';
import { isImageChatAttachment, sameChatAttachment } from '../oopz/OopzAttachments';
import { chatReactionViews, ChatReactionView, isOopzReactionEmoji } from '../oopz/OopzReactions';
import {
  officialStickerExcerpt, officialStickerFallback, parseOfficialStickerMarkers, readableOfficialStickerText,
  stripOfficialStickerText
} from '../oopz/OopzOfficialStickers';
import type { OopzChatAttachment, OopzChatMessage, OopzChatReference, OopzPersonInfo } from '../oopz/OopzSession';

export interface ChatReferenceView {
  author: string;
  excerpt: string;
}

export interface ChatTextRun {
  text: string;
  oopzEmoji: boolean;
  isMention?: boolean;
}

export interface ChatStickerView {
  id: string;
  url: string;
  fallback: string;
}

interface ChatMessageContent {
  messageId: string;
  senderName: string;
  senderAvatar: string;
  isSelf: boolean;
  timestampMs: number;
  timeText: string;
  rawText: string;
  cleanText: string;
  bodyText: string;
  textRuns: ChatTextRun[];
  mentionKey: string;
  stickers: ChatStickerView[];
  mediaRevision: number;
  attachments: OopzChatAttachment[];
  reference?: ChatReferenceView;
  reactions: ChatReactionView[];
  reactionRevision: number;
}

@Observed
export class ChatMessageItem {
  readonly key: string;
  content: ChatMessageContent;

  constructor(key: string, content: ChatMessageContent) {
    this.key = key;
    this.content = content;
  }
}

export interface ChatMessageContext {
  selfUid: string;
  findPerson: (uid: string) => OopzPersonInfo | undefined;
  isRecalled: (messageId: string) => boolean;
  stickerUrl?: (id: string) => string;
}

export function isChatImage(attachment: OopzChatAttachment): boolean {
  return isImageChatAttachment(attachment);
}

export function chatMessageExcerpt(text: string, attachments: OopzChatAttachment[]): string {
  const excerpt = officialStickerExcerpt(text).trim();
  if (excerpt.length > 0) return excerpt;
  if (attachments.length === 0) return '消息';
  return attachments.some((attachment: OopzChatAttachment): boolean => isChatImage(attachment)) ? '[图片]' : '[附件]';
}

export function chatReferenceView(source: OopzChatReference | undefined, recalled: boolean,
  findPerson: (uid: string) => OopzPersonInfo | undefined): ChatReferenceView {
  if (recalled || source?.recalled) return { author: '', excerpt: '引用的消息已撤回' };
  if (source === undefined) return { author: '', excerpt: '引用消息暂不可见' };
  const person = findPerson(source.senderUid);
  const text = readableMentions(cleanChatContent(source.content, source.attachments.length > 0),
    (uid: string): string | undefined => findPerson(uid)?.name);
  return {
    author: person?.name || source.senderUid.slice(0, 6) || '成员',
    excerpt: chatMessageExcerpt(text, source.attachments).replace(/[\u{103200}-\u{10320f}]/gu, '[表情]')
  };
}

export function cleanChatContent(content: string, hasAttachments: boolean): string {
  const text = content.trim().replace(/https?:\/\/[^\s)]*[?&]sign=[^\s)]*/gi, '[附件]');
  return hasAttachments ? text.replace(/!\[IMAGEw\d*h\d*\]\([^)]+\)/gi, '').trim() : text;
}

function splitOopzEmojiRuns(text: string): ChatTextRun[] {
  const runs: ChatTextRun[] = [];
  let plain = '';
  for (const character of text) {
    const codepoint = character.codePointAt(0) ?? 0;
    if (codepoint < 0x103200 || codepoint > 0x10320f) {
      plain += character;
      continue;
    }
    if (plain.length > 0) runs.push({ text: plain, oopzEmoji: false });
    plain = '';
    runs.push({ text: character, oopzEmoji: true });
  }
  if (runs.length > 0 && plain.length > 0) runs.push({ text: plain, oopzEmoji: false });
  return runs;
}

// Text-only @ tokens are a visual cue only. Never use these runs for notification state.
export function chatTextRuns(text: string, ids: string[], all: boolean, name?: MentionName): ChatTextRun[] {
  const wire = text.includes('(met)');
  if (!wire && !text.includes('@')) return splitOopzEmojiRuns(text);
  const mentions = wire ? wireMentionRuns(text, name) : splitMentionRuns(text, ids, all, !all && ids.length === 0);
  if (!mentions.some((run) => run.isMention)) return splitOopzEmojiRuns(text);
  const runs: ChatTextRun[] = [];
  for (const run of mentions) {
    if (run.isMention) {
      runs.push({ text: run.text, oopzEmoji: false, isMention: true });
    } else {
      const emojiRuns = splitOopzEmojiRuns(run.text);
      if (emojiRuns.length === 0) runs.push({ text: run.text, oopzEmoji: false });
      else runs.push(...emojiRuns);
    }
  }
  return runs;
}

function hasOopzEmoji(content: ChatMessageContent): boolean {
  return content.textRuns.some((run: ChatTextRun): boolean => run.oopzEmoji) ||
    content.reactions.some((reaction: ChatReactionView): boolean => isOopzReactionEmoji(reaction.emoji));
}

function formatChatTime(timestampMs: number): string {
  if (timestampMs <= 0) return '';
  const date = new Date(timestampMs);
  const pad = (value: number): string => value < 10 ? `0${value}` : String(value);
  return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function sameAttachments(left: OopzChatAttachment[], right: OopzChatAttachment[]): boolean {
  return left === right || (left.length === right.length && left.every((item: OopzChatAttachment, index: number) => {
    return sameChatAttachment(item, right[index]);
  }));
}

function sameReactionViews(left: ChatReactionView[], right: ChatReactionView[]): boolean {
  if (left === right) return true;
  if (left.length !== right.length) return false;
  for (let index = 0; index < left.length; index++) {
    const a = left[index];
    const b = right[index];
    if (a.emoji !== b.emoji || a.count !== b.count || a.reactedBySelf !== b.reactedBySelf) return false;
  }
  return true;
}

function presentMessage(message: OopzChatMessage, context: ChatMessageContext,
  messagesById: Map<string, OopzChatMessage>, previous?: ChatMessageContent): ChatMessageContent {
  const person = context.findPerson(message.senderUid);
  const senderName = person !== undefined ? person.name : (message.senderUid.slice(0, 6) || '成员');
  const senderAvatar = person?.avatar ?? '';
  const isSelf = context.selfUid.length > 0 && context.selfUid === message.senderUid;
  const referenceId = message.referenceMessageId;
  const original = referenceId ? messagesById.get(referenceId) : undefined;
  const source = original !== undefined && !message.reference?.recalled ? toChatReference(original) : message.reference;
  const reference = referenceId ? chatReferenceView(source, context.isRecalled(referenceId), context.findPerson) : undefined;
  const ids = message.mentionList ?? [];
  const all = message.isMentionAll === true;
  const mentionKey = (all ? '*' : '') + ids.join('|');
  const name: MentionName = (uid: string): string | undefined => context.findPerson(uid)?.name;
  const raw = cleanChatContent(message.content, message.attachments.length > 0);
  const markers = parseOfficialStickerMarkers(raw);
  const stickers: ChatStickerView[] = [];
  for (let index = 0; index < markers.length; index++) {
    const marker = markers[index];
    const url = marker.id.length > 0 && context.stickerUrl !== undefined ? context.stickerUrl(marker.id) : '';
    stickers.push({ id: marker.id, url: url, fallback: officialStickerFallback(marker.id) });
  }
  const mediaUnchanged = previous !== undefined && sameAttachments(previous.attachments, message.attachments) &&
    stickers.length === previous.stickers.length && stickers.every((sticker: ChatStickerView, index: number): boolean =>
      sticker.id === previous.stickers[index].id && sticker.url === previous.stickers[index].url);
  const bodyRaw = markers.length ? stripOfficialStickerText(raw) : raw;
  const bodyText = readableMentions(bodyRaw, name);
  const cleanText = markers.length ? readableMentions(readableOfficialStickerText(raw), name) : bodyText;
  const reactions = chatReactionViews(message.reactions, context.selfUid);
  const reactionsUnchanged = previous !== undefined && sameReactionViews(previous.reactions, reactions);
  if (previous !== undefined && previous.messageId === message.messageId && previous.rawText === message.content &&
    previous.mentionKey === mentionKey && previous.cleanText === cleanText && previous.bodyText === bodyText &&
    mediaUnchanged && reactionsUnchanged &&
    previous.timestampMs === message.timestampMs && previous.senderName === senderName &&
    previous.senderAvatar === senderAvatar && previous.isSelf === isSelf && previous.reference?.author === reference?.author &&
    previous.reference?.excerpt === reference?.excerpt) {
    return previous;
  }

  return {
    messageId: message.messageId, senderName: senderName, senderAvatar: senderAvatar, isSelf: isSelf,
    timestampMs: message.timestampMs, timeText: formatChatTime(message.timestampMs), rawText: message.content,
    cleanText: cleanText, bodyText: bodyText, mentionKey: mentionKey, stickers: stickers,
    mediaRevision: (previous?.mediaRevision ?? 0) + (mediaUnchanged ? 0 : 1),
    textRuns: previous?.rawText === message.content && previous.bodyText === bodyText && previous.mentionKey === mentionKey ?
      previous.textRuns : chatTextRuns(bodyRaw, ids, all, name),
    attachments: message.attachments, reference: reference, reactions: reactions,
    reactionRevision: (previous?.reactionRevision ?? 0) + (reactionsUnchanged ? 0 : 1)
  };
}

// The usual structural edits are a single append/recall or a 30-row history page.
const MAX_INCREMENTAL_EDITS = 64;

export class ChatMessageDataSource implements IDataSource {
  private rows: ChatMessageItem[] = [];
  private positions = new Map<string, number>();
  private readonly listeners = new Set<DataChangeListener>();
  private readonly serverKeys = new Map<string, string>();
  private readonly clientKeys = new Map<string, string>();
  private anonymousKeys = new WeakMap<OopzChatMessage, string>();
  private nextAnonymousId: number = 0;
  private messagesById = new Map<string, OopzChatMessage>();
  private referenceTargets = new Set<string>();
  private missingProfiles = new Set<string>();
  private containsEmoji: boolean = false;

  totalCount(): number { return this.rows.length; }

  getData(index: number): ChatMessageItem { return this.rows[index]; }

  indexOf(key: string): number { return this.positions.get(key) ?? -1; }

  registerDataChangeListener(listener: DataChangeListener): void { this.listeners.add(listener); }

  unregisterDataChangeListener(listener: DataChangeListener): void { this.listeners.delete(listener); }

  reset(): void {
    const hadRows = this.rows.length > 0;
    this.rows = [];
    this.positions.clear();
    this.serverKeys.clear();
    this.clientKeys.clear();
    this.anonymousKeys = new WeakMap<OopzChatMessage, string>();
    this.messagesById.clear();
    this.referenceTargets.clear();
    this.missingProfiles.clear();
    this.containsEmoji = false;
    if (hadRows) this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
  }

  append(message: OopzChatMessage, context: ChatMessageContext): boolean | undefined {
    // A late original can also update existing replies. Reconcile those through update().
    if (message.messageId && this.referenceTargets.has(message.messageId)) return undefined;
    if (this.missingProfiles.has(message.senderUid) && context.findPerson(message.senderUid) !== undefined) {
      return undefined;
    }
    const key = this.stableKey(message);
    if (this.positions.has(key)) return undefined;
    const content = presentMessage(message, this.observeProfiles(context, this.missingProfiles), this.messagesById);
    const index = this.rows.length;
    this.rows.push(new ChatMessageItem(key, content));
    this.positions.set(key, index);
    if (message.messageId) this.messagesById.set(message.messageId, message);
    if (message.referenceMessageId) this.referenceTargets.add(message.referenceMessageId);
    this.containsEmoji = this.containsEmoji || hasOopzEmoji(content);
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDataAdd(index));
    return this.containsEmoji;
  }

  update(messages: OopzChatMessage[], context: ChatMessageContext): boolean {
    const messagesById = new Map<string, OopzChatMessage>();
    const referenceTargets = new Set<string>();
    const missingProfiles = new Set<string>();
    const presentation = this.observeProfiles(context, missingProfiles);
    for (const message of messages) {
      if (message.messageId) messagesById.set(message.messageId, message);
      if (message.referenceMessageId) referenceTargets.add(message.referenceMessageId);
    }

    const next: ChatMessageItem[] = [];
    const nextPositions = new Map<string, number>();
    const changed: number[] = [];
    const added: number[] = [];
    const removed: number[] = [];
    let lastPreviousIndex = -1;
    let reordered = false;
    let hasEmoji = false;
    for (const message of messages) {
      const key = this.stableKey(message);
      const previousIndex = this.positions.get(key);
      const row = previousIndex === undefined ? undefined : this.rows[previousIndex];
      const content = presentMessage(message, presentation, messagesById, row?.content);
      if (row === undefined || previousIndex === undefined) {
        added.push(next.length);
        next.push(new ChatMessageItem(key, content));
      } else {
        if (lastPreviousIndex > previousIndex) reordered = true;
        lastPreviousIndex = previousIndex;
        if (row.content !== content) {
          row.content = content;
          changed.push(next.length);
        }
        next.push(row);
      }
      nextPositions.set(key, next.length - 1);
      hasEmoji = hasEmoji || hasOopzEmoji(content);
    }
    for (let index = this.rows.length - 1; index >= 0; index--) {
      if (!nextPositions.has(this.rows[index].key)) removed.push(index);
    }
    this.positions = nextPositions;
    this.messagesById = messagesById;
    this.referenceTargets = referenceTargets;
    this.missingProfiles = missingProfiles;
    this.containsEmoji = hasEmoji;

    if (this.listeners.size === 0) {
      this.rows = next;
    } else if (reordered || added.length + removed.length > MAX_INCREMENTAL_EDITS) {
      this.rows = next;
      this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
    } else {
      // Each operation exposes the matching intermediate index to ArkUI before the next operation.
      for (const index of removed) {
        this.rows.splice(index, 1);
        this.listeners.forEach((listener: DataChangeListener): void => listener.onDataDelete(index));
      }
      for (const index of added) {
        this.rows.splice(index, 0, next[index]);
        this.listeners.forEach((listener: DataChangeListener): void => listener.onDataAdd(index));
      }
      for (const index of changed) {
        this.listeners.forEach((listener: DataChangeListener): void => listener.onDataChange(index));
      }
    }
    return hasEmoji;
  }

  private observeProfiles(context: ChatMessageContext, missing: Set<string>): ChatMessageContext {
    return {
      selfUid: context.selfUid, isRecalled: context.isRecalled, stickerUrl: context.stickerUrl,
      findPerson: (uid: string): OopzPersonInfo | undefined => {
        const person = context.findPerson(uid);
        if (uid && person === undefined) missing.add(uid);
        return person;
      }
    };
  }

  private stableKey(message: OopzChatMessage): string {
    const client = chatClientMessageKey(message);
    const server = message.messageId;
    if (!client && !server) {
      const key = this.anonymousKeys.get(message) ?? `anonymous/${++this.nextAnonymousId}`;
      this.anonymousKeys.set(message, key);
      return key;
    }
    const key = this.clientKeys.get(client) ?? this.serverKeys.get(server) ?? (client || `server/${server}`);
    if (client) this.clientKeys.set(client, key);
    if (server) this.serverKeys.set(server, key);
    return key;
  }
}
