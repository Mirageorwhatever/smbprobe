import { preferences } from '@kit.ArkData'
import { common } from '@kit.AbilityKit'

/**
 * 轻量设置存储，用于记住上次填写的连接参数，避免每次重输。
 * 存在应用沙箱的 preferences 里（仅本应用可读）。
 */
export class Settings {
  private prefs: preferences.Preferences | null = null

  async init(ctx: common.UIAbilityContext): Promise<void> {
    if (this.prefs !== null) {
      return
    }
    this.prefs = await preferences.getPreferences(ctx, 'smbsync_settings')
  }

  get ready(): boolean {
    return this.prefs !== null
  }

  async get(key: string, defValue: string): Promise<string> {
    if (this.prefs === null) {
      return defValue
    }
    try {
      const v = await this.prefs.get(key, defValue)
      if (typeof v === 'string') {
        return v as string
      }
      return defValue
    } catch (e) {
      return defValue
    }
  }

  async put(key: string, value: string): Promise<void> {
    if (this.prefs === null) {
      return
    }
    try {
      await this.prefs.put(key, value)
    } catch (e) {
      // 忽略单次写入失败
    }
  }

  async flush(): Promise<void> {
    if (this.prefs === null) {
      return
    }
    try {
      await this.prefs.flush()
    } catch (e) {
      // 忽略
    }
  }
}
