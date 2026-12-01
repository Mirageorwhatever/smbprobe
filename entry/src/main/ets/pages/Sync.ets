import { picker, fileShare } from '@kit.CoreFileKit'
import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { IndexStore } from '../sync/IndexStore'
import { SyncEngine, SyncConfig } from '../sync/Engine'
import { uriToPath } from '../sync/Types'
import { Settings } from '../sync/Settings'
import { OpsJournal } from '../sync/OpsJournal'
import { LocalSource } from '../sync/LocalSource'
import { WatchManager, watchManager } from '../sync/WatchManager'
import { BackgroundKeeper } from '../sync/BackgroundKeeper'

const DOMAIN: number = 0x0000
const TAG: string = 'SMBCAP'

class LogLine {
  time: string = ''
  text: string = ''
  level: string = ''

  constructor(time: string, text: string, level: string) {
    this.time = time
    this.text = text
    this.level = level
  }
}

@Entry
@Component
struct Sync {
  @State server: string = '192.168.1.100'
  @State share: string = ''
  @State username: string = ''
  @State password: string = ''
  @State domain: string = ''
  @State remoteRoot: string = '_smbsync_test'
  @State localUri: string = ''
  @State localPath: string = '（未选择）'
  @State logs: LogLine[] = []
  @State busy: boolean = false
  @State progress: string = ''
  @State summary: string = ''
  @State watching: boolean = false
  @State watchInfo: string = ''
  /** 卡片点击序号：应用已在前台时，靠它触发同步 */
  @StorageLink('cardTapSeq') @Watch('onCardTap') cardTapSeq: number = 0

  private store: IndexStore | null = null
  private engine: SyncEngine | null = null
  private settings: Settings = new Settings()
  private watchMgr: WatchManager = watchManager
  private debounceTimer: number = -1
  private pendingAuto: boolean = false
  private watchEventCount: number = 0
  private keeper: BackgroundKeeper = new BackgroundKeeper()
  private keepTimer: number = -1
  private fallbackTimer: number = -1

  aboutToAppear(): void {
    this.log('同步工具就绪：选目录填参数后点「开始同步」', 'ok')
    this.watchMgr.setHandler((fn: string, ev: number) => this.onWatchEvent(fn, ev))
    if (this.watchMgr.count > 0) {
      this.watching = true
      this.watchInfo = `监听 ${this.watchMgr.count} 个目录（延续）`
      this.log(`监听仍在运行（${this.watchMgr.count} 个目录），补一次同步`, 'ok')
      this.scheduleSync()
    }
    // 冷启动：由卡片拉起
    const auto = AppStorage.get<boolean>('autoSyncRequest')
    if (auto === true) {
      AppStorage.setOrCreate<boolean>('autoSyncRequest', false)
      this.log('从卡片启动，自动开始同步', 'ok')
      setTimeout(() => {
        this.startSync()
      }, 900)
    }
    this.restore()
  }

  /** 应用已在前台时再次点卡片：onNewWant 会更新 cardTapSeq */
  onCardTap(): void {
    AppStorage.setOrCreate<boolean>('autoSyncRequest', false)
    this.log('收到卡片点击，开始同步', 'ok')
    setTimeout(() => {
      this.startSync()
    }, 500)
  }

  /** 恢复上次填写的参数 */
  private async restore(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext
      await this.settings.init(ctx)
      this.server = await this.settings.get('server', this.server)
      this.share = await this.settings.get('share', this.share)
      this.username = await this.settings.get('username', this.username)
      this.password = await this.settings.get('password', this.password)
      this.domain = await this.settings.get('domain', this.domain)
      this.remoteRoot = await this.settings.get('remoteRoot', this.remoteRoot)
      const savedUri = await this.settings.get('localUri', '')
      if (savedUri.length > 0) {
        this.localUri = savedUri
        this.localPath = uriToPath(savedUri)
        try {
          await fileShare.activatePermission([{
            uri: savedUri,
            operationMode: fileShare.OperationMode.READ_MODE
          }])
          this.log(`已恢复上次参数与目录：${this.localPath}`, 'ok')
        } catch (e) {
          this.log(`已恢复参数，但目录授权已失效，请重新选择目录`, 'warn')
        }
      } else {
        this.log('已恢复上次参数')
      }
    } catch (e) {
      this.log(`恢复参数失败：${this.errText(e as BusinessError)}`, 'warn')
    }
  }

  /** 保存当前参数 */
  private async persist(): Promise<void> {
    await this.settings.put('server', this.server)
    await this.settings.put('share', this.share)
    await this.settings.put('username', this.username)
    await this.settings.put('password', this.password)
    await this.settings.put('domain', this.domain)
    await this.settings.put('remoteRoot', this.remoteRoot)
    await this.settings.put('localUri', this.localUri)
    await this.settings.flush()
  }

  private two(n: number): string {
    return n < 10 ? `0${n}` : `${n}`
  }

  private nowStr(): string {
    const d = new Date()
    return `${this.two(d.getHours())}:${this.two(d.getMinutes())}:${this.two(d.getSeconds())}`
  }

  private log(text: string, level: string = 'info'): void {
    const t = this.nowStr()
    this.logs = [new LogLine(t, text, level)].concat(this.logs)
    hilog.info(DOMAIN, TAG, '%{public}s', `[${t}] ${level} ${text}`)
  }

  private exportLogs(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', '===== LOG EXPORT BEGIN =====')
    const chrono: LogLine[] = this.logs.slice().reverse()
    chrono.forEach((l: LogLine) => {
      hilog.info(DOMAIN, TAG, '%{public}s', `[${l.time}] ${l.level} ${l.text}`)
    })
    hilog.info(DOMAIN, TAG, '%{public}s', '===== LOG EXPORT END =====')
    this.log(`已导出 ${chrono.length} 条日志`, 'ok')
  }

  private getStore(): IndexStore {
    if (this.store === null) {
      const ctx = getContext(this) as common.UIAbilityContext
      this.store = new IndexStore(ctx)
    }
    return this.store
  }

  private async chooseDir(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext
      const p = new picker.DocumentViewPicker(ctx)
      const opts = new picker.DocumentSelectOptions()
      opts.maxSelectNumber = 1
      opts.selectMode = picker.DocumentSelectMode.FOLDER
      const uris: string[] = await p.select(opts)
      if (uris.length === 0) {
        return
      }
      this.localUri = uris[0]
      this.localPath = uriToPath(this.localUri)
      this.log(`已选目录：${this.localPath}`, 'ok')
      try {
        await fileShare.persistPermission([{
          uri: this.localUri,
          operationMode: fileShare.OperationMode.READ_MODE
        }])
        this.log('目录授权已持久化', 'ok')
      } catch (e) {
        this.log(`授权持久化失败（本次仍可用）：${this.errText(e as BusinessError)}`, 'warn')
      }
      await this.persist()
    } catch (e) {
      this.log(`选择目录失败：${this.errText(e as BusinessError)}`, 'err')
    }
  }

  private errText(e: BusinessError): string {
    if (e !== null && e !== undefined && e.message !== undefined) {
      return e.message
    }
    return JSON.stringify(e)
  }

  private async startSync(): Promise<void> {
    if (this.busy) {
      return
    }
    this.busy = true
    this.summary = ''
    this.progress = ''
    const cfg = new SyncConfig()
    cfg.server = this.server.trim()
    cfg.share = this.share.trim()
    cfg.username = this.username.trim()
    cfg.password = this.password
    cfg.domain = this.domain.trim()
    cfg.localUri = this.localUri
    cfg.remoteRoot = this.remoteRoot.trim()

    try {
      const store = this.getStore()
      await this.persist()
      const ctx = getContext(this) as common.UIAbilityContext
      const journal = new OpsJournal(ctx)
      this.engine = new SyncEngine(store, journal,
        (text: string, level: string) => { this.log(text, level) },
        (done: number, total: number, cur: string) => {
          this.progress = total > 0 ? `${done}/${total}  ${cur}` : ''
        })
      const st = await this.engine.run(cfg)
      this.summary = `上传 ${st.uploaded} · 内容未变 ${st.unchanged} · 跳过 ${st.skipped} · 失败 ${st.failed}`
    } catch (e) {
      this.log(`同步中断：${this.errText(e as BusinessError)}`, 'err')
      this.summary = '同步失败，见日志'
    } finally {
      this.busy = false
      this.engine = null
      if (this.pendingAuto) {
        this.pendingAuto = false
        this.autoSync()
      }
    }
  }

  // ---------------- 监听 ----------------

  private startWatching(): void {
    if (this.localUri.length === 0) {
      this.log('请先选择本地目录', 'warn')
      return
    }
    const local = new LocalSource(this.localUri)
    const maxDirs = 128
    const rels = local.collectDirs(maxDirs)
    const abs: string[] = []
    for (const r of rels) {
      abs.push(local.joinPath(r))
    }
    this.watchEventCount = 0
    const ok = this.watchMgr.start(abs, (fn: string, ev: number) => {
      this.onWatchEvent(fn, ev)
    })
    this.watching = ok > 0
    this.watchInfo = `监听 ${ok}/${abs.length} 个目录`
    const capped = rels.length >= maxDirs ? '（已达 128 目录上限，更深层不监听）' : ''
    this.log(`监听启动：${ok}/${abs.length} 个目录${capped}`, ok > 0 ? 'ok' : 'err')
    if (ok === 0) {
      this.log('一个 watcher 都没建起来：该目录可能不支持事件通知，请用手动同步', 'err')
    }
  }

  /** 申请长时任务，让进程不被系统冻结 */
  private async startKeeper(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext
      const ok = await this.keeper.start(ctx)
      if (ok) {
        this.log('已申请长时任务：后台不会被冻结', 'ok')
        this.watchInfo = `${this.watchInfo} · 后台常驻`
      } else {
        this.log('长时任务申请未成功', 'warn')
      }
    } catch (e) {
      this.log(`长时任务申请失败：${this.errText(e as BusinessError)}（后台可能被冻结）`, 'warn')
    }
  }

  /**
   * 两条定时器，成本都很低：
   *  - 保活：每 9 分钟刷新一次连续任务（系统要求 10 分钟内更新进度）
   *  - 兜底：每 30 分钟扫一次（纯本地扫描；无变更时引擎会直接跳过 SMB 连接，不耗 WiFi）
   */
  private startTimers(): void {
    this.stopTimers()
    const ctx = getContext(this) as common.UIAbilityContext
    this.keepTimer = setInterval(() => {
      this.keeper.refresh(ctx)
    }, 9 * 60 * 1000)
    this.fallbackTimer = setInterval(() => {
      this.log('定时兜底：检查是否有漏掉的变更')
      this.autoSync()
    }, 30 * 60 * 1000)
  }

  private stopTimers(): void {
    if (this.keepTimer >= 0) {
      clearInterval(this.keepTimer)
      this.keepTimer = -1
    }
    if (this.fallbackTimer >= 0) {
      clearInterval(this.fallbackTimer)
      this.fallbackTimer = -1
    }
  }

  private stopWatching(): void {
    this.watchMgr.stop()
    this.watching = false
    this.watchInfo = ''
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer)
      this.debounceTimer = -1
    }
    this.log('监听已停止')
  }

  private onWatchEvent(fileName: string, event: number): void {
    this.watchEventCount++
    if (this.watchEventCount <= 5 || this.watchEventCount % 20 === 0) {
      this.log(`事件 #${this.watchEventCount}  ${fileName}  ev=${event}`)
    }
    this.scheduleSync()
  }

  /** 空闲超时（毫秒）。对齐 FreeFileSync RealTimeSync 的默认 Delay=10s */
  private static readonly DEBOUNCE_MS: number = 10000

  /** 去抖：最后一次事件后等待 DEBOUNCE_MS 才触发，避免连续写入把网络打满 */
  private scheduleSync(): void {
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer)
    }
    this.debounceTimer = setTimeout(() => {
      this.debounceTimer = -1
      this.autoSync()
    }, Sync.DEBOUNCE_MS)
  }

  private async autoSync(): Promise<void> {
    if (this.busy) {
      this.pendingAuto = true
      return
    }
    this.pendingAuto = false
    this.log('变更已稳定，开始自动同步', 'ok')
    await this.startSync()
  }

  aboutToDisappear(): void {
    // 只解除事件处理器，**不停止 watcher**。
    // watcher 归应用级单例所有，页面销毁（切后台时可能发生）不应中断监听；
    // 页面重建后会在 aboutToAppear 里重新注册处理器并补一次同步。
    this.watchMgr.setHandler(null)
  }

  build() {
    Column() {
      Row() {
        Text('SMB 同步').fontSize(20).fontWeight(FontWeight.Bold).layoutWeight(1)
        Text(this.busy ? '运行中…' : '空闲')
          .fontSize(12)
          .fontColor(this.busy ? '#FF8800' : '#999')
      }
      .width('100%')
      .padding({ bottom: 10 })

      Scroll() {
        Column() {
          Row() {
            Text('本地目录').fontSize(14).width(80).fontColor('#666')
            Text(this.localPath).fontSize(12).fontColor('#333').layoutWeight(1)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Button('选择').height(32).fontSize(12).margin({ left: 8 })
              .enabled(!this.busy)
              .onClick(() => { this.chooseDir() })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('服务器').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.server }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.server = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('共享名').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.share, placeholder: '必填' }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.share = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('远端目录').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.remoteRoot, placeholder: '建议填写，避免污染共享根' })
              .layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.remoteRoot = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('用户名').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.username }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.username = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('密码').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.password }).type(InputType.Password).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.password = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('域').fontSize(14).width(80).fontColor('#666')
            TextInput({ text: this.domain, placeholder: '可留空' }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.domain = v })
          }.width('100%').margin({ bottom: 8 })

          Divider().margin({ top: 6, bottom: 10 })

          Button(this.busy ? '同步中…' : '开始同步')
            .width('100%').height(44).fontSize(15)
            .backgroundColor(this.busy ? '#999' : '#0A59F7')
            .enabled(!this.busy)
            .onClick(() => { this.startSync() })

          Button('中止')
            .width('100%').height(36).fontSize(13).margin({ top: 8 })
            .backgroundColor('#D32F2F')
            .enabled(this.busy)
            .onClick(() => {
              if (this.engine !== null) {
                this.engine.abort()
                this.log('已请求中止…', 'warn')
              }
            })

          Row() {
            Button(this.watching ? '停止监听' : '开始监听')
              .layoutWeight(1).height(38).fontSize(13)
              .backgroundColor(this.watching ? '#E65100' : '#00897B')
              .onClick(() => {
                if (this.watching) {
                  this.stopWatching()
                } else {
                  this.startWatching()
                }
              })
          }.width('100%').margin({ top: 8 })

          if (this.watchInfo.length > 0) {
            Text(this.watchInfo).fontSize(11).fontColor('#00897B')
              .width('100%').margin({ top: 4 })
          }

          if (this.summary.length > 0) {
            Text(this.summary).fontSize(13).fontColor('#0A59F7')
              .width('100%').margin({ top: 8 })
          }
          if (this.progress.length > 0) {
            Text(this.progress).fontSize(11).fontColor('#666')
              .width('100%').margin({ top: 4 })
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }

          Row() {
            Button('导出日志').layoutWeight(1).height(34).fontSize(12)
              .backgroundColor('#0A59F7').margin({ right: 8 })
              .onClick(() => { this.exportLogs() })
            Button('清空日志').layoutWeight(1).height(34).fontSize(12)
              .backgroundColor('#888')
              .onClick(() => { this.logs = [] })
          }.width('100%').margin({ top: 12, bottom: 10 })

          Column() {
            ForEach(this.logs, (item: LogLine, idx: number) => {
              Text(`[${item.time}] ${item.text}`)
                .fontSize(11)
                .fontFamily('monospace')
                .fontColor(item.level === 'err' ? '#D32F2F'
                  : item.level === 'ok' ? '#008800'
                    : item.level === 'warn' ? '#E65100' : '#333')
                .width('100%')
                .margin({ bottom: 2 })
            }, (item: LogLine, idx: number) => `${idx}_${item.time}_${item.text}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(8)
          .backgroundColor('#F5F5F5')
          .borderRadius(6)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .padding(14)
  }
}
