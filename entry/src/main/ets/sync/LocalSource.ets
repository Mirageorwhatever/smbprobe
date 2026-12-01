import { fileIo } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { FileMeta, uriToPath, shouldSkipName, MAX_FILE_BYTES } from './Types'

/**
 * 本地源：**只读**。
 * 只提供 list/stat/read 三个能力，没有任何写方法——
 * 这是防止把临时文件写回被同步目录的架构级约束。
 */
export class LocalSource {
  private root: string = ''

  constructor(uri: string) {
    this.root = uriToPath(uri)
  }

  getRoot(): string {
    return this.root
  }

  joinPath(rel: string): string {
    if (rel.length === 0) {
      return this.root
    }
    return `${this.root}/${rel}`
  }

  /** 列一层目录（非递归）。返回子项元数据。 */
  listDir(rel: string): FileMeta[] {
    const dir = this.joinPath(rel)
    const names: string[] = fileIo.listFileSync(dir)
    const out: FileMeta[] = []
    for (const name of names) {
      const childRel = rel.length === 0 ? name : `${rel}/${name}`
      try {
        const st = fileIo.statSync(this.joinPath(childRel))
        out.push(new FileMeta(childRel, st.isDirectory(), st.size, st.mtime * 1000))
      } catch (e) {
        // 单个条目 stat 失败不影响整体扫描
      }
    }
    return out
  }

  /**
   * BFS 全量扫描，返回所有条目（目录与文件都包含）。
   * 跳过临时文件与系统垃圾（见 Types.shouldSkipName）。
   */
  scanAll(onDir: (rel: string, count: number) => void,
          onError: (rel: string, msg: string) => void): FileMeta[] {
    const all: FileMeta[] = []
    const queue: string[] = ['']
    while (queue.length > 0) {
      const rel = queue.shift() as string
      let children: FileMeta[] = []
      try {
        children = this.listDir(rel)
      } catch (e) {
        onError(rel, errText(e as BusinessError))
        continue
      }
      let kept = 0
      for (const c of children) {
        const baseName = c.relPath.substring(c.relPath.lastIndexOf('/') + 1)
        if (shouldSkipName(baseName)) {
          continue
        }
        kept++
        all.push(c)
        if (c.isDir) {
          queue.push(c.relPath)
        }
      }
      onDir(rel, kept)
    }
    return all
  }

  /** 整文件读取。超过 1 GiB 或不完整读取都会抛错。 */
  readFile(rel: string): ArrayBuffer {
    const p = this.joinPath(rel)
    const st = fileIo.statSync(p)
    if (st.size > MAX_FILE_BYTES) {
      throw new Error(`文件超过 1 GiB（${st.size} 字节）`)
    }
    const f = fileIo.openSync(p, fileIo.OpenMode.READ_ONLY)
    try {
      const buf = new ArrayBuffer(st.size)
      if (st.size === 0) {
        return buf
      }
      const n = fileIo.readSync(f.fd, buf)
      if (n !== st.size) {
        throw new Error(`读取不完整 ${n}/${st.size}`)
      }
      return buf
    } finally {
      fileIo.closeSync(f)
    }
  }

  /** 单个文件当前大小，用于稳定性判定 */
  sizeOf(rel: string): number {
    return fileIo.statSync(this.joinPath(rel)).size
  }

  /**
   * 只收集目录（不收集文件），用于建立 watcher。
   * maxDirs 是上限——inotify watch 数量有系统限制，超了要降级。
   */
  collectDirs(maxDirs: number): string[] {
    const queue: string[] = ['']
    const out: string[] = []
    while (queue.length > 0 && out.length < maxDirs) {
      const rel = queue.shift() as string
      out.push(rel)
      try {
        const children = this.listDir(rel)
        for (const c of children) {
          if (c.isDir) {
            queue.push(c.relPath)
          }
        }
      } catch (e) {
        // 单个目录读失败不影响其它
      }
    }
    return out
  }

  /**
   * 稳定性检查：间隔 ms 毫秒再 stat 一次，大小不变才认为已稳定。
   * 专门对付「同步盘正在写」的半成品文件。
   */
  async waitStable(rel: string, expectedSize: number, gapMs: number): Promise<boolean> {
    await sleep(gapMs)
    try {
      return this.sizeOf(rel) === expectedSize
    } catch (e) {
      return false
    }
  }
}

/** 简单延时 */
export function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms)
  })
}

/** 把异常转成一句人话 */
export function errText(e: BusinessError): string {
  if (e !== null && e !== undefined && e.message !== undefined) {
    return e.message
  }
  return JSON.stringify(e)
}
