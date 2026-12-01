import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';
import hilog from '@ohos.hilog';
import { BusinessError } from '@ohos.base';

export default class EntryAbility extends UIAbility {
  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      windowStage.loadContent('pages/Index', (error: BusinessError): void => {
        if (error.code !== 0) {
          hilog.error(0x0000, 'PocketAiProbe', 'loadContent failed: %{public}d %{public}s',
            error.code, error.message);
        }
      });
    } catch (exception) {
      const error = exception as BusinessError;
      hilog.error(0x0000, 'PocketAiProbe', 'loadContent threw: %{public}d %{public}s',
        error.code, error.message);
    }
  }
}
