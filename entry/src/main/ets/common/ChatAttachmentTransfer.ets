import { common } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { filePreview } from '@kit.PreviewKit';
import { systemShare } from '@kit.ShareKit';
import { hasSystemCapability } from './PlatformCompat';
import {
  chatAttachmentView, ChatAttachmentView, isHttpsAttachmentUrl, MAX_ATTACHMENT_BYTES, safeAttachmentFileName
} from '../oopz/OopzAttachments';
import type { OopzChatAttachment } from '../oopz/OopzSession';

const CACHE_TTL_MS = 10 * 60 * 1000;
const PICKER_CAP = 'SystemCapability.FileManagement.UserFileService';

async function downloadBytes(attachment: OopzChatAttachment): Promise<ArrayBuffer> {
  if (!isHttpsAttachmentUrl(attachment.url) || attachment.fileSize > MAX_ATTACHMENT_BYTES) {
    throw new Error('附件不可下载');
  }
  const request = http.createHttp();
  try {
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      maxLimit: MAX_ATTACHMENT_BYTES,
      usingCache: false,
      connectTimeout: 15000,
      readTimeout: 120000
    };
    if (deviceInfo.sdkApiVersion >= 23) options.maxRedirects = 0;
    const response = await request.request(attachment.url, options);
    const bytes = response.result;
    if (response.responseCode !== 200 || response.performanceTiming?.redirectTiming > 0 ||
      !(bytes instanceof ArrayBuffer) || bytes.byteLength === 0 || bytes.byteLength > MAX_ATTACHMENT_BYTES) {
      throw new Error('附件下载失败');
    }
    return bytes;
  } catch {
    throw new Error('附件下载失败');
  } finally {
    request.destroy();
  }
}

async function writeBytes(path: string, bytes: ArrayBuffer): Promise<void> {
  try {
    const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      if (await fileIo.write(file.fd, bytes) !== bytes.byteLength) throw new Error('附件写入不完整');
    } finally {
      await fileIo.close(file);
    }
  } catch {
    throw new Error('附件写入失败');
  }
}

// The receiving app may read the URI after show/openPreview returns. Expire handed-off files
// later, and sweep leftovers from a previous process on the next transfer.
async function expireCopies(cacheDir: string): Promise<void> {
  const cutoff = Date.now() - CACHE_TTL_MS;
  const names = await fileIo.listFile(cacheDir).catch((): string[] => []);
  for (const name of names) {
    const match = /^chat-attachment-(\d+)-[0-9a-f-]{36}(?:\.[a-z0-9]{1,8})?$/i.exec(name);
    if (match && Number(match[1]) < cutoff) await fileIo.unlink(cacheDir + '/' + name).catch(() => {});
  }
}

async function openCopy(context: common.UIAbilityContext, view: ChatAttachmentView, name: string, mimeType: string,
  bytes: ArrayBuffer, current: () => boolean): Promise<boolean> {
  const preview = view.kind === 'file' && hasSystemCapability('SystemCapability.FileManagement.FilePreview.Core');
  const share = hasSystemCapability('SystemCapability.Collaboration.SystemShare');
  if (!preview && !share) return false;
  const suffix = view.extension ? '.' + view.extension : '';
  const path = context.cacheDir + '/chat-attachment-' + Date.now() + '-' + util.generateRandomUUID() + suffix;
  let opened = false;
  try {
    await writeBytes(path, bytes);
    const uri = fileUri.getUriFromPath(path);
    if (preview && current()) {
      try {
        if (await filePreview.canPreview(context, uri) && current()) {
          await filePreview.openPreview(context, { title: name, uri: uri, mimeType: mimeType });
          opened = true;
          return true;
        }
      } catch {
        // A missing preview provider can still fall through to the system share sheet.
      }
    }
    if (share && current()) {
      const data = new systemShare.SharedData({
        utd: view.kind === 'audio' ? uniformTypeDescriptor.UniformDataType.AUDIO :
          uniformTypeDescriptor.UniformDataType.FILE,
        uri: uri, title: name
      });
      await new systemShare.ShareController(data).show(context, {
        previewMode: systemShare.SharePreviewMode.DETAIL, selectionMode: systemShare.SelectionMode.SINGLE
      });
      opened = true;
    }
    return opened;
  } catch {
    return false;
  } finally {
    if (opened) {
      setTimeout(() => { fileIo.unlink(path).catch(() => {}); }, CACHE_TTL_MS);
    } else {
      await fileIo.unlink(path).catch(() => {});
    }
  }
}

// Never surface a provider exception, a signed URL or a sandbox path.
export async function transferAttachment(context: common.UIAbilityContext, attachment: OopzChatAttachment,
  saveOnly: boolean, current: () => boolean): Promise<string> {
  const view = chatAttachmentView(attachment);
  if (!view.actionable || (view.kind !== 'audio' && view.kind !== 'file')) return view.subtitle || '附件不可下载';
  const canSave = hasSystemCapability(PICKER_CAP);
  if (saveOnly && !canSave) return '此设备不支持保存附件';
  const name = safeAttachmentFileName(attachment);
  let bytes: ArrayBuffer;
  try {
    await expireCopies(context.cacheDir).catch(() => {});
    if (!current()) return '';
    bytes = await downloadBytes(attachment);
  } catch {
    return '附件下载失败，请稍后重试';
  }
  try {
    if (!current()) return '';
    const declared = attachment.mimeType ?? '';
    const mimeType = view.extension === 'pdf' ? 'application/pdf' :
      (/^[a-z0-9.+-]+\/[a-z0-9.+-]+$/i.test(declared) ? declared : 'application/octet-stream');
    if (!saveOnly && await openCopy(context, view, name, mimeType, bytes, current)) return '';
    if (!current()) return '';
    if (!canSave) return '此设备无法打开或保存附件';
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [name];
    const uris = await new picker.DocumentViewPicker(context).save(options);
    if (!current() || !uris.length || !uris[0]) return '';
    await writeBytes(uris[0], bytes);
    return '附件已保存';
  } catch {
    return '保存附件失败，请重试';
  }
}
