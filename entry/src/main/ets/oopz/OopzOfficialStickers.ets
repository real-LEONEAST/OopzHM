// Official Oopz sticker markers (`![STICKER]('008')`) and `GET /uni/officialSticker/v2/list` parsing.
// Kept independent from session/network code so chat rendering and Node self-tests share the same rules.

import { isHttpsAttachmentUrl } from './OopzAttachments';

export interface OfficialStickerMarker {
  id: string;
}

export interface OfficialStickerEntry {
  id: string;
  url: string;
  displayName: string;
  width: number;
  height: number;
  animated: boolean;
}

interface OfficialStickerMediaRaw {
  url?: string;
  imageUrl?: string;
  iconUrl?: string;
  src?: string;
  animatedUrl?: string;
  gifUrl?: string;
}

interface OfficialStickerRawNode {
  status?: boolean;
  id?: string | number;
  stickerId?: string | number;
  stickerID?: string | number;
  key?: string | number;
  code?: string | number;
  uniqueId?: string | number;
  stickerCode?: string | number;
  name?: string;
  title?: string;
  displayName?: string;
  url?: string;
  imageUrl?: string;
  imgUrl?: string;
  src?: string;
  pic?: string;
  previewUrl?: string;
  staticUrl?: string;
  stickerUrl?: string;
  resourceUrl?: string;
  iconUrl?: string;
  gifUrl?: string;
  animatedUrl?: string;
  animated?: boolean;
  width?: number | string;
  height?: number | string;
  image?: string | OfficialStickerMediaRaw;
  icon?: string | OfficialStickerMediaRaw;
  data?: Object;
  list?: Object;
  stickers?: Object;
  officialStickers?: Object;
  stickerList?: Object;
  officialStickerList?: Object;
  groups?: Object;
  groupList?: Object;
  categories?: Object;
  packList?: Object;
  items?: Object;
  records?: Object;
  rows?: Object;
  children?: Object;
}

function rawText(value: string | number | undefined | null): string {
  if (typeof value === 'string') return value;
  if (typeof value === 'number' && isFinite(value)) return String(value);
  return '';
}

function rawNumber(value: number | string | undefined | null): number {
  if (typeof value === 'number') return isFinite(value) && value > 0 ? value : 0;
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed = Number(value);
    return isFinite(parsed) && parsed > 0 ? parsed : 0;
  }
  return 0;
}

function mediaUrl(value: string | OfficialStickerMediaRaw | undefined): string {
  if (value === undefined || value === null) return '';
  if (typeof value === 'string') return value;
  const media = value as OfficialStickerMediaRaw;
  return rawText(media.url) || rawText(media.imageUrl) || rawText(media.iconUrl) || rawText(media.src) ||
    rawText(media.animatedUrl) || rawText(media.gifUrl);
}

function firstValidUrl(candidates: string[]): string {
  for (let index = 0; index < candidates.length; index++) {
    const candidate = candidates[index].trim();
    if (isHttpsAttachmentUrl(candidate)) return candidate;
  }
  return '';
}

function stickerNodeUrl(node: OfficialStickerRawNode): string {
  const animatedCandidates: string[] = [
    rawText(node.animatedUrl), rawText(node.gifUrl), mediaUrl(node.image), mediaUrl(node.icon)
  ];
  if (node.animated === true) {
    const animated = firstValidUrl(animatedCandidates);
    if (animated.length > 0) return animated;
  }
  const candidates: string[] = [
    rawText(node.url), rawText(node.imageUrl), rawText(node.imgUrl), rawText(node.src), rawText(node.pic),
    rawText(node.previewUrl), rawText(node.staticUrl), rawText(node.stickerUrl), rawText(node.resourceUrl),
    mediaUrl(node.image), rawText(node.iconUrl), mediaUrl(node.icon), rawText(node.gifUrl),
    rawText(node.animatedUrl)
  ];
  return firstValidUrl(candidates);
}

function validStickerId(value: string): string {
  const id = value.trim();
  return /^[a-zA-Z0-9_-]{1,64}$/.test(id) ? id : '';
}

function stickerNodeId(node: OfficialStickerRawNode): string {
  const raw = rawText(node.stickerId) || rawText(node.stickerID) || rawText(node.stickerCode) ||
    rawText(node.id) || rawText(node.key) || rawText(node.code) || rawText(node.uniqueId);
  return validStickerId(raw);
}

function parseStickerNode(node: OfficialStickerRawNode): OfficialStickerEntry | undefined {
  const id = stickerNodeId(node);
  if (id.length === 0) return undefined;
  const url = stickerNodeUrl(node);
  if (url.length === 0) return undefined;
  return {
    id: id,
    url: url,
    displayName: rawText(node.displayName) || rawText(node.name) || rawText(node.title),
    width: rawNumber(node.width),
    height: rawNumber(node.height),
    animated: node.animated === true
  };
}

function appendStickerValue(value: Object | undefined | null, out: OfficialStickerEntry[], seen: Set<string>,
  depth: number): void {
  if (value === undefined || value === null || depth > 10) return;
  if (Array.isArray(value)) {
    const list = value as Object[];
    for (let index = 0; index < list.length; index++) {
      appendStickerValue(list[index], out, seen, depth + 1);
    }
    return;
  }
  appendStickerNode(value, out, seen, depth);
}

function appendStickerNode(value: Object, out: OfficialStickerEntry[], seen: Set<string>, depth: number): void {
  const node = value as OfficialStickerRawNode;
  if (node.status === false) return;
  const children: (Object | undefined)[] = [node.data, node.list, node.stickers, node.officialStickers,
    node.stickerList, node.officialStickerList, node.groups, node.groupList, node.categories, node.packList,
    node.items, node.records, node.rows, node.children];
  // A group may have its own ID and icon; it must not shadow a sticker with the same ID.
  let group = false;
  for (const child of children) {
    if (child === null || typeof child !== 'object') continue;
    group = true;
    appendStickerValue(child, out, seen, depth + 1);
  }
  if (group) return;
  const entry = parseStickerNode(node);
  if (entry !== undefined && !seen.has(entry.id)) {
    seen.add(entry.id);
    out.push(entry);
  }
}

export function parseOfficialStickerList(raw: Object): OfficialStickerEntry[] {
  const out: OfficialStickerEntry[] = [];
  appendStickerValue(raw, out, new Set<string>(), 0);
  return out;
}

function officialStickerRegex(): RegExp {
  return /!\[STICKER\]\(([^)\r\n]*)\)/gi;
}

function markerId(value: string): string {
  const token = value.trim();
  if (token.length >= 2 && (token[0] === "'" || token[0] === '"') && token[0] === token[token.length - 1]) {
    return validStickerId(token.slice(1, -1));
  }
  return validStickerId(token);
}

export function parseOfficialStickerMarkers(text: string): OfficialStickerMarker[] {
  const markers: OfficialStickerMarker[] = [];
  if (typeof text !== 'string' || text.length === 0) return markers;
  const regex = officialStickerRegex();
  let match = regex.exec(text);
  while (match !== null) {
    const id = markerId(match[1]);
    markers.push({ id: id });
    match = regex.exec(text);
  }
  return markers;
}

export function officialStickerFallback(id: string): string {
  const value = validStickerId(id);
  return value.length > 0 ? '[表情 ' + value + ']' : '[表情]';
}

export function readableOfficialStickerText(text: string): string {
  return text.replace(officialStickerRegex(), (_raw: string, token: string): string =>
    officialStickerFallback(markerId(token)));
}

export function stripOfficialStickerText(text: string): string {
  if (typeof text !== 'string' || text.length === 0) return '';
  if (!hasOfficialStickerMarker(text)) return text;
  return text.replace(officialStickerRegex(), '').replace(/[ \t]{2,}/g, ' ').trim();
}

export function officialStickerExcerpt(text: string): string {
  if (typeof text !== 'string' || text.length === 0) return '';
  const regex = officialStickerRegex();
  return text.replace(regex, '[表情]');
}

export function hasOfficialStickerMarker(text: string): boolean {
  return typeof text === 'string' && officialStickerRegex().test(text);
}

export class OopzOfficialStickerCache {
  private readonly byId: Map<string, OfficialStickerEntry> = new Map<string, OfficialStickerEntry>();

  replace(entries: OfficialStickerEntry[]): void {
    this.byId.clear();
    for (let index = 0; index < entries.length; index++) {
      const entry = entries[index];
      if (entry.id.length > 0 && entry.url.length > 0) this.byId.set(entry.id, entry);
    }
  }

  entryFor(id: string): OfficialStickerEntry | undefined {
    const key = validStickerId(id);
    return this.byId.get(key) ?? (/^0+\d+$/.test(key) ? this.byId.get(key.replace(/^0+(?=\d)/, '')) : undefined);
  }

  urlFor(id: string): string {
    return this.entryFor(id)?.url ?? '';
  }

  size(): number {
    return this.byId.size;
  }

  clear(): void {
    this.byId.clear();
  }
}
