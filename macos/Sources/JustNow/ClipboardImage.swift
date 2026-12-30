import AppKit
import CoreGraphics
import CryptoKit
import ImageIO

enum ClipboardImage {
    enum Failure: String, Error {
        case empty = "剪贴板里没有 PNG 或 TIFF 图片"
        case changed = "剪贴板已更新，请重新点选"
        case large = "图片过大，请使用 4000 万像素以内的图片"
        case invalid = "图片无法解码，请重新截图"
        case write = "临时图片写入失败，请检查剩余空间"
    }

    /// Capture the user's choice on the press, without waiting for another
    /// application to render promised pixels before AppKit gets the event.
    struct Request {
        private let name: NSPasteboard.Name
        private let version: Int
        private let type: NSPasteboard.PasteboardType

        @MainActor init(from board: NSPasteboard = .general) throws {
            name = board.name
            version = board.changeCount
            guard let format = board.availableType(from: [.png, .tiff]) else { throw Failure.empty }
            guard board.changeCount == version else { throw Failure.changed }
            type = format
        }

        func read() throws -> Data {
            let board = NSPasteboard(name: name)
            guard board.changeCount == version else { throw Failure.changed }
            let data = board.data(forType: type)
            guard board.changeCount == version else { throw Failure.changed }
            guard let data, !data.isEmpty else { throw Failure.empty }
            return data
        }
    }

    /// Decode only after checking the declared dimensions. Rendering and PNG
    /// compression take place off the main thread.
    static func encode(_ data: Data) throws -> URL {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
            let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = (meta[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let h = (meta[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { throw Failure.invalid }
        guard Core.canEncode(width: w, height: h) else { throw Failure.large }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
            image.width == w, image.height == h,
            let color = CGColorSpace(name: CGColorSpace.sRGB)
        else { throw Failure.invalid }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let rendered = pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h,
                    bitsPerComponent: 8, bytesPerRow: w * 4, space: color,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { throw Failure.invalid }
        guard let url = Core.saveRGBA(pixels, width: w, height: h) else { throw Failure.write }
        return url
    }
}

/// The chooser and the standalone preview share one serial encoder. Keep only
/// the last input digest and the identity of our output, never the pasteboard.
final class ClipboardImageStore {
    private let worker = DispatchQueue(label: "app.justnow.image", qos: .userInitiated)
    private var last: (digest: SHA256.Digest, url: URL, stamp: Stamp)?
    private var nextCleanup = Date.distantFuture

    private struct Stamp: Equatable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanos: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_size > 0 else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    func startCleanup() {
        worker.async { self.cleanup() }
    }

    private func cleanup() {
        Core.cleanExpiredImages()
        nextCleanup = Date().addingTimeInterval(3600)
    }

    func prepare(_ request: ClipboardImage.Request) -> ClipboardFile {
        prepare { try request.read() }
    }

    func prepare(_ data: Data) -> ClipboardFile {
        prepare { data }
    }

    private func prepare(_ read: @escaping () throws -> Data) -> ClipboardFile {
        ClipboardFile(queue: worker) {
            let data = try read()
            if Date() >= self.nextCleanup { self.cleanup() }
            let digest = SHA256.hash(data: data)
            if let hit = self.last, hit.digest == digest, Stamp(hit.url) == hit.stamp {
                return hit.url
            }
            let url = try ClipboardImage.encode(data)
            guard let stamp = Stamp(url) else { throw ClipboardImage.Failure.write }
            self.last = (digest, url, stamp)
            return url
        }
    }
}

/// Start the native session on the physical press. The chooser asks for a
/// regular file URL, which we supply only once PNG encoding has completed.
/// The worker reads the requested pasteboard version and encodes the PNG
/// without dispatching synchronously back to the main thread.
final class ClipboardFile: NSObject, NSPasteboardItemDataProvider {
    private let ready = DispatchGroup()
    private var result: Result<URL, Error>?

    init(queue: DispatchQueue, encode: @escaping () throws -> URL) {
        super.init()
        ready.enter()
        queue.async {
            self.result = Result { try encode() }
            self.ready.leave()
        }
    }

    func onReady(_ use: @escaping @MainActor (Result<URL, Error>) -> Void) {
        ready.notify(queue: .main) {
            MainActor.assumeIsolated {
                if let result = self.result { use(result) }
            }
        }
    }

    var completed: Result<URL, Error>? {
        ready.wait(timeout: .now()) == .success ? result : nil
    }

    func writer() -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        if let completed {
            guard case .success(let url) = completed,
                  item.setString(url.absoluteString, forType: .fileURL) else { return nil }
        } else {
            guard item.setDataProvider(self, forTypes: [.fileURL]) else { return nil }
        }
        return item
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .fileURL, ready.wait(timeout: .now() + 1) == .success,
              case .success(let url) = result, FileManager.default.isReadableFile(atPath: url.path)
        else { return }
        item.setString(url.absoluteString, forType: type)
    }
}
