// Local-only privacy consent persistence. This store never contacts a remote service.

import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  PRIVACY_POLICY_VERSION, PrivacyConsentRecord, privacyConsentRequired
} from './PrivacyPolicy';

const TAG = 'OopzPrivacyConsent';
const PREF_NAME = 'oopz_privacy_consent';
const KEY_VERSION = 'policyVersion';
const KEY_ACCEPTED_AT = 'acceptedAt';

export async function loadPrivacyConsent(context: common.UIAbilityContext): Promise<PrivacyConsentRecord> {
  try {
    const pref = await preferences.getPreferences(context, PREF_NAME);
    const version = String(await pref.get(KEY_VERSION, ''));
    const acceptedAt = String(await pref.get(KEY_ACCEPTED_AT, ''));
    const record: PrivacyConsentRecord = { version: version, acceptedAt: acceptedAt };
    return record;
  } catch (error) {
    hilog.warn(0x0, TAG, 'Unable to read local consent state');
    const empty: PrivacyConsentRecord = { version: '', acceptedAt: '' };
    return empty;
  }
}

export function hasValidPrivacyConsent(record: PrivacyConsentRecord): boolean {
  return !privacyConsentRequired(record.version);
}

export async function savePrivacyConsent(context: common.UIAbilityContext): Promise<PrivacyConsentRecord> {
  const acceptedAt = new Date().toISOString();
  const pref = await preferences.getPreferences(context, PREF_NAME);
  await pref.put(KEY_VERSION, PRIVACY_POLICY_VERSION);
  await pref.put(KEY_ACCEPTED_AT, acceptedAt);
  await pref.flush();
  const record: PrivacyConsentRecord = { version: PRIVACY_POLICY_VERSION, acceptedAt: acceptedAt };
  return record;
}
