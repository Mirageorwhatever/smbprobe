import { cryptoFramework } from '@kit.CryptoArchitectureKit'

/** 字节数组转小写十六进制 */
function toHex(bytes: Uint8Array): string {
  let s = ''
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i]
    const h = b.toString(16)
    s += h.length === 1 ? `0${h}` : h
  }
  return s
}

/**
 * 计算 SHA-256。
 * 用于内容比对——因为远端 mtime 不可控（探测结论 C1），只能靠内容判断。
 */
export async function sha256(data: ArrayBuffer): Promise<string> {
  const md = cryptoFramework.createMd('SHA256')
  const blob: cryptoFramework.DataBlob = { data: new Uint8Array(data) }
  await md.update(blob)
  const out: cryptoFramework.DataBlob = await md.digest()
  return toHex(out.data)
}

/** 只取前 8 位用于日志展示 */
export function shortHash(h: string): string {
  return h.length > 8 ? h.substring(0, 8) : h
}
