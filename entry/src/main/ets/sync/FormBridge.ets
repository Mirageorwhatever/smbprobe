import { preferences } from '@kit.ArkData'
import { common } from '@kit.AbilityKit'
import { formBindingData, formProvider } from '@kit.FormKit'

const STORE: string = 'smbsync_forms'
const KEY: string = 'formIds'

async function loadIds(ctx: common.Context): Promise<string[]> {
  try {
    const p = await preferences.getPreferences(ctx, STORE)
    const raw = await p.get(KEY, '')
    if (typeof raw === 'string' && (raw as string).length > 0) {
      return (raw as string).split(',')
    }
  } catch (e) {
    // 忽略
  }
  return []
}

async function saveIds(ctx: common.Context, ids: string[]): Promise<void> {
  try {
    const p = await preferences.getPreferences(ctx, STORE)
    await p.put(KEY, ids.join(','))
    await p.flush()
  } catch (e) {
    // 忽略
  }
}

/** 卡片创建时登记 formId（卡片进程与主进程可能不同，必须持久化） */
export async function registerFormId(ctx: common.Context, formId: string): Promise<void> {
  const ids = await loadIds(ctx)
  if (ids.indexOf(formId) < 0) {
    ids.push(formId)
    await saveIds(ctx, ids)
  }
}

export async function unregisterFormId(ctx: common.Context, formId: string): Promise<void> {
  const ids = await loadIds(ctx)
  const next: string[] = []
  for (const id of ids) {
    if (id !== formId) {
      next.push(id)
    }
  }
  await saveIds(ctx, next)
}

/**
 * 把同步状态推给所有卡片。
 * level: idle | syncing | ok | err
 */
export async function publishStatus(ctx: common.Context, status: string, level: string): Promise<void> {
  const ids = await loadIds(ctx)
  if (ids.length === 0) {
    return
  }
  for (const id of ids) {
    try {
      const data = formBindingData.createFormBindingData({
        status: status,
        level: level
      })
      await formProvider.updateForm(id, data)
    } catch (e) {
      // 单张卡片失败不影响其它
    }
  }
}
