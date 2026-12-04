import { common } from '@kit.AbilityKit';
import napiBridge from 'libtxp_ohos_napi.so';
import { HarmonyOAuthCoordinator } from '../auth/HarmonyOAuthCoordinator';

interface SnippetDto {
  id?: string;
  trigger: string;
  replacement: string;
  boundary: string;
  case_mode: string;
  enabled: boolean;
}

@Entry
@Component
struct Index {
  @State snippets: SnippetDto[] = [];
  @State triggerDraft: string = '';
  @State replacementDraft: string = '';
  @State oauthClientId: string = '';
  @State syncPassphrase: string = '';
  @State statusMessage: string = 'Local-First Vault active (HarmonyOS NEXT)';
  @State showProminentDisclosure: boolean = false;
  @State showDeleteConfirm: boolean = false;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    napiBridge.openVault(`${ctx.filesDir}/text_expander_ohos.db`, 'harmonyos-ui-device');
    this.reloadSnippets();
  }

  private reloadSnippets(): void {
    const raw = napiBridge.listSnippetsJson(false);
    if (raw) {
      this.snippets = JSON.parse(raw) as SnippetDto[];
    } else {
      this.snippets = [];
    }
  }

  private saveSnippet(): void {
    const trig = this.triggerDraft.trim();
    if (!trig || !this.replacementDraft) {
      this.statusMessage = 'Enter both a trigger keyword and replacement phrase.';
      return;
    }
    const payload = JSON.stringify({
      trigger: trig,
      replacement: this.replacementDraft,
      boundary: 'WordBoundary',
      case_mode: 'Exact',
    });
    napiBridge.upsertSnippetJson(payload, Date.now());
    this.triggerDraft = '';
    this.replacementDraft = '';
    this.reloadSnippets();
    this.statusMessage = `Saved ${trig} to encrypted HarmonyOS SQLite vault.`;
  }

  build() {
    Column({ space: 12 }) {
      Text('Text Expander — Snippet Vault')
        .fontSize(22)
        .fontWeight(FontWeight.Bold)

      Text(this.statusMessage)
        .fontSize(13)
        .fontColor('#1E40AF')

      TextInput({ placeholder: 'Trigger (e.g. ;sig)', text: this.triggerDraft })
        .onChange((val: string) => {
          this.triggerDraft = val;
        })

      TextArea({ placeholder: 'Replacement phrase ({{date}}, {{clipboard}}, $|)', text: this.replacementDraft })
        .height(84)
        .onChange((val: string) => {
          this.replacementDraft = val;
        })

      Row({ space: 8 }) {
        Button('{{date}}').onClick(() => {
          this.replacementDraft += '{{date}}';
        })
        Button('{{clipboard}}').onClick(() => {
          this.replacementDraft += '{{clipboard}}';
        })
        Button('$|').onClick(() => {
          this.replacementDraft += '$|';
        })
        Button('Save Snippet').onClick(() => {
          this.saveSnippet();
        })
      }

      List({ space: 8 }) {
        ForEach(this.snippets, (item: SnippetDto) => {
          ListItem() {
            Row() {
              Column({ space: 4 }) {
                Text(item.trigger).fontWeight(FontWeight.Bold)
                Text(item.replacement).fontSize(13).fontColor('#475569')
              }.layoutWeight(1)

              if (item.id) {
                Button('Delete').onClick(() => {
                  napiBridge.deleteSnippet(item.id!, Date.now());
                  this.reloadSnippets();
                })
              }
            }
            .padding(10)
            .backgroundColor('#F8FAFC')
            .borderRadius(8)
          }
        })
      }
      .layoutWeight(1)

      Divider()

      TextInput({ placeholder: 'Google OAuth Client ID (drive.appdata + openid)', text: this.oauthClientId })
        .onChange((val: string) => {
          this.oauthClientId = val;
        })

      TextInput({ placeholder: 'E2EE Passphrase (memory only)', text: this.syncPassphrase })
        .type(InputType.Password)
        .onChange((val: string) => {
          this.syncPassphrase = val;
        })

      Row({ space: 10 }) {
        Button('Enable Google Drive Sync').onClick(() => {
          this.showProminentDisclosure = true;
        })

        Button('Delete Account & Synced Data')
          .backgroundColor('#B91C1C')
          .onClick(() => {
            this.showDeleteConfirm = true;
          })
      }

      if (this.showProminentDisclosure) {
        Column({ space: 8 }) {
          Text('Prominent Disclosure: External Google Drive Sync')
            .fontWeight(FontWeight.Bold)
          Text(
            'Authorizing sync opens the HarmonyOS system browser requesting strictly openid and ' +
              'drive.appdata scopes. Tokens stay inside HUKS AssetStoreKit and phrases are E2EE encrypted.'
          ).fontSize(13)
          Row({ space: 8 }) {
            Button('Agree & Open System Browser').onClick(() => {
              this.showProminentDisclosure = false;
              const ctx = getContext(this) as common.UIAbilityContext;
              HarmonyOAuthCoordinator.startBrowserPkce(ctx, this.oauthClientId, true).catch((err: Error) => {
                this.statusMessage = `OAuth error: ${err.message}`;
              });
            })
            Button('Cancel').onClick(() => {
              this.showProminentDisclosure = false;
            })
          }
        }
        .padding(12)
        .backgroundColor('#EFF6FF')
        .borderRadius(8)
      }

      if (this.showDeleteConfirm) {
        Column({ space: 8 }) {
          Text('Confirm Permanent Erasure')
            .fontWeight(FontWeight.Bold)
          Text('Clears HUKS AssetStore secrets, revokes OAuth state, and wipes local vault snippets.')
            .fontSize(13)
          Row({ space: 8 }) {
            Button('Confirm Wipe')
              .backgroundColor('#B91C1C')
              .onClick(() => {
                this.showDeleteConfirm = false;
                this.syncPassphrase = '';
                HarmonyOAuthCoordinator.wipeAllAuthAndCloudSecrets().then(() => {
                  for (const s of this.snippets) {
                    if (s.id) {
                      napiBridge.deleteSnippet(s.id, Date.now());
                    }
                  }
                  this.reloadSnippets();
                  this.statusMessage = 'Wiped AssetStore secrets and local HarmonyOS vault.';
                });
              })
            Button('Cancel').onClick(() => {
              this.showDeleteConfirm = false;
            })
          }
        }
        .padding(12)
        .backgroundColor('#FEF2F2')
        .borderRadius(8)
      }
    }
    .padding(16)
    .width('100%')
    .height('100%')
  }
}
