import Foundation
import UniformTypeIdentifiers

/// Finder's groups for "Kind", in the order used when sorting by kind.
enum FileGroup: Int {
    case folders, applications, documents, pdfs, spreadsheets, presentations, images, movies, music, fonts, other
}

/// What the grid below the list can show, in any combination.
enum GridKind: String, CaseIterable {
    case pictures = "Pictures", videos = "Videos", documents = "Documents", audio = "Audio"

    var groups: Set<FileGroup> {
        switch self {
        case .pictures: [.images]
        case .videos: [.movies]
        case .documents: [.documents, .pdfs, .spreadsheets, .presentations]
        case .audio: [.music]
        }
    }
    var symbol: String {
        switch self {
        case .pictures: "photo"
        case .videos: "film"
        case .documents: "doc.text"
        case .audio: "waveform"
        }
    }
}

extension FileItem {
    // .ts is nearly always TypeScript, not the video format of the same name.
    @MainActor private static var groups: [String: FileGroup] = ["": .other, "ts": .documents]

    /// The group this belongs to, judged by its ending.
    @MainActor var group: FileGroup {
        if isFolder { return .folders }
        let ending = url.pathExtension.lowercased()
        if let known = Self.groups[ending] { return known }
        let group = Self.group(of: UTType(filenameExtension: ending))
        Self.groups[ending] = group
        return group
    }

    private static func group(of type: UTType?) -> FileGroup {
        guard let type else { return .other }
        // From specific to general: a PDF, for example, also counts as a document.
        let order: [(FileGroup, [UTType])] = [
            (.applications, [.application]), (.pdfs, [.pdf]), (.images, [.image]), (.movies, [.movie]), (.music, [.audio]), (.fonts, [.font]),
            (.spreadsheets, [.spreadsheet, .delimitedText]), (.presentations, [.presentation]), (.documents, [.text, .compositeContent]),
        ]
        return order.first { $0.1.contains { type.conforms(to: $0) } }?.0 ?? .other
    }
}
