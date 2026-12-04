import { InputMethodExtensionAbility, inputMethodEngine } from '@kit.IMEKit';
import { Want } from '@kit.AbilityKit';
import napiBridge from 'libtxp_ohos_napi.so';
import { isSensitiveOhosInput, shouldPassthroughHardwareShortcut } from './ImeInputGuard';

interface ExpansionPayload {
  delete_graphemes: number;
  insert_text: string;
}

interface UndoPayload {
  delete_graphemes: number;
  restore_text: string;
}

/**
 * Pure StageModel ArkTS InputMethodExtensionAbility targeting HarmonyOS NEXT (5 / 6)
 * with zero AOSP and zero GMS dependencies.
 */
export default class TextExpanderImeExtension extends InputMethodExtensionAbility {
  private inputClient: inputMethodEngine.TextInputClient | null = null;

  onCreate(want: Want): void {
    const dbPath = `${this.context.filesDir}/text_expander_ohos.db`;
    napiBridge.openVault(dbPath, 'harmonyos-ime-device');

    const delegate = inputMethodEngine.getKeyboardDelegate();
    delegate.on('inputStart', (kbController, textInputClient) => {
      this.inputClient = textInputClient;
      napiBridge.resetContext();
      this.syncSecurityStateFromClient();
    });

    delegate.on('inputStop', () => {
      this.inputClient = null;
      napiBridge.resetContext();
    });

    delegate.on('keyDown', (keyEvent) => {
      if (
        shouldPassthroughHardwareShortcut(
          keyEvent.ctrlKey ?? false,
          keyEvent.altKey ?? false,
          keyEvent.metaKey ?? false
        )
      ) {
        return false;
      }

      if (keyEvent.keyCode === 2055) {
        // KeyCode 2055 (DEL) restores immediate trigger expansion if eligible.
        const rawUndo = napiBridge.processBackspaceJson();
        if (rawUndo && this.inputClient) {
          const undo = JSON.parse(rawUndo) as UndoPayload;
          if (undo.delete_graphemes > 0) {
            this.inputClient.deleteBackward(undo.delete_graphemes);
          }
          this.inputClient.insertText(undo.restore_text);
          return true;
        }
        return false;
      }

      const ch = keyEvent.unicodeChar ? String.fromCodePoint(keyEvent.unicodeChar) : '';
      if (!ch || !this.inputClient) {
        return false;
      }

      const now = Date.now();
      const dateStr = new Date(now).toISOString().slice(0, 10);
      const timeStr = new Date(now).toTimeString().slice(0, 5);
      const rawReply = napiBridge.processCharJson(ch, now, dateStr, timeStr, null);
      if (!rawReply) {
        return false;
      }

      const expansion = JSON.parse(rawReply) as ExpansionPayload;
      this.inputClient.insertText(ch);
      if (expansion.delete_graphemes > 0) {
        this.inputClient.deleteBackward(expansion.delete_graphemes);
      }
      this.inputClient.insertText(expansion.insert_text);
      return true;
    });
  }

  onDestroy(): void {
    this.inputClient = null;
    napiBridge.resetContext();
  }

  private syncSecurityStateFromClient(): void {
    if (!this.inputClient) {
      napiBridge.setSecureField(true);
      return;
    }
    this.inputClient.getEditorAttribute((_err, attr) => {
      const sensitive = isSensitiveOhosInput(attr);
      napiBridge.setActiveApp(attr?.bundleName ?? null);
      napiBridge.setSecureField(sensitive);
    });
  }
}
