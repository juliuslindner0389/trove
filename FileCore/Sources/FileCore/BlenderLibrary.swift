import CoreGraphics
import Foundation

/// A scene saved by Blender.
public struct BlendProject: Equatable, Sendable {
    public let url: URL
    public let modified: Date
    /// Such as "4.0"; missing when the file is compressed.
    public let version: String?
    public var title: String { url.deletingPathExtension().lastPathComponent }
}

/// Pictures that belong together: one with the color, and others that say how light falls on it.
public struct TextureSet: Equatable, Sendable {
    public enum Map: String, Sendable { case color, normal, roughness, metalness, occlusion, height, opacity }
    public let title: String
    public let maps: [Map: URL]
    public let modified: Date
    public var color: URL { maps[.color]! }
    public var folder: URL { color.deletingLastPathComponent() }
}

public enum BlenderItem: Equatable, Sendable { case project(BlendProject), material(TextureSet) }

public enum BlenderLibrary {
    /// Everything in the folder and the folders inside it: projects by date, then materials by name.
    public static func load(_ folder: URL) -> [BlenderItem] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var projects: [BlendProject] = [], sets: [String: (name: String, maps: [TextureSet.Map: URL], modified: Date)] = [:]
        for case let url as URL in all {
            let kind = url.pathExtension.lowercased()
            guard kind == "blend" || pictures.contains(kind), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            if kind == "blend" { projects.append(BlendProject(url: url, modified: modified, version: BlendFile(url)?.version)); continue }
            guard let (name, map) = split(url.deletingPathExtension().lastPathComponent) else { continue }
            let key = url.deletingLastPathComponent().path + "/" + name.lowercased()
            var set = sets[key] ?? (name, [:], .distantPast)
            // Of several sizes or formats, the first by name is as good as any, but it has to stay the same one.
            if set.maps[map].map({ url.path < $0.path }) ?? true { set.maps[map] = url }
            set.modified = max(set.modified, modified)
            sets[key] = set
        }
        let materials = sets.values.filter { $0.maps[.color] != nil }
        let short = Dictionary(grouping: materials) { title($0.name, short: true).lowercased() }
        return projects.sorted { $0.modified > $1.modified }.map(BlenderItem.project)
            + materials.map { set in
                let name = title(set.name, short: true)
                return TextureSet(title: short[name.lowercased()]!.count > 1 ? title(set.name, short: false) : name, maps: set.maps, modified: set.modified)
            }.sorted { ($0.title.lowercased(), $0.color.path) < ($1.title.lowercased(), $1.color.path) }.map(BlenderItem.material)
    }

    private static let pictures: Set = ["png", "jpg", "jpeg", "tif", "tiff", "exr", "webp"]
    private static let words: [String: TextureSet.Map] = [
        "basecolor": .color, "color": .color, "colour": .color, "col": .color, "albedo": .color, "diffuse": .color, "diff": .color,
        "normal": .normal, "normalgl": .normal, "normaldx": .normal, "nrm": .normal, "nor": .normal, "norm": .normal,
        "roughness": .roughness, "rough": .roughness, "rgh": .roughness, "metalness": .metalness, "metallic": .metalness, "metal": .metalness,
        "ambientocclusion": .occlusion, "occlusion": .occlusion, "occ": .occlusion, "ao": .occlusion,
        "displacement": .height, "disp": .height, "height": .height, "bump": .height, "opacity": .opacity, "alpha": .opacity,
    ]
    /// Sizes, formats and normal styles that sites add to their names.
    private static let extras: Set = ["1k", "2k", "4k", "8k", "16k", "512", "1024", "2048", "4096", "8192", "jpg", "png", "exr", "gl", "dx", "opengl", "directx", "sd", "hd"]

    /// "Wood_011_basecolor" is the color of "Wood_011". Nothing for pictures that are not part of a material.
    static func split(_ file: String) -> (name: String, map: TextureSet.Map)? {
        func trimmed(_ parts: ArraySlice<Substring>) -> ArraySlice<Substring> {
            var parts = parts
            while let last = parts.last, extras.contains(last.lowercased()) { parts.removeLast() }
            return parts
        }
        var parts = trimmed(file.split { "_- .".contains($0) }[...])
        guard let map = parts.last.flatMap({ words[$0.lowercased()] }) else { return nil }
        parts.removeLast()
        if map == .color, parts.last?.lowercased() == "base" { parts.removeLast() }
        if map == .occlusion, parts.last?.lowercased() == "ambient" { parts.removeLast() }
        parts = trimmed(parts)
        return parts.isEmpty ? nil : (parts.joined(separator: " "), map)
    }

    private static func title(_ name: String, short: Bool) -> String {
        var parts = name.split(separator: " ")
        if short { while parts.count > 1, parts.last!.allSatisfy(\.isNumber) { parts.removeLast() } }
        return parts.joined(separator: " ")
    }
}

/// Reads the version and the small picture Blender puts at the start of its files. Compressed files have neither in reach.
public struct BlendFile {
    public let version: String
    private let data: Data
    private let start: Int
    private let isLarge: Bool

    public init?(_ url: URL) {
        guard !url.isOnlyInCloud, let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 40, data.prefix(7) == Data("BLENDER".utf8) else { return nil }
        self.data = data
        // "BLENDER-v400", or "BLENDER17-01v0500" since Blender 5.
        let isLarge = data[7] != UInt8(ascii: "-") && data[7] != UInt8(ascii: "_")
        self.isLarge = isLarge
        start = isLarge ? 17 : 12
        guard let number = Int(String(decoding: data[(isLarge ? 13 : 9)..<start], as: UTF8.self)) else { return nil }
        version = "\(number / 100).\(number % 100)"
    }

    public var picture: CGImage? {
        guard isLarge || data[7] == UInt8(ascii: "-") else { return nil }
        func number<T: FixedWidthInteger>(_ at: Int, _: T.Type) -> Int? {
            guard at >= 0, at + MemoryLayout<T>.size <= data.count else { return nil }
            return Int(truncatingIfNeeded: data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: T.self)) })
        }
        var at = start
        for _ in 0..<8 {
            guard at + 32 <= data.count, let length = isLarge ? number(at + 16, Int64.self) : number(at + 4, Int32.self), length >= 0, length < data.count else { return nil }
            let body = at + (isLarge ? 32 : 24)
            if data[at..<at + 4] == Data("TEST".utf8) {
                guard let width = number(body, Int32.self), let height = number(body + 4, Int32.self), (1...4096).contains(width), (1...4096).contains(height),
                      length >= 8 + width * height * 4, body + 8 + width * height * 4 <= data.count else { return nil }
                // Blender stores the lowest row first.
                var pixels = Data(capacity: width * height * 4)
                for row in (0..<height).reversed() { pixels += data[(body + 8 + row * width * 4)..<(body + 8 + (row + 1) * width * 4)] }
                return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: CGDataProvider(data: pixels as CFData)!, decode: nil,
                               shouldInterpolate: true, intent: .defaultIntent)
            }
            at = body + length
        }
        return nil
    }
}
