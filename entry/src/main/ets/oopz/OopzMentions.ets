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
  if (!value || value === ALL_MENTION_LABEL || /[^\p{L}\p{N}_.:-]/u.test(value)) return '';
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

function mentionToken(candidate: MentionCandidate): string {
  return candidate.isAll ? '@' + ALL_MENTION_LABEL : '@' + candidate.uid;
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

/** Replaces the active @ query with a canonical @uid or @全体成员 token. */
export function insertMention(draft: MentionDraft, candidate: MentionCandidate, cursor: number = draft.text.length): MentionInsertion {
  const safe = safeCursor(cursor, draft.text.length);
  const trigger = detectMentionTrigger(draft.text, safe);
  const existing = sanitizeMentionDraft(draft, safe);
  const uid = cleanMentionUid(candidate.uid);
  if (trigger === undefined || (!candidate.isAll && uid.length === 0)) return existing;
  const safeCandidate: MentionCandidate = candidate.isAll ? candidate : memberCandidate(candidate, uid);
  const token = mentionToken(safeCandidate);
  const before = draft.text.slice(0, trigger.start);
  const after = draft.text.slice(trigger.end);
  const separator = after.length > 0 && /^\s/u.test(after) ? '' : ' ';
  const text = before + token + separator + after;
  const list = existing.mentionList.slice();
  if (!safeCandidate.isAll && !list.includes(safeCandidate.uid)) list.push(safeCandidate.uid);
  return sanitizeMentionDraft({
    text: text,
    mentionList: list,
    isMentionAll: existing.isMentionAll || safeCandidate.isAll
  }, before.length + token.length + separator.length);
}

function tokenPresent(text: string, token: string): boolean {
  let offset = text.indexOf(token);
  while (offset >= 0) {
    if (isMentionTokenBoundary(text, offset, offset + token.length)) return true;
    offset = text.indexOf(token, offset + token.length);
  }
  return false;
}

/** Prunes mention IDs whose canonical token was deleted from the draft text. */
export function sanitizeMentionDraft(draft: MentionDraft, cursor: number = draft.text.length): MentionInsertion {
  const text = draft.text;
  const list: string[] = [];
  const seen = new Set<string>();
  for (const raw of draft.mentionList) {
    const uid = cleanMentionUid(raw);
    if (uid.length > 0 && !seen.has(uid) && tokenPresent(text, '@' + uid)) {
      list.push(uid);
      seen.add(uid);
    }
  }
  const hasAll = draft.isMentionAll && tokenPresent(text, '@' + ALL_MENTION_LABEL);
  return { text: text, mentionList: list, isMentionAll: hasAll, cursor: safeCursor(cursor, text.length) };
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
