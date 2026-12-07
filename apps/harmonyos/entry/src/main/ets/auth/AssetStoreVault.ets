import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

const textEncoder = new util.TextEncoder();
const textDecoder = util.TextDecoder.create('utf-8');

/**
 * Stores OAuth tokens and wrapped sync key parameters exclusively inside HarmonyOS
 * `@kit.AssetStoreKit` backed by HUKS (`DEVICE_FIRST_UNLOCKED`), never in plaintext prefs.
 */
export class AssetStoreVault {
  static async putSecret(alias: string, plaintext: string): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, textEncoder.encodeInto(alias));
    query.set(asset.Tag.SECRET, textEncoder.encodeInto(plaintext));
    query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    query.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(query);
  }

  static async getSecret(alias: string): Promise<string | null> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, textEncoder.encodeInto(alias));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const matches = await asset.query(query);
    if (!matches || matches.length === 0) {
      return null;
    }
    const secretBytes = matches[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
    return secretBytes ? textDecoder.decodeToString(secretBytes) : null;
  }

  static async wipeAll(): Promise<void> {
    const query: asset.AssetMap = new Map();
    await asset.remove(query);
  }
}
