import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { Settings } from './Settings'
import { IndexStore } from './IndexStore'
import { OpsJournal } from './OpsJournal'
import { SyncEngine, SyncConfig } from './Engine'
import { SyncStats } from './Types'
import { errText } from './LocalSource'
import { BackgroundKeeper } from './BackgroundKeeper'
import { publishStatus } from './FormBridge'

const DOMAIN: number = 0x0000
const TAG: string = 'SMBCAP'

/** 全局互斥：同一时刻只允许一次同步（页面与后台可能同时触发） */
let syncing: boolean = false

export function isSyncing(): boolean {
  return syncing
}

function nowStr(): string {
  const d = new Date()
  const two = (n: number): string => (n < 10 ? `0${n}` : `${n}`)
  return `${two(d.getHours())}:${two(d.getMinutes())}`
}

/**
 * 无界面同步：由卡片 call 事件拉起 Ability 后在后台执行。
 * 全程只写 hilog 与卡片状态，不依赖任何 UI。
 */
export async function runHeadlessSync(ctx: common.UIAbilityContext): Promise<void> {
  if (syncing) {
    hilog.info(DOMAIN, TAG, '%{public}s', '[headless] 已有同步在进行，忽略本次触发')
    return
  }
  syncing = true
  const keeper = new BackgroundKeeper()
  try {
    await publishStatus(ctx, '同步中…', 'syncing')
    // 仅在本次同步期间申请长时任务，完成后释放 —— 不会留下常驻通知
    let kept = false
    try {
      kept = await keeper.start(ctx)
      hilog.info(DOMAIN, TAG, '%{public}s', `[headless] 长时任务=${kept}`)
    } catch (e) {
      hilog.info(DOMAIN, TAG, '%{public}s', `[headless] 长时任务申请失败：${errText(e as BusinessError)}`)
    }

    const settings = new Settings()
    await settings.init(ctx)
    const localUri = await settings.get('localUri', '')
    if (localUri.length === 0) {
      await publishStatus(ctx, '未配置同步目录', 'err')
      return
    }

    const cfg = new SyncConfig()
    cfg.server = await settings.get('server', '')
    cfg.share = await settings.get('share', '')
    cfg.username = await settings.get('username', '')
    cfg.password = await settings.get('password', '')
    cfg.domain = await settings.get('domain', '')
    cfg.remoteRoot = await settings.get('remoteRoot', '')
    cfg.localUri = localUri

    const store = new IndexStore(ctx)
    const journal = new OpsJournal(ctx)
    const engine = new SyncEngine(store, journal,
      (t: string, l: string) => {
        hilog.info(DOMAIN, TAG, '%{public}s', `[headless] ${l} ${t}`)
      },
      (done: number, total: number, cur: string) => {
        // 进度不刷卡片，避免频繁 updateForm
      })

    const st: SyncStats = await engine.run(cfg)

    const t = nowStr()
    let text = ''
    let level = 'ok'
    if (st.failed > 0) {
      text = `${t} 失败 ${st.failed} 个`
      level = 'err'
    } else if (st.uploaded > 0) {
      text = `${t} 已上传 ${st.uploaded} 个`
    } else {
      text = `${t} 已是最新`
    }
    hilog.info(DOMAIN, TAG, '%{public}s', `[headless] 完成：${text}`)
    await publishStatus(ctx, text, level)

    if (kept) {
      await keeper.stop(ctx)
    }
  } catch (e) {
    hilog.info(DOMAIN, TAG, '%{public}s', `[headless] 异常：${errText(e as BusinessError)}`)
    await publishStatus(ctx, `${nowStr()} 同步失败`, 'err')
    try {
      await keeper.stop(ctx)
    } catch (e2) {
      // 忽略
    }
  } finally {
    syncing = false
  }
}
