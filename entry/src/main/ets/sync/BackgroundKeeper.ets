import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { wantAgent } from '@kit.AbilityKit'
import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'

/**
 * 长时任务（continuous task）管理器。
 *
 * 作用：告诉系统"我这个进程正在做数据传输，别冻结它"。
 * 这是鸿蒙上做「后台实时同步」的唯一正规途径 —— 等价于 Windows 上
 * RealTimeSync 的「常驻托盘 + 开机自启」。
 *
 * 约束：DATA_TRANSFER 类型若超过 10 分钟没有更新进度，任务会被系统取消。
 * 所以需要定期 refresh()。
 */
export class BackgroundKeeper {
  private running: boolean = false

  async start(ctx: common.UIAbilityContext): Promise<boolean> {
    if (this.running) {
      return true
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: ctx.abilityInfo.bundleName,
          abilityName: ctx.abilityInfo.name
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      }
      const agent = await wantAgent.getWantAgent(info)
      await backgroundTaskManager.startBackgroundRunning(ctx,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent)
      this.running = true
      return true
    } catch (e) {
      const err = e as BusinessError
      throw new Error(err.message)
    }
  }

  /**
   * 保活：刷新连续任务，避免因「长时间无进度」被系统取消。
   * 成本 ≈ 一次 API 调用，不涉及 IO 与网络。
   */
  async refresh(ctx: common.UIAbilityContext): Promise<boolean> {
    if (!this.running) {
      return false
    }
    try {
      await backgroundTaskManager.updateBackgroundRunning(ctx, ['dataTransfer'])
      return true
    } catch (e) {
      return false
    }
  }

  async stop(ctx: common.UIAbilityContext): Promise<void> {
    if (!this.running) {
      return
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(ctx)
    } catch (e) {
      // 忽略
    }
    this.running = false
  }

  get isRunning(): boolean {
    return this.running
  }
}
