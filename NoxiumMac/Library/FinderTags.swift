import Foundation

enum FinderTags {
    /// Reads the tags from the file itself. `URLResourceValues.tagNames` can miss tags that are there.
    static func has(_ url: URL) -> Bool {
        let name = "com.apple.metadata:_kMDItemUserTags"
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0 else { return false }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
        guard count > 0, let tags = try? PropertyListSerialization.propertyList(from: data.prefix(count), format: nil) as? [Any] else { return false }
        return !tags.isEmpty
    }
}
