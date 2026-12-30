import Foundation
import JustNowCore

struct SourceFolder: Hashable {
    let url: URL
    let label: String
}

struct RecentFile: Identifiable, Equatable {
    let url: URL
    let source: String
    let age: String
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

struct ScanResult {
    var files: [RecentFile] = []
    var failures: [URL] = []
}

/// Synchronous and independent of AppKit. Call these functions on a worker.
enum Core {
    private static func take(_ address: UnsafeMutablePointer<CChar>?) -> String? {
        guard let address else { return nil }
        defer { jn_string_free(address) }
        return String(validatingUTF8: address)
    }

    static func scan(_ sources: [SourceFolder]) -> ScanResult {
        guard let handle = jn_recent_new() else {
            return ScanResult(failures: sources.map(\.url))
        }
        defer { jn_recent_free(handle) }
        var result = ScanResult()
        for source in sources {
            // This is the only call that enumerates a directory.
            guard source.url.isFileURL,
                jn_recent_add(handle, source.url.path, source.label) != 0
            else {
                result.failures.append(source.url)
                continue
            }
        }
        for index in 0..<jn_recent_count(handle) {
            guard let path = take(jn_recent_path(handle, index)),
                let source = take(jn_recent_label(handle, index)),
                let age = take(jn_recent_age(handle, index))
            else { continue }
            result.files.append(
                RecentFile(
                    url: URL(fileURLWithPath: path, isDirectory: false),
                    source: source, age: age))
        }
        return result
    }

    static let maxPixels = Int(jn_max_pixels())

    static func canEncode(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= maxPixels / height
    }

    static func saveRGBA(_ bytes: [UInt8], width: Int, height: Int) -> URL? {
        guard canEncode(width: width, height: height),
            bytes.count == width * height * 4
        else { return nil }
        let output = bytes.withUnsafeBufferPointer {
            take(jn_save_premultiplied_rgba(UInt32(width), UInt32(height), $0.baseAddress, $0.count))
        }
        return output.map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    static func cleanExpiredImages() { jn_cleanup() }
}
