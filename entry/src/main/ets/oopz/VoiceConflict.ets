// Only inspect server errors and explicit account events. Ordinary presence, auth
// failures and chat content cannot identify another owner of this RTC session.
export function isVoiceTakeover(reason: string): boolean {
  return /same[_ -]?uid[_ -]?login|duplicate[_ -]?login|logged in (?:elsewhere|on another device)|(?:session|connection)[_ -]?(?:replaced|conflict)|takeover|kicked|其他设备(?:上)?(?:已)?(?:登录|加入)|异地登录|重复登录|被踢|被挤下线|连接冲突/i.test(reason);
}

export function isVoiceJoinBusy(reason: string): boolean {
  return /HTTP 409\b|旧连接尚未释放|上一次连接尚未释放|正在退出语音频道|already in (?:the )?channel|channel[_ -]?busy/i.test(reason);
}
