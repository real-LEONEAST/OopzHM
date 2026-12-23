import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getTheme } from '../common/Theme';

const TAG: string = 'OopzCaptcha';
// Oopz 网页端公开配置 systemSettings.captchaAppid（0.91.841）。
const CAPTCHA_APP_ID: string = '193162446';
const RESULT_PREFIX: string = '[OopzCaptchaResult] ';
const MAX_TICKET_LENGTH: number = 4096;
const MAX_RANDSTR_LENGTH: number = 256;

function buildCaptchaHtml(isDark: boolean, backgroundHex: string): string {
  const darkFlag = isDark ? 'true' : 'false';
  return [
    '<!DOCTYPE html>',
    '<html lang="zh-CN">',
    '<head>',
    '<meta charset="UTF-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">',
    '<style>html{margin:0;padding:0;width:100%;height:100%;background:' + backgroundHex +
      ';} body{margin:0;padding:0;width:100%;min-height:100%;display:flex;align-items:center;' +
      'justify-content:center;flex-direction:column;background:' + backgroundHex + ';overflow:auto;}' +
      ' #tcaptcha_transform_dy{left:auto !important;right:auto !important;margin:0 auto !important;}' +
      ' #wrap{display:flex;align-items:center;justify-content:center;margin:0 auto;}' +
      ' #captcha-host{display:flex;align-items:center;justify-content:center;margin:0 auto;}' +
      '</style>',
    '</head>',
    '<body>',
    '<div id="wrap"><div id="captcha-host"></div></div>',
    '<script>',
    'var finished=false, ready=false;',
    'function report(m){ console.log("[OopzCaptcha] " + m); }',
    'function deliver(obj){ console.log("[OopzCaptchaResult] " + JSON.stringify(obj)); }',
    'function finish(obj){ if(finished)return; finished=true; deliver(obj); }',
    'function fail(m){ finish({ret:-1,message:String(m||"安全验证加载失败")}); }',
    'function init(){',
    '  if(finished)return;',
    '  if(typeof TencentCaptcha!=="function"){ fail("安全验证组件加载失败，请检查网络后重试"); return; }',
    '  try {',
    '    var captcha=new TencentCaptcha("' + CAPTCHA_APP_ID + '", function(res){',
    '      if(finished)return;',
    '      var ret=res&&typeof res.ret==="number"?res.ret:-1;',
    '      if(ret===0 && res.ticket && res.randstr){',
    '        report("verified ticketLen="+res.ticket.length+" randstrLen="+res.randstr.length);',
    '        finish({ret:0,ticket:res.ticket,randstr:res.randstr});',
    '        return;',
    '      }',
    '      if(ret===2){ finish({ret:2}); return; }',
    '      fail("安全验证未通过，请重试");',
    '    }, {"type":"embed","enableDarkMode":"' + darkFlag + '","needFeedBack":false});',
    '    report("constructed");',
    '    captcha.show();',
    '    ready=true;',
    '    report("show-returned");',
    '  } catch(e) { report("init-error"); fail("安全验证初始化失败，请重试"); }',
    '}',
    'window.onerror=function(){ report("window-error"); fail("安全验证加载失败，请重试"); };',
    'var script=document.createElement("script");',
    'script.src="https://turing.captcha.qcloud.com/TJCaptcha.js";',
    'script.onload=function(){ report("script-onload"); init(); };',
    'script.onerror=function(){ fail("安全验证组件加载失败，请检查网络后重试"); };',
    'document.head.appendChild(script);',
    'setTimeout(function(){ if(!ready){ report("load-timeout"); fail("安全验证加载超时，请检查网络后重试"); } }, 20000);',
    '</script>',
    '</body>',
    '</html>'
  ].join('\n');
}

interface CaptchaResult {
  ret: number;
  ticket?: string;
  randstr?: string;
  message?: string;
}

@Component
export struct TencentCaptchaWeb {
  onVerified: (ticket: string, randStr: string) => void = () => {};
  onFailed: (message: string) => void = () => {};
  onCancelled: () => void = () => {};
  @StorageProp('oopzIsDark') private isDark: boolean = true;
  private readonly controller: webview.WebviewController = new webview.WebviewController();
  private started: boolean = false;
  private handled: boolean = false;
  @State private status: string = '正在加载安全验证…';

  aboutToDisappear(): void {
    this.handled = true;
    try {
      this.controller.stop();
      this.controller.loadUrl('about:blank');
    } catch {
      // Webview may already be detached during teardown.
    }
  }

  private isTrustedSource(sourceId: string): boolean {
    if (sourceId.length === 0) {
      return true;
    }
    return sourceId.startsWith('https://web.oopz.cn') || sourceId === 'about:blank';
  }

  private handleConsoleLine(line: string, sourceId: string): void {
    if (this.handled || !this.isTrustedSource(sourceId)) {
      return;
    }
    if (line.indexOf('[OopzCaptcha] show-returned') >= 0) {
      this.status = '请完成拼图验证';
      return;
    }
    const index = line.indexOf(RESULT_PREFIX);
    if (index < 0) {
      return;
    }
    const json = line.substring(index + RESULT_PREFIX.length);
    if (json.length === 0 || json.length > MAX_TICKET_LENGTH + MAX_RANDSTR_LENGTH + 256) {
      return;
    }
    try {
      const parsed: Object = JSON.parse(json) as Object;
      if (parsed === null || typeof parsed !== 'object') {
        return;
      }
      const result = parsed as CaptchaResult;
      if (typeof result.ret !== 'number') {
        return;
      }
      if (result.ret === 0) {
        const ticket = typeof result.ticket === 'string' ? result.ticket : '';
        const randStr = typeof result.randstr === 'string' ? result.randstr : '';
        if (ticket.length === 0 || ticket.length > MAX_TICKET_LENGTH ||
          randStr.length === 0 || randStr.length > MAX_RANDSTR_LENGTH) {
          this.handled = true;
          this.onFailed('安全验证结果无效，请重试');
          return;
        }
        this.handled = true;
        this.status = '验证通过';
        hilog.info(0x0, TAG, 'captcha verified ticketLen=%{public}d randStrLen=%{public}d', ticket.length,
          randStr.length);
        this.onVerified(ticket, randStr);
        return;
      }
      this.handled = true;
      if (result.ret === 2) {
        this.onCancelled();
        return;
      }
      const message = typeof result.message === 'string' && result.message.length > 0 ? result.message :
        '安全验证未通过，请重试';
      this.onFailed(message);
    } catch (error) {
      hilog.warn(0x0, TAG, 'invalid captcha result payload');
    }
  }

  private cancel(): void {
    if (this.handled) {
      return;
    }
    this.handled = true;
    this.onCancelled();
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.status)
          .fontSize(12)
          .fontColor(getTheme(this.isDark).textSecondary)
          .layoutWeight(1)
        Button('取消')
          .height(30)
          .fontSize(12)
          .fontColor(getTheme(this.isDark).text)
          .backgroundColor(getTheme(this.isDark).surfaceSolid)
          .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
          .borderRadius(8)
          .accessibilityText('取消安全验证')
          .onClick(() => { this.cancel(); })
      }
      .width('100%')
      .padding({ left: 6, right: 2 })

      Web({ src: 'about:blank', controller: this.controller })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .mixedMode(MixedMode.None)
        .backgroundColor(getTheme(this.isDark).surfaceAlt)
        .width('100%')
        .height(276)
        .borderRadius(12)
        .onPageEnd((event) => {
          // 初始 about:blank 完成后再载入验证码页面，避免初始导航覆盖 loadData。
          if (event.url === 'about:blank' && !this.started && !this.handled) {
            this.started = true;
            try {
              const html = buildCaptchaHtml(this.isDark, getTheme(this.isDark).surfaceAlt);
              this.controller.loadData(html, 'text/html', 'UTF-8', 'https://web.oopz.cn/', 'https://web.oopz.cn/');
            } catch (error) {
              if (!this.handled) {
                this.handled = true;
                this.onFailed('安全验证加载失败，请重试');
              }
            }
          }
        })
        .onConsole((event) => {
          this.handleConsoleLine(event.message.getMessage(), event.message.getSourceId());
          return false;
        })
        .onErrorReceive((event) => {
          hilog.warn(0x0, TAG, 'captcha web resource error isMainFrame=%{public}s', String(event.request.isMainFrame()));
        })
    }
    .width('100%')
    .padding(8)
    .backgroundColor(getTheme(this.isDark).surfaceAlt)
    .border({ width: 1, color: getTheme(this.isDark).borderSubtle })
    .borderRadius(14)
  }
}
