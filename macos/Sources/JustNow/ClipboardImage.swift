import AppKit
import CoreGraphics
import ImageIO

enum ClipboardImage {
    enum Failure: String, Error {
        case empty = "剪贴板里没有 PNG 或 TIFF 图片"
        case large = "图片过大，请使用 4000 万像素以内的图片"
        case invalid = "图片无法解码，请重新截图"
        case write = "临时图片写入失败，请检查剩余空间"
    }

    /// Called by the clipboard button only. No polling, no writes to the pasteboard.
    @MainActor static func read() throws -> Data {
        let pasteboard = NSPasteboard.general
        guard let type = pasteboard.availableType(from: [.png, .tiff]),
            let data = pasteboard.data(forType: type), !data.isEmpty
        else { throw Failure.empty }
        return data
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
