import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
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

export function testBottomBarViews() {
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
  assert.match(bar, /canBlur: boolean = hasSystemCapability\('SystemCapability.ArkUI.ArkUI.Full'\)/);
  assert.doesNotMatch(bar, /@kit\.UIDesignKit|\.systemMaterial\(|\.linearGradient\(|surfaceSolid/);
  const glass = pageMethodSource(bar, 'glass');
  assertPageOrder(glass, 'if (this.canBlur)', '.borderRadius(height / 2)', '.backgroundEffect({ radius:',
    '.hitTestBehavior(HitTestMode.None)', '} Row()', 'getTheme(this.isDark).dockGlass',
    'getTheme(this.isDark).dockEdge', '.shadow(', '.hitTestBehavior(HitTestMode.None)');
  assertPageOrder(pageMethodSource(bar, 'capsule'), 'this.glass(BottomBarLayout.capsuleHeight)',
    'getTheme(this.isDark).dockSelection', '.translate(', '.animation(', '.hitTestBehavior(HitTestMode.None)',
    "this.tabItem('频道', 'voice')", "this.tabItem('我的', 'account')", 'maxWidth: 164',
    '.height(BottomBarLayout.capsuleHeight)', '.hitTestBehavior(HitTestMode.Default)', 'this.handleDockTouch(event)');
  assertPageOrder(pageMethodSource(bar, 'tabItem'), 'SymbolGlyph(', '.dockAccent', 'Text(label)', '.dockAccent',
    '.accessibilityText(label)', '.accessibilitySelected(',
    '.onClick(() => { this.go(key); })');
  assertPageOrder(pageMethodSource(bar, 'miniCall'), 'this.glass(BottomBarLayout.miniCallHeight)',
    '.height(BottomBarLayout.miniCallHeight)', '.hitTestBehavior(HitTestMode.Default)',
    'this.handleDockTouch(event)', 'this.openActiveRoom()');

  const account = sourceOf('components/AccountPanel');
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
