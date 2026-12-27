// Pure attachment classification, formatting and merge helpers shared by chat UI and self-tests.

import type { OopzChatAttachment } from './OopzSession';

export type ChatAttachmentKind = 'image' | 'video' | 'audio' | 'file' | 'unknown';

export interface ChatAttachmentView {
  kind: ChatAttachmentKind;
  title: string;
  subtitle: string;
  hasValidUrl: boolean;
  actionable: boolean;
  extension: string;
}

const IMAGE_EXTENSIONS: string[] = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'heif', 'svg', 'avif'];
const VIDEO_EXTENSIONS: string[] = ['mp4', 'mov', 'mkv', 'avi', 'flv', 'webm', 'm4v', '3gp', 'ts', 'mpeg', 'mpg'];
const AUDIO_EXTENSIONS: string[] = ['mp3', 'wav', 'flac', 'aac', 'm4a', 'ogg', 'opus', 'amr', 'wma'];
const FILE_EXTENSIONS: string[] = [
  'pdf', 'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'txt', 'log', 'json', 'xml', 'csv', 'md',
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'apk', 'hap', 'exe', 'dmg', 'iso', 'rtf', 'epub', 'bin', 'msi', 'bat', 'sh', 'html'
];

function barePath(value: string): string {
  return value.trim().split('?')[0].split('#')[0].trim();
}

function baseName(value: string): string {
  const path = barePath(value);
  const slash = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
  return slash >= 0 ? path.slice(slash + 1) : path;
}

function fileExtension(value: string): string {
  let name = baseName(value);
  try {
    name = baseName(decodeURIComponent(name));
  } catch {
    // A literal percent in a display name is valid.
  }
  const dot = name.lastIndexOf('.');
  if (dot <= 0 || dot === name.length - 1) return '';
  const ext = name.slice(dot + 1).toLowerCase();
  return /^[a-z0-9]{1,8}$/.test(ext) ? ext : '';
}

function extensionKind(extension: string): ChatAttachmentKind | '' {
  if (extension.length === 0) return '';
  if (IMAGE_EXTENSIONS.indexOf(extension) >= 0) return 'image';
  if (VIDEO_EXTENSIONS.indexOf(extension) >= 0) return 'video';
  if (AUDIO_EXTENSIONS.indexOf(extension) >= 0) return 'audio';
  if (FILE_EXTENSIONS.indexOf(extension) >= 0) return 'file';
  return '';
}

function imageKind(kind: string): boolean {
  return kind === 'IMAGE' || kind === 'RAWIMAGE' || kind.startsWith('IMAGE/') ||
    kind === 'STICKER' || kind === 'CUSTOM_STICKER' || kind === 'INTERACTION_STICKER' ||
    kind === 'GIF' || kind === 'ANIMATED_IMAGE';
}

export function isHttpsAttachmentUrl(value: string): boolean {
  if (typeof value !== 'string') return false;
  if (value.length === 0 || value.length > 4096 || value.trim() !== value) return false;
  if (/[\s\u0000-\u001f\u007f"'<>\\]/.test(value)) return false;
  if (!/^https:\/\//i.test(value)) return false;
  const authority = value.slice(8).split(/[/?#]/)[0];
  const parts = authority.split(':');
  if (parts.length > 2 || (parts.length === 2 &&
    (!/^\d{1,5}$/.test(parts[1]) || Number(parts[1]) < 1 || Number(parts[1]) > 65535))) return false;
  const labels = parts[0].split('.');
  return parts[0].length <= 253 && labels.length > 1 && /^[a-z]/i.test(labels[labels.length - 1]) &&
    labels.every((label: string): boolean => /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/i.test(label));
}

export function classifyAttachmentKind(attachment: OopzChatAttachment): ChatAttachmentKind {
  const kindRaw = (attachment.attachmentType ?? '').trim().toUpperCase();
  const nameKind = extensionKind(fileExtension(attachment.displayName ?? ''));
  const urlKind = extensionKind(fileExtension(attachment.url ?? ''));
  // CDN object IDs can have opaque suffixes. Only a known non-image suffix vetoes a sticker.
  if (imageKind(kindRaw) || attachment.animated === true) {
    if (nameKind && nameKind !== 'image') return nameKind;
    if (urlKind && urlKind !== 'image') return urlKind;
    return 'image';
  }
  if (kindRaw === 'VIDEO' || kindRaw === 'SHORT_VIDEO' || kindRaw === 'RAWVIDEO' || kindRaw.startsWith('VIDEO/')) {
    return 'video';
  }
  if (kindRaw === 'AUDIO' || kindRaw.startsWith('AUDIO/')) {
    return 'audio';
  }
  if (kindRaw === 'FILE' || kindRaw.startsWith('FILE/')) {
    return 'file';
  }
  if (nameKind && nameKind !== 'image') return nameKind;
  if (urlKind && urlKind !== 'image') return urlKind;
  const mime = (attachment.mimeType ?? '').toLowerCase();
  if (mime.startsWith('video/')) return 'video';
  if (mime.startsWith('audio/')) return 'audio';
  if (mime.startsWith('image/') || nameKind === 'image' || urlKind === 'image') return 'image';
  return 'unknown';
}

export function isImageChatAttachment(attachment: OopzChatAttachment): boolean {
  // History search also indexes relative paths. Rendering and transfer require a separate HTTPS check.
  return (attachment.url ?? '').trim().length > 0 && classifyAttachmentKind(attachment) === 'image';
}

export function attachmentExtension(attachment: OopzChatAttachment): string {
  const fromName = fileExtension(attachment.displayName ?? '');
  if (fromName.length > 0) return fromName;
  return fileExtension(attachment.url ?? '');
}

export function formatAttachmentSize(bytes: number): string {
  if (typeof bytes !== 'number' || !isFinite(bytes) || bytes <= 0) return '';
  if (bytes < 1024) return Math.round(bytes) + ' B';
  const units: string[] = ['KB', 'MB', 'GB', 'TB'];
  let value = bytes / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  const rounded = value >= 10 ? Math.round(value) : Math.round(value * 10) / 10;
  return String(rounded) + ' ' + units[unit];
}

export function formatAttachmentDuration(seconds: number): string {
  if (typeof seconds !== 'number' || !isFinite(seconds) || seconds <= 0) return '';
  const total = Math.floor(seconds);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const secs = total % 60;
  const pad = (value: number): string => value < 10 ? '0' + value : String(value);
  if (hours > 0) return hours + ':' + pad(minutes) + ':' + pad(secs);
  return minutes + ':' + pad(secs);
}

function defaultTitle(kind: ChatAttachmentKind): string {
  if (kind === 'image') return '图片附件';
  if (kind === 'video') return '视频附件';
  if (kind === 'audio') return '音频附件';
  if (kind === 'file') return '文件附件';
  return '附件';
}

function joinParts(parts: string[]): string {
  const kept: string[] = [];
  for (const part of parts) {
    if (part.length > 0) kept.push(part);
  }
  return kept.join(' · ');
}

export const MAX_ATTACHMENT_BYTES: number = 20 * 1024 * 1024;

export function chatAttachmentView(attachment: OopzChatAttachment): ChatAttachmentView {
  const kind = classifyAttachmentKind(attachment);
  const hasValidUrl = isHttpsAttachmentUrl(attachment.url);
  const extension = attachmentExtension(attachment);
  const displayName = (attachment.displayName ?? '').trim();
  const title = displayName.length > 0 ? safeAttachmentFileName(attachment) : defaultTitle(kind);
  const sizeText = formatAttachmentSize(attachment.fileSize ?? 0);
  const durationText = formatAttachmentDuration(attachment.duration ?? 0);
  let subtitle = '';
  let actionable = false;

  if (!hasValidUrl) {
    subtitle = '附件地址不可用';
  } else if (kind === 'unknown') {
    subtitle = '附件类型暂不支持';
  } else if ((kind === 'file' || kind === 'audio') && attachment.fileSize > MAX_ATTACHMENT_BYTES) {
    subtitle = '超过 20 MB 下载上限';
  } else {
    actionable = true;
    if (kind === 'video' || kind === 'audio') {
      subtitle = joinParts([sizeText, durationText]);
    } else if (kind === 'file') {
      subtitle = sizeText;
    } else if (kind === 'image') {
      subtitle = '图片附件';
    }
  }
  return {
    kind: kind,
    title: title,
    subtitle: subtitle,
    hasValidUrl: hasValidUrl,
    actionable: actionable,
    extension: extension
  };
}

export function safeAttachmentFileName(attachment: OopzChatAttachment): string {
  const kind = classifyAttachmentKind(attachment);
  const fallback = kind === 'video' ? '视频附件' : (kind === 'audio' ? '音频附件' : (kind === 'image' ? '图片附件' : '附件'));
  const rawExplicit = baseName(attachment.displayName ?? '');
  const explicit = rawExplicit.replace(/[.\s]/g, '').length > 0 ? rawExplicit : '';
  const fromUrl = baseName(attachment.url ?? '');
  let name = explicit.length > 0 ? explicit : (fromUrl.length > 0 ? fromUrl : fallback);
  try {
    name = decodeURIComponent(name);
  } catch {
    // Keep the raw name when the URL component is not valid percent-encoding.
  }
  name = baseName(name).replace(/(?:^|[&;])sign\s*=.*$/i, '');
  name = name.replace(/[\\/:*?"<>|%\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, '_').replace(/\s+/g, ' ').trim();
  name = name.replace(/^\.+/, '');
  if (name.length === 0 || name === '.' || name === '..') name = fallback;
  const extension = attachmentExtension(attachment);
  if (extension.length > 0 && fileExtension(name).length === 0) {
    name = name + '.' + extension;
  }
  // 60 code points fit even if every character needs four UTF-8 bytes.
  const characters = Array.from(name);
  if (characters.length > 60) {
    const ext = fileExtension(name);
    const suffix = ext ? '.' + ext : '';
    name = characters.slice(0, 60 - suffix.length).join('') + suffix;
  }
  return name.length > 0 ? name : fallback;
}

function sameOptionalText(left: string | undefined, right: string | undefined): boolean {
  return (left ?? '') === (right ?? '');
}

export function sameChatAttachment(left: OopzChatAttachment, right: OopzChatAttachment): boolean {
  return left.attachmentType === right.attachmentType && left.url === right.url &&
    left.fileKey === right.fileKey && left.width === right.width && left.height === right.height &&
    left.displayName === right.displayName && (left.fileSize ?? 0) === (right.fileSize ?? 0) &&
    sameOptionalText(left.hash, right.hash) && (left.animated === true) === (right.animated === true) &&
    sameOptionalText(left.previewFileKey, right.previewFileKey) && sameOptionalText(left.mimeType, right.mimeType) &&
    (left.duration ?? 0) === (right.duration ?? 0) && sameOptionalText(left.poster, right.poster) &&
    sameOptionalText(left.cover, right.cover);
}

function hasIdentity(item: OopzChatAttachment): boolean {
  return !!(item.fileKey || item.hash || item.url || item.displayName);
}

function sameIdentity(current: OopzChatAttachment, previous: OopzChatAttachment): boolean {
  if (current.fileKey && previous.fileKey) return current.fileKey === previous.fileKey;
  if (current.hash && previous.hash) return current.hash === previous.hash;
  if (current.url && previous.url) return current.url === previous.url;
  return !!current.displayName && current.displayName === previous.displayName;
}

export function mergeChatAttachments(primary: OopzChatAttachment[], fallback: OopzChatAttachment[]): OopzChatAttachment[] {
  if (primary.length === 0) return fallback;
  if (fallback.length === 0) return primary;
  let changed = false;
  const mergedList: OopzChatAttachment[] = [];
  for (let index = 0; index < primary.length; index++) {
    const current = primary[index];
    // A metadata-only push can omit all identifiers. Only pair it when there is no ambiguity.
    const singleton = primary.length === 1 && fallback.length === 1 &&
      (!hasIdentity(current) || !hasIdentity(fallback[0]));
    const previous = singleton ? fallback[0] :
      fallback.find((item: OopzChatAttachment): boolean => sameIdentity(current, item));
    if (!previous) {
      mergedList.push(current);
      continue;
    }
    const merged: OopzChatAttachment = {
      attachmentType: current.attachmentType.length > 0 ? current.attachmentType : previous.attachmentType,
      url: current.url.length > 0 ? current.url : previous.url,
      fileKey: current.fileKey.length > 0 ? current.fileKey : previous.fileKey,
      width: current.width > 0 ? current.width : previous.width,
      height: current.height > 0 ? current.height : previous.height,
      displayName: current.displayName.length > 0 ? current.displayName : previous.displayName,
      fileSize: (current.fileSize ?? 0) > 0 ? current.fileSize : previous.fileSize,
      hash: (current.hash ?? '').length > 0 ? current.hash : previous.hash,
      animated: current.animated === true || previous.animated === true,
      previewFileKey: (current.previewFileKey ?? '').length > 0 ? current.previewFileKey : previous.previewFileKey,
      mimeType: (current.mimeType ?? '').length > 0 ? current.mimeType : previous.mimeType,
      duration: (current.duration ?? 0) > 0 ? current.duration : previous.duration,
      poster: (current.poster ?? '').length > 0 ? current.poster : previous.poster,
      cover: (current.cover ?? '').length > 0 ? current.cover : previous.cover
    };
    if (!sameChatAttachment(current, merged)) changed = true;
    mergedList.push(merged);
  }
  return changed ? mergedList : primary;
}
