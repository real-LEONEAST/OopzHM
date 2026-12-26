import { pasteboard } from '@kit.BasicServicesKit';
import { AppSpacing, DIALOG_SCRIM, getTheme, glassSurface, GlassSurfaceModifier } from '../common/Theme';
import {
  AREA_KEYWORD_LIMIT, DiscoveryArea, DiscoveryGame, joinedArea
} from '../oopz/OopzDiscovery';
import { OopzArea, OopzCred } from '../oopz/OopzSession';
import { parseInvite } from '../oopz/OopzInvite';
import { AppStore } from '../store/AppStore';

@Component
export struct DiscoveryPanel {
  @Prop subscriptions: OopzArea[] = [];
  @Prop showTitle: boolean = true;
  @Prop bottomInset: number = 0;
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  @StorageProp('oopzGlassEnabled') private glassEnabled: boolean = true;
  @StorageProp('oopzIsPc') private isPc: boolean = false;
  onEnter: (area: DiscoveryArea) => Promise<void> = async () => {};
  onBackHandler: (handler: () => boolean) => void = () => {};
  private readonly store: AppStore = AppStore.get();
  private account?: OopzCred;
  private revision: number = 0;
  private timer: number = -1;
  @State private entering: boolean = false;
  @State private finding: boolean = false;
  @State private actionError: string = '';
  @State private input: string = '';
  @State private gameId: string = '0';
  @State private games: DiscoveryGame[] = [];
  @State private lobby: DiscoveryArea[] = [];
  @State private hot: DiscoveryArea[] = [];
  @State private results: DiscoveryArea[] = [];
  @State private loading: boolean = false;
  @State private failed: boolean = false;
  @State private preview?: DiscoveryArea = undefined;
  @State private copyStatus: string = '';

  aboutToAppear(): void {
    this.account = this.store.session.getCred();
    this.onBackHandler((): boolean => {
      if (this.entering) return true;
      if (this.preview) {
        this.dismissPreview();
        return true;
      }
      return false;
    });
    this.schedule();
  }

  aboutToDisappear(): void {
    this.account = undefined;
    this.revision++;
    clearTimeout(this.timer);
  }

  private current(): boolean {
    return this.account !== undefined && this.account === this.store.session.getCred();
  }

  private schedule(delay: number = 0): void {
    clearTimeout(this.timer);
    const revision = ++this.revision;
    this.failed = false;
    this.loading = true;
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.load(revision);
    }, delay);
  }

  private async load(revision: number): Promise<void> {
    if (!this.current() || this.revision !== revision) return;
    const keyword = this.input.trim();
    try {
      if (keyword) {
        const rows = await this.store.session.searchAreas(keyword);
        if (this.current() && revision === this.revision) this.results = rows;
      } else {
        const home = await this.store.session.discoveryHome(this.gameId);
        if (!this.current() || revision !== this.revision) return;
        if (this.gameId === '0' || this.games.length === 0) this.games = home.games;
        this.lobby = home.lobby;
        this.hot = home.hot;
      }
    } catch {
      if (this.current() && revision === this.revision) this.failed = true;
    } finally {
      if (this.current() && revision === this.revision) this.loading = false;
    }
  }

  private edit(value: string): void {
    const previous = this.input.trim();
    this.input = value;
    const keyword = value.trim();
    if (keyword === previous) return;
    this.finding = false;
    this.actionError = '';
    // Invite URLs go only through parseInvite/findArea. Never send the link to keyword search.
    if (this.directLookupOnly()) {
      clearTimeout(this.timer);
      this.revision++;
      this.loading = false;
      this.actionError = parseInvite(keyword).error ?? '';
      return;
    }
    this.schedule(keyword ? 320 : 0);
  }

  private directLookupOnly(): boolean {
    return this.input.includes('/') || this.input.trim().length > AREA_KEYWORD_LIMIT;
  }

  private open(area: DiscoveryArea): void {
    if (!this.current() || this.entering || this.preview || this.loading || this.finding) return;
    this.actionError = '';
    this.copyStatus = '';
    if (joinedArea(area.areaId, this.store.areas)) {
      this.enter(area);
      return;
    }
    this.preview = area;
  }

  private dismissPreview(): void {
    if (this.entering) return;
    this.preview = undefined;
    this.actionError = '';
  }

  private async find(): Promise<void> {
    if (!this.current() || this.finding || this.entering || this.preview || !this.input.trim()) return;
    const revision = this.revision;
    this.finding = true;
    this.actionError = '';
    try {
      const area = await this.store.session.findArea(this.input.trim());
      if (!this.current() || revision !== this.revision) return;
      if (joinedArea(area.areaId, this.store.areas)) {
        await this.enter(area);
        return;
      }
      this.copyStatus = '';
      this.preview = area;
    } catch (error) {
      if (this.current() && revision === this.revision) {
        this.actionError = (error as Error).message || '查找失败，请重试';
      }
    } finally {
      if (this.current() && revision === this.revision) this.finding = false;
    }
  }

  private async enter(area: DiscoveryArea): Promise<void> {
    if (!this.current() || this.entering) return;
    this.entering = true;
    this.actionError = '';
    try {
      await this.onEnter(area);
    } catch (error) {
      if (this.current()) this.actionError = (error as Error).message || '无法进入该域，请重试';
    } finally {
      if (this.current()) this.entering = false;
    }
  }

  private async copyId(id: string): Promise<void> {
    if (!this.current() || this.copyStatus === '正在复制') return;
    this.copyStatus = '正在复制';
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, id));
      if (this.current() && (this.preview?.code || this.preview?.areaId) === id) this.copyStatus = '已复制域 ID';
    } catch {
      if (this.current() && (this.preview?.code || this.preview?.areaId) === id) this.copyStatus = '复制失败，请重试';
    }
  }

  @Builder
  private closeButton() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([getTheme(this.isDark).textSecondary])
    }.width(36).height(36).padding(0).backgroundColor(getTheme(this.isDark).surfaceAlt)
      .accessibilityText('关闭域预览')
      .enabled(!this.entering).onClick(() => { this.dismissPreview(); })
  }

  @Builder
  private gameChip(game: DiscoveryGame) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 6 }) {
        if (game.icon) {
          Image(game.icon).width(20).height(20).borderRadius(6).objectFit(ImageFit.Cover)
        }
        Text(game.name).fontSize(13).maxLines(1)
          .fontColor(this.gameId === game.id ? getTheme(this.isDark).accentText : getTheme(this.isDark).text)
      }
    }.height(34).padding({ left: 12, right: 12 })
      .backgroundColor(this.gameId === game.id ? getTheme(this.isDark).accent : getTheme(this.isDark).surfaceAlt)
      .accessibilityText(game.name + (this.gameId === game.id ? '，已选中' : ''))
      .onClick(() => {
        if (this.gameId === game.id) return;
        this.gameId = game.id;
        this.schedule();
      })
  }

  @Builder
  private avatar(area: DiscoveryArea) {
    Stack() {
      Text(area.name.slice(0, 1)).fontSize(20).fontColor(getTheme(this.isDark).accent)
      if (area.avatar || area.banner) {
        Image(area.avatar || area.banner).width('100%').height('100%').objectFit(ImageFit.Cover)
      }
    }.width(50).height(50).borderRadius(14).clip(true).backgroundColor(getTheme(this.isDark).accentSoft)
  }

  @Builder
  private stats(area: DiscoveryArea) {
    Text((area.online === undefined ? '在线数未知' : `${area.online} 在线`) + '  ·  ' +
      (area.subscribe === undefined ? '订阅数未知' : `${area.subscribe} 订阅`))
      .fontSize(12).fontColor(getTheme(this.isDark).textSecondary).maxLines(1)
  }

  @Builder
  private section(title: string, rows: DiscoveryArea[]) {
    if (rows.length > 0) {
      Text(title).width('100%').fontSize(16).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).text)
        .margin({ top: 8, bottom: 2 })
      ForEach(rows, (area: DiscoveryArea) => {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 12 }) {
            this.avatar(area)
            Column({ space: 4 }) {
              Text(area.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(getTheme(this.isDark).text)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (area.game || area.description) {
                Text(area.game || area.description).fontSize(12).fontColor(getTheme(this.isDark).textSecondary)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              if (area.online !== undefined || area.subscribe !== undefined) {
                this.stats(area)
              } else {
                Text('ID ' + (area.code || area.areaId)).fontSize(12).fontColor(getTheme(this.isDark).textMuted)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Text(joinedArea(area.areaId, this.subscriptions) ? '进入' : '预览')
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(getTheme(this.isDark).accent)
          }.width('100%')
        }.width('100%').height(90).padding(12).borderRadius(AppSpacing.radius)
          .backgroundColor(getTheme(this.isDark).surfaceSolid)
          .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
          .accessibilityText((joinedArea(area.areaId, this.subscriptions) ? '进入域 ' : '预览域 ') + area.name)
          .onClick(() => { this.open(area); })
      }, (area: DiscoveryArea) => area.areaId)
    }
  }

  @Builder
  private previewCard(area: DiscoveryArea) {
    Stack() {
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 10 }) {
            this.avatar(area)
            Text(area.name).layoutWeight(1).fontSize(18).fontWeight(FontWeight.Bold)
              .fontColor(getTheme(this.isDark).text).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            this.closeButton()
          }.width('100%')
          if (area.banner && area.avatar) {
            Image(area.banner).width('100%').height(94).borderRadius(12).objectFit(ImageFit.Cover)
          }
          Row({ space: 8 }) {
            Text('ID ' + (area.code || area.areaId)).layoutWeight(1).fontSize(14).fontColor(getTheme(this.isDark).text)
            Button({ type: ButtonType.Circle }) {
              Image($r('sys.media.ohos_ic_public_copy')).width(18).height(18).fillColor(getTheme(this.isDark).accent)
            }.width(38).height(38).padding(0).backgroundColor(getTheme(this.isDark).accentSoft)
              .accessibilityText('复制域 ID').onClick(() => { this.copyId(area.code || area.areaId); })
          }.width('100%')
          if (this.copyStatus) {
            Text(this.copyStatus).fontSize(13).fontColor(getTheme(this.isDark).accent)
          }
          this.stats(area)
          Text(area.description || '暂无简介').fontSize(14).fontColor(getTheme(this.isDark).textSecondary)
          if (this.actionError) {
            Text(this.actionError).fontSize(13).fontColor(getTheme(this.isDark).dangerForeground)
          }
          Button(this.entering ? '正在进入…' : joinedArea(area.areaId, this.subscriptions) ? '进入该域' : '加入该域')
            .width('100%').height(42).enabled(!this.entering)
            .fontColor(getTheme(this.isDark).accentText).backgroundColor(getTheme(this.isDark).accent)
            .onClick(() => { this.enter(area); })
        }.width('100%').alignItems(HorizontalAlign.Start).padding(18)
      }.width('90%').constraintSize({ maxWidth: 440, maxHeight: '92%' }).borderRadius(18)
        .attributeModifier(new GlassSurfaceModifier(glassSurface('popup', this.isDark, this.glassEnabled)))
    }.width('100%').height('100%').padding({ bottom: this.bottomInset })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private browse() {
    Search({ value: this.input, placeholder: '搜索域名称、域 ID 或粘贴邀请链接' })
      .height(42).width('100%')
      .fontColor(getTheme(this.isDark).text).backgroundColor(getTheme(this.isDark).surfaceAlt)
      .onChange((value: string) => { this.edit(value); })
      .onSubmit(() => {
        if (this.directLookupOnly() || /^\d+$/.test(this.input.trim())) this.find();
        else if (!this.finding) this.schedule();
      })
    if (!this.input.trim() && this.games.length > 0) {
      Scroll() {
        Row({ space: 8 }) {
          this.gameChip({ id: '0', name: '全部', icon: '' })
          ForEach(this.games, (game: DiscoveryGame) => {
            this.gameChip(game)
          }, (game: DiscoveryGame) => game.id)
        }
      }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
    }
    // Keep lookup and retry actions reachable when RESIZE leaves a short viewport.
    Scroll() {
      Column({ space: 8 }) {
        if (parseInvite(this.input.trim()).invite) {
          Button(this.finding ? '查找中…' : this.directLookupOnly() ? '查看邀请的域' : '按域 ID 查找')
            .width('100%').height(38).enabled(!this.finding).borderRadius(10)
            .backgroundColor(getTheme(this.isDark).accentSoft).fontColor(getTheme(this.isDark).accent)
            .onClick(() => { this.find(); })
        }
        if (this.actionError && !this.preview) {
          Text(this.actionError).fontSize(13).fontColor(getTheme(this.isDark).dangerForeground)
        }
        if (!this.directLookupOnly()) { this.resultsList() }
      }.width('100%').padding({ bottom: this.bottomInset + AppSpacing.card })
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  @Builder
  private resultsList() {
    if (this.loading) {
      LoadingProgress().width(32).height(32).color(getTheme(this.isDark).accent).margin({ top: 22 })
        .accessibilityText('正在加载域')
    } else if (this.failed) {
      Text('域列表加载失败').fontSize(14).fontColor(getTheme(this.isDark).textSecondary).margin({ top: 22 })
      Button('重试').fontColor(getTheme(this.isDark).accentText).backgroundColor(getTheme(this.isDark).accent)
        .onClick(() => { if (!this.loading) this.schedule(); })
    } else if (this.input.trim() ? this.results.length === 0 : !this.lobby.length && !this.hot.length) {
      Text(this.input.trim() ? '没有匹配的域，试试其他关键词' : '这个分类暂无推荐域')
        .fontSize(14).fontColor(getTheme(this.isDark).textSecondary).margin({ top: 22 })
    } else if (this.input.trim()) {
      this.section('搜索结果', this.results)
    } else {
      this.section('组队大厅', this.lobby)
      this.section('热门推荐', this.hot)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: 10 }) {
        if (this.showTitle) {
          Row() {
            Text('发现域').fontSize(19).fontWeight(FontWeight.Bold).fontColor(getTheme(this.isDark).text).layoutWeight(1)
          }.width('100%').padding(this.isPc ? 0 : 8).borderRadius(AppSpacing.radius)
            .attributeModifier(new GlassSurfaceModifier(this.isPc ? undefined :
              glassSurface('header', this.isDark, this.glassEnabled)))
        }
        this.browse()
      }.width('100%').height('100%').padding({ left: 14, right: 14, top: 10 })
        .constraintSize({ maxWidth: 740 }).enabled(!this.preview && !this.entering)
        .accessibilityLevel(this.preview ? 'no-hide-descendants' : 'auto')
      if (this.preview) {
        Row().width('100%').height('100%').backgroundColor(DIALOG_SCRIM)
          .onClick(() => { this.dismissPreview(); })
        this.previewCard(this.preview)
      }
    }.width('100%').height('100%').backgroundColor(getTheme(this.isDark).bg)
  }
}
