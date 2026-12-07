export const BLOCKED_OHOS_APP_BUNDLES = [
  'com.huawei.hwid',
  'com.huawei.passwordvault',
  'com.1password.ohos',
  'com.bitwarden.ohos',
];

export interface OhosEditorAttribute {
  inputType: number;
  enterKeyType?: number;
  bundleName?: string;
}

/**
 * HarmonyOS NEXT `@kit.IMEKit` TextInputType enum guards:
 * - PASSWORD (7), NUMBER_PASSWORD (8), NEW_PASSWORD (9), VISIBLE_PASSWORD (10), ONE_TIME_CODE (11).
 */
export function isSensitiveOhosInput(attr: OhosEditorAttribute | null | undefined): boolean {
  if (!attr) {
    return true;
  }
  const sensitiveTypes = [7, 8, 9, 10, 11];
  if (sensitiveTypes.includes(attr.inputType)) {
    return true;
  }
  const bundle = (attr.bundleName ?? '').trim().toLowerCase();
  if (bundle.length > 0 && BLOCKED_OHOS_APP_BUNDLES.includes(bundle)) {
    return true;
  }
  return false;
}

export function shouldPassthroughHardwareShortcut(
  ctrlPressed: boolean,
  altPressed: boolean,
  metaPressed: boolean
): boolean {
  return ctrlPressed || altPressed || metaPressed;
}
