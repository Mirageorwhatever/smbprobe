/**
 * SMB 同步卡片。
 *
 * 点击「立即同步」→ postCardAction(action: 'call')：
 *   - 在**后台**拉起 EntryAbility，不调度到前台、不打开界面
 *   - Ability 内执行无界面同步，完成后通过 formProvider.updateForm 把状态写回本卡片
 */

let storage = new LocalStorage()

@Entry(storage)
@Component
struct SyncCard {
  @LocalStorageProp('status') status: string = '点击立即同步'
  @LocalStorageProp('level') level: string = 'idle'

  private statusColor(): string {
    if (this.level === 'err') {
      return '#D32F2F'
    }
    if (this.level === 'ok') {
      return '#00875A'
    }
    if (this.level === 'syncing') {
      return '#E65100'
    }
    return '#8C8C8C'
  }

  build() {
    Column() {
      Row() {
        Text('SMB 同步')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1A1A1A')
          .layoutWeight(1)
        Text('⇅').fontSize(18).fontColor('#0A59F7')
      }
      .width('100%')

      Text(this.status)
        .fontSize(12)
        .fontColor(this.statusColor())
        .margin({ top: 8 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Blank()

      Button('立即同步')
        .width('100%')
        .height(38)
        .fontSize(14)
        .backgroundColor('#0A59F7')
        .onClick(() => {
          postCardAction(this, {
            action: 'call',
            bundleName: 'com.zhanghs.smbprobe',
            moduleName: 'entry',
            abilityName: 'EntryAbility',
            params: {
              // call 类型必填：用于触发 UIAbility 中对应的方法
              method: 'onCardSyncRequest',
              autoSync: true
            }
          })
        })
    }
    .width('100%')
    .height('100%')
    .padding(14)
    .backgroundColor('#FFFFFF')
    .borderRadius(16)
  }
}
