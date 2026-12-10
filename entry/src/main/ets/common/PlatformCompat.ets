import { deviceInfo } from '@kit.BasicServicesKit';

export function hasSystemCapability(syscap: string): boolean {
  try {
    return typeof canIUse === 'function' && canIUse(syscap);
  } catch {
    return false;
  }
}

function probeVersion(version: string | number): boolean | undefined {
  try {
    if (typeof deviceInfo.apiAvailable === 'function') {
      return deviceInfo.apiAvailable(version);
    }
  } catch {
    // Older system-info modules can omit the version probe.
  }
  return undefined;
}

export function supportsApi(apiLevel: number, syscap?: string): boolean {
  // The SDK recognizes inline version checks. Guarded calls can use a local compatibility directive.
  const available = probeVersion(apiLevel) ?? (deviceInfo.sdkApiVersion >= apiLevel);
  return available && (syscap === undefined || hasSystemCapability(syscap));
}

export function supportsHarmonyVersion(version: string, syscap: string, legacyApiLevel?: number): boolean {
  // Distribution APIs can declare a separate SDK level alongside their product version.
  const available = probeVersion(version) ??
    (legacyApiLevel !== undefined && deviceInfo.sdkApiVersion >= legacyApiLevel);
  return available && hasSystemCapability(syscap);
}
