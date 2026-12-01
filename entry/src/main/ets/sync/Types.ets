/**
 * 同步模块的公共类型与工具。
 */

/** 一个条目的元数据（本地或远端统一表示） */
export class FileMeta {
  relPath: string = ''
  isDir: boolean = false
  size: number = 0
  mtimeMs: number = 0

  constructor(relPath: string, isDir: boolean, size: number, mtimeMs: number) {
    this.relPath = relPath
    this.isDir = isDir
    this.size = size
    this.mtimeMs = mtimeMs
  }
}

/** 索引里记录的一条已同步文件 */
export class SyncRecord {
  relPath: string = ''
  size: number = 0
  /** 本地 mtime（毫秒）。本地 mtime 可信，可作为变更提示；远端 mtime 不可信 */
  mtimeMs: number = 0
  /** 内容 SHA-256；空串表示尚未计算 */
  hash: string = ''
  syncedAt: number = 0

  constructor(relPath: string, size: number, mtimeMs: number, hash: string, syncedAt: number) {
    this.relPath = relPath
    this.size = size
    this.mtimeMs = mtimeMs
    this.hash = hash
    this.syncedAt = syncedAt
  }
}

/** 持久化索引（M1 用 JSON，M2 换 RDB） */
export class SyncIndex {
  rootUri: string = ''
  server: string = ''
  share: string = ''
  lastSyncAt: number = 0
  files: SyncRecord[] = []
  /** 已在远端建好的目录（相对路径），避免每轮重复 mkdir */
  dirs: string[] = []
}

/** 一次同步的统计 */
export class SyncStats {
  scanned: number = 0
  uploaded: number = 0
  skipped: number = 0
  /** 读了文件、算了哈希，但内容与索引一致，因此没有上传 */
  unchanged: number = 0
  failed: number = 0
  bytes: number = 0
}

/** 单文件上限：HAR 的 writeFile/readFile 上限 1 GiB */
export const MAX_FILE_BYTES: number = 1024 * 1024 * 1024

/**
 * 把 picker 返回的 URI 转成 fs 可用的裸路径。
 * 不硬编码 'file://docs'：authority 可能变化（外部存储 / SD 卡）。
 * 注意：URI 对非 ASCII 字符做了百分号编码（如「教辅书」→ %E6%95%99...），必须解码，
 * 否则 listFile 会拿着编码串当目录名去找，返回空。
 */
export function uriToPath(uri: string): string {
  let raw = uri
  const i = uri.indexOf('/storage')
  if (i >= 0) {
    raw = uri.substring(i)
  } else {
    const j = uri.indexOf('/mnt')
    if (j >= 0) {
      raw = uri.substring(j)
    }
  }
  return safeDecode(raw)
}

function safeDecode(s: string): string {
  if (s.indexOf('%') < 0) {
    return s
  }
  try {
    return decodeURIComponent(s)
  } catch (e) {
    return s
  }
}

/** 需要跳过的文件名/后缀（同步盘临时文件、系统垃圾） */
const SKIP_EXACT: string[] = ['Thumbs.db', '.DS_Store', 'desktop.ini']
const SKIP_SUFFIX: string[] = ['.smbsync-tmp', '.smbsync-part', '.tmp', '.part', '.crdownload']

export function shouldSkipName(name: string): boolean {
  if (name.length === 0) {
    return true
  }
  if (SKIP_EXACT.indexOf(name) >= 0) {
    return true
  }
  if (name.startsWith('~$')) {
    return true
  }
  const lower = name.toLowerCase()
  for (const s of SKIP_SUFFIX) {
    if (lower.endsWith(s)) {
      return true
    }
  }
  return false
}
