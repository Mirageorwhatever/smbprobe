import { SmbClient } from '@isaced/libsmb2-ohos'
import type { SmbClientOptions, SmbDirEntry, SmbShare, SmbStat } from '@isaced/libsmb2-ohos'
import { BusinessError } from '@kit.BasicServicesKit'
import { util } from '@kit.ArkTS'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { fileIo, picker, fileShare } from '@kit.CoreFileKit'
import { common } from '@kit.AbilityKit'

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

class Combo {
  label: string = ''
  opts: SmbClientOptions

  constructor(label: string, opts: SmbClientOptions) {
    this.label = label
    this.opts = opts
  }
}

@Entry
@Component
struct Index {
  @State server: string = '192.168.1.100'
  @State shareName: string = 'share'
  @State username: string = ''
  @State password: string = ''
  @State domain: string = ''
  @State testDir: string = ''
  @State logs: LogLine[] = []
  @State busy: boolean = false
  @State connected: boolean = false

  private client: SmbClient | null = null

  aboutToAppear(): void {
    this.log('应用已启动，等待输入 SMB 参数', 'ok')
  }

  private errText(e: BusinessError): string {
    if (e !== null && e !== undefined && e.message !== undefined) {
      return e.message
    }
    return JSON.stringify(e)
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
    const line = new LogLine(t, text, level)
    this.logs = [line].concat(this.logs)
    hilog.info(DOMAIN, TAG, '%{public}s', `[${t}] ${level} ${text}`)
  }

  private exportLogs(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', '===== LOG EXPORT BEGIN =====')
    const chrono: LogLine[] = this.logs.slice().reverse()
    chrono.forEach((l: LogLine) => {
      hilog.info(DOMAIN, TAG, '%{public}s', `[${l.time}] ${l.level} ${l.text}`)
    })
    hilog.info(DOMAIN, TAG, '%{public}s', '===== LOG EXPORT END =====')
    this.log(`已导出 ${chrono.length} 条日志到系统日志`, 'ok')
  }

  private clearLogs(): void {
    this.logs = []
  }

  private async guard(name: string, fn: () => Promise<void>): Promise<void> {
    if (this.busy) {
      return
    }
    this.busy = true
    this.log(`▶ ${name} 开始`)
    const t0 = Date.now()
    try {
      await fn()
      this.log(`✅ ${name} 完成，耗时 ${Date.now() - t0} ms`, 'ok')
    } catch (e) {
      this.log(`❌ ${name} 失败：${this.errText(e as BusinessError)}`, 'err')
    } finally {
      this.busy = false
    }
  }

  private buildClient(): SmbClient {
    const opts: SmbClientOptions = {
      server: this.server.trim(),
      timeoutSeconds: 15
    }
    const share = this.shareName.trim()
    if (share.length > 0) {
      opts.share = share
    }
    const user = this.username.trim()
    if (user.length > 0) {
      opts.username = user
    }
    if (this.password.length > 0) {
      opts.password = this.password
    }
    const dom = this.domain.trim()
    if (dom.length > 0) {
      opts.domain = dom
    }
    return new SmbClient(opts)
  }

  private async testConnect(): Promise<void> {
    await this.guard('T1 连接共享', async () => {
      const cli = this.buildClient()
      this.client = cli
      if (this.shareName.trim().length === 0) {
        const shares: SmbShare[] = await cli.listShares()
        this.log(`发现 ${shares.length} 个共享：`)
        shares.forEach((s: SmbShare) => {
          this.log(`   · ${s.name}  ${s.comment}  hidden=${s.isHidden}`)
        })
        this.log('共享名为空：本次只枚举共享，未建立连接。填入共享名后重跑 T1。', 'warn')
        return
      }
      await cli.connectShare(this.shareName.trim())
      const entries: SmbDirEntry[] = await cli.listDirectory(this.testDir.trim())
      this.connected = true
      this.log(`目录共 ${entries.length} 项，前 20 条：`)
      entries.slice(0, 20).forEach((e: SmbDirEntry) => {
        this.log(`   ${e.isDirectory ? '[D]' : '[F]'} ${e.name}  ${e.size} B  ${this.fmt(e.modifiedTime)}`)
      })
    })
  }

  private makeOpts(user: string, useDomain: boolean): SmbClientOptions {
    const o: SmbClientOptions = {
      server: this.server,
      username: user,
      password: this.password,
      timeoutSeconds: 15
    }
    const s = this.shareName.trim()
    if (s.length > 0) {
      o.share = s
    }
    const d = this.domain.trim()
    if (useDomain && d.length > 0) {
      o.domain = d
    }
    return o
  }

  private async testAuthMatrix(): Promise<void> {
    await this.guard('T2 认证方式矩阵', async () => {
      if (this.username.trim().length === 0) {
        this.log('请先填用户名', 'warn')
        return
      }
      const u = this.username.trim()
      const d = this.domain.trim()
      const combos: Combo[] = []
      combos.push(new Combo('username（无domain）', this.makeOpts(u, false)))
      if (d.length > 0) {
        combos.push(new Combo(`domain字段=${d}`, this.makeOpts(u, true)))
        combos.push(new Combo(`${d}\\${u}`, this.makeOpts(`${d}\\${u}`, false)))
        combos.push(new Combo(`${u}@${d}`, this.makeOpts(`${u}@${d}`, false)))
      }
      const share = this.shareName.trim()
      if (share.length === 0) {
        this.log('共享名为空：本项用「枚举共享」代替「列目录」作为验证依据', 'warn')
      }
      for (const c of combos) {
        try {
          const probe = new SmbClient(c.opts)
          if (share.length > 0) {
            await probe.connectShare(share)
            await probe.listDirectory('')
            this.log(`✅ 可用：${c.label}`, 'ok')
          } else {
            const s: SmbShare[] = await probe.listShares()
            this.log(`✅ 可用：${c.label}（枚举到 ${s.length} 个共享）`, 'ok')
          }
        } catch (e) {
          this.log(`✗ ${c.label}：${this.errText(e as BusinessError)}`)
        }
      }
      this.log('把第一个 ✅ 的组合记下来')
    })
  }

  private requireClient(): SmbClient | null {
    if (this.client === null || !this.connected) {
      this.log('请先在「共享名」里填一个共享，然后重跑 T1 建立连接', 'warn')
      return null
    }
    return this.client
  }

  private async testPerf(): Promise<void> {
    await this.guard('T3 目录遍历性能', async () => {
      const cli = this.requireClient()
      if (cli === null) {
        return
      }
      const t0 = Date.now()
      const entries: SmbDirEntry[] = await cli.listDirectory(this.testDir.trim())
      const ms = Date.now() - t0
      const rate = entries.length > 0 ? Math.round(entries.length / (ms / 1000)) : 0
      this.log(`目录项数 ${entries.length} / 耗时 ${ms} ms（${rate} 项/秒）`)
      this.log(`判据：1000 项应 < 5000 ms`, 'warn')
    })
  }

  private async testMtime(): Promise<void> {
    await this.guard('T4 时间戳行为', async () => {
      const cli = this.requireClient()
      if (cli === null) {
        return
      }
      const probe = `__mtime_probe_${Date.now()}.txt`
      const data: ArrayBuffer = new util.TextEncoder().encode('probe').buffer as ArrayBuffer
      const tWrite = Date.now()
      await cli.writeFile(probe, data)
      const st: SmbStat = await cli.stat(probe)
      const tStat = Date.now()
      this.log(`本地写入时刻：${this.fmt(tWrite)}`)
      this.log(`stat 返回 mtime：${this.fmt(st.modifiedTime)}`)
      const drift = Math.abs(st.modifiedTime - tStat)
      if (drift < 15000) {
        this.log(`▶ mtime ≈ 写入时刻（差 ${drift} ms）`, 'err')
        this.log('❗ 客户端无法指定 mtime，远端时间由服务器决定', 'err')
        this.log('❗ 结论：必须用「双端索引+内容哈希」，不能依赖 mtime', 'err')
      } else {
        this.log(`▶ mtime 与写入时刻相差 ${Math.round(drift / 1000)} 秒`, 'warn')
      }
      try {
        await cli.unlink(probe)
        this.log('探针文件已删除')
      } catch (e) {
        this.log(`请手工删除 ${probe}`, 'warn')
      }
    })
  }

  private async testAtomic(): Promise<void> {
    await this.guard('T5 原子写 / rename', async () => {
      const cli = this.requireClient()
      if (cli === null) {
        return
      }
      const base = `__atomic_${Date.now()}`
      const tmp = `${base}.tmp`
      const fin = `${base}.txt`
      const data: ArrayBuffer = new util.TextEncoder().encode('atomic-test').buffer as ArrayBuffer
      await cli.writeFile(tmp, data)
      this.log(`写入临时文件 ${tmp} 成功`)
      await cli.rename(tmp, fin)
      this.log(`rename → ${fin} 成功`)
      const data2: ArrayBuffer = new util.TextEncoder().encode('second-payload').buffer as ArrayBuffer
      try {
        await cli.writeFile(fin, data2)
        const st: SmbStat = await cli.stat(fin)
        this.log(`覆盖写：${st.size === data2.byteLength ? '成功' : '大小不符'}`, 'ok')
      } catch (e) {
        this.log(`覆盖写失败：${this.errText(e as BusinessError)}`, 'err')
      }
      try {
        const tmp2 = `${base}.tmp2`
        await cli.writeFile(tmp2, data)
        await cli.rename(tmp2, fin)
        this.log('rename 覆盖已存在目标：成功', 'ok')
      } catch (e) {
        this.log(`rename 覆盖失败（需先删后改名）：${this.errText(e as BusinessError)}`, 'warn')
      }
      try {
        await cli.unlink(fin)
        this.log('测试文件已清理')
      } catch (e) {
        this.log(`请手工删除 ${fin}`, 'warn')
      }
    })
  }

  private async testDirCapability(): Promise<void> {
    await this.guard('T6 目录能力探测', async () => {
      const ctx = getContext(this) as common.UIAbilityContext
      const p = new picker.DocumentViewPicker(ctx)
      const opts = new picker.DocumentSelectOptions()
      opts.maxSelectNumber = 1
      opts.selectMode = picker.DocumentSelectMode.FOLDER
      const uris: string[] = await p.select(opts)
      if (uris.length === 0) {
        this.log('未选择目录', 'warn')
        return
      }
      const uri = uris[0]
      this.log(`选中：${uri}`)

      // 尝试把 file://docs/storage/... 转成裸路径 /storage/...
      let realPath = uri
      if (uri.startsWith('file://docs')) {
        realPath = uri.substring('file://docs'.length)
      }
      this.log(`路径形式：${realPath}`)

      try {
        const st = fileIo.statSync(realPath)
        this.log(`stat(path) ✅ isDirectory=${st.isDirectory()} size=${st.size}`, 'ok')
      } catch (e) {
        this.log(`stat(path) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        const names = await fileIo.listFile(realPath)
        this.log(`listFile(path) ✅ 条目=${names.length}`, 'ok')
        names.slice(0, 10).forEach((n: string) => this.log(`   · ${n}`))
      } catch (e) {
        this.log(`listFile(path) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        const names = await fileIo.listFile(realPath, { recursion: true })
        this.log(`listFile(path,recursion) ✅ 条目=${names.length}`, 'ok')
        names.slice(0, 10).forEach((n: string) => this.log(`   · ${n}`))
      } catch (e) {
        this.log(`listFile(path,recursion) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        const w = fileIo.createWatcher(realPath, 0x2 | 0x100 | 0x200, (ev) => {
          this.log(`watch(path): ${ev.fileName} event=${ev.event}`, 'info')
        })
        w.start()
        this.log('createWatcher(path) ✅ 已启动（30 秒后自动停）', 'ok')
        setTimeout(() => {
          try {
            w.stop()
            this.log('watcher 已停止')
          } catch (e2) {
            this.log(`watcher.stop 失败 ${this.errText(e2 as BusinessError)}`, 'warn')
          }
        }, 30000)
      } catch (e) {
        this.log(`createWatcher(path) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        const st = fileIo.statSync(uri)
        this.log(`stat(uri) ✅ isDirectory=${st.isDirectory()} size=${st.size}`, 'ok')
      } catch (e) {
        this.log(`stat(uri) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        const f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY)
        this.log(`open(uri) ✅ fd=${f.fd}`, 'ok')
        fileIo.closeSync(f)
      } catch (e) {
        this.log(`open(uri) ❌ ${this.errText(e as BusinessError)}`, 'err')
      }

      try {
        await fileShare.persistPermission([{
          uri: uri,
          operationMode: fileShare.OperationMode.READ_MODE
        }])
        this.log('persistPermission(READ) ✅', 'ok')
      } catch (e) {
        this.log(`persistPermission ❌ ${this.errText(e as BusinessError)}`, 'err')
      }
    })
  }

  private fmt(ms: number): string {
    if (Number.isNaN(ms) || ms <= 0) {
      return '0'
    }
    const d = new Date(ms)
    if (Number.isNaN(d.getTime())) {
      return String(ms)
    }
    return `${d.getFullYear()}-${this.two(d.getMonth() + 1)}-${this.two(d.getDate())} ` +
      `${this.two(d.getHours())}:${this.two(d.getMinutes())}:${this.two(d.getSeconds())}`
  }

  build() {
    Column() {
      Row() {
        Text('SMB 能力探测').fontSize(20).fontWeight(FontWeight.Bold).layoutWeight(1)
        Text(this.busy ? '运行中…' : (this.connected ? '已连接' : '未连接'))
          .fontSize(12)
          .fontColor(this.busy ? '#FF8800' : (this.connected ? '#00AA00' : '#999'))
      }
      .width('100%')
      .padding({ bottom: 12 })

      Scroll() {
        Column() {
          Row() {
            Text('服务器').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.server }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.server = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('共享名').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.shareName }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.shareName = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('用户名').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.username }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.username = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('密码').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.password }).type(InputType.Password).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.password = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('域').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.domain }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.domain = v })
          }.width('100%').margin({ bottom: 8 })

          Row() {
            Text('起始目录').fontSize(14).width(90).fontColor('#666')
            TextInput({ text: this.testDir }).layoutWeight(1).fontSize(14)
              .onChange((v: string) => { this.testDir = v })
          }.width('100%').margin({ bottom: 8 })

          Divider().margin({ top: 8, bottom: 12 })

          Button('T1  连接 / 列目录').width('100%').height(40).fontSize(14)
            .backgroundColor('#0A59F7').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testConnect() })

          Button('T2  认证方式矩阵').width('100%').height(40).fontSize(14)
            .backgroundColor('#6A5ACD').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testAuthMatrix() })

          Button('T3  目录遍历性能').width('100%').height(40).fontSize(14)
            .backgroundColor('#00897B').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testPerf() })

          Button('T4  时间戳行为（关键）').width('100%').height(40).fontSize(14)
            .backgroundColor('#D32F2F').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testMtime() })

          Button('T5  原子写 / rename').width('100%').height(40).fontSize(14)
            .backgroundColor('#E65100').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testAtomic() })

          Button('T6  目录能力探测').width('100%').height(40).fontSize(14)
            .backgroundColor('#7B1FA2').enabled(!this.busy).margin({ bottom: 8 })
            .onClick(() => { this.testDirCapability() })

          Row() {
            Button('导出日志').layoutWeight(1).height(36).fontSize(13)
              .backgroundColor('#0A59F7').margin({ right: 8 })
              .onClick(() => { this.exportLogs() })
            Button('清空日志').layoutWeight(1).height(36).fontSize(13)
              .backgroundColor('#888').onClick(() => { this.clearLogs() })
          }.width('100%').margin({ top: 4, bottom: 12 })

          Column() {
            ForEach(this.logs, (item: LogLine, idx: number) => {
              Text(`[${item.time}] ${item.text}`)
                .fontSize(12)
                .fontFamily('monospace')
                .fontColor(item.level === 'err' ? '#D32F2F'
                  : item.level === 'ok' ? '#00AA00'
                    : item.level === 'warn' ? '#E65100' : '#333')
                .width('100%')
                .margin({ bottom: 3 })
            }, (item: LogLine, idx: number) => `${idx}_${item.time}_${item.text}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(10)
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
    .padding(16)
  }
}
