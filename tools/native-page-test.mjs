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
  const fade = pageMethodSource(bar.slice(bar.indexOf('export struct BottomBarFade')), 'build');
  assertPageOrder(fade, '.height(BottomBarLayout.fadeHeight)', '.linearGradient(',
    'getTheme(this.isDark).bg, 1', '.hitTestBehavior(HitTestMode.None)');
  assert.match(bar, /\.height\(BottomBarLayout\.capsuleHeight\)/);
  assert.match(bar, /\.height\(BottomBarLayout\.height\(this\.safeArea\.contentBottom, this\.inCall && this\.showMiniBar\)\)/);
  assert.match(bar, /top: BottomBarLayout\.topGap, bottom: BottomBarLayout\.bottomPadding\(this\.safeArea\.contentBottom\)/);
  assert.match(bar, /this\.safeArea\.immersive \? getTheme\(this\.isDark\)\.surface : getTheme\(this\.isDark\)\.bg, 1/);
  assert.match(bar, /\.alignItems\(this\.alignOfGrip\(\)\)/);

  const account = sourceOf('components/AccountPanel');
  const scroll = pageMethodSource(account, 'accountScroll');
  assertPageOrder(scroll, 'Scroll()', 'this.connectionStatus()', 'this.legalOptions()', 'this.securityOptions()',
    'bottom: this.bottomBarVisible ? BottomBarLayout.fadeHeight');
  assert.doesNotMatch(scroll, /contentBottom|BottomBarLayout\.height/);
  assertPageOrder(pageMethodSource(account, 'build'), 'this.accountScroll()',
    'if (this.bottomBarVisible) { BottomBarFade() }', 'PageNotice(');
  const standalone = pageMethodSource(sourceOf('pages/Account'), 'pageContent');
  assertPageOrder(standalone, 'AccountPanel({ bottomBarVisible: this.safeArea.keyboard.bottom === 0 })',
    '.layoutWeight(1)', 'if (this.safeArea.keyboard.bottom === 0)', "BottomBar({ active: 'account', showMiniBar: true");

  const native = sourceOf('pages/NativeVoice');
  const mobile = pageMethodSource(native, 'mobileShell');
  assertPageOrder(mobile, 'AccountPanel({', 'bottomBarVisible: this.mobileDockVisible($$.pane)', 'PageNotice(',
    '.layoutWeight(1)', 'bottom: this.mobileDockVisible($$.pane) ? 0 : this.safeArea.contentBottom',
    'if (this.mobileDockVisible($$.pane))', 'BottomBar({');
  assertPageOrder(pageMethodSource(native, 'voiceRoomPane'), 'Scroll()', 'this.callActions(true)', 'VoiceMemberRow(',
    "bottom: this.mobileDockVisible('room') ? BottomBarLayout.fadeHeight");
  assertPageOrder(pageMethodSource(native, 'roomDetailPane'), 'this.textChatPane()', 'this.voiceRoomPane()',
    "if (this.mobileDockVisible('room')) { BottomBarFade() }");
  assertPageOrder(pageMethodSource(native, 'desktopShell'), 'this.sidebarVoiceDock()',
    '.padding({ bottom: this.safeArea.contentBottom })');
  assertPageOrder(pageMethodSource(native, 'chatHistory'), 'this.chatSearchMatches()', 'ChatTimeline(',
    'ChatMentionPicker(', '.layoutWeight(1)', '.layoutWeight(1)');
  assertPageOrder(pageMethodSource(native, 'textChatPane'), 'this.chatHistory()', 'this.chatToolsOpen',
    'CHAT_COMPOSER_ID', 'bottom:', 'this.isPc || this.layout.splitChannels ? 0 : this.safeArea.contentBottom');
  assert.match(sourceOf('components/ChatMentionPicker'), /maxHeight: '100%'/);
  assert.match(sourceOf('components/ChatMessageRow'), /Scroll\(\) \{ this\.menu\(\) \}[^]*bottom: 10 \+ this\.safeArea\.contentBottom/);
  assert.match(sourceOf('components/LoginForm'), /Scroll\(\)[^]*QrLoginPanel\([^]*SmsLoginPanel\([^]*bottom: this\.safeArea\.contentBottom/);
  console.log('Native views: dock, fade, account, voice, chat, menus and login passed');
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) testBottomBarViews();
