const MAX_MENTION_UID_LENGTH: number = 128;
const MAX_MENTION_QUERY_LENGTH: number = 64;
const ALL_MENTION_LABEL: string = '全体成员';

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
  /** Kept for structural compatibility with components/ChatMessageDataSource.ets ChatTextRun. */
  oopzEmoji: boolean;
  isMention: boolean;
  mentionUid: string;
  isMentionAll: boolean;
}

function cleanUid(uid: string): string {
  const value = uid.trim();
  if (value.length === 0 || value.length > MAX_MENTION_UID_LENGTH || /[^\p{L}\p{N}_.:-]/u.test(value)) return '';
  return value;
}

function normalize(value: string): string {
  return value.trim().toLocaleLowerCase();
}

function initials(value: string): string {
  const words = value.trim().split(/[\s_-]+/u).filter((word: string): boolean => word.length > 0);
  if (words.length <= 1) return words.length === 0 ? '' : words[0].slice(0, 1).toLocaleLowerCase();
  return words.map((word: string): string => word.slice(0, 1)).join('').toLocaleLowerCase();
}

function validMember(member: MentionMember): MentionMember | undefined {
  const uid = cleanUid(member.uid);
  const name = member.name.trim();
  if (uid.length === 0 || name.length === 0) return undefined;
  return {
    uid: uid,
    name: name,
    remark: member.remark?.trim(),
    nickname: member.nickname?.trim(),
    pinyinInitials: member.pinyinInitials?.trim()
  };
}

function isBoundary(character: string): boolean {
  return character.length === 0 || /[\s([{"'“‘，。！？、；：：]/u.test(character);
}

/** Returns the @ query immediately before the cursor, if it is a mention trigger. */
export function detectMentionTrigger(text: string, cursor: number = text.length): MentionTrigger | undefined {
  const end = Math.max(0, Math.min(cursor, text.length));
  const before = text.slice(0, end);
  const at = before.lastIndexOf('@');
  if (at < 0 || !isBoundary(at === 0 ? '' : before.charAt(at - 1))) return undefined;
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
    const fields = [member.name, member.remark ?? '', member.nickname ?? '', member.pinyinInitials ?? ''];
    const compactInitials = member.pinyinInitials?.length ? member.pinyinInitials : initials(member.name);
    fields.push(compactInitials);
    const matched = needle.length === 0 || fields.some((field: string): boolean => normalize(field).includes(needle));
    if (!matched) continue;
    seen.add(member.uid);
    candidates.push({ ...member, isAll: false });
  }
  return candidates;
}

function mentionToken(candidate: MentionCandidate): string {
  return candidate.isAll ? '@' + ALL_MENTION_LABEL : '@' + candidate.uid;
}

/** Replaces the active @ query with a canonical @uid or @全体成员 token. */
export function insertMention(draft: MentionDraft, candidate: MentionCandidate, cursor: number = draft.text.length): MentionInsertion {
  const trigger = detectMentionTrigger(draft.text, cursor);
  if (trigger === undefined) return { ...sanitizeMentionDraft(draft), cursor: cursor };
  const token = mentionToken(candidate);
  const before = draft.text.slice(0, trigger.start);
  const after = draft.text.slice(trigger.end);
  const text = before + token + ' ' + after;
  const list = draft.mentionList.map((uid: string): string => cleanUid(uid)).filter((uid: string): boolean => uid.length > 0);
  if (candidate.isAll) {
    return { text: text, mentionList: [], isMentionAll: true, cursor: before.length + token.length + 1 };
  }
  if (!list.includes(candidate.uid)) list.push(candidate.uid);
  return sanitizeMentionDraft({ text: text, mentionList: list, isMentionAll: false }, before.length + token.length + 1);
}

function tokenPresent(text: string, uid: string): boolean {
  const token = '@' + uid;
  let offset = text.indexOf(token);
  while (offset >= 0) {
    const before = offset === 0 ? '' : text.charAt(offset - 1);
    const after = text.charAt(offset + token.length);
    if (isBoundary(before) && (after.length === 0 || !/[\p{L}\p{N}_.:-]/u.test(after))) return true;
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
    const uid = cleanUid(raw);
    if (uid.length > 0 && !seen.has(uid) && tokenPresent(text, uid)) {
      list.push(uid);
      seen.add(uid);
    }
  }
  const hasAll = draft.isMentionAll && text.includes('@' + ALL_MENTION_LABEL);
  return { text: text, mentionList: list, isMentionAll: hasAll, cursor: Math.max(0, Math.min(cursor, text.length)) };
}

/** Splits text into runs that can be rendered with a mention highlight style. */
export function splitMentionRuns(text: string, mentionList: string[], isMentionAll: boolean): MentionTextRun[] {
  const allowed = new Set<string>();
  for (const raw of mentionList) {
    const uid = cleanUid(raw);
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
    const before = match.index === 0 ? '' : text.charAt(match.index - 1);
    const tokenBoundary = isBoundary(before);
    const highlighted = tokenBoundary && (all ? isMentionAll : allowed.has(uid));
    runs.push({ text: token, oopzEmoji: false, isMention: highlighted, mentionUid: highlighted ? uid : '', isMentionAll: highlighted && all });
    cursor = match.index + token.length;
    match = pattern.exec(text);
  }
  if (cursor < text.length) {
    runs.push({ text: text.slice(cursor), oopzEmoji: false, isMention: false, mentionUid: '', isMentionAll: false });
  }
  return runs;
}
