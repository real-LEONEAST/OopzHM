// PC drag-and-drop image URI/MIME/size validation helper for chat composer onDrop integration.

import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';

export const MAX_DROP_IMAGE_BYTES = 32 * 1024 * 1024;
export const MAX_DROP_FILES_PER_EVENT = 4;
// String literal avoids referencing UniformDataType.FILE_URI (@since 15) directly on API 13 builds.
export const FILE_URI_UTD = 'general.file-uri';

export const ALLOWED_IMAGE_EXTENSIONS: string[] = [
  '.jpg', '.jpeg', '.png', '.webp', '.heic', '.heif', '.bmp', '.gif'
];

export const ALLOWED_IMAGE_MIME_TYPES: string[] = [
  'image/jpeg', 'image/jpg', 'image/png', 'image/webp',
  'image/heic', 'image/heif', 'image/bmp', 'image/gif'
];

const ALLOWED_URI_SCHEMES: string[] = ['file://', 'datashare://'];

const EXTENSION_SET: Set<string> = new Set<string>(ALLOWED_IMAGE_EXTENSIONS);
const MIME_SET: Set<string> = new Set<string>(ALLOWED_IMAGE_MIME_TYPES);

export type DropRejectReason =
  | 'empty_uri'
  | 'invalid_uri'
  | 'unsupported_scheme'
  | 'path_traversal'
  | 'unsupported_mime'
  | 'unsupported_extension'
  | 'mime_extension_mismatch'
  | 'invalid_size'
  | 'file_too_large'
  | 'duplicate'
  | 'too_many_files';

export interface DropImageCandidate {
  uri: string;
  name?: string;
  mimeType?: string;
  sizeBytes?: number;
}

export interface DropImageValidationResult {
  accepted: boolean;
  reason?: DropRejectReason;
  normalizedUri?: string;
  extension?: string;
}

export interface DropRejectedItem {
  candidate: DropImageCandidate;
  reason: DropRejectReason;
}

export interface DropImageFilterResult {
  accepted: DropImageCandidate[];
  rejected: DropRejectedItem[];
}

function hasControlChars(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return true;
  }
  return false;
}

function stripQueryAndFragment(uri: string): string {
  const qIdx = uri.indexOf('?');
  const hIdx = uri.indexOf('#');
  let end = uri.length;
  if (qIdx >= 0 && qIdx < end) end = qIdx;
  if (hIdx >= 0 && hIdx < end) end = hIdx;
  return uri.slice(0, end);
}

function extractExtension(text: string): string {
  const clean = stripQueryAndFragment(text).trim().toLowerCase();
  const slash = Math.max(clean.lastIndexOf('/'), clean.lastIndexOf('\\'));
  const base = slash >= 0 ? clean.slice(slash + 1) : clean;
  const dot = base.lastIndexOf('.');
  if (dot <= 0 || dot === base.length - 1) return '';
  return base.slice(dot);
}

function hasPathTraversal(uri: string): boolean {
  const pathPart = stripQueryAndFragment(uri);
  let decoded = pathPart;
  try {
    decoded = decodeURIComponent(pathPart);
  } catch {
    return true;
  }
  const normalized = decoded.replaceAll('\\', '/');
  const segments = normalized.split('/');
  for (let i = 0; i < segments.length; i++) {
    if (segments[i] === '..') return true;
  }
  return false;
}

function normalizeImageExtension(ext: string): string {
  if (ext === '.jpg' || ext === '.jpeg') return '.jpg';
  return ext;
}

function mimeMatchesExtension(mime: string, ext: string): boolean {
  if (mime === 'image/jpeg' || mime === 'image/jpg') return ext === '.jpg' || ext === '.jpeg';
  if (mime === 'image/png') return ext === '.png';
  if (mime === 'image/webp') return ext === '.webp';
  if (mime === 'image/heic') return ext === '.heic';
  if (mime === 'image/heif') return ext === '.heif';
  if (mime === 'image/bmp') return ext === '.bmp';
  if (mime === 'image/gif') return ext === '.gif';
  return false;
}

function hasAllowedScheme(uriLower: string): boolean {
  for (let i = 0; i < ALLOWED_URI_SCHEMES.length; i++) {
    if (uriLower.startsWith(ALLOWED_URI_SCHEMES[i])) return true;
  }
  return false;
}

function belongsToUtd(recordType: string, baseType: string): boolean {
  if (recordType === baseType) return true;
  try {
    const desc = uniformTypeDescriptor.getTypeDescriptor(recordType);
    if (desc !== undefined && desc !== null) {
      return desc.belongsTo(baseType);
    }
  } catch {
    // Unknown custom UTD falls back to exact equality above.
  }
  return false;
}

export function validateDroppedImageCandidate(
  candidate: DropImageCandidate,
  maxBytes: number = MAX_DROP_IMAGE_BYTES
): DropImageValidationResult {
  const uri = candidate.uri.trim();
  if (uri.length === 0) return { accepted: false, reason: 'empty_uri' };
  if (hasControlChars(uri)) return { accepted: false, reason: 'invalid_uri' };
  const uriLower = uri.toLowerCase();
  if (!hasAllowedScheme(uriLower)) return { accepted: false, reason: 'unsupported_scheme' };
  if (hasPathTraversal(uri)) return { accepted: false, reason: 'path_traversal' };

  const rawMime = (candidate.mimeType ?? '').trim().toLowerCase();
  const mime = rawMime.indexOf(';') >= 0 ? rawMime.slice(0, rawMime.indexOf(';')).trim() : rawMime;
  const hasMime = mime.length > 0;
  if (hasMime && !MIME_SET.has(mime)) {
    return { accepted: false, reason: 'unsupported_mime' };
  }

  const extFromName = candidate.name !== undefined ? extractExtension(candidate.name) : '';
  const extFromUri = extractExtension(uri);
  if (extFromName.length > 0 && !EXTENSION_SET.has(extFromName)) {
    return { accepted: false, reason: 'unsupported_extension' };
  }
  if (extFromUri.length > 0 && !EXTENSION_SET.has(extFromUri)) {
    return { accepted: false, reason: 'unsupported_extension' };
  }
  if (extFromName.length > 0 && extFromUri.length > 0 &&
    normalizeImageExtension(extFromName) !== normalizeImageExtension(extFromUri)) {
    return { accepted: false, reason: 'mime_extension_mismatch' };
  }

  const ext = extFromUri.length > 0 ? extFromUri : extFromName;
  if (!hasMime && ext.length === 0) {
    return { accepted: false, reason: 'unsupported_extension' };
  }
  if (hasMime && extFromName.length > 0 && !mimeMatchesExtension(mime, extFromName)) {
    return { accepted: false, reason: 'mime_extension_mismatch' };
  }
  if (hasMime && extFromUri.length > 0 && !mimeMatchesExtension(mime, extFromUri)) {
    return { accepted: false, reason: 'mime_extension_mismatch' };
  }

  if (candidate.sizeBytes !== undefined) {
    if (!Number.isFinite(candidate.sizeBytes) || candidate.sizeBytes <= 0) {
      return { accepted: false, reason: 'invalid_size' };
    }
    if (candidate.sizeBytes > maxBytes) {
      return { accepted: false, reason: 'file_too_large' };
    }
  }

  return {
    accepted: true,
    normalizedUri: uri,
    extension: ext
  };
}

export function filterDroppedImages(
  candidates: DropImageCandidate[],
  maxCount: number = MAX_DROP_FILES_PER_EVENT,
  maxBytes: number = MAX_DROP_IMAGE_BYTES
): DropImageFilterResult {
  const accepted: DropImageCandidate[] = [];
  const rejected: DropRejectedItem[] = [];
  const seen: Set<string> = new Set<string>();
  const cap = Math.max(0, Math.floor(maxCount));

  for (let i = 0; i < candidates.length; i++) {
    const candidate = candidates[i];
    const check = validateDroppedImageCandidate(candidate, maxBytes);
    if (!check.accepted || check.normalizedUri === undefined) {
      rejected.push({ candidate: candidate, reason: check.reason ?? 'invalid_uri' });
      continue;
    }
    if (seen.has(check.normalizedUri)) {
      rejected.push({ candidate: candidate, reason: 'duplicate' });
      continue;
    }
    if (accepted.length >= cap) {
      rejected.push({ candidate: candidate, reason: 'too_many_files' });
      continue;
    }
    seen.add(check.normalizedUri);
    accepted.push({
      uri: check.normalizedUri,
      name: candidate.name,
      mimeType: candidate.mimeType,
      sizeBytes: candidate.sizeBytes
    });
  }

  return { accepted: accepted, rejected: rejected };
}

export function extractDroppedImageCandidates(event: DragEvent): DropImageCandidate[] {
  const out: DropImageCandidate[] = [];
  try {
    const data = event.getData();
    const records = data.getRecords();
    for (let i = 0; i < records.length; i++) {
      const record = records[i];
      const recordType = record.getType();
      if (belongsToUtd(recordType, uniformTypeDescriptor.UniformDataType.IMAGE)) {
        const img = record as unifiedDataChannel.Image;
        const resolvedUri = (img.imageUri !== undefined && img.imageUri.length > 0) ? img.imageUri : (img.uri ?? '');
        out.push({
          uri: resolvedUri,
          name: img.details?.['name'],
          mimeType: img.details?.['mimeType']
        });
      } else if (belongsToUtd(recordType, uniformTypeDescriptor.UniformDataType.FILE) ||
        belongsToUtd(recordType, FILE_URI_UTD)) {
        const file = record as unifiedDataChannel.File;
        out.push({
          uri: file.uri ?? '',
          name: file.details?.['name'],
          mimeType: file.details?.['mimeType']
        });
      }
    }
  } catch {
    return [];
  }
  return out;
}
