// EPUB 容器（ZIP）读取：纯 JS 解包，不依赖 WebView 的 DecompressionStream。
//
// 原实现用 zip.js：它默认走原生 `new DecompressionStream('deflate-raw')`，
// 而 'deflate-raw' 要到 Chromium 103 才支持。鸿蒙/HarmonyOS 与部分老版
// Android System WebView 的内核低于该版本时，open(book) 会直接抛
// 「unsupported format: deflate-raw」，表现为「书籍解析失败，文件可能已损坏」。
//
// 这里只做 EPUB 需要的最小 ZIP 读取：解析中央目录，按需解压单个条目。
// 解压复用已随项目分发的 fflate（MIT）：它的 unzlibSync 只跳过 2 字节头与
// 4 字节校验尾、不校验 adler32，因此把 ZIP 的裸 deflate 流补一个 zlib 头
// 再交给它即可，无需额外引入依赖。

import { unzlibSync } from './foliate-js/vendor/fflate.js'

const SIG_EOCD = 0x06054b50
const SIG_ZIP64_EOCD = 0x06064b50
const SIG_ZIP64_LOCATOR = 0x07064b50
const SIG_CENTRAL = 0x02014b50
const SIG_LOCAL = 0x04034b50
const FLAG_ENCRYPTED = 0x0001
const METHOD_STORED = 0
const METHOD_DEFLATE = 8

const utf8 = new TextDecoder('utf-8')

function decodeName(bytes) {
  const name = utf8.decode(bytes)
  // 极旧的中文压缩包文件名可能是 GBK 且没有 UTF-8 标志位。
  if (name.includes('\uFFFD')) {
    try {
      return new TextDecoder('gbk').decode(bytes)
    } catch (e) {
      return name
    }
  }
  return name
}

function readAllBytes(file) {
  if (typeof file.arrayBuffer === 'function') {
    return file.arrayBuffer().then(buffer => new Uint8Array(buffer))
  }
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(new Uint8Array(reader.result))
    reader.onerror = () => reject(reader.error || new Error('读取书籍文件失败'))
    reader.readAsArrayBuffer(file)
  })
}

function findEndOfCentralDirectory(view, total) {
  const stop = Math.max(0, total - 0xffff - 22)
  for (let pos = total - 22; pos >= stop; pos--) {
    if (view.getUint32(pos, true) === SIG_EOCD) return pos
  }
  return -1
}

function parseCentralDirectory(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  const total = bytes.length
  const eocd = findEndOfCentralDirectory(view, total)
  if (eocd < 0) throw new Error('EPUB 缺少 ZIP 目录，文件可能被截断')

  let count = view.getUint16(eocd + 10, true)
  let offset = view.getUint32(eocd + 16, true)
  if (count === 0xffff || offset === 0xffffffff) {
    const locator = eocd - 20
    if (locator >= 0 && view.getUint32(locator, true) === SIG_ZIP64_LOCATOR) {
      const zip64 = view.getUint32(locator + 8, true)
        + view.getUint32(locator + 12, true) * 0x100000000
      if (zip64 + 56 <= total && view.getUint32(zip64, true) === SIG_ZIP64_EOCD) {
        count = view.getUint32(zip64 + 32, true)
          + view.getUint32(zip64 + 36, true) * 0x100000000
        offset = view.getUint32(zip64 + 48, true)
          + view.getUint32(zip64 + 52, true) * 0x100000000
      }
    }
  }
  if (!(offset < total)) throw new Error('EPUB ZIP 目录偏移非法')

  const entries = new Map()
  let pos = offset
  for (let i = 0; i < count && pos + 46 <= total; i++) {
    if (view.getUint32(pos, true) !== SIG_CENTRAL) break
    const flags = view.getUint16(pos + 8, true)
    const method = view.getUint16(pos + 10, true)
    let compressedSize = view.getUint32(pos + 20, true)
    let size = view.getUint32(pos + 24, true)
    const nameLength = view.getUint16(pos + 28, true)
    const extraLength = view.getUint16(pos + 30, true)
    const commentLength = view.getUint16(pos + 32, true)
    let localOffset = view.getUint32(pos + 42, true)
    const name = decodeName(bytes.subarray(pos + 46, pos + 46 + nameLength))

    // ZIP64 扩展字段：32 位字段溢出时真实值按顺序放在这里。
    let extra = pos + 46 + nameLength
    const extraEnd = extra + extraLength
    while (extra + 4 <= extraEnd) {
      const id = view.getUint16(extra, true)
      const length = view.getUint16(extra + 2, true)
      if (id === 0x0001) {
        let cursor = extra + 4
        const limit = cursor + length
        const read64 = () => {
          if (cursor + 8 > limit) return null
          const value = view.getUint32(cursor, true)
            + view.getUint32(cursor + 4, true) * 0x100000000
          cursor += 8
          return value
        }
        if (size === 0xffffffff) size = read64() ?? size
        if (compressedSize === 0xffffffff) compressedSize = read64() ?? compressedSize
        if (localOffset === 0xffffffff) localOffset = read64() ?? localOffset
      }
      extra += 4 + length
    }

    if (!name.endsWith('/')) {
      entries.set(name, { name, flags, method, size, compressedSize, localOffset })
    }
    pos += 46 + nameLength + extraLength + commentLength
  }
  if (!entries.size) throw new Error('EPUB 内没有任何文件')
  return { view, entries }
}

function entryBytes(parsed, bytes, entry) {
  const { view } = parsed
  const pos = entry.localOffset
  if (pos + 30 > bytes.length || view.getUint32(pos, true) !== SIG_LOCAL) {
    throw new Error('EPUB 内文件损坏：' + entry.name)
  }
  if (entry.flags & FLAG_ENCRYPTED) {
    throw new Error('EPUB 内文件已加密：' + entry.name)
  }
  const start = pos + 30 + view.getUint16(pos + 26, true) + view.getUint16(pos + 28, true)
  const raw = bytes.subarray(start, Math.min(bytes.length, start + entry.compressedSize))
  if (entry.method === METHOD_STORED) return raw
  if (entry.method === METHOD_DEFLATE) return inflateRaw(raw)
  throw new Error('不支持的 ZIP 压缩方式（' + entry.method + '）：' + entry.name)
}

// ZIP 的 deflate 流没有 zlib 头尾；补一个 0x78 0x01 头与 4 字节尾，
// unzlibSync 会自行跳过这两段（不校验 adler32），等价于裸 deflate 解压。
function inflateRaw(raw) {
  const wrapped = new Uint8Array(raw.length + 6)
  wrapped[0] = 0x78
  wrapped[1] = 0x01
  wrapped.set(raw, 2)
  return unzlibSync(wrapped)
}

export async function openZip(file) {
  const bytes = await readAllBytes(file)
  const parsed = parseCentralDirectory(bytes)
  const entries = []
  for (const entry of parsed.entries.values()) {
    entries.push({ filename: entry.name, uncompressedSize: entry.size })
  }

  const lookup = name => {
    if (typeof name !== 'string') return null
    const direct = parsed.entries.get(name)
    if (direct) return direct
    // OPF 里的 href 可能被转义；按解码后的路径再找一次。
    for (const decode of [decodeURI, decodeURIComponent]) {
      try {
        const found = parsed.entries.get(decode(name))
        if (found) return found
      } catch (e) { /* 非法转义序列：忽略 */ }
    }
    return null
  }

  const read = name => {
    const entry = lookup(name)
    return entry ? entryBytes(parsed, bytes, entry) : null
  }

  return {
    entries,
    loadText: name => {
      const data = read(name)
      return data ? utf8.decode(data) : null
    },
    loadBlob: (name, type) => {
      const data = read(name)
      return data ? new Blob([data], { type: type || '' }) : null
    },
    getSize: name => lookup(name)?.size ?? 0,
  }
}
