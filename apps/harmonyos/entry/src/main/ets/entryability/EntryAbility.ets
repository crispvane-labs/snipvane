import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { HarmonyOAuthCoordinator } from '../auth/HarmonyOAuthCoordinator';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handleIncomingWant(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.handleIncomingWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index');
  }

  private handleIncomingWant(want: Want): void {
    if (want.uri && want.uri.startsWith('com.crispvane.snipvane://')) {
      HarmonyOAuthCoordinator.handleRedirectUri(want.uri).catch(() => {
        // Error surfaced cleanly via vault status telemetry on refresh.
      });
    }
  }
}
