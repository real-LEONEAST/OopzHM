// Public policy identity and consent-version decisions.
// Keep this file free of HarmonyOS Kit imports so Node self-tests can load it.

export const OPERATOR_NAME: string = 'LEONEAST';
export const CONTACT_EMAIL: string = 'xuyusennuaa@gmail.com';
export const PRIVACY_POLICY_VERSION: string = '2026-12-15';
export const PRIVACY_POLICY_URL: string = 'https://real-LEONEAST.github.io/OopzHM/legal/privacy.html';
export const USER_AGREEMENT_URL: string = 'https://real-LEONEAST.github.io/OopzHM/legal/user-agreement.html';

export type PrivacyConsentState = 'missing' | 'stale' | 'valid';

export interface PrivacyConsentRecord {
  version: string;
  acceptedAt: string;
}

export function privacyConsentState(storedVersion: string): PrivacyConsentState {
  const version = storedVersion.trim();
  if (version.length === 0) {
    return 'missing';
  }
  return version === PRIVACY_POLICY_VERSION ? 'valid' : 'stale';
}

export function privacyConsentRequired(storedVersion: string): boolean {
  return privacyConsentState(storedVersion) !== 'valid';
}
