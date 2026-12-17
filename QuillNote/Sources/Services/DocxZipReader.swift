import Foundation
import Compression

/// 轻量 docx(zip) 读取器：用系统 Compression framework 解压 word/document.xml，
/// 零第三方依赖，兼容 iOS 16.6。支持 store(0) 与 deflate(8) 两种压缩方法。
enum DocxZipError: LocalizedError {
    case notFound
    case badZip
    case unsupported(Int)

    var errorDescription: String? {
        switch self {
        case .notFound: return "docx 内找不到正文（word/document.xml）"
        case .badZip: return "docx 文件损坏或不受支持"
        case .unsupported(let m): return "不支持的 docx 压缩方式：\(m)"
        }
    }
}

struct DocxZipReader {
    /// 从 docx(zip) 中读取指定条目（如 "word/document.xml"）的解压后字节。
    static func read(_ entry: String, in zipURL: URL) throws -> Data {
        let data = try Data(contentsOf: zipURL)
        let bytes = [UInt8](data)
        var i = 0
        while i + 30 <= bytes.count {
            guard read32(bytes, i) == 0x04034b50 else { // PK\x03\x04 local file header
                i += 1
                continue
            }
            let method = Int(read16(bytes, i + 8))
            let flags = Int(read16(bytes, i + 6))
            let compSize = Int(read32(bytes, i + 18))
            let nameLen = Int(read16(bytes, i + 26))
            let extraLen = Int(read16(bytes, i + 28))
            let nameStart = i + 30
            guard nameStart + nameLen + extraLen <= bytes.count else { throw DocxZipError.badZip }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            var dataStart = nameStart + nameLen + extraLen

            var size = compSize
            if flags & 0x08 != 0 || size == 0 {
                if let central = findInCentralDirectory(name, in: bytes) { size = central }
            }
            guard dataStart + size <= bytes.count else { throw DocxZipError.badZip }

            if name == entry {
                let compressed = Array(bytes[dataStart..<(dataStart + size)])
                switch method {
                case 0: return Data(compressed)
                case 8: return try inflate(compressed)
                default: throw DocxZipError.unsupported(method)
                }
            }
            dataStart += size
            i = dataStart
        }
        throw DocxZipError.notFound
    }

    /// 把整个 zip（epub/docx）解包到目标目录，保留内部路径结构。
    /// 复用与 read 相同的 local header 解析与 inflate 逻辑，支持 store(0)/deflate(8)。
    static func unzipAll(in zipURL: URL, to destDir: URL) throws {
        let data = try Data(contentsOf: zipURL)
        let bytes = [UInt8](data)
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        var i = 0
        while i + 30 <= bytes.count {
            guard read32(bytes, i) == 0x04034b50 else { i += 1; continue }
            let method = Int(read16(bytes, i + 8))
            let flags = Int(read16(bytes, i + 6))
            var compSize = Int(read32(bytes, i + 18))
            let nameLen = Int(read16(bytes, i + 26))
            let extraLen = Int(read16(bytes, i + 28))
            let nameStart = i + 30
            guard nameStart + nameLen + extraLen <= bytes.count else { throw DocxZipError.badZip }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            let dataStart = nameStart + nameLen + extraLen
            if flags & 0x08 != 0 || compSize == 0 {
                if let central = findInCentralDirectory(name, in: bytes) { compSize = central }
            }
            guard dataStart + compSize <= bytes.count else { throw DocxZipError.badZip }

            if !name.isEmpty && !name.hasSuffix("/") {
                // 防目录穿越：去掉任何 .. 路径段。
                let safe = name.split(separator: "/").filter { $0 != ".." && $0 != "." }.joined(separator: "/")
                if !safe.isEmpty {
                    let outURL = destDir.appendingPathComponent(safe)
                    try fm.createDirectory(at: outURL.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    let compressed = Array(bytes[dataStart..<(dataStart + compSize)])
                    let content: Data
                    switch method {
                    case 0: content = Data(compressed)
                    case 8: content = try inflate(compressed)
                    default: throw DocxZipError.unsupported(method)
                    }
                    try content.write(to: outURL, options: .atomic)
                }
            }
            i = dataStart + compSize
        }
    }

    private static func findInCentralDirectory(_ entry: String, in bytes: [UInt8]) -> Int? {
        var i = 0
        while i + 46 <= bytes.count {
            if read32(bytes, i) == 0x02014b50 { // PK\x01\x02
                let compSize = Int(read32(bytes, i + 20))
                let nameLen = Int(read16(bytes, i + 28))
                let extraLen = Int(read16(bytes, i + 30))
                let commentLen = Int(read16(bytes, i + 32))
                let nameStart = i + 46
                guard nameStart + nameLen <= bytes.count else { return nil }
                let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
                if name == entry { return compSize }
                i = nameStart + nameLen + extraLen + commentLen
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func read16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    private static func read32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    private static func inflate(_ data: [UInt8]) throws -> Data {
        let bufferSize = 1 << 14
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        let dest = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            compression_stream_destroy(stream)
            dest.deallocate()
            stream.deallocate()
        }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
            throw DocxZipError.badZip
        }
        stream.pointee.dst_ptr = dest
        stream.pointee.dst_size = bufferSize

        var output = Data()
        var status = COMPRESSION_STATUS_OK
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = data.count
            repeat {
                status = compression_stream_process(stream, 0)
                let produced = bufferSize - stream.pointee.dst_size
                if produced > 0 {
                    output.append(dest, count: produced)
                    stream.pointee.dst_ptr = dest
                    stream.pointee.dst_size = bufferSize
                }
            } while status == COMPRESSION_STATUS_OK && stream.pointee.src_size > 0
        }
        guard status == COMPRESSION_STATUS_END || status == COMPRESSION_STATUS_OK else {
            throw DocxZipError.badZip
        }
        return output
    }
}

/// docx document.xml 文本解析（配合解压后的 XML 使用）。
final class DocxTextParser: NSObject, XMLParserDelegate {
    private(set) var text = ""
    private var capture = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "w:t" { capture = true }
        if elementName == "w:p" && !text.isEmpty { text.append("\n") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capture { text.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "w:t" { capture = false }
    }

    static func parse(xml: Data) -> String {
        let p = DocxTextParser()
        let parser = XMLParser(data: xml)
        parser.delegate = p
        parser.parse()
        return p.text
    }
}
