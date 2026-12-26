import type { OopzChatAttachment, OopzChatMessage } from './OopzSession';
import { isMentionTokenBoundary } from './OopzMentions';

export interface MessageSearchQuery {
  keyword?: string;
  senderUid?: string;
  onlyImages?: boolean;
  onlyReferences?: boolean;
  onlyMentionMe?: boolean;
}

export interface MessageSearchHighlight {
  text: string;
  matched: boolean;
  start: number;
  end: number;
}

export interface MessageSearchResult {
  messageId: string;
  scrollIndex: number;
  senderUid: string;
  timestampMs: number;
  content: string;
  highlights: MessageSearchHighlight[];
}

export interface ServerSearchRequest {
  channelId: string;
  query: MessageSearchQuery;
  cursor?: string;
  limit?: number;
}

/** Implement this only after the official server search contract has been captured and verified. */
export interface ServerSearchAdapter {
  search(request: ServerSearchRequest): Promise<MessageSearchResult[]>;
}

export class UnconfiguredServerSearchAdapter implements ServerSearchAdapter {
  async search(_request: ServerSearchRequest): Promise<MessageSearchResult[]> {
    throw new Error('服务端消息搜索接口尚未核实，请先完成协议抓包验证');
  }
}

function normalized(value: string | undefined): string {
  return (value ?? '').trim().toLocaleLowerCase();
}

function isImage(attachment: OopzChatAttachment): boolean {
  // Keep this aligned with line 1's isChatImage rule until that helper is shared here.
  const url = attachment.url.trim();
  if (url.length === 0) return false;
  const kind = attachment.attachmentType.trim().toLocaleUpperCase();
  if (kind === 'IMAGE' || kind === 'RAWIMAGE' || kind.startsWith('IMAGE/')) return true;
  if (kind.length > 0) return false;
  const path = url.split(/[?#]/u)[0].toLocaleLowerCase();
  return /\.(?:apng|avif|bmp|gif|heic|heif|ico|jpe?g|jxl|png|svg|tiff?|webp)$/u.test(path);
}

function hasImage(message: OopzChatMessage): boolean {
  return message.attachments.some((attachment: OopzChatAttachment): boolean => isImage(attachment));
}

function hasReference(message: OopzChatMessage): boolean {
  return (message.referenceMessageId ?? '').trim().length > 0 || message.reference !== undefined;
}

function hasMentionFor(message: OopzChatMessage, selfUid: string): boolean {
  const uid = selfUid.trim();
  if (uid.length === 0) return false;
  const candidate = '@' + uid;
  let offset = message.content.indexOf(candidate);
  while (offset >= 0) {
    if (isMentionTokenBoundary(message.content, offset, offset + candidate.length)) return true;
    offset = message.content.indexOf(candidate, offset + candidate.length);
  }
  const allToken = '@全体成员';
  let allOffset = message.content.indexOf(allToken);
  while (allOffset >= 0) {
    if (isMentionTokenBoundary(message.content, allOffset, allOffset + allToken.length)) return true;
    allOffset = message.content.indexOf(allToken, allOffset + allToken.length);
  }
  return false;
}

function stableMessageId(message: OopzChatMessage): string {
  if (message.messageId.trim().length > 0) return message.messageId.trim();
  if (message.clientMessageId.trim().length > 0) return message.clientMessageId.trim();
  return '';
}

export function extractSearchHighlights(content: string, keyword: string): MessageSearchHighlight[] {
  const needle = foldText(keyword.trim()).value;
  if (needle.length === 0) return [{ text: content, matched: false, start: 0, end: content.length }];
  const source = foldText(content);
  const result: MessageSearchHighlight[] = [];
  let cursor = 0;
  let match = source.value.indexOf(needle, cursor);
  while (match >= 0) {
    const originalStart = source.starts[match];
    const foldedEnd = match + needle.length - 1;
    const originalEnd = source.ends[foldedEnd];
    if (originalStart > cursor) {
      result.push({ text: content.slice(cursor, originalStart), matched: false, start: cursor, end: originalStart });
    }
    result.push({ text: content.slice(originalStart, originalEnd), matched: true, start: originalStart, end: originalEnd });
    cursor = originalEnd;
    match = source.value.indexOf(needle, foldedEnd + 1);
  }
  if (cursor < content.length) result.push({ text: content.slice(cursor), matched: false, start: cursor, end: content.length });
  return result;
}

interface FoldedText {
  value: string;
  starts: number[];
  ends: number[];
}

function foldText(text: string): FoldedText {
  let value = '';
  const starts: number[] = [];
  const ends: number[] = [];
  for (let index = 0; index < text.length;) {
    const codepoint = text.codePointAt(index);
    const size = codepoint !== undefined && codepoint > 0xffff ? 2 : 1;
    const folded = text.slice(index, index + size).toLocaleLowerCase();
    value += folded;
    for (let offset = 0; offset < folded.length; offset++) {
      starts.push(index);
      ends.push(index + size);
    }
    index += size;
  }
  return { value: value, starts: starts, ends: ends };
}

export function searchMessages(messages: OopzChatMessage[], query: MessageSearchQuery, selfUid: string): MessageSearchResult[] {
  const keyword = foldText((query.keyword ?? '').trim()).value;
  const sender = normalized(query.senderUid);
  const result: MessageSearchResult[] = [];
  messages.forEach((message: OopzChatMessage, index: number): void => {
    const id = stableMessageId(message);
    if (id.length === 0) return;
    if (sender.length > 0 && normalized(message.senderUid) !== sender) return;
    if (query.onlyImages === true && !hasImage(message)) return;
    if (query.onlyReferences === true && !hasReference(message)) return;
    if (query.onlyMentionMe === true && !hasMentionFor(message, selfUid)) return;
    if (keyword.length > 0 && !foldText(message.content).value.includes(keyword)) return;
    result.push({
      messageId: id,
      scrollIndex: index,
      senderUid: message.senderUid,
      timestampMs: message.timestampMs,
      content: message.content,
      highlights: extractSearchHighlights(message.content, keyword)
    });
  });
  return result;
}
