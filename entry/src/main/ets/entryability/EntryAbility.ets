import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { runHeadlessSync } from '../sync/HeadlessSync';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    this.handleTrigger(want);
  }

  /** 应用已存在时再次被卡片拉起会走这里 */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    this.handleTrigger(want);
  }

  /**
   * 卡片的 call 事件触发本方法（卡片 params.method = 'onCardSyncRequest'）。
   * 注意：call 类型必须在 params 里带 method，否则动作会被静默丢弃。
   */
  onCardSyncRequest(): void {
    hilog.info(DOMAIN, 'SMBCAP', '%{public}s', '[card] onCardSyncRequest 被调用');
    runHeadlessSync(this.context);
  }

  /**
   * 卡片的 call 事件会在后台拉起本 Ability（不调度到前台）。
   * 这里直接跑无界面同步，不依赖任何页面。
   */
  private handleTrigger(want: Want): void {
    const need = this.hasAutoSync(want);
    hilog.info(DOMAIN, 'SMBCAP', '%{public}s', `[card] trigger=${need}`);
    // 页面不再走旧的自触发路径，避免重复同步
    AppStorage.setOrCreate<boolean>('autoSyncRequest', false);
    if (need) {
      runHeadlessSync(this.context);
    }
  }

  private hasAutoSync(want: Want): boolean {
    if (want.parameters === undefined || want.parameters === null) {
      hilog.info(DOMAIN, 'SMBCAP', '%{public}s', '[card] raw=undefined');
      return false;
    }
    let dump = '[unserializable]';
    try {
      dump = JSON.stringify(want.parameters);
    } catch (e) {
      // 忽略
    }
    hilog.info(DOMAIN, 'SMBCAP', '%{public}s', `[card] raw=${dump}`);
    if (want.parameters['autoSync'] === true) {
      return true;
    }
    // 卡片 params 会被序列化成 JSON 字符串塞在 params 字段里
    const nested = want.parameters['params'];
    if (typeof nested === 'string') {
      try {
        const parsed = JSON.parse(nested as string) as Record<string, boolean>;
        if (parsed !== null && parsed !== undefined && parsed['autoSync'] === true) {
          return true;
        }
      } catch (e) {
        // 忽略
      }
    }
    return false;
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Sync', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    hilog.info(DOMAIN, 'SMBCAP', '%{public}s', `[${this.nowStr()}] ok ===== APP FOREGROUND =====`);
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    hilog.info(DOMAIN, 'SMBCAP', '%{public}s', `[${this.nowStr()}] warn ===== APP BACKGROUND =====`);
  }

  private nowStr(): string {
    const d = new Date();
    const two = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    return `${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}`;
  }
}
