import AppKit
import Foundation

@MainActor
final class ImageCache: ObservableObject {
    static let shared = ImageCache()

    private let images = NSCache<NSString, NSImage>()

    init(costLimit: Int = 256 * 1024 * 1024) {
        images.totalCostLimit = costLimit
    }

    func image(for key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    func set(_ image: NSImage, for key: String) {
        let pixels = image.representations.map { max(1, $0.pixelsWide) * max(1, $0.pixelsHigh) }.max() ?? 1
        images.setObject(image, forKey: key as NSString, cost: pixels * 4)
    }

    func removeAll() {
        images.removeAllObjects()
    }

    static func key(_ components: String...) -> String {
        components.map { "\($0.utf8.count):\($0)" }.joined()
    }
}
