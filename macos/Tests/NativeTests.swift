import Foundation

/// macOS-only checks. No permission request or access to the real pasteboard.
/// The input is a 2x2 opaque image and an app-created temporary folder.
@main
struct NativeTests {
    static func main() throws {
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
    }
}
