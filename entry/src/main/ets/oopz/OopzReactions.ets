// Reaction data model, parsing, merge and protocol boundaries.
//
// Adding a reaction was captured on web.oopz.cn: POST /im/session/v1/gimReaction
// with query a=<areaId>&c=<channelId> and the exact body built below.
// Removing a reaction, batch gimReactions and gimReactionPersons still have no
// verified request/response bodies, so those capabilities stay disabled until a
// real capture is recorded.

export const REACTION_PROTOCOL_VERIFIED: boolean = true;
export const REACTION_REMOVE_PROTOCOL_VERIFIED: boolean = false;
export const REACTION_BATCH_PROTOCOL_VERIFIED: boolean = false;
export const REACTION_PENDING_NOTICE: string = '待核实协议';
export const REACTION_REMOVE_PENDING_NOTICE: string = '取消回应协议待核实';
export const MAX_REACTION_EMOJI_LENGTH: number = 32;
export const MAX_REACTION_GROUPS: number = 50;

export interface ReactionEndpoints {
  addOrRemove: string;
  batchList: string;
  persons: string;
}

export const REACTION_ENDPOINTS: ReactionEndpoints = {
  addOrRemove: '/im/session/v1/gimReaction',
  batchList: '/im/session/v1/gimReactions',
  persons: '/im/session/v2/gimReactionPersons'
};

// Verified add-reaction payload. `emoji` must be sent verbatim so both standard
// Unicode emoji and Oopz PUA glyphs are preserved.
export interface AddReactionBody {
  messageId: string;
  emoji: string;
  type: string;
  channel: string;
  area: string;
  target: string;
  anchor: string;
}

export function addReactionPath(areaId: string, channelId: string): string {
  return REACTION_ENDPOINTS.addOrRemove + '?a=' + encodeURIComponent(areaId) +
    '&c=' + encodeURIComponent(channelId);
}

export function buildAddReactionBody(areaId: string, channelId: string, messageId: string,
  emoji: string): AddReactionBody {
  return {
    messageId: messageId,
    emoji: emoji,
    type: 'REPLY',
    channel: channelId,
    area: areaId,
    target: '',
    anchor: ''
  };
}

// Normalized reaction stored on a chat message. `personUids` stays available so
// a later verified batch/persons response can reuse the same model.
export interface OopzChatReaction {
  emoji: string;
  count: number;
  reactedBySelf: boolean;
  personUids: string[];
}

// View model consumed by ChatMessageRow. Self state is resolved against the
// active account instead of trusting a server-local "me" flag alone.
export interface ChatReactionView {
  emoji: string;
  count: number;
  reactedBySelf: boolean;
}

// Adapter-normalized entry. These field names are intentionally isolated here;
// they are not a claim about the unverified wire payload. Replace this parser
// when the real gimReactions/gimReaction response body is captured.
export interface ReactionRawEntry {
  emoji?: string;
  value?: string;
  count?: number | string;
  personUids?: Array<string | number>;
  persons?: Array<string | number>;
  reactedBySelf?: boolean;
  me?: boolean;
}

function cleanEmoji(entry: ReactionRawEntry): string {
  const raw = typeof entry.emoji === 'string' ? entry.emoji :
    (typeof entry.value === 'string' ? entry.value : '');
  if (!raw.trim() || /[\u0000-\u001f\u007f]/.test(raw)) return '';
  return Array.from(raw).length > MAX_REACTION_EMOJI_LENGTH ? '' : raw;
}

function parsedCount(value: number | string | undefined): number {
  if (typeof value === 'number') {
    return isFinite(value) ? Math.max(0, Math.floor(value)) : 0;
  }
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed = Number(value);
    return isFinite(parsed) ? Math.max(0, Math.floor(parsed)) : 0;
  }
  return 0;
}

function personUidsOf(entry: ReactionRawEntry): string[] {
  const raw = Array.isArray(entry.personUids) ? entry.personUids :
    (Array.isArray(entry.persons) ? entry.persons : []);
  const seen = new Set<string>();
  const result: string[] = [];
  for (const value of raw.slice(0, 500)) {
    const uid = typeof value === 'string' ? value.trim() :
      (typeof value === 'number' && isFinite(value) ? String(value) : '');
    if (uid.length === 0 || seen.has(uid)) continue;
    seen.add(uid);
    result.push(uid);
  }
  return result;
}

function entrySelf(entry: ReactionRawEntry, personUids: string[], selfUid: string): boolean {
  if (entry.reactedBySelf === true || entry.me === true) return true;
  return selfUid.length > 0 && personUids.indexOf(selfUid) >= 0;
}

function normalizeOne(entry: ReactionRawEntry, selfUid: string): OopzChatReaction | undefined {
  if (entry === null || entry === undefined) return undefined;
  const emoji = cleanEmoji(entry);
  if (emoji.length === 0) return undefined;
  const personUids = personUidsOf(entry);
  const reactedBySelf = entrySelf(entry, personUids, selfUid);
  let count = Math.max(parsedCount(entry.count), personUids.length);
  if (count <= 0 && reactedBySelf) count = 1;
  if (count <= 0) return undefined;
  return { emoji: emoji, count: count, reactedBySelf: reactedBySelf, personUids: personUids };
}

// Deduplicate by emoji while preserving first-seen order. Duplicate groups keep
// the largest count, union person IDs and keep the self highlight sticky.
export function parseChatReactions(raw: ReactionRawEntry[] | undefined, selfUid: string = ''): OopzChatReaction[] {
  if (!Array.isArray(raw)) return [];
  const result: OopzChatReaction[] = [];
  const positions = new Map<string, number>();
  for (const entry of raw) {
    const normalized = normalizeOne(entry, selfUid);
    if (normalized === undefined) continue;
    const existingIndex = positions.get(normalized.emoji);
    if (existingIndex === undefined) {
      if (result.length >= MAX_REACTION_GROUPS) continue;
      positions.set(normalized.emoji, result.length);
      result.push(normalized);
      continue;
    }
    const existing = result[existingIndex];
    const uids = existing.personUids.slice();
    for (const uid of normalized.personUids) {
      if (uids.indexOf(uid) < 0) uids.push(uid);
    }
    result[existingIndex] = {
      emoji: existing.emoji,
      count: Math.max(existing.count, normalized.count, uids.length),
      reactedBySelf: existing.reactedBySelf || normalized.reactedBySelf,
      personUids: uids
    };
  }
  return result;
}

export function sameChatReaction(left: OopzChatReaction, right: OopzChatReaction): boolean {
  if (left.emoji !== right.emoji || left.count !== right.count ||
    left.reactedBySelf !== right.reactedBySelf || left.personUids.length !== right.personUids.length) {
    return false;
  }
  for (let index = 0; index < left.personUids.length; index++) {
    if (left.personUids[index] !== right.personUids[index]) return false;
  }
  return true;
}

export function sameChatReactions(left: OopzChatReaction[] | undefined,
  right: OopzChatReaction[] | undefined): boolean {
  if (left === right) return true;
  const a = left ?? [];
  const b = right ?? [];
  if (a.length !== b.length) return false;
  for (let index = 0; index < a.length; index++) {
    if (!sameChatReaction(a[index], b[index])) return false;
  }
  return true;
}

function hasSelfReaction(reaction: OopzChatReaction, selfUid: string): boolean {
  return reaction.reactedBySelf || (selfUid.length > 0 && reaction.personUids.includes(selfUid));
}

// Embedded history/live data can be partial. Keep confirmed self adds until
// an explicit replacement, even if a later echo lacks self information.
export function mergeChatReactions(primary: OopzChatReaction[], fallback: OopzChatReaction[],
  selfUid: string = ''): OopzChatReaction[] {
  if (primary.length === 0) return fallback;
  if (fallback.length === 0 || primary === fallback) return primary;
  const positions = new Map<string, number>();
  for (let i = 0; i < primary.length; i++) positions.set(primary[i].emoji, i);
  let changed = false;
  const merged = primary.slice();
  for (const item of fallback) {
    const index = positions.get(item.emoji);
    if (index === undefined) {
      positions.set(item.emoji, merged.length);
      merged.push(item);
      changed = true;
    } else if (hasSelfReaction(item, selfUid) && !hasSelfReaction(merged[index], selfUid)) {
      const incoming = merged[index];
      const uids = incoming.personUids.slice();
      if (selfUid && item.personUids.includes(selfUid)) uids.push(selfUid);
      merged[index] = {
        emoji: item.emoji, count: Math.max(item.count, incoming.count, uids.length),
        reactedBySelf: true, personUids: uids
      };
      changed = true;
    }
  }
  return changed ? merged : primary;
}

export function chatReactionViews(reactions: OopzChatReaction[] | undefined,
  selfUid: string): ChatReactionView[] {
  const views: ChatReactionView[] = [];
  if (!Array.isArray(reactions)) return views;
  for (const reaction of reactions) {
    if (reaction.count <= 0 || reaction.emoji.length === 0) continue;
    const reactedBySelf = hasSelfReaction(reaction, selfUid);
    views.push({ emoji: reaction.emoji, count: reaction.count, reactedBySelf: reactedBySelf });
  }
  return views;
}

export function isOopzReactionEmoji(emoji: string): boolean {
  if (emoji.length === 0) return false;
  for (const character of emoji) {
    const codepoint = character.codePointAt(0) ?? 0;
    if (codepoint < 0x103200 || codepoint > 0x10320f) return false;
  }
  return true;
}

export function canToggleChatReaction(messageId: string, recalled: boolean, hasSelf: boolean): boolean {
  return hasSelf && messageId.trim().length > 0 && !recalled;
}

// Apply the local effect of a server-confirmed add. Existing reaction groups are
// not mutated, and re-adding an already highlighted self reaction is idempotent.
export function addChatReactionLocal(existing: OopzChatReaction[], emoji: string,
  selfUid: string): OopzChatReaction[] {
  const result: OopzChatReaction[] = [];
  let found = false;
  for (const reaction of existing) {
    if (reaction.emoji !== emoji) {
      result.push(reaction);
      continue;
    }
    found = true;
    if (hasSelfReaction(reaction, selfUid)) {
      result.push(reaction);
      continue;
    }
    const personUids = reaction.personUids.slice();
    if (selfUid.length > 0 && personUids.indexOf(selfUid) < 0) personUids.push(selfUid);
    result.push({
      emoji: reaction.emoji,
      count: reaction.count + 1,
      reactedBySelf: true,
      personUids: personUids
    });
  }
  if (!found) {
    result.push({
      emoji: emoji,
      count: 1,
      reactedBySelf: true,
      personUids: selfUid.length > 0 ? [selfUid] : []
    });
  }
  return result;
}
