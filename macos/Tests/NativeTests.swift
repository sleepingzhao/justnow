import AppKit

/// macOS-only checks. No permission request or access to the real pasteboard.
/// The input is a 2x2 opaque image and an app-created temporary folder.
@main
struct NativeTests {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("JustNow 临时 \(UUID())", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let sample = temp.appendingPathComponent("报价单 #1.txt", isDirectory: false)
        try Data("Sample".utf8).write(to: sample)
        let grant = try FolderGrant(url: temp)
        let restored = try PropertyListDecoder().decode(
            FolderGrant.self, from: PropertyListEncoder().encode(grant))
        let scan = FolderGrant.scan([restored])
        guard scan.unavailable.isEmpty, scan.files.count == 1,
            scan.files[0].url.resolvingSymlinksInPath().path == sample.resolvingSymlinksInPath().path
        else { fatalError("Unable to resolve local directory bookmark") }
        let pixels: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 255]
        guard let original = Core.saveRGBA(pixels, width: 2, height: 2) else {
            fatalError("Could not write image fixture")
        }
        defer { try? fm.removeItem(at: original) }
        let input = try Data(contentsOf: original)
        let decoded = try ClipboardImage.encode(input)
        defer { try? fm.removeItem(at: decoded) }
        let roundTrip = try Data(contentsOf: decoded)
        guard roundTrip == input else { fatalError("PNG round trip changed the image") }
        print("PASS macOS folder bookmark and ImageIO → Rust PNG round trip")

        // Use a private pasteboard. A chooser must be able to read the URL
        // from the first press even if encoding has not finished at mouseDown.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func offered(_ file: ClipboardFile) -> URL {
            guard let item = file.writer(), item.types == [.fileURL] else {
                fatalError("Missing file URL on first press")
            }
            guard let value = item.string(forType: .fileURL),
                  let url = URL(string: value), url.isFileURL, fm.isReadableFile(atPath: url.path)
            else { fatalError("Chooser could not obtain a readable file URL") }
            return url
        }
        let queue = DispatchQueue(label: "app.justnow.test.delayed")
        queue.suspend()
        let delayed = ClipboardFile(queue: queue) { decoded }
        guard let pending = delayed.writer(), pending.types == [.fileURL], delayed.completed == nil
        else { fatalError("Offering the clipboard row waited for the encoder") }
        queue.resume()
        guard pasteboard.writeObjects([pending]),
              pasteboard.string(forType: .fileURL) == decoded.absoluteString
        else { fatalError("Deferred .fileURL did not resolve on the first drag") }

        let store = ClipboardImageStore()
        let presses = (0..<20).map { _ in store.prepare(input) }
        let urls = Set(presses.map(offered))
        guard urls.count == 1, let first = urls.first, first != original,
              try Data(contentsOf: first) == input
        else { fatalError("Repeated clicks wrote duplicate screenshots") }
        try fm.removeItem(at: first)
        let rebuilt = offered(store.prepare(input))
        defer { try? fm.removeItem(at: rebuilt) }
        guard first != rebuilt, try Data(contentsOf: rebuilt) == input else {
            fatalError("Deleted cache entry was reused")
        }
        try Data(repeating: 1, count: input.count).write(to: rebuilt)
        let restoredImage = offered(store.prepare(input))
        defer { try? fm.removeItem(at: restoredImage) }
        guard restoredImage != rebuilt, try Data(contentsOf: restoredImage) == input else {
            fatalError("Edited cache entry was reused")
        }
        guard let other = Core.saveRGBA([0, 255, 0, 255], width: 1, height: 1)
        else { fatalError("Second clipboard sample") }
        defer { try? fm.removeItem(at: other) }
        let otherData = try Data(contentsOf: other)
        let changed = offered(store.prepare(otherData))
        defer { try? fm.removeItem(at: changed) }
        guard changed != restoredImage, try Data(contentsOf: changed) == otherData,
              try Data(contentsOf: restoredImage) == input
        else { fatalError("A new screenshot must not overwrite the previous selection") }
        let invalid = store.prepare(Data([0, 1, 2]))
        if let bad = invalid.writer(), bad.string(forType: .fileURL) != nil {
            fatalError("Invalid input offered a stale URL")
        }
        guard let tiff = NSBitmapImageRep(data: input)?.tiffRepresentation else {
            fatalError("Could not prepare TIFF fixture")
        }
        let tiffURL = offered(store.prepare(tiff))
        defer { try? fm.removeItem(at: tiffURL) }
        guard tiffURL == offered(store.prepare(tiff)), try Data(contentsOf: tiffURL) == input else {
            fatalError("TIFF input should reuse a single converted PNG")
        }
        print("PASS clipboard first press, 20 clicks → 1 PNG, deleted/edited files, changed and invalid images")
    }
}
