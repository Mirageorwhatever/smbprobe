import { fileIo } from '@kit.CoreFileKit'
import { common } from '@kit.AbilityKit'
import { SyncIndex, SyncRecord } from './Types'

/**
 * 索引存储（M1 用 JSON 文件，M2 计划换 relationalStore）。
 * 文件落在**应用沙箱**（ctx.filesDir），绝不写进被同步目录 —— 否则会造成同步回环。
 */
export class IndexStore {
  private file: string = ''
  private data: SyncIndex = new SyncIndex()
  private byPath: Map<string, SyncRecord> = new Map<string, SyncRecord>()

  constructor(ctx: common.UIAbilityContext) {
    this.file = `${ctx.filesDir}/sync-index.json`
    this.load()
  }

  get data_(): SyncIndex {
    return this.data
  }

  /** 已在索引里记录过、且大小未变的文件可以直接跳过 */
  lookup(rel: string): SyncRecord | null {
    const r = this.byPath.get(rel)
    return r === undefined ? null : r
  }

  upsert(rel: string, size: number, mtimeMs: number, hash: string): void {
    const existing = this.byPath.get(rel)
    if (existing !== undefined) {
      existing.size = size
      existing.mtimeMs = mtimeMs
      existing.hash = hash
      existing.syncedAt = Date.now()
      return
    }
    const rec = new SyncRecord(rel, size, mtimeMs, hash, Date.now())
    this.data.files.push(rec)
    this.byPath.set(rel, rec)
  }

  setContext(rootUri: string, server: string, share: string): void {
    this.data.rootUri = rootUri
    this.data.server = server
    this.data.share = share
  }

  markSynced(): void {
    this.data.lastSyncAt = Date.now()
  }

  /** 已在远端建好的目录 */
  hasDir(rel: string): boolean {
    return this.data.dirs.indexOf(rel) >= 0
  }

  addDir(rel: string): void {
    if (this.data.dirs.indexOf(rel) < 0) {
      this.data.dirs.push(rel)
    }
  }

  clear(): void {
    this.data.files = []
    this.data.dirs = []
    this.byPath.clear()
  }

  count(): number {
    return this.data.files.length
  }

  load(): void {
    this.data = new SyncIndex()
    this.byPath.clear()
    try {
      if (!fileIo.accessSync(this.file)) {
        return
      }
      const text = fileIo.readTextSync(this.file)
      if (text.length === 0) {
        return
      }
      const parsed = JSON.parse(text) as SyncIndex
      if (parsed === null || parsed === undefined) {
        return
      }
      this.data = parsed
      if (this.data.files === undefined || this.data.files === null) {
        this.data.files = []
      }
      if (this.data.dirs === undefined || this.data.dirs === null) {
        this.data.dirs = []
      }
      for (const r of this.data.files) {
        // 兼容旧版索引（没有 mtimeMs / hash 字段）
        if (r.hash === undefined || r.hash === null) {
          r.hash = ''
        }
        if (r.mtimeMs === undefined || r.mtimeMs === null) {
          r.mtimeMs = 0
        }
        this.byPath.set(r.relPath, r)
      }
    } catch (e) {
      this.data = new SyncIndex()
      this.byPath.clear()
    }
  }

  save(): void {
    try {
      const text = JSON.stringify(this.data)
      const tmp = `${this.file}.tmp`
      const f = fileIo.openSync(tmp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      try {
        fileIo.writeSync(f.fd, text)
      } finally {
        fileIo.closeSync(f)
      }
      try {
        fileIo.unlinkSync(this.file)
      } catch (e) {
        // 目标不存在
      }
      fileIo.renameSync(tmp, this.file)
    } catch (e) {
      // 索引写失败不阻断同步，下次重扫即可
    }
  }
}
