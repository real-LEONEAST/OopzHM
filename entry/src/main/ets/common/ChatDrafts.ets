export class ChatDrafts {
  private readonly drafts: Map<string, string> = new Map<string, string>();

  save(channelId: string, text: string): void {
    if (channelId.length === 0) return;
    if (text.length === 0) {
      this.drafts.delete(channelId);
      return;
    }
    this.drafts.set(channelId, text);
  }

  restore(channelId: string): string {
    if (channelId.length === 0) return '';
    return this.drafts.get(channelId) ?? '';
  }

  clear(channelId: string, text?: string): void {
    if (channelId.length === 0) return;
    if (text === undefined || this.drafts.get(channelId) === text) {
      this.drafts.delete(channelId);
    }
  }

  clearAll(): void {
    this.drafts.clear();
  }

  size(): number {
    return this.drafts.size;
  }
}
