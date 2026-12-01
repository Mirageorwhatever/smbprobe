import type { SmbClientOptions } from '@isaced/libsmb2-ohos'
import { BusinessError } from '@kit.BasicServicesKit'
import { LocalSource, errText } from './LocalSource'
import { RemoteSink } from './RemoteSink'
import { IndexStore } from './IndexStore'
import { sha256, shortHash } from './Hash'
import { OpsJournal } from './OpsJournal'
import { FileMeta, SyncStats, MAX_FILE_BYTES } from './Types'

/** 一次同步的输入参数 */
export class SyncConfig {
  server: string = ''
  share: string = ''
  username: string = ''
  password: string = ''
  domain: string = ''
  localUri: string = ''
  /** 远端子目录前缀；为空表示直接写共享根目录（危险，测试时请务必填写） */
  remoteRoot: string = ''
  /** 每个文件读取后等待的稳定间隔；0 表示不等待 */
  stabilityGapMs: number = 0
}

/**
 * 同步引擎：扫描 → 算差异 → 串行上传。
 * 不依赖任何 UI 类型，日志与进度通过回调输出。
 */
export class SyncEngine {
  private store: IndexStore
  private journal: OpsJournal
  private logFn: (text: string, level: string) => void
  private progressFn: (done: number, total: number, current: string) => void
  private aborted: boolean = false

  constructor(store: IndexStore,
              journal: OpsJournal,
              logFn: (text: string, level: string) => void,
              progressFn: (done: number, total: number, current: string) => void) {
    this.store = store
    this.journal = journal
    this.logFn = logFn
    this.progressFn = progressFn
  }

  abort(): void {
    this.aborted = true
  }

  private log(text: string, level: string = 'info'): void {
    this.logFn(text, level)
  }

  /** 拼接远端路径：前缀 + 相对路径 */
  private rp(prefix: string, rel: string): string {
    if (prefix.length === 0) {
      return rel
    }
    return `${prefix}/${rel}`
  }

  /**
   * 崩溃恢复：处理日志里「有开始、没有结束」的写操作。
   *  - 临时文件在、目标不在 → 删除已完成但改名没完成 → 把临时文件提升为目标
   *  - 临时文件与目标都在   → 保守保留目标，删掉临时文件
   *  - 都不在              → 无残留，忽略
   */
  private async recover(sink: RemoteSink, prefix: string): Promise<void> {
    const pending = this.journal.pending()
    if (pending.length === 0) {
      return
    }
    this.log(`检测到 ${pending.length} 条未完成的写操作，开始恢复`, 'warn')
    for (const rel of pending) {
      const target = this.rp(prefix, rel)
      try {
        const hasTmp = await sink.exists(`${target}__syncing`)
        const hasTarget = await sink.exists(target)
        if (hasTmp && !hasTarget) {
          await sink.promoteTmp(target)
          this.log(`恢复：${rel} 已用临时文件补全`, 'ok')
        } else if (hasTmp && hasTarget) {
          await sink.cleanupTemp(target)
          this.log(`恢复：${rel} 目标已存在，清理临时文件`)
        } else {
          this.log(`恢复：${rel} 无残留，忽略`)
        }
      } catch (err) {
        this.log(`恢复 ${rel} 失败：${errText(err as BusinessError)}`, 'err')
      }
    }
  }

  async run(cfg: SyncConfig): Promise<SyncStats> {
    this.aborted = false
    const stats = new SyncStats()

    if (cfg.localUri.length === 0) {
      throw new Error('未选择本地目录')
    }
    if (cfg.server.length === 0 || cfg.share.length === 0) {
      throw new Error('服务器与共享名不能为空')
    }

    // 容错：共享名里如果带了路径（形如「共享/子目录」），自动拆成 共享 + 远端目录
    let shareName = cfg.share.trim()
    let remotePrefix = cfg.remoteRoot.trim()
    if (shareName.indexOf('/') >= 0) {
      const idx = shareName.indexOf('/')
      const rest = shareName.substring(idx + 1)
      shareName = shareName.substring(0, idx)
      this.log(`共享名里带了路径，已自动拆分：共享=${shareName}，子目录=${rest}`, 'warn')
      if (remotePrefix.length === 0) {
        remotePrefix = rest
      } else {
        remotePrefix = `${rest}/${remotePrefix}`
      }
    }

    const local = new LocalSource(cfg.localUri)
    this.log(`本地根目录：${local.getRoot()}`)

    // ---------- Step 1 扫描 ----------
    let dirCount = 0
    const entries: FileMeta[] = local.scanAll((rel: string, count: number) => {
      dirCount++
      if (dirCount % 20 === 0) {
        this.log(`扫描中… 已进入 ${dirCount} 个目录`)
      }
    }, (rel: string, msg: string) => {
      this.log(`扫描失败 [${rel.length === 0 ? '/' : rel}]：${msg}`, 'err')
    })
    stats.scanned = entries.length
    let fileCount = 0
    for (const e of entries) {
      if (!e.isDir) {
        fileCount++
      }
    }
    this.log(`扫描完成：${entries.length} 个条目（${fileCount} 个文件，${entries.length - fileCount} 个目录）`, 'ok')

    // ---------- 省电早退：无变更就不连 SMB ----------
    // 建立 SMB 连接是整套流程里最耗电的动作（唤醒 WiFi 射频 + 握手 + 认证）。
    // 只要所有文件都在"快路径命中"状态、且没有未完成的写操作，就完全不需要联网。
    let pendingFiles = 0
    for (const e of entries) {
      if (e.isDir) {
        continue
      }
      const r = this.store.lookup(e.relPath)
      const fastHit = r !== null && r.size === e.size && r.mtimeMs === e.mtimeMs && r.hash.length > 0
      if (!fastHit) {
        pendingFiles++
      }
    }
    const journalPending = this.journal.pending().length
    if (pendingFiles === 0 && journalPending === 0) {
      stats.skipped = fileCount
      this.log(`无变更（${fileCount} 个文件全部未变），跳过 SMB 连接以省电`, 'ok')
      this.store.markSynced()
      this.store.save()
      return stats
    }
    this.log(`待检查文件 ${pendingFiles} 个${journalPending > 0 ? `，未完成写操作 ${journalPending} 条` : ''}`)

    // ---------- Step 2 连接 SMB ----------
    const opts: SmbClientOptions = {
      server: cfg.server,
      share: shareName,
      timeoutSeconds: 30
    }
    if (cfg.username.length > 0) {
      opts.username = cfg.username
    }
    if (cfg.password.length > 0) {
      opts.password = cfg.password
    }
    if (cfg.domain.length > 0) {
      opts.domain = cfg.domain
    }
    const sink = new RemoteSink(opts)
    this.log(`连接 SMB ${cfg.server}/${shareName} …`)
    await sink.connect(shareName)
    this.log('SMB 已连接', 'ok')

    // 远端子目录前缀：把同步结果收拢到一个目录里，避免污染共享根
    let prefix = remotePrefix
    while (prefix.startsWith('/')) {
      prefix = prefix.substring(1)
    }
    while (prefix.endsWith('/')) {
      prefix = prefix.substring(0, prefix.length - 1)
    }
    if (prefix.length === 0) {
      this.log('⚠ 未指定远端子目录，文件将直接写入共享根目录（同名会被覆盖）', 'warn')
    } else {
      this.log(`远端目标目录：${prefix}`)
      await sink.mkdirp(prefix)
    }

    this.store.setContext(cfg.localUri, cfg.server, cfg.share)

    // ---------- 崩溃恢复：处理上次没走完的写操作 ----------
    await this.recover(sink, prefix)
    this.journal.clear()

    // ---------- Step 3 建目录（空目录也要传） ----------
    let madeDirs = 0
    let knownDirs = 0
    for (const e of entries) {
      if (!e.isDir) {
        continue
      }
      const remoteDir = this.rp(prefix, e.relPath)
      if (this.store.hasDir(remoteDir)) {
        knownDirs++
        continue
      }
      try {
        await sink.mkdirp(remoteDir)
        this.store.addDir(remoteDir)
        madeDirs++
      } catch (err) {
        this.log(`建目录失败 ${e.relPath}：${errText(err as BusinessError)}`, 'warn')
      }
    }
    this.log(`目录处理完成：新建 ${madeDirs} 个，已在索引中 ${knownDirs} 个`)

    // ---------- Step 4 上传 ----------
    let done = 0
    for (const e of entries) {
      if (this.aborted) {
        this.log('已请求中止，停止上传', 'warn')
        break
      }
      if (e.isDir) {
        continue
      }
      done++
      this.progressFn(done, fileCount, e.relPath)

      if (e.size > MAX_FILE_BYTES) {
        this.log(`跳过 ${e.relPath}：超过 1 GiB`, 'warn')
        stats.failed++
        continue
      }

      // 0 字节：很可能是文件刚创建还没写入内容，也可能是库写空文件失败
      if (e.size === 0) {
        this.log(`暂缓 ${e.relPath}：当前 0 字节（文件可能正在创建）`, 'warn')
        stats.skipped++
        continue
      }

      const rec = this.store.lookup(e.relPath)
      // 快路径：大小 + 本地 mtime 都未变，且已有哈希 → 直接跳过，连读都不用。
      // 本地 mtime 是可信的（不可信的只是远端 mtime），用它做变更提示不会漏变更。
      if (rec !== null && rec.size === e.size && rec.mtimeMs === e.mtimeMs && rec.hash.length > 0) {
        stats.skipped++
        continue
      }

      try {
        // 稳定性：读取前再确认一次大小（对付正在写的半成品）
        const nowSize = local.sizeOf(e.relPath)
        if (nowSize !== e.size) {
          this.log(`跳过 ${e.relPath}：扫描后大小变化（${e.size} → ${nowSize}），本轮不稳定`, 'warn')
          stats.skipped++
          continue
        }

        const data = local.readFile(e.relPath)
        if (data.byteLength !== e.size) {
          this.log(`跳过 ${e.relPath}：读取长度 ${data.byteLength} ≠ ${e.size}`, 'warn')
          stats.skipped++
          continue
        }

        const digest = await sha256(data)

        // 慢路径：已经读了、也算了哈希，但内容其实没变（只是 mtime 变了）→ 不上传
        if (rec !== null && rec.hash.length > 0 && rec.hash === digest) {
          this.store.upsert(e.relPath, e.size, e.mtimeMs, digest)
          stats.skipped++
          stats.unchanged++
          this.log(`= ${e.relPath}  内容未变（${shortHash(digest)}），跳过上传`)
          continue
        }

        const parent = e.relPath.lastIndexOf('/')
        if (parent > 0) {
          await sink.mkdirp(this.rp(prefix, e.relPath.substring(0, parent)))
        }
        this.journal.start(e.relPath)
        await sink.putFile(this.rp(prefix, e.relPath), data)
        this.journal.commit(e.relPath)
        this.store.upsert(e.relPath, e.size, e.mtimeMs, digest)
        stats.uploaded++
        stats.bytes += e.size
        this.log(`↑ ${e.relPath}  ${e.size} B  ${shortHash(digest)}`, 'ok')
      } catch (err) {
        stats.failed++
        this.journal.fail(e.relPath)
        this.log(`✗ ${e.relPath}：${errText(err as BusinessError)}`, 'err')
        await sink.cleanupTemp(this.rp(prefix, e.relPath))
      }
    }

    // ---------- Step 5 提交 ----------
    this.store.markSynced()
    this.store.save()
    this.journal.clear()
    this.progressFn(fileCount, fileCount, '')
    this.log(`同步结束：上传 ${stats.uploaded}，内容未变 ${stats.unchanged}，跳过 ${stats.skipped}，失败 ${stats.failed}，共 ${Math.round(stats.bytes / 1024)} KB`,
      stats.failed > 0 ? 'warn' : 'ok')
    return stats
  }
}
