import { SmbClient } from '@isaced/libsmb2-ohos'
import type { SmbClientOptions } from '@isaced/libsmb2-ohos'
import { BusinessError } from '@kit.BasicServicesKit'
import { errText } from './LocalSource'

/**
 * 远端汇（SMB）：**只写**。
 * 刻意不提供 removeRel() —— v1 没有"同步删除"语义。
 * putFile 内部的 unlink 只服务于"替换目标文件"这一写入流程。
 */
export class RemoteSink {
  private client: SmbClient | null = null
  private opts: SmbClientOptions
  private createdDirs: Set<string> = new Set<string>()

  constructor(opts: SmbClientOptions) {
    this.opts = opts
  }

  async connect(share: string): Promise<void> {
    this.client = new SmbClient(this.opts)
    await this.client.connectShare(share)
    this.createdDirs.clear()
  }

  private require(): SmbClient {
    if (this.client === null) {
      throw new Error('SMB 未连接')
    }
    return this.client
  }

  /** 探测一个路径是否存在（文件或目录） */
  async exists(rel: string): Promise<boolean> {
    if (rel.length === 0) {
      return true
    }
    try {
      await this.require().stat(rel)
      return true
    } catch (e) {
      return false
    }
  }

  /** 逐级建目录；已建过的跳过，避免重复调用 */
  async mkdirp(rel: string): Promise<void> {
    if (rel.length === 0) {
      return
    }
    const parts: string[] = rel.split('/')
    let cur = ''
    for (const p of parts) {
      if (p.length === 0) {
        continue
      }
      cur = cur.length === 0 ? p : `${cur}/${p}`
      if (this.createdDirs.has(cur)) {
        continue
      }
      try {
        await this.require().mkdir(cur)
      } catch (e) {
        // 目录已存在会抛错，忽略
      }
      this.createdDirs.add(cur)
    }
  }

  /**
   * 上传一个文件。
   * 序列：写临时文件 → 删目标 → 改名。
   * 因为远端 rename 不能覆盖已存在目标（探测结论 C2），删除是必需的。
   */
  async putFile(rel: string, data: ArrayBuffer): Promise<void> {
    const cli = this.require()
    const tmp = `${rel}__syncing`
    await cli.writeFile(tmp, data)
    try {
      await cli.unlink(rel)
    } catch (e) {
      // 目标不存在时 unlink 会失败，属于正常情况
    }
    await cli.rename(tmp, rel)
  }

  /** 清理失败的残留临时文件（尽力而为） */
  async cleanupTemp(rel: string): Promise<void> {
    try {
      await this.require().unlink(`${rel}__syncing`)
    } catch (e) {
      // 忽略
    }
  }

  /** 把临时文件提升为目标文件（崩溃恢复用） */
  async promoteTmp(rel: string): Promise<void> {
    await this.require().rename(`${rel}__syncing`, rel)
  }
}

export { errText, BusinessError }
