import { common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'OopzLegalLinks';
const VIEW_DATA_ACTION = 'ohos.want.action.viewData';

export function openLegalPage(context: common.UIAbilityContext, uri: string): void {
  const want: Want = { action: VIEW_DATA_ACTION, uri: uri };
  context.startAbility(want).catch((error: BusinessError) => {
    hilog.warn(0x0, TAG, 'Unable to open legal page, code=%{public}d', error.code);
  });
}
