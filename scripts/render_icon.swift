// Renders design/AppIcon.svg into the AppIcon asset catalog sizes.
// Usage: swift scripts/render_icon.swift   (from the repo root)
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let svg = root.appending(path: "design/AppIcon.svg")
let out = root.appending(path: "BackIssueReader/Resources/Assets.xcassets/AppIcon.appiconset")
guard let image = NSImage(contentsOf: svg) else { fatalError("can't read \(svg.path)") }
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

var entries: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { fatalError() }
        rep.size = NSSize(width: px, height: px)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: name))
        entries.append("""
            {"filename":"\(name)","idiom":"mac","scale":"\(scale)x","size":"\(points)x\(points)"}
        """)
    }
}
let contents = "{\"images\":[\n\(entries.joined(separator: ",\n"))\n],\"info\":{\"author\":\"xcode\",\"version\":1}}\n"
try contents.write(to: out.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
try "{\"info\":{\"author\":\"xcode\",\"version\":1}}\n".write(
    to: out.deletingLastPathComponent().appending(path: "Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(entries.count) sizes to \(out.path)")
