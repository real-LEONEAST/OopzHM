import { MentionDraft, sanitizeMentionDraft } from '../oopz/OopzMentions';

const MAX_CHANNEL_DRAFTS = 100;

export function channelDraftKey(areaId: string, channelId: string): string {
  return areaId && channelId ? JSON.stringify([areaId, channelId]) : '';
}

export class ChatDrafts {
  private readonly drafts: Map<string, MentionDraft> = new Map<string, MentionDraft>();

  save(channelId: string, text: string): void {
    this.saveDraft(channelId, { text: text, mentionList: [], isMentionAll: false });
  }

  saveDraft(channelId: string, draft: MentionDraft): void {
    if (channelId.length === 0) return;
    if (draft.text.length === 0) {
      this.drafts.delete(channelId);
      return;
    }
    this.drafts.delete(channelId);
    while (this.drafts.size >= MAX_CHANNEL_DRAFTS) {
      const keys = Array.from(this.drafts.keys());
      if (keys.length === 0) break;
      this.drafts.delete(keys[0]);
    }
    this.drafts.set(channelId, sanitizeMentionDraft(draft));
  }

  restore(channelId: string): string {
    return this.restoreDraft(channelId).text;
  }

  restoreDraft(channelId: string): MentionDraft {
    const draft = this.drafts.get(channelId);
    if (!draft) return { text: '', mentionList: [], isMentionAll: false };
    return sanitizeMentionDraft(draft);
  }

  clear(channelId: string, text?: string): void {
    if (channelId.length === 0) return;
    if (text === undefined || this.drafts.get(channelId)?.text === text) {
      this.drafts.delete(channelId);
    }
  }

  clearAll(): void {
    this.drafts.clear();
  }

  clearArea(areaId: string): void {
    const prefix = '[' + JSON.stringify(areaId) + ',';
    for (const key of Array.from(this.drafts.keys())) {
      if (key.startsWith(prefix)) this.drafts.delete(key);
    }
  }

  size(): number {
    return this.drafts.size;
  }
}
