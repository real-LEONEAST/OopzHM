import { getTheme, glassSurface, GlassSurfaceModifier } from '../common/Theme';
import { OopzPrivilege } from '../oopz/OopzAreaAdmin';
import { cleanMentionUid, filterMentionCandidates, MentionCandidate, MentionMember } from '../oopz/OopzMentions';
import type { OopzCred } from '../oopz/OopzSession';
import { AppStore } from '../store/AppStore';

const PAGE_SIZE = 50;

@Component
export struct ChatMentionPicker {
  @Prop areaId: string = '';
  @Prop channelId: string = '';
  @Prop @Watch('queryChanged') query: string = '';
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzGlassEnabled') private glassEnabled: boolean = true;
  onPick: (candidate: MentionCandidate, confirmed: boolean) => void = () => {};
  onClose: () => void = () => {};
  private readonly store: AppStore = AppStore.get();
  private account?: OopzCred;
  private readonly members: Map<string, MentionMember> = new Map<string, MentionMember>();
  private pageOffset: number = 0;
  private timer: number = -1;
  private revision: number = 0;
  private matches: MentionMember[] = [];
  @State private searchStatus: string = '';
  private canMentionAll: boolean = false;
  @State private more: boolean = false;
  @State private loading: boolean = false;
  @State private failed: boolean = false;
  @State private checking: boolean = false;
  @State private confirm?: MentionCandidate = undefined;
  @State private candidates: MentionCandidate[] = [];
  @State private denied: boolean = false;

  aboutToAppear(): void {
    this.account = this.store.session.getCred();
    this.canMentionAll = this.store.hasAreaPrivilege(this.areaId, OopzPrivilege.MENTION_ALL);
    // Only seed candidates from the active area, never from global contacts.
    for (const channel of this.store.channelsByArea.get(this.areaId) ?? []) {
      for (const member of this.store.membersByChannel.get(channel.channelId) ?? []) {
        this.addMember(member.uid);
      }
    }
    for (const uid of this.store.areaMemberIds.get(this.areaId) ?? []) this.addMember(uid);
    this.queryChanged();
    this.loadMore();
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer);
    this.revision++;
    this.account = undefined;
  }

  private current(): boolean {
    return !!this.account && this.store.session.getCred() === this.account;
  }

  private addMember(uid: string): void {
    if (!cleanMentionUid(uid) || this.members.size >= 1000) return;
    const name = this.store.getPersonByUid(uid)?.name || '成员';
    this.members.set(uid, { uid: uid, name: name.slice(0, 128) });
  }

  private queryChanged(): void {
    this.confirm = undefined;
    clearTimeout(this.timer);
    this.matches = [];
    this.filter();
    const revision = ++this.revision;
    const keyword = this.query;
    this.searchStatus = '正在搜索频道成员…';
    this.timer = setTimeout(() => { this.search(keyword, revision); }, 280);
  }

  private async search(keyword: string, revision: number): Promise<void> {
    if (!this.current() || revision !== this.revision) return;
    const area = this.areaId;
    const channel = this.channelId;
    try {
      const ids = await this.store.session.mentionMembers(area, channel, keyword);
      if (!this.current() || revision !== this.revision) return;
      await this.store.ensurePersons(ids);
      if (!this.current() || revision !== this.revision || area !== this.areaId || channel !== this.channelId) return;
      this.matches = ids.map((uid: string): MentionMember => {
        return { uid: uid, name: this.store.getPersonByUid(uid)?.name || '成员' };
      });
      this.searchStatus = '';
      this.filter();
    } catch {
      if (this.current() && revision === this.revision) this.searchStatus = '搜索失败，显示已加载的成员';
    }
  }

  private filter(): void {
    const local = filterMentionCandidates(Array.from(this.members.values()), this.query,
      { canMentionAll: this.canMentionAll });
    // The server can match an area nickname that differs from the cached user profile.
    const remote = filterMentionCandidates(this.matches, '', { canMentionAll: false });
    const ids = new Set<string>(remote.map((item: MentionCandidate): string => item.uid));
    this.candidates = local.filter((item: MentionCandidate): boolean => item.isAll).concat(remote,
      local.filter((item: MentionCandidate): boolean => !item.isAll && !ids.has(item.uid)));
  }

  private async loadMore(): Promise<void> {
    if (!this.current() || this.loading) return;
    this.loading = true;
    this.failed = false;
    try {
      const page = await this.store.admin.getAreaMembers(this.areaId, this.pageOffset, PAGE_SIZE);
      if (!this.current()) return;
      const ids: string[] = [];
      for (const member of page.members.slice(0, PAGE_SIZE)) {
        const uid = cleanMentionUid(member.uid);
        if (uid) ids.push(uid);
      }
      await this.store.ensurePersons(ids);
      if (!this.current()) return;
      for (const uid of ids) this.addMember(uid);
      this.pageOffset += PAGE_SIZE;
      this.more = this.pageOffset < page.totalCount && this.pageOffset < 1000;
      this.filter();
    } catch {
      if (this.current()) this.failed = true;
    } finally {
      if (this.current()) this.loading = false;
    }
  }

  private choose(candidate: MentionCandidate): void {
    if (!this.current() || this.checking) return;
    if (!candidate.isAll) {
      this.onPick(candidate, false);
    } else if (this.store.hasAreaPrivilege(this.areaId, OopzPrivilege.MENTION_ALL)) {
      this.confirm = candidate;
    } else {
      this.denyAll();
    }
  }

  private denyAll(): void {
    this.confirm = undefined;
    this.denied = true;
    this.canMentionAll = false;
    this.filter();
  }

  private async confirmAll(): Promise<void> {
    const candidate = this.confirm;
    if (!this.current() || !candidate || this.checking) return;
    this.checking = true;
    try {
      const detail = await this.store.loadAreaDetail(this.areaId, true);
      if (!this.current() || this.confirm !== candidate) return;
      if (detail.areaId === this.areaId && this.store.hasAreaPrivilege(this.areaId, OopzPrivilege.MENTION_ALL)) {
        this.onPick(candidate, true);
      } else {
        this.denyAll();
      }
    } catch {
      if (this.current()) this.denyAll();
    } finally {
      if (this.current()) this.checking = false;
    }
  }

  @Builder
  private list() {
    List() {
      ForEach(this.candidates, (candidate: MentionCandidate) => {
        ListItem() {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 8 }) {
              Text('@').fontSize(17).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).accent)
              Text(candidate.name).layoutWeight(1).fontSize(14).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor(getTheme(this.isDark).text)
              if (!candidate.isAll && candidate.name !== candidate.uid) {
                Text(candidate.uid.slice(0, 10)).fontSize(11).fontColor(getTheme(this.isDark).textMuted)
              }
            }.width('100%')
          }.width('100%').height(40).padding({ left: 10, right: 10 })
            .backgroundColor(candidate.isAll ? getTheme(this.isDark).accentSoft : Color.Transparent)
            .accessibilityText('提及' + candidate.name).onClick(() => { this.choose(candidate); })
        }
      }, (candidate: MentionCandidate) => candidate.uid + '|' + candidate.name)
      ListItem() {
        if (this.loading) {
          LoadingProgress().width(26).height(26).color(getTheme(this.isDark).accent)
        } else if (this.failed || this.more) {
          Button(this.failed ? '加载失败，重试' : '加载更多成员').fontSize(13).height(36)
            .backgroundColor(getTheme(this.isDark).surfaceAlt).fontColor(getTheme(this.isDark).accent)
            .onClick(() => { this.loadMore(); })
        } else if (this.candidates.length === 0) {
          Text('已加载成员中没有匹配项').fontSize(13).fontColor(getTheme(this.isDark).textSecondary).padding(8)
        }
      }
    }.width('100%').layoutWeight(1)
  }

  build() {
    Column({ space: 4 }) {
      Row() {
        Text(this.denied ? '无法确认全体成员提及权限' : this.searchStatus || '选择要提及的成员')
          .fontSize(12).fontColor(getTheme(this.isDark).textSecondary).layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([getTheme(this.isDark).textSecondary])
        }.width(32).height(32).padding(0).backgroundColor(getTheme(this.isDark).surfaceAlt)
          .accessibilityText('关闭提及候选').onClick(() => { this.onClose(); })
      }.width('100%')
      if (this.confirm) {
        Scroll() {
          Column({ space: 10 }) {
            Text('确认插入 @全体成员？').fontSize(15).fontColor(getTheme(this.isDark).text)
            Row({ space: 12 }) {
              Button('取消').fontSize(14).backgroundColor(getTheme(this.isDark).surfaceAlt)
                .fontColor(getTheme(this.isDark).text).onClick(() => { this.confirm = undefined; })
              Button(this.checking ? '正在核对权限' : '确认插入').fontSize(14).enabled(!this.checking)
                .backgroundColor(getTheme(this.isDark).accent).fontColor(getTheme(this.isDark).accentText)
                .onClick(() => { this.confirmAll(); })
            }
          }.padding(6)
        }.layoutWeight(1)
      } else {
        this.list()
      }
    }.width('100%').height(222).constraintSize({ maxHeight: '100%', maxWidth: 420 })
      .padding(8).borderRadius(16)
      .attributeModifier(new GlassSurfaceModifier(glassSurface('popup', this.isDark, this.glassEnabled && !this.confirm)))
  }
}
