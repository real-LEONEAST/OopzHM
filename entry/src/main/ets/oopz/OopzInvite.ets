export interface ParsedInvite {
  code: string;
  kind: 'code' | 'url';
}

export interface InviteParseResult {
  invite?: ParsedInvite;
  error?: string;
}

// Only send a code to find. Never open the pasted URL or accept alternate authorities, paths or queries.
export function parseInvite(input: string): InviteParseResult {
  if (!input) return { error: '请输入域 ID 或邀请链接' };
  if (input.length > 128 || /[\s\\\u0000-\u001f\u007f]/u.test(input)) {
    return { error: '请检查域 ID 或邀请链接格式' };
  }
  if (/^[A-Za-z0-9_-]+$/u.test(input)) return { invite: { code: input, kind: 'code' } };
  const match = /^https:\/\/oopz\.cn\/i\/([A-Za-z0-9_-]{6})$/i.exec(input);
  if (!match || !input.endsWith('/i/' + match[1])) return { error: '请使用 https://oopz.cn/i/ 开头的完整邀请链接' };
  return { invite: { code: match[1], kind: 'url' } };
}
