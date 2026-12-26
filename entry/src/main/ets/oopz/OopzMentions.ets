const MAX_MENTION_UID_LENGTH: number = 128;
const MAX_MENTION_QUERY_LENGTH: number = 64;
const ALL_MENTION_LABEL: string = '全体成员';
export const CHAT_INPUT_LIMIT = 4000;

export interface MentionMember {
  uid: string;
  name: string;
  remark?: string;
  nickname?: string;
  pinyinInitials?: string;
}

export interface MentionPermission {
  canMentionAll: boolean;
}

export interface MentionTrigger {
  start: number;
  end: number;
  query: string;
}

export interface MentionCandidate extends MentionMember {
  isAll: boolean;
}

export interface MentionDraft {
  text: string;
  mentionList: string[];
  isMentionAll: boolean;
  spans?: MentionSpan[];
}

export interface MentionSpan {
  start: number;
  label: string;
  uid: string;
}

export interface WireMention {
  person: string;
  isBot: boolean;
  botType: string;
  offset: number;
}

export interface EncodedMentions {
  content: string;
  mentionList: WireMention[];
  isMentionAll: boolean;
}

export interface MentionInsertion extends MentionDraft {
  cursor: number;
}

export interface MentionTextRun {
  text: string;
  /** Emoji splitting runs after mention detection in ChatMessageDataSource. */
  oopzEmoji: boolean;
  isMention: boolean;
  mentionUid: string;
  isMentionAll: boolean;
}

export function cleanMentionUid(uid: string): string {
  if (typeof uid !== 'string' || uid.length > MAX_MENTION_UID_LENGTH) return '';
  const value = uid.trim();
  if (!value || value === 'All' || value === ALL_MENTION_LABEL || /[^\p{L}\p{N}_.:-]/u.test(value)) return '';
  return value;
}

function normalize(value: string): string {
  return value.trim().toLocaleLowerCase();
}

function memberCandidate(member: MentionMember, uid: string): MentionCandidate {
  return {
    uid: uid,
    name: member.name,
    remark: member.remark,
    nickname: member.nickname,
    pinyinInitials: member.pinyinInitials,
    isAll: false
  };
}

function initials(value: string): string {
  const words = value.trim().split(/[\s_-]+/u).filter((word: string): boolean => word.length > 0);
  if (words.length <= 1) return words.length === 0 ? '' : words[0].slice(0, 1).toLocaleLowerCase();
  return words.map((word: string): string => word.slice(0, 1)).join('').toLocaleLowerCase();
}

function optionalName(value?: string): string | undefined {
  return typeof value === 'string' && value.length <= 128 ? value.trim() : undefined;
}

function validMember(member: MentionMember): MentionMember | undefined {
  if (!member || typeof member.name !== 'string' || member.name.length > 128) return undefined;
  const uid = cleanMentionUid(member.uid);
  const name = member.name.trim();
  if (uid.length === 0 || name.length === 0) return undefined;
  return {
    uid: uid,
    name: name,
    remark: optionalName(member.remark),
    nickname: optionalName(member.nickname),
    pinyinInitials: optionalName(member.pinyinInitials)
  };
}

/** A mention may follow Chinese, emoji, and punctuation, but never an e-mail/user-name character. */
export function isMentionBoundaryCharacter(character: string): boolean {
  return character.length === 0 || !/[A-Za-z0-9._%+\-]/u.test(character);
}

function characterBefore(text: string, index: number): string {
  if (index <= 0) return '';
  let start = index - 1;
  const tail = text.charCodeAt(start);
  if (tail >= 0xdc00 && tail <= 0xdfff && start > 0) {
    const head = text.charCodeAt(start - 1);
    if (head >= 0xd800 && head <= 0xdbff) start--;
  }
  return text.slice(start, index);
}

function characterAfter(text: string, index: number): string {
  if (index >= text.length) return '';
  const codepoint = text.codePointAt(index);
  if (codepoint === undefined) return '';
  const size = codepoint > 0xffff ? 2 : 1;
  return text.slice(index, Math.min(text.length, index + size));
}

export function isMentionTokenBoundary(text: string, start: number, end: number): boolean {
  return isMentionBoundaryCharacter(characterBefore(text, start)) &&
    isMentionBoundaryCharacter(characterAfter(text, end));
}

function safeCursor(cursor: number, textLength: number): number {
  if (!Number.isFinite(cursor)) return textLength;
  return Math.max(0, Math.min(Math.floor(cursor), textLength));
}

// Selection callbacks can precede or follow the text change. Recover the end of the edited range.
export function editedCursor(previous: string, next: string, cursor: number): number {
  const predicted = safeCursor(cursor + next.length - previous.length, next.length);
  let tail = 0;
  while (tail < Math.min(previous.length, next.length) &&
    previous[previous.length - tail - 1] === next[next.length - tail - 1]) tail++;
  let head = 0;
  while (head < Math.min(previous.length, next.length) && previous[head] === next[head]) head++;
  const earliest = next.length - tail;
  const latest = head + Math.max(0, next.length - previous.length);
  return Math.max(earliest, Math.min(predicted, latest));
}

/** Returns the @ query immediately before the cursor, if it is a mention trigger. */
export function detectMentionTrigger(text: string, cursor: number = text.length): MentionTrigger | undefined {
  const end = safeCursor(cursor, text.length);
  const before = text.slice(0, end);
  const at = before.lastIndexOf('@');
  if (at < 0 || !isMentionTokenBoundary(text, at, end)) return undefined;
  const query = before.slice(at + 1);
  if (query.length > MAX_MENTION_QUERY_LENGTH || /[\s@]/u.test(query)) return undefined;
  return { start: at, end: end, query: query };
}

export function filterMentionCandidates(members: MentionMember[], query: string, permission: MentionPermission): MentionCandidate[] {
  const needle = normalize(query).slice(0, MAX_MENTION_QUERY_LENGTH);
  const candidates: MentionCandidate[] = [];
  if (permission.canMentionAll && (needle.length === 0 || normalize(ALL_MENTION_LABEL).includes(needle))) {
    candidates.push({ uid: '*', name: ALL_MENTION_LABEL, isAll: true });
  }
  const seen = new Set<string>();
  for (const raw of members) {
    const member = validMember(raw);
    if (member === undefined || seen.has(member.uid)) continue;
    const fields = [member.uid, member.name, member.remark ?? '', member.nickname ?? '', member.pinyinInitials ?? ''];
    const compactInitials = member.pinyinInitials?.length ? member.pinyinInitials : initials(member.name);
    fields.push(compactInitials);
    const matched = needle.length === 0 || fields.some((field: string): boolean => normalize(field).includes(needle));
    if (!matched) continue;
    seen.add(member.uid);
    candidates.push(memberCandidate(member, member.uid));
  }
  return candidates;
}

function displayLabel(name?: string): string {
  const label = optionalName(name)?.replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, '').trim();
  return '@' + (label && label !== ALL_MENTION_LABEL && !label.includes('(met)') ? label : '成员');
}

// The toolbar can be opened between Latin characters, where typing @ would be part of an email.
export function startMention(text: string, cursor: number): MentionInsertion {
  const end = safeCursor(cursor, text.length);
  const before = text.slice(0, end);
  const after = text.slice(end);
  const prefix = isMentionBoundaryCharacter(characterBefore(text, end)) ? '@' : ' @';
  const suffix = isMentionBoundaryCharacter(characterAfter(text, end)) ? '' : ' ';
  return { text: before + prefix + suffix + after, cursor: end + prefix.length, mentionList: [], isMentionAll: false };
}

export function pickMention(draft: MentionDraft, candidate: MentionCandidate, cursor: number,
  canMentionAll: boolean, confirmed: boolean): MentionInsertion | undefined {
  if (candidate.isAll && (!canMentionAll || !confirmed)) return undefined;
  if (!candidate.isAll && !cleanMentionUid(candidate.uid)) return undefined;
  if (!detectMentionTrigger(draft.text, cursor)) return undefined;
  const next = insertMention(draft, candidate, cursor);
  if (next.text.length > CHAT_INPUT_LIMIT || next.mentionList.length > 100) return undefined;
  return next;
}

/** A label may contain spaces or match another member's name. Bind only the selected range. */
export function insertMention(draft: MentionDraft, candidate: MentionCandidate, cursor: number = draft.text.length): MentionInsertion {
  const trigger = detectMentionTrigger(draft.text, cursor);
  const existing = sanitizeMentionDraft(draft, cursor);
  const uid = candidate.isAll ? 'All' : cleanMentionUid(candidate.uid);
  if (!trigger || !uid) return existing;
  const label = candidate.isAll ? '@' + ALL_MENTION_LABEL : displayLabel(candidate.name);
  const after = draft.text.slice(trigger.end);
  const separator = /^\s/u.test(after) ? '' : ' ';
  const text = draft.text.slice(0, trigger.start) + label + separator + after;
  const end = trigger.start + label.length + separator.length;
  const spans = shiftedSpans(existing.spans ?? [], trigger.start, trigger.end, text.length - draft.text.length);
  spans.push({ start: trigger.start, uid: uid, label: label });
  spans.sort((a: MentionSpan, b: MentionSpan): number => a.start - b.start);
  return fromSpans(text, spans, end);
}

function shiftedSpans(spans: MentionSpan[], start: number, end: number, delta: number): MentionSpan[] {
  const result: MentionSpan[] = [];
  for (const span of spans) {
    if (span.start + span.label.length <= start) result.push(span);
    else if (span.start >= end) result.push({ start: span.start + delta, uid: span.uid, label: span.label });
  }
  return result;
}

function fromSpans(text: string, spans: MentionSpan[], cursor: number): MentionInsertion {
  const ids = new Set<string>();
  const valid: MentionSpan[] = [];
  let end = 0;
  let all = false;
  for (const span of spans) {
    const next = span.start + span.label.length;
    if (span.start < end || !text.startsWith(span.label, span.start) ||
      !isMentionTokenBoundary(text, span.start, next)) continue;
    if (span.uid === 'All' && span.label === '@' + ALL_MENTION_LABEL) all = true;
    else if (cleanMentionUid(span.uid)) ids.add(span.uid);
    else continue;
    end = next;
    valid.push({ start: span.start, label: span.label, uid: span.uid });
  }
  return { text: text, spans: valid, mentionList: Array.from(ids), isMentionAll: all, cursor: safeCursor(cursor, text.length) };
}

export function sanitizeMentionDraft(draft: MentionDraft, cursor: number = draft.text.length): MentionInsertion {
  if (draft.spans) {
    const selected = draft.spans.filter((span: MentionSpan): boolean =>
      span.uid === 'All' ? draft.isMentionAll : draft.mentionList.includes(span.uid));
    return fromSpans(draft.text, selected, cursor);
  }
  // Older in-memory drafts used @uid labels.
  const spans: MentionSpan[] = [];
  let offset = 0;
  for (const run of splitMentionRuns(draft.text, draft.mentionList, draft.isMentionAll)) {
    if (run.isMention) spans.push({ start: offset, label: run.text, uid: run.isMentionAll ? 'All' : run.mentionUid });
    offset += run.text.length;
  }
  return fromSpans(draft.text, spans, cursor);
}

export function editMentionDraft(draft: MentionDraft, text: string, cursor: number): MentionInsertion {
  const current = sanitizeMentionDraft(draft);
  if (text === draft.text) return fromSpans(text, current.spans ?? [], cursor);
  const delta = text.length - draft.text.length;
  let start = 0;
  // Use the caret to disambiguate adjacent identical labels when one is deleted.
  const limit = Math.min(cursor, cursor - delta, text.length, draft.text.length);
  while (start < limit && text[start] === draft.text[start]) start++;
  let end = draft.text.length;
  while (end > start && end + delta > start && draft.text[end - 1] === text[end + delta - 1]) end--;
  return fromSpans(text, shiftedSpans(current.spans ?? [], start, end, delta), cursor);
}

export function trimMentionDraft(draft: MentionDraft): MentionInsertion {
  const text = draft.text.trim();
  const offset = draft.text.length - draft.text.trimStart().length;
  const spans = shiftedSpans(sanitizeMentionDraft(draft).spans ?? [], 0, offset, -offset);
  return fromSpans(text, spans, text.length);
}

export function encodeMentions(text: string, draft?: MentionDraft): EncodedMentions {
  if (text.includes('(met)')) throw new Error('请使用 @ 选择成员，消息中不能直接输入提及标记');
  if (!draft || draft.text !== text) return { content: text, mentionList: [], isMentionAll: false };
  const current = sanitizeMentionDraft(draft);
  let content = '';
  let offset = 0;
  for (const span of current.spans ?? []) {
    content += text.slice(offset, span.start) + '(met)' + span.uid + '(met)';
    offset = span.start + span.label.length;
  }
  const list = current.mentionList.map((uid: string): WireMention => {
    return { person: uid, isBot: false, botType: '', offset: -1 };
  });
  return { content: content + text.slice(offset), mentionList: list, isMentionAll: current.isMentionAll };
}

export function parseMentionMembers(raw: Object): string[] {
  const env = raw as Record<string, Object>;
  const data = env?.['data'] as Record<string, Object>;
  const members = data?.['members'];
  if (env?.['status'] === false || !Array.isArray(members)) throw new Error('无法读取提及成员');
  const ids = new Set<string>();
  for (const row of (members as Record<string, Object>[]).slice(0, 100)) {
    const uid = cleanMentionUid(row?.['uid'] as string);
    if (uid) ids.add(uid);
  }
  return Array.from(ids);
}

export type MentionName = (uid: string) => string | undefined;

export function wireMentionRuns(text: string, name?: MentionName): MentionTextRun[] {
  const runs: MentionTextRun[] = [];
  let offset = 0;
  while (offset < text.length) {
    const start = text.indexOf('(met)', offset);
    const plain = text.slice(offset, start < 0 ? text.length : start);
    if (plain) runs.push({ text: plain, isMention: false, mentionUid: '', isMentionAll: false, oopzEmoji: false });
    if (start < 0) break;
    const end = text.indexOf('(met)', start + 5);
    const raw = end < 0 ? '' : text.slice(start + 5, end);
    const uid = cleanMentionUid(raw);
    const all = raw === 'All';
    const label = all ? '@' + ALL_MENTION_LABEL : displayLabel(uid ? name?.(uid) : undefined);
    runs.push({ text: label, isMention: true, mentionUid: uid, isMentionAll: all, oopzEmoji: false });
    offset = end < 0 ? start + 5 : end + 5;
  }
  return runs;
}

export function readableMentions(text: string, name?: MentionName): string {
  if (!text.includes('(met)')) return text;
  return wireMentionRuns(text, name).map((run: MentionTextRun): string => run.text).join('');
}

/** Splits text into runs that can be rendered with a mention highlight style. */
export function splitMentionRuns(text: string, mentionList: string[], isMentionAll: boolean,
  plainText: boolean = false): MentionTextRun[] {
  const allowed = new Set<string>();
  for (const raw of mentionList) {
    const uid = cleanMentionUid(raw);
    if (uid.length > 0) allowed.add(uid);
  }
  const runs: MentionTextRun[] = [];
  const pattern = /@全体成员|@[\p{L}\p{N}_.:-]{1,128}/gu;
  let cursor = 0;
  let match: RegExpExecArray | null = pattern.exec(text);
  while (match !== null) {
    if (match.index > cursor) {
      runs.push({ text: text.slice(cursor, match.index), oopzEmoji: false, isMention: false, mentionUid: '', isMentionAll: false });
    }
    const token = match[0];
    const all = token === '@' + ALL_MENTION_LABEL;
    const uid = all ? '' : token.slice(1);
    const tokenBoundary = isMentionTokenBoundary(text, match.index, match.index + token.length);
    const highlighted = tokenBoundary && (plainText || (all ? isMentionAll : allowed.has(uid)));
    runs.push({ text: token, oopzEmoji: false, isMention: highlighted, mentionUid: highlighted ? uid : '', isMentionAll: highlighted && all });
    cursor = match.index + token.length;
    match = pattern.exec(text);
  }
  if (cursor < text.length) {
    runs.push({ text: text.slice(cursor), oopzEmoji: false, isMention: false, mentionUid: '', isMentionAll: false });
  }
  return runs;
}
