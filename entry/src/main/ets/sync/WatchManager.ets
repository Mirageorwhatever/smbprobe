import { fileIo } from '@kit.CoreFileKit'

/**
 * 目录变更监听管理。
 *
 * 重要事实：`fs.createWatcher` **不递归**，一个 watcher 只管一个目录。
 * 所以必须为每个子目录各建一个，并做数量上限保护（inotify watch 有系统上限）。
 *
 * 只订阅 MODIFY / CREATE / DELETE，不订阅 ACCESS —— 避免自己读文件时误触发。
 */
export class WatchManager {
  private list: fileIo.Watcher[] = []
  private closed: boolean = false
  private handler: ((fileName: string, event: number) => void) | null = null

  /** 监听的事件位：IN_MODIFY(0x2) | IN_CREATE(0x100) | IN_DELETE(0x200) */
  private static readonly EVENTS: number = 0x2 | 0x100 | 0x200

  /** 由当前活跃页面注册事件处理器；页面销毁时应置 null，但不要停 watcher */
  setHandler(h: ((fileName: string, event: number) => void) | null): void {
    this.handler = h
  }

  /**
   * 为一批绝对目录路径建立监听。
   * 返回成功建立的数量。
   */
  start(dirs: string[], onEvent: (fileName: string, event: number) => void): number {
    this.stop()
    this.closed = false
    this.handler = onEvent
    let ok = 0
    for (const d of dirs) {
      try {
        const w = fileIo.createWatcher(d, WatchManager.EVENTS, (ev) => {
          if (!this.closed && this.handler !== null) {
            this.handler(ev.fileName, ev.event)
          }
        })
        w.start()
        this.list.push(w)
        ok++
      } catch (e) {
        // 单个目录失败不影响其它
      }
    }
    return ok
  }

  stop(): void {
    this.closed = true
    for (const w of this.list) {
      try {
        w.stop()
      } catch (e) {
        // 忽略
      }
    }
    this.list = []
  }

  get count(): number {
    return this.list.length
  }
}

/**
 * 应用级单例。
 * 关键：watcher 的生命周期必须跟 Ability 走，不能跟页面走——
 * 否则页面一销毁（切后台就可能发生）监听就全停了。
 */
export const watchManager: WatchManager = new WatchManager()
