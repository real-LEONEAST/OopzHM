import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { runInNewContext } from 'node:vm';

function sourceOf(file) {
  return readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8');
}

// Limit structural assertions to the builder that owns the viewport.
export function pageMethodSource(source, name) {
  const match = source.match(new RegExp('^  (?:private )?(?:async )?' + name + '\\([\\s\\S]*?^  \\}', 'm'));
  assert.ok(match, 'Missing page method ' + name);
  return match[0];
}

export function assertPageOrder(body, ...fragments) {
  let remaining = body.replace(/\s+/g, ' ');
  for (const part of fragments) {
    const start = remaining.indexOf(part);
    assert.notEqual(start, -1, 'Expected in order in ' + body.split('\n')[0].trim() + ' → ' + part);
    remaining = remaining.slice(start + part.length);
  }
}

// Run the page's actual non-builder methods with a mock ArkUI host under ordinary Node.
export function pageMethods(ts, file, names, globals) {
  const source = sourceOf(file);
  const methods = names.map((name) => pageMethodSource(source, name));
  const compiled = ts.transpileModule('class Page {\n' + methods.join('\n') + '\n}\nnew Page()', {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.None },
    reportDiagnostics: true
  });
  assert.equal(compiled.diagnostics.length, 0, 'Unable to compile ' + file);
  return runInNewContext(compiled.outputText, { ...globals });
}

function testSolidChrome() {
  const native = sourceOf('pages/NativeVoice');
  const caption = pageMethodSource(sourceOf('components/DesktopVoiceHeader'), 'build');
  const dock = pageMethodSource(native, 'sidebarVoiceDock');
  const rail = pageMethodSource(native, 'desktopDomainRail');
  const shell = pageMethodSource(native, 'desktopShell');
  const header = pageMethodSource(native, 'headerBar');
  const chat = pageMethodSource(native, 'chatChannelHeader');
  const controls = pageMethodSource(sourceOf('components/VoiceCallControls'), 'build');
  assertPageOrder(caption, 'this.safeArea.captionBottom', 'this.safeArea.captionRight',
    'this.desktopHeaderTopPadding()', '.backgroundColor(getTheme(this.isDark).surfaceSolid)');
  assertPageOrder(dock, 'this.returnToCallButton(', 'this.callActions(true, true)');
  assert.match(rail, /\.backgroundColor\(getTheme\(this\.isDark\)\.rail\)/);
  const channels = pageMethodSource(native, 'desktopChannelPane');
  assert.match(channels, /\.backgroundColor\(getTheme\(this\.isDark\)\.canvasTint\)/);
  assertPageOrder(shell, 'DesktopVoiceHeader(', 'this.desktopDomainRail()', 'this.desktopChannelPane()',
    'this.sidebarVoiceDock()', '.backgroundColor(getTheme(this.isDark).canvasTint)', '.width(this.layout.channelPaneWidth)',
    'this.roomDetailPane()', '.backgroundColor(getTheme(this.isDark).bg)');
  for (const [body, edge] of [[caption, 'bottom'], [dock, 'top'], [rail, 'right'], [shell, 'right']]) {
    assertPageOrder(body, '.border({ width: { ' + edge + ': 1 }, color: getTheme(this.isDark).borderSubtle })');
    assert.equal(body.match(/\.border\(/g)?.length, 1, 'one separator per desktop boundary');
    assert.doesNotMatch(body, /Divider\(|\.borderWidth\(|\.outline|\.shadow\(|\.linearGradient\(/);
  }
  assertPageOrder(pageMethodSource(native, 'pageContent'), 'this.mobileNavigation()', 'this.safeArea.contentTop');
  assertPageOrder(header, 'this.returnToCallButton(', '.height(50)', 'this.safeArea.contentLeft',
    'this.safeArea.contentRight', '.backgroundColor(getTheme(this.isDark).bg)');
  for (const body of [channels, header]) {
    assert.doesNotMatch(body, /Divider\(|\.border\(|\.borderWidth\(|\.outline|\.shadow\(|\.linearGradient\(/);
  }
  assertPageOrder(chat, '.backgroundColor(getTheme(this.isDark).surface)',
    '.border({ width: 1, color: getTheme(this.isDark).borderSubtle })');
  assert.equal(chat.match(/\.border\(/g)?.length, 1);
  assert.doesNotMatch(chat, /Divider\(|\.borderWidth\(|\.outline|\.shadow\(/);
  assertPageOrder(pageMethodSource(native, 'returnToCallButton'),
    '.backgroundColor(dock ? Color.Transparent : getTheme(this.isDark).surfaceAlt)', 'this.jumpToActiveRoom()');
  assertPageOrder(controls, 'this.voice.toggleMicrophone()', 'this.phoneOutputButton()', 'this.playbackMuteButton()',
    'this.voice.leave()', 'maxWidth: this.dock ? 188 : this.compact ? (this.isPc ? 256 : 232) : 286');
  assertPageOrder(pageMethodSource(native, 'voiceRoomPane'), 'VoiceMemberRow(',
    '.backgroundColor(this.isPc ? getTheme(this.isDark).bg : getTheme(this.isDark).surface)');
  for (const [component, builder] of [['ChatMessageRow', 'menu'], ['ChatMentionPicker', 'build'],
    ['DiscoveryPanel', 'previewCard']]) {
    assert.match(pageMethodSource(sourceOf('components/' + component), builder),
      /\.backgroundColor\(getTheme\(this\.isDark\)\.surfaceSolid\)/, component);
  }
}

export function testBottomBarViews() {
  testSolidChrome();
  const bar = sourceOf('components/BottomBar');
  for (const file of ['components/BottomBar', 'components/AccountPanel', 'components/DiscoveryPanel',
    'pages/NativeVoice', 'pages/Account', 'common/LayoutBreakpoints']) {
    assert.doesNotMatch(sourceOf(file), /BottomBarFade|fadeHeight/, file);
  }
  const overlay = pageMethodSource(bar, 'build');
  assertPageOrder(overlay, 'if (this.showMiniBar)', 'this.miniCall()', 'this.capsule()', ".width('100%')",
    '.height(BottomBarLayout.height(this.safeArea.contentBottom, this.showMiniBar))',
    'top: BottomBarLayout.topGap, bottom: BottomBarLayout.bottomPadding(this.safeArea.contentBottom)',
    '.alignItems(this.alignOfGrip())', '.hitTestBehavior(HitTestMode.None)');
  assert.doesNotMatch(overlay, /background|Gradient|\.onClick|\.onTouch|contentLeft|contentRight/,
    'the full-width overlay paints nothing and leaves the sides, gaps and gesture area to the page');
  assert.doesNotMatch(sourceOf('common/Theme'), /ImmersiveMaterial|chromeGlass|desktopCanvas/);
  for (const folder of ['pages', 'components']) {
    const directory = new URL('../entry/src/main/ets/' + folder + '/', import.meta.url);
    for (const file of readdirSync(directory).filter(name => name.endsWith('.ets'))) {
      const view = readFileSync(new URL(file, directory), 'utf8');
      if (file === 'BottomBar.ets' || file === 'AccountPanel.ets') {
        assert.match(view, /@StorageProp\('oopzGlassEnabled'\) private glassEnabled: boolean = true;/, file);
      } else {
        assert.doesNotMatch(view, /oopzGlassEnabled/, file);
      }
      if (file !== 'BottomBar.ets' && file !== 'GlassBackdrop.ets') {
        assert.doesNotMatch(view, /glassSurface|glassBackdrop|GlassSurfaceModifier|\.dockEdge|\.backgroundEffect\(/, file);
      }
      assert.doesNotMatch(view, /\.(?:blur|backdropBlur|backgroundBlurStyle|foregroundBlurStyle)\(|ImmersiveMaterial/, file);
      const controls = view.match(/\b(?:Toggle|Slider)\(\{/g) ?? [];
      assert.equal((view.match(/\.attributeModifier\(new SolidControlModifier\(\)\)/g) ?? []).length,
        controls.length, file + ' opts every switch and slider out of global material');
      for (const [call, options] of [[/\.bind(?:Context)?Menu\(/g, /nativeMenuOptions\(this\.isDark/g],
        [/\.showAlertDialog\(/g, /nativeDialogOptions\(this\.isDark,/g],
        [/\.showToast\(/g, /nativeToastOptions\([^,]+, this\.isDark\)/g]]) {
        assert.equal((view.match(call) ?? []).length, (view.match(options) ?? []).length, file + ' ' + call);
      }
    }
  }
  assert.doesNotMatch(bar, /@kit\.UIDesignKit|\.systemMaterial\(|\.linearGradient\(|surfaceSolid/);
  const glass = sourceOf('components/GlassBackdrop');
  assertPageOrder(glass, 'if ($$.surface.effect !== undefined)', '.borderRadius($$.radius)',
    '.backgroundEffect($$.surface.effect)', '.hitTestBehavior(HitTestMode.None)', '.accessibilityLevel(\'no\')',
    '} Row()', '.backgroundColor($$.surface.fill)', '.border($$.surface.border)',
    '.shadow($$.surface.shadow ?? { radius: 0, color: Color.Transparent })', '.hitTestBehavior(HitTestMode.None)');
  assert.doesNotMatch(glass, /\.onTouch|\.onClick|HitTestMode.Default/);
  assertPageOrder(pageMethodSource(bar, 'capsule'), "glassSurface('floatingBar', this.isDark, this.glassEnabled)",
    'radius: BottomBarLayout.capsuleHeight / 2', "glassSurface('selection', this.isDark, this.glassEnabled)",
    'radius: BottomBarLayout.tabHeight / 2', ".width('50%')", '.translate(', '.animation(', '.hitTestBehavior(HitTestMode.None)',
    "this.tabItem('频道', 'voice')", "this.tabItem('我的', 'account')", 'maxWidth: 164',
    '.height(BottomBarLayout.capsuleHeight)', '.hitTestBehavior(HitTestMode.Default)', 'this.handleDockTouch(event)');
  assertPageOrder(pageMethodSource(bar, 'tabItem'), 'SymbolGlyph(', '.dockAccent', 'Text(label)', '.dockAccent',
    '.accessibilityText(label)', '.accessibilitySelected(',
    '.onClick(() => { this.go(key); })');
  assertPageOrder(pageMethodSource(bar, 'miniCall'), "glassSurface('miniBar', this.isDark, this.glassEnabled)",
    'radius: BottomBarLayout.miniCallHeight / 2',
    '.height(BottomBarLayout.miniCallHeight)', '.hitTestBehavior(HitTestMode.Default)',
    'this.handleDockTouch(event)', 'this.openActiveRoom()');

  const account = sourceOf('components/AccountPanel');
  const appearance = pageMethodSource(account, 'appearanceOptions');
  assertPageOrder(appearance, "Text('主题模式')", "this.themeOption('深色', 'dark')", "Text('沉浸光感')",
    "Text('通话模式')");
  const setting = appearance.slice(appearance.indexOf("this.themeOption('深色'"), appearance.indexOf("Text('通话模式')"));
  assert.deepEqual(setting.match(/\bText\([^\n]*?\)/g), ["Text('沉浸光感')"], 'no subtitle or explanatory text');
  assertPageOrder(setting, 'Row({ space: 12 })', "Text('沉浸光感').layoutWeight(1).fontSize(14)",
    'Toggle({ type: ToggleType.Switch, isOn: this.glassEnabled })', ".accessibilityText('沉浸光感')",
    '.enabled(GLASS_CAPS.blur || GLASS_CAPS.systemMaterial)', 'this.store.setGlassEnabled(this.context(), enabled)');
  const controls = sourceOf('components/VoiceCallControls');
  assert.equal((controls.match(/\.bindPopup\(this\.hoverHint === '[^']+', this\.hintOptions\(/g) ?? []).length, 6);
  assertPageOrder(pageMethodSource(controls, 'inputDevicePicker'), 'AVInputCastPicker(',
    '.bindMenu(this.mediaInputMenuOpen, this.mediaInputMenu,', 'nativeMenuOptions(this.isDark,',
    'this.mediaInputMenuOpen = false; }))');
  const scroll = pageMethodSource(account, 'accountScroll');
  assertPageOrder(scroll, 'Scroll()', 'this.connectionStatus()', 'this.legalOptions()', 'this.securityOptions()',
    'bottom: this.dockHeight + AppSpacing.page', ".height('100%')");
  assert.doesNotMatch(scroll, /contentBottom|BottomBarLayout\.height|contentEndOffset/);
  assertPageOrder(pageMethodSource(account, 'build'), 'this.accountScroll()',
    'PageNotice({ message: $notice, warning: false, dockHeight: this.dockHeight })');
  assertPageOrder(pageMethodSource(sourceOf('components/PageNotice'), 'build'),
    'bottom: this.dockHeight + 10', '.hitTestBehavior(HitTestMode.None)');
  const standalone = pageMethodSource(sourceOf('pages/Account'), 'pageContent');
  assertPageOrder(standalone, 'Stack({ alignContent: Alignment.Bottom })', 'AccountPanel({ dockHeight: this.dockHeight() })',
    'if (this.dockHeight() > 0)', "BottomBar({ active: 'account', showMiniBar: this.inCall",
    'bottom: this.dockHeight() > 0 ? 0 : this.safeArea.contentBottom');
  assert.doesNotMatch(standalone, /layoutWeight|Column\(/);

  const native = sourceOf('pages/NativeVoice');
  const mobile = pageMethodSource(native, 'mobileShell');
  assertPageOrder(mobile, 'Stack({ alignContent: Alignment.Bottom })', 'AccountPanel({',
    'dockHeight: this.mobileDockHeight($$.pane)', 'PageNotice({ message: $notice, dockHeight: this.mobileDockHeight($$.pane) })',
    'if (this.mobileDockVisible($$.pane))', 'BottomBar({', 'showMiniBar: false', '.layoutWeight(1)',
    'bottom: this.mobileDockVisible($$.pane) ? 0 : this.safeArea.contentBottom');
  assertPageOrder(pageMethodSource(native, 'voiceRoomPane'), 'Scroll()', 'this.callActions(true)', 'VoiceMemberRow(',
    "bottom: this.mobilePaneInset('room') + 12", ".height('100%')");
  assertPageOrder(pageMethodSource(native, 'roomDetailPane'), 'this.textChatPane()', 'this.voiceRoomPane()');
  assertPageOrder(pageMethodSource(native, 'desktopShell'), 'this.sidebarVoiceDock()',
    '.padding({ bottom: this.safeArea.contentBottom })');
  assertPageOrder(pageMethodSource(native, 'chatHistory'), 'this.chatSearchMatches()', 'ChatTimeline(',
    'ChatMentionPicker(', '.layoutWeight(1)', '.layoutWeight(1)');
  assertPageOrder(pageMethodSource(native, 'textChatPane'), 'this.chatHistory()', 'this.chatToolsOpen',
    'CHAT_COMPOSER_ID', 'bottom:', 'this.isPc || this.layout.splitChannels ? 0 : this.safeArea.contentBottom');
  assert.match(sourceOf('components/ChatMentionPicker'), /maxHeight: '100%'/);
  assert.match(sourceOf('components/ChatMessageRow'), /Scroll\(\) \{ this\.menu\(\) \}[^]*bottom: 10 \+ this\.safeArea\.contentBottom/);
  assert.match(sourceOf('components/LoginForm'), /Scroll\(\)[^]*QrLoginPanel\([^]*SmsLoginPanel\([^]*bottom: this\.safeArea\.contentBottom/);
  console.log('Native views: overlay, glass, hit testing, account, voice, chat, menus and login passed');
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) testBottomBarViews();
