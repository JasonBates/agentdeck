import Foundation

/// Folders that get a pill of their own on the deck, named after the folder: a notes
/// vault, a writing folder. Set with AGENTDECK_FOLDER_PILLS, colon-separated like PATH.
/// A card working in one of them, or anywhere below it, carries the folder's name, and
/// the deck gathers those cards under one pill whichever agent or board they belong to.
/// Project pills cannot do this: they follow repositories and Herdr workspaces, and a
/// vault is neither.
///
/// The bridge decides rather than the page so the folders stay in the machine's own
/// settings, and so the comparison is done once, by code that can be tested.
struct FolderPills {
    struct Folder: Equatable {
        var path: String    // normalised, for comparing
        var label: String   // the folder's name as it was written
    }
    let folders: [Folder]

    init(_ raw: String?, home: String = NSHomeDirectory()) {
        folders = (raw ?? "").split(separator: ":")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { entry -> Folder in
                let expanded = Self.expand(entry, home: home)
                return Folder(path: expanded.lowercased(),
                              label: URL(fileURLWithPath: expanded).lastPathComponent)
            }
            // The root would claim every card on the deck, which is never what was meant.
            .filter { $0.path != "/" }
    }

    var isEmpty: Bool { folders.isEmpty }

    /// The name of the folder a card belongs under, or nil. Whole path components only,
    /// so `Notes` does not claim `Notes2`. Case is folded: the default macOS volume is
    /// case-insensitive, and the same folder is reported as `~/Code` by one tool and
    /// `~/CODE` by another. Where folders nest, the deepest one wins.
    func label(for cwd: String, home: String = NSHomeDirectory()) -> String? {
        guard !folders.isEmpty, !cwd.isEmpty else { return nil }
        let path = Self.expand(cwd, home: home).lowercased()
        return folders
            .filter { path == $0.path || path.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }?
            .label
    }

    /// Marks the cards in place. A bridge with no folders configured sends exactly the
    /// payload it sent before the setting existed.
    func mark(_ agents: inout [DeckAgent]) {
        guard !folders.isEmpty else { return }
        for i in agents.indices {
            agents[i].folder = label(for: agents[i].cwd)
        }
    }

    /// Lexical only: expands `~`, drops a trailing slash and resolves `.` and `..`
    /// without touching the disk, since this runs for every card on every tick.
    static func expand(_ path: String, home: String) -> String {
        var p = path
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + String(p.dropFirst(1)) }
        return URL(fileURLWithPath: p).standardizedFileURL.path
    }
}
