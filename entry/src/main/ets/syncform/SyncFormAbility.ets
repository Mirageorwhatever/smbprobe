import { formBindingData, FormExtensionAbility } from '@kit.FormKit'
import { Want } from '@kit.AbilityKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { registerFormId, unregisterFormId } from '../sync/FormBridge'

const DOMAIN: number = 0x0000
const TAG: string = 'SMBCAP'

/**
 * 服务卡片的提供者。
 * 卡片的生命周期是「按需拉起 → 执行回调 → 用完即退」，
 * 所以这里**不做任何同步工作**：只登记 formId、返回初始数据。
 * 真正的同步由卡片的 call 事件在后台拉起 EntryAbility 后执行。
 */
export default class SyncFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    let formId = ''
    if (want.parameters !== undefined && want.parameters !== null) {
      const v = want.parameters['ohos.extra.param.key.form_identity']
      if (v !== undefined && v !== null) {
        formId = `${v}`
      }
    }
    hilog.info(DOMAIN, TAG, '%{public}s', `[form] onAddForm ${formId}`)
    if (formId.length > 0) {
      registerFormId(this.context, formId)
    }
    return formBindingData.createFormBindingData({
      status: '点击立即同步',
      level: 'idle'
    })
  }

  onRemoveForm(formId: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s', `[form] onRemoveForm ${formId}`)
    unregisterFormId(this.context, formId)
  }
}
