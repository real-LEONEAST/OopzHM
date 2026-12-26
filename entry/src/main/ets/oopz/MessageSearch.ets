import type { OopzChatAttachment, OopzChatMessage } from './OopzSession';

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
  const kind = attachment.attachmentType.toLocaleUpperCase();
  return kind === 'IMAGE' || kind === 'RAWIMAGE' || kind.startsWith('IMAGE/');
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
    const after = message.content.charAt(offset + candidate.length);
    if (after.length === 0 || !/[\p{L}\p{N}_.:-]/u.test(after)) return true;
    offset = message.content.indexOf(candidate, offset + candidate.length);
  }
  const allOffset = message.content.indexOf('@全体成员');
  if (allOffset < 0) return false;
  const afterAll = message.content.charAt(allOffset + '@全体成员'.length);
  return afterAll.length === 0 || !/[\p{L}\p{N}_.:-]/u.test(afterAll);
}

function stableMessageId(message: OopzChatMessage): string {
  if (message.messageId.trim().length > 0) return message.messageId.trim();
  if (message.clientMessageId.trim().length > 0) return message.clientMessageId.trim();
  return '';
}

export function extractSearchHighlights(content: string, keyword: string): MessageSearchHighlight[] {
  const needle = normalized(keyword);
  if (needle.length === 0) return [{ text: content, matched: false, start: 0, end: content.length }];
  const source = content.toLocaleLowerCase();
  const result: MessageSearchHighlight[] = [];
  let cursor = 0;
  let match = source.indexOf(needle, cursor);
  while (match >= 0) {
    if (match > cursor) result.push({ text: content.slice(cursor, match), matched: false, start: cursor, end: match });
    const end = match + needle.length;
    result.push({ text: content.slice(match, end), matched: true, start: match, end: end });
    cursor = end;
    match = source.indexOf(needle, cursor);
  }
  if (cursor < content.length) result.push({ text: content.slice(cursor), matched: false, start: cursor, end: content.length });
  return result;
}

export function searchMessages(messages: OopzChatMessage[], query: MessageSearchQuery, selfUid: string): MessageSearchResult[] {
  const keyword = normalized(query.keyword);
  const sender = normalized(query.senderUid);
  const result: MessageSearchResult[] = [];
  messages.forEach((message: OopzChatMessage, index: number): void => {
    const id = stableMessageId(message);
    if (id.length === 0) return;
    if (sender.length > 0 && normalized(message.senderUid) !== sender) return;
    if (query.onlyImages === true && !hasImage(message)) return;
    if (query.onlyReferences === true && !hasReference(message)) return;
    if (query.onlyMentionMe === true && !hasMentionFor(message, selfUid)) return;
    if (keyword.length > 0 && !normalized(message.content).includes(keyword)) return;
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
