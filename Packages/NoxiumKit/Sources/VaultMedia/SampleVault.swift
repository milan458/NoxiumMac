import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VaultStore

/// Fills a vault with test content: generated pictures for UI tests, or a folder of real
/// photos for App Store screenshot runs. Never offered to people using the app.
public enum SampleVault {
    static let palettes: [(UInt32, UInt32, UInt32)] = [
        (0xE2453A, 0xF2B35E, 0x1A1512), (0x2B2622, 0x6FB98F, 0xEDE6DF), (0x141110, 0xF2B35E, 0x574D44),
        (0x3A332D, 0xE2453A, 0xEDE6DF), (0x1A1512, 0xA89F96, 0xF2B35E), (0x0C0A09, 0x6FB98F, 0xE2453A),
    ]

    @discardableResult
    public static func populate(_ session: VaultSession, pictures: Int = 12) throws -> [Frame] {
        var frames: [Frame] = []
        let roll = try session.createRoll(name: "Sample roll", colour: .amber)
        for index in 0..<pictures {
            guard let jpeg = makePicture(index: index, size: CGSize(width: 1200, height: index % 3 == 0 ? 1600 : 900)) else { continue }
            var input = NewFrame(kind: .photo, source: .data(jpeg), originalFilename: String(format: "SAMPLE_%02d.JPG", index + 1), uti: UTType.jpeg.identifier)
            input.thumbnail = MediaInspector.imageThumbnail(data: jpeg)
            input.width = 1200
            input.height = index % 3 == 0 ? 1600 : 900
            input.captureDate = Date().addingTimeInterval(-Double(index) * 86_400 * 3)
            input.rollId = index < 4 ? roll.id : nil
            frames.append(try session.add(input))
        }
        frames.append(try session.addNote(title: "Welcome to Noxium", body: """
        This is a sample vault. Everything here is encrypted on this iPhone.

        • Draw your bolt pattern to open the door.
        • Develop photos from Photos or Files with the + button.
        • Deleted frames wait 30 days in the fixer tray.

        Nobody can reset your pattern — not us, not Apple. Keep it safe.
        """))
        return frames
    }

    /// Screenshot runs: develops every JPEG in `folder` (newest first by file name) and files
    /// them into the rolls listed in `rolls.txt` ("Name: file, file"), then adds one note.
    @discardableResult
    public static func populate(_ session: VaultSession, photosIn folder: URL) throws -> [Frame] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var rollFor: [String: String] = [:]
        let colours: [RollColour] = [.amber, .safelight, .sky]
        let lines = (try? String(contentsOf: folder.appendingPathComponent("rolls.txt"), encoding: .utf8))?.split(separator: "\n") ?? []
        for (index, line) in lines.enumerated() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let roll = try session.createRoll(name: parts[0].trimmingCharacters(in: .whitespaces), colour: colours[index % colours.count])
            for file in parts[1].split(separator: ",") { rollFor[file.trimmingCharacters(in: .whitespaces)] = roll.id }
        }
        var frames: [Frame] = []
        for (index, file) in files.enumerated() {
            let data = try Data(contentsOf: file)
            var input = NewFrame(kind: .photo, source: .data(data), originalFilename: file.lastPathComponent, uti: UTType.jpeg.identifier)
            input.thumbnail = MediaInspector.imageThumbnail(data: data)
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                input.width = props[kCGImagePropertyPixelWidth] as? Int
                input.height = props[kCGImagePropertyPixelHeight] as? Int
            }
            // Four photos a day, so the library groups into full rows under each day.
            input.captureDate = Date().addingTimeInterval(-Double(index / 4) * 86_400 * 3 - Double(index % 4) * 3_600)
            input.rollId = rollFor[file.lastPathComponent]
            frames.append(try session.add(input))
        }
        frames.append(try session.addNote(title: "Lisbon, things to keep", body: """
        Pastéis at the corner café on Rua Augusta.
        Tram 28 before 9 to skip the queue.
        Miradouro da Senhora do Monte at sunset.
        """))
        return frames
    }

    /// A simple abstract "photo": gradient sky, sun, hills.
    public static func makePicture(index: Int, size: CGSize) -> Data? {
        let palette = palettes[index % palettes.count]
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [cg(palette.0), cg(palette.2)] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: [])
        }
        let sunRadius = CGFloat(min(width, height)) * (0.12 + CGFloat(index % 4) * 0.03)
        context.setFillColor(cg(palette.1))
        context.fillEllipse(in: CGRect(x: CGFloat(width) * (0.2 + CGFloat(index % 5) * 0.13), y: CGFloat(height) * 0.55, width: sunRadius * 2, height: sunRadius * 2))
        for layer in 0..<3 {
            context.setFillColor(cg(palette.2, alpha: 0.5 + Double(layer) * 0.2))
            let path = CGMutablePath()
            let base = CGFloat(height) * (0.38 - CGFloat(layer) * 0.1)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: base))
            let steps = 6
            for step in 0...steps {
                let x = CGFloat(width) * CGFloat(step) / CGFloat(steps)
                let wave = sin(Double(step + index + layer * 2)) * Double(height) * 0.06
                path.addLine(to: CGPoint(x: x, y: base + CGFloat(wave)))
            }
            path.addLine(to: CGPoint(x: CGFloat(width), y: 0))
            path.closeSubpath()
            context.addPath(path)
            context.fillPath()
        }
        guard let image = context.makeImage() else { return nil }
        return MediaInspector.jpeg(image, quality: 0.85)
    }

    static func cg(_ hex: UInt32, alpha: Double = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
