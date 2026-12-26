import { hdsMaterial } from '@kit.UIDesignKit';
import { deviceInfo } from '@kit.BasicServicesKit';

// EntryAbility loads this module only on API 23+ systems advertising HDS Core.
export function supportsImmersive(): boolean {
  if (deviceInfo.sdkApiVersion >= 23) {
    return hdsMaterial.getSystemMaterialTypes().includes(hdsMaterial.MaterialType.IMMERSIVE);
  }
  return false;
}
