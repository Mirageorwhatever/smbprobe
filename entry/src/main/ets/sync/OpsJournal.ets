import { fileIo } from '@kit.CoreFileKit'
import { common } from '@kit.AbilityKit'

/**
 * 写入操作日志（write-ahead journal）。
 * 每个写操作前先记一条 S(开始)，完成后记 C(提交) 或 E(失败)。
 * 进程在中间被杀时，下次启动能从「有 S 无 C/E」的记录里找出可疑项并收敛。
 *
 * 采用追加写（append），每条记录不重写整个文件，成本是常数级。
 */
export class OpsJournal {
  private file: string = ''

  constructor(ctx: common.UIAbilityContext) {
    this.file = `${ctx.filesDir}/ops.log`
  }

  private append(kind: string, rel: string): void {
    try {
      const line = `${kind}\t${rel}\n`
      const f = fileIo.openSync(this.file,
        fileIo.OpenMode.APPEND | fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY)
      try {
        fileIo.writeSync(f.fd, line)
      } finally {
        fileIo.closeSync(f)
      }
    } catch (e) {
      // 日志写失败不阻断同步
    }
  }

  start(rel: string): void {
    this.append('S', rel)
  }

  commit(rel: string): void {
    this.append('C', rel)
  }

  fail(rel: string): void {
    this.append('E', rel)
  }

  /** 有开始、没有结束的记录（去重，保持首次出现的顺序） */
  pending(): string[] {
    const started: string[] = []
    const finished: Set<string> = new Set<string>()
    try {
      if (!fileIo.accessSync(this.file)) {
        return []
      }
      const text = fileIo.readTextSync(this.file)
      const lines: string[] = text.split('\n')
      for (const raw of lines) {
        const t = raw.trim()
        if (t.length === 0) {
          continue
        }
        const idx = t.indexOf('\t')
        if (idx <= 0) {
          continue
        }
        const kind = t.substring(0, idx)
        const rel = t.substring(idx + 1)
        if (kind === 'S') {
          if (started.indexOf(rel) < 0) {
            started.push(rel)
          }
        } else {
          finished.add(rel)
        }
      }
    } catch (e) {
      return []
    }
    const out: string[] = []
    for (const r of started) {
      if (!finished.has(r)) {
        out.push(r)
      }
    }
    return out
  }

  clear(): void {
    try {
      if (fileIo.accessSync(this.file)) {
        fileIo.unlinkSync(this.file)
      }
    } catch (e) {
      // 忽略
    }
  }
}
