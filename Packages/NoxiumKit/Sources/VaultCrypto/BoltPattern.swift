import Foundation

/// A bolt pattern drawn on the 5×5 plate. Indices run 0–24, row by row.
///
/// Encoding: `"v1:" + indices joined by "-"`, for example `v1:20-16-11-7-8-4`.
public struct BoltPattern: Equatable, Hashable, Sendable {
    public static let columns = 5
    public static let boltCount = columns * columns
    public static let minimumBolts = 6

    public private(set) var bolts: [Int]

    public init() { bolts = [] }

    /// Builds a pattern by replaying `indices` through `append`, so in-between
    /// bolts are added exactly as they would be while drawing.
    public init(drawing indices: [Int]) {
        bolts = []
        for index in indices { append(index) }
    }

    public init?(encoded: String) {
        guard encoded.hasPrefix("v1:") else { return nil }
        let body = encoded.dropFirst(3)
        let parts = body.split(separator: "-", omittingEmptySubsequences: false)
        var result: [Int] = []
        for part in parts {
            guard let value = Int(part), (0..<Self.boltCount).contains(value), !result.contains(value) else { return nil }
            result.append(value)
        }
        bolts = result
    }

    public var encoded: String {
        "v1:" + bolts.map(String.init).joined(separator: "-")
    }

    public var isComplete: Bool { bolts.count >= Self.minimumBolts }
    public var isEmpty: Bool { bolts.isEmpty }
    public var count: Int { bolts.count }

    public func contains(_ bolt: Int) -> Bool { bolts.contains(bolt) }

    /// Adds `bolt` to the pattern. Any unused bolts lying exactly on the straight
    /// segment from the previous bolt are added first, as on Android pattern locks.
    /// Returns the bolts that were added, in order (empty if `bolt` was already used).
    @discardableResult
    public mutating func append(_ bolt: Int) -> [Int] {
        guard (0..<Self.boltCount).contains(bolt), !bolts.contains(bolt) else { return [] }
        var added: [Int] = []
        if let last = bolts.last {
            for between in Self.boltsBetween(last, bolt) where !bolts.contains(between) {
                bolts.append(between)
                added.append(between)
            }
        }
        bolts.append(bolt)
        added.append(bolt)
        return added
    }

    public mutating func reset() { bolts.removeAll() }

    /// Lattice points strictly between `a` and `b` on the 5×5 grid.
    public static func boltsBetween(_ a: Int, _ b: Int) -> [Int] {
        let (r1, c1) = (a / columns, a % columns)
        let (r2, c2) = (b / columns, b % columns)
        let dr = r2 - r1, dc = c2 - c1
        let steps = gcd(abs(dr), abs(dc))
        guard steps > 1 else { return [] }
        let sr = dr / steps, sc = dc / steps
        return (1..<steps).map { k in (r1 + sr * k) * columns + (c1 + sc * k) }
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var (x, y) = (a, b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }
}
