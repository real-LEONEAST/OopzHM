import type { OopzArea } from './OopzSession';

export const AREA_KEYWORD_LIMIT = 64;

export interface DiscoveryArea {
  areaId: string;
  name: string;
  code: string;
  avatar: string;
  banner: string;
  description: string;
  game: string;
  online?: number;
  subscribe?: number;
}

export interface DiscoveryGame {
  id: string;
  name: string;
  icon: string;
}

export interface DiscoveryHome {
  games: DiscoveryGame[];
  lobby: DiscoveryArea[];
  hot: DiscoveryArea[];
}

// Only the current account's subscriptions establish membership. A public code is not an area ID.
export function joinedArea(areaId: string, subscriptions: OopzArea[]): OopzArea | undefined {
  if (!areaId) return undefined;
  return subscriptions.find((area: OopzArea): boolean => area.areaId === areaId);
}

function record(value?: Object): Record<string, Object> | undefined {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return undefined;
  return value as Record<string, Object>;
}

function list(value?: Object): Object[] {
  return Array.isArray(value) ? (value as Object[]).slice(0, 100) : [];
}

function displayText(value: Object, limit: number): string {
  if (typeof value !== 'string') return '';
  return value.slice(0, limit).replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, ' ').trim();
}

export function discoveryId(value: Object): string {
  if (typeof value === 'number' && Number.isSafeInteger(value) && value >= 0) return String(value);
  if (typeof value !== 'string' || value.length > 128 || !/^[A-Za-z0-9_.:-]+$/.test(value)) return '';
  return value;
}

function count(value: Object): number | undefined {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined;
}

export function discoveryImage(value: Object): string {
  if (typeof value !== 'string' || value.length > 2048 || /[\s\\\u0000-\u001f\u007f]/.test(value)) return '';
  return /^https:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)+(?::443)?(?:[/?#].*)?$/i.test(value) ? value : '';
}

function areas(raw: Object | undefined, search: boolean): DiscoveryArea[] {
  const result: DiscoveryArea[] = [];
  const ids = new Set<string>();
  for (const item of list(raw)) {
    const row = record(item);
    if (!row) continue;
    const id = discoveryId(search ? row['id'] : row['areaId']);
    if (!id || ids.has(id)) continue;
    const code = discoveryId(row['code']);
    const name = displayText(search ? row['name'] : row['areaName'], 80);
    result.push({
      areaId: id, name: name || code || id, code: code,
      avatar: discoveryImage(row['areaAvatar']),
      banner: discoveryImage(search ? row['banner'] : row['areaBanner']),
      description: displayText(row['areaDesc'], 500),
      game: displayText(row['tagGameName'], 64),
      online: count(row['online']), subscribe: count(row['subscribe'])
    });
    ids.add(id);
  }
  return result;
}

function dataOf(raw: Object): Record<string, Object> | undefined {
  const envelope = record(raw);
  if (!envelope || envelope['status'] === false) return undefined;
  return record(envelope['data']);
}

export function parseDiscoveryHome(raw: Object): DiscoveryHome {
  const data = dataOf(raw);
  const lobby = record(data?.['lobby'])?.['list'];
  const hot = record(data?.['hotArea'])?.['list'];
  if (!data || (!Array.isArray(lobby) && !Array.isArray(hot) && !Array.isArray(data['hotTagGameList']))) {
    throw new Error('无法读取发现域列表');
  }
  const games: DiscoveryGame[] = [];
  const ids = new Set<string>();
  for (const value of list(data['hotTagGameList'])) {
    const row = record(value);
    if (!row) continue;
    const id = discoveryId(row['id']);
    const name = displayText(row['name'], 48);
    if (!id || id === '0' || !name || ids.has(id)) continue;
    ids.add(id);
    games.push({ id: id, name: name, icon: discoveryImage(row['icon']) });
  }
  return { lobby: areas(lobby, false), hot: areas(hot, false), games: games };
}

export function parseCrossAreas(raw: Object): DiscoveryArea[] {
  const rows = dataOf(raw)?.['areas'];
  if (!Array.isArray(rows)) throw new Error('无法读取域搜索结果');
  return areas(rows, true);
}

export function parseFoundArea(raw: Object): DiscoveryArea {
  // An invalid invitation can return HTTP 200, status:true and data:true.
  const row = dataOf(raw);
  if (!row || typeof row['id'] !== 'string' || !discoveryId(row['id'])) {
    throw new Error('未找到匹配的域或邀请链接');
  }
  const area = areas([row], true)[0];
  area.avatar = discoveryImage(row['avatar']);
  return area;
}

// Response schema is not guaranteed. Accept only an exact requested ID -> integer map.
export function parseAreasMentionUnread(raw: Object, requested: string[]): Map<string, number> {
  const result = new Map<string, number>();
  const data = dataOf(raw);
  if (!data) return result;
  const keys = new Set<string>(Object.keys(data));
  for (const id of requested) {
    if (!discoveryId(id) || !keys.has(id)) continue;
    const value = count(data[id]);
    if (value !== undefined && value > 0) result.set(id, value);
  }
  return result;
}
