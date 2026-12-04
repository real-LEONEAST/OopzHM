// Credential storage for the native Oopz session.
// Primary: HarmonyOS Asset Store Kit (@kit.AssetStoreKit) — encrypted at rest.
// Fallback: app-private preferences (plain) for devices/builds without asset support.

import { preferences } from '@kit.ArkData';
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { hasSystemCapability } from '../common/PlatformCompat';
import type { OopzCred } from './OopzSession';

const TAG = 'OopzCredStore';
const ASSET_CAPABILITY = 'SystemCapability.Security.Asset';
const STORE_NAME: string = 'oopz_native_session';
const KEY_DEVICE: string = 'device_id';
const KEY_CRED: string = 'cred';
const KEY_CRED_SOURCE = 'cred_source';
const ALIAS_MAIN: string = 'oopz_cred_v1';
const ALIAS_SELFTEST: string = 'oopz_cred_selftest';

type CredSource = 'asset' | 'preferences' | 'cleared';

interface StoredCred {
  deviceId?: string;
  personUid?: string;
  jwtToken?: string;
  privateKey?: string;
  appVersion?: string;
}

function enc(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

function dec(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]);
  }
  return out;
}

export class OopzCredStore {
  private readonly context: common.UIAbilityContext;
  private credOperation: Promise<void> = Promise.resolve();

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private async open(): Promise<preferences.Preferences> {
    return await preferences.getPreferences(this.context, STORE_NAME);
  }

  private serialize<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.credOperation.then(operation);
    this.credOperation = result.then(() => {}, () => {});
    return result;
  }

  private queryMap(alias: string, includeSecret: boolean): asset.AssetMap {
    const map: asset.AssetMap = new Map();
    map.set(asset.Tag.ALIAS, enc(alias));
    if (includeSecret) {
      map.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    }
    return map;
  }

  private async assetPut(alias: string, json: string): Promise<void> {
    const map: asset.AssetMap = new Map();
    map.set(asset.Tag.ALIAS, enc(alias));
    map.set(asset.Tag.SECRET, enc(json));
    map.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    map.set(asset.Tag.REQUIRE_PASSWORD_SET, false);
    map.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(map);
  }

  private async assetGet(alias: string): Promise<string | undefined> {
    if (!hasSystemCapability(ASSET_CAPABILITY)) return undefined;
    try {
      const rows = await asset.query(this.queryMap(alias, true));
      if (rows.length === 0) {
        return undefined;
      }
      const secret = rows[0].get(asset.Tag.SECRET);
      if (secret === undefined) {
        return undefined;
      }
      return dec(secret as Uint8Array);
    } catch (error) {
      return undefined;
    }
  }

  private async assetDel(alias: string): Promise<void> {
    if (!hasSystemCapability(ASSET_CAPABILITY)) return;
    try {
      await asset.remove(this.queryMap(alias, false));
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code !== asset.ErrorCode.NOT_FOUND) {
        hilog.warn(0x0, TAG, 'Unable to remove stored asset, code=%{public}d', code);
      }
    }
  }

  async loadDeviceId(): Promise<string> {
    const store = await this.open();
    const value = await store.get(KEY_DEVICE, '');
    return typeof value === 'string' ? value as string : '';
  }

  async saveDeviceId(deviceId: string): Promise<void> {
    const store = await this.open();
    await store.put(KEY_DEVICE, deviceId);
    await store.flush();
  }

  async saveCred(cred: OopzCred): Promise<void> {
    const payload: StoredCred = {
      deviceId: cred.deviceId,
      personUid: cred.personUid,
      jwtToken: cred.jwtToken,
      privateKey: cred.privateKey,
      appVersion: cred.appVersion
    };
    const json = JSON.stringify(payload);
    await this.serialize(async () => {
      const store = await this.open();
      let source: CredSource = 'preferences';
      if (hasSystemCapability(ASSET_CAPABILITY)) {
        try {
          await this.assetPut(ALIAS_MAIN, json);
          source = 'asset';
        } catch {
          // Keep the new session in Preferences when Asset Store is unavailable.
        }
      }
      await store.put(KEY_CRED_SOURCE, source);
      if (source === 'asset') {
        await store.delete(KEY_CRED);
      } else {
        await store.put(KEY_CRED, json);
      }
      await store.flush();
    });
  }

  loadCred(): Promise<OopzCred | undefined> {
    return this.serialize(async () => {
      const store = await this.open();
      const source = await store.get(KEY_CRED_SOURCE, '');
      if (source === 'cleared') return undefined;

      if (source !== 'preferences') {
        const cred = this.parseCred(await this.assetGet(ALIAS_MAIN));
        if (cred !== undefined) {
          // Before this marker existed, both stores could contain different sessions.
          if (source !== 'asset') {
            try {
              await store.put(KEY_CRED_SOURCE, 'asset');
              await store.delete(KEY_CRED);
              await store.flush();
            } catch {
              hilog.warn(0x0, TAG, 'Unable to clean legacy credential fallback');
            }
          }
          return cred;
        }
        if (source === 'asset') return undefined;
      }
      const raw = await store.get(KEY_CRED, '');
      return this.parseCred(typeof raw === 'string' ? raw : undefined);
    });
  }

  private parseCred(json?: string): OopzCred | undefined {
    if (json === undefined || json.length === 0) {
      return undefined;
    }
    try {
      const obj = JSON.parse(json) as StoredCred;
      const deviceId = obj.deviceId;
      const personUid = obj.personUid;
      const jwtToken = obj.jwtToken;
      const privateKey = obj.privateKey;
      if (deviceId === undefined || personUid === undefined || jwtToken === undefined || privateKey === undefined) {
        return undefined;
      }
      const appVersion = obj.appVersion;
      const cred: OopzCred = {
        deviceId: deviceId,
        personUid: personUid,
        jwtToken: jwtToken,
        privateKey: privateKey,
        appVersion: appVersion !== undefined ? appVersion : '73817'
      };
      return cred;
    } catch (error) {
      return undefined;
    }
  }

  async clearCred(): Promise<void> {
    await this.serialize(async () => {
      try {
        const store = await this.open();
        // Persist logout even if the OS cannot remove the asset at this moment.
        await store.put(KEY_CRED_SOURCE, 'cleared');
        await store.delete(KEY_CRED);
        await store.flush();
      } finally {
        await this.assetDel(ALIAS_MAIN);
      }
    });
  }

  async secureTest(): Promise<boolean> {
    if (!hasSystemCapability(ASSET_CAPABILITY)) return false;
    try {
      const sample = '{"probe":1}';
      await this.assetPut(ALIAS_SELFTEST, sample);
      const got = await this.assetGet(ALIAS_SELFTEST);
      await this.assetDel(ALIAS_SELFTEST);
      return got === sample;
    } catch (error) {
      return false;
    }
  }
}
