const MIN_INVITE_CODE_LENGTH: number = 4;
const MAX_INVITE_CODE_LENGTH: number = 64;
const MAX_INVITE_INPUT_LENGTH: number = 2048;
const OOPZ_HOST: string = 'oopz.cn';

export type InviteInputKind = 'code' | 'url';

export interface ParsedInvite {
  code: string;
  kind: InviteInputKind;
  source: string;
  host: string;
}

export interface InviteParseFailure {
  code: 'empty' | 'too_long' | 'invalid_code' | 'invalid_url' | 'unsupported_host' | 'missing_code';
  message: string;
}

export interface InviteParseResult {
  invite?: ParsedInvite;
  failure?: InviteParseFailure;
}

export interface InviteJoinRequest {
  code: string;
  areaId?: string;
}

export interface InviteJoinResult {
  accepted: boolean;
  areaId?: string;
  message: string;
}

/** This contract intentionally has no URL. The repository contains no verified join endpoint. */
export interface InviteJoinAdapter {
  join(request: InviteJoinRequest): Promise<InviteJoinResult>;
}

export class UnconfiguredInviteJoinAdapter implements InviteJoinAdapter {
  async join(_request: InviteJoinRequest): Promise<InviteJoinResult> {
    throw new Error('域邀请加入接口尚未核实，请先完成官方协议抓包验证');
  }
}

function failure(code: InviteParseFailure['code'], message: string): InviteParseResult {
  return { failure: { code: code, message: message } };
}

export function validateInviteCode(input: string): string | undefined {
  const code = input.trim();
  if (code.length < MIN_INVITE_CODE_LENGTH || code.length > MAX_INVITE_CODE_LENGTH) return undefined;
  if (!/^[A-Za-z0-9_-]+$/u.test(code)) return undefined;
  return code;
}

function decodeComponent(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return '';
  }
}

function queryValue(query: string, names: string[]): string {
  for (const pair of query.split('&')) {
    if (pair.length === 0) continue;
    const pieces = pair.split('=');
    const name = decodeComponent(pieces[0]).toLocaleLowerCase();
    if (!names.includes(name)) continue;
    return decodeComponent(pieces.slice(1).join('='));
  }
  return '';
}

function pathCode(path: string): string {
  const parts = path.split('/').filter((part: string): boolean => part.length > 0).map((part: string): string => decodeComponent(part));
  for (let i = 0; i < parts.length - 1; i++) {
    const marker = parts[i].toLocaleLowerCase();
    if (marker === 'invite' || marker === 'invitation' || marker === 'join' || marker === 'i') return parts[i + 1];
  }
  return '';
}

function parseUrl(input: string): InviteParseResult {
  const match = /^(https?|oopz):\/\/([^/?#]+)([^?#]*)(?:\?([^#]*))?(?:#.*)?$/u.exec(input);
  if (match === null) return failure('invalid_url', '邀请链接格式无效');
  const host = match[2].toLocaleLowerCase();
  if (host !== OOPZ_HOST && !host.endsWith('.' + OOPZ_HOST)) return failure('unsupported_host', '邀请链接域名不是 Oopz 官方域名');
  const query = match[4] ?? '';
  let code = queryValue(query, ['code', 'invite', 'invitecode', 'invitationcode']);
  if (code.length === 0) code = pathCode(match[3]);
  const valid = validateInviteCode(code);
  if (valid === undefined) return failure(code.length === 0 ? 'missing_code' : 'invalid_code', '邀请链接中的邀请码无效');
  return { invite: { code: valid, kind: 'url', source: input, host: host } };
}

export function parseInvite(input: string): InviteParseResult {
  const source = input.trim();
  if (source.length === 0) return failure('empty', '请输入邀请码或邀请链接');
  if (source.length > MAX_INVITE_INPUT_LENGTH) return failure('too_long', '邀请内容过长');
  if (/\s/u.test(source)) {
    if (!/^https?:\/\//iu.test(source) && !/^oopz:\/\//iu.test(source)) return failure('invalid_code', '邀请码不能包含空白或控制字符');
  }
  if (/^(?:https?|oopz):\/\//iu.test(source)) return parseUrl(source);
  const code = validateInviteCode(source);
  return code === undefined ? failure('invalid_code', '邀请码只能包含字母、数字、下划线或短横线') :
    { invite: { code: code, kind: 'code', source: source, host: '' } };
}
