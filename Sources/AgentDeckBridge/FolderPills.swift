import Foundation

/// Folders that get a pill of their own on the deck, named after the folder: a notes
/// vault, a writing folder. Set with AGENTDECK_FOLDER_PILLS, colon-separated like PATH.
/// A card working in one of them, or anywhere below it, carries the folder's name, and
/// the deck gathers those cards under one pill whichever agent or board they belong to.
/// "Working in" is the session's own folder first. Failing that it is what the session
/// has opened: a session started at the top of a vault that reads or edits a file in a
/// named folder belongs under that folder's pill, since where it was started says
/// nothing about what it is doing. See FolderActivity below.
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
    /// payload it sent before the setting existed. `transcript` gives a card's transcript
    /// file, where it has one; it is asked only for a card its own folder did not place.
    func mark(_ agents: inout [DeckAgent], transcript: (String) -> String? = { _ in nil }) {
        guard !folders.isEmpty else { return }
        for i in agents.indices {
            agents[i].folder = label(for: agents[i].cwd)
                ?? transcript(agents[i].paneId).flatMap { FolderActivity.label(transcript: $0, pills: self) }
        }
    }

    /// The folder a path given to a tool falls in, or nil. The value is taken as a tool
    /// was handed it, so quotes and spaces around it are dropped first (Antigravity
    /// stores its paths quoted inside the string). It must begin with the folder: a
    /// shell command that merely mentions the folder somewhere is not a file opened.
    func label(forToolValue value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: Self.wrapping)
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~") else { return nil }
        // Only the first line: a path is one line, and the rest of a long value is not
        // worth lowercasing to compare a prefix.
        let first = trimmed.prefix { $0 != "\n" }
        return label(for: String(first.prefix(2048)))
    }
    private static let wrapping = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\"'`"))

    /// Lexical only: expands `~`, drops a trailing slash and resolves `.` and `..`
    /// without touching the disk, since this runs for every card on every tick.
    static func expand(_ path: String, home: String) -> String {
        var p = path
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + String(p.dropFirst(1)) }
        return URL(fileURLWithPath: p).standardizedFileURL.path
    }
}

// MARK: - What a session has opened
//
// A transcript records each tool call with the arguments it was given. A file a session
// read or edited appears there as a path of its own (Claude's `input.file_path`,
// Antigravity's `args.Path`, Pi's `arguments.path`), and that is the evidence used. Tool
// output is not: a search run from the top of a vault lists files in every folder, and a
// session that printed a folder's name has not worked in it.
//
// A session's first reads are often its only ones in the folder (the instructions, then
// an hour of talk), so the whole file counts, not its tail. It is read once when the
// transcript is first seen and only its new bytes after that. The newest path found
// decides, so a session that moves from one named folder to another follows.
enum FolderActivity {
    private struct Seen { var offset: UInt64; var label: String? }
    private static let lock = NSLock()
    private static var seen: [String: Seen] = [:]
    /// The keys a tool call's arguments are stored under, across the agents read here.
    private static let argumentKeys: Set<String> = ["input", "args", "arguments"]

    static func label(transcript path: String, pills: FolderPills) -> String? {
        guard !pills.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        var state = seen[path] ?? Seen(offset: 0, label: nil)
        guard let fh = FileHandle(forReadingAtPath: path) else { return state.label }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        // A file shorter than what was read has been replaced; start again.
        if size < state.offset { state = Seen(offset: 0, label: nil) }
        guard size > state.offset else { seen[path] = state; return state.label }
        try? fh.seek(toOffset: state.offset)
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return state.label }
        // Whole lines only: the last one may still be being written.
        guard let end = data.lastIndex(of: 0x0A) else { seen[path] = state; return state.label }
        let whole = data[data.startIndex...end]
        if let found = newest(in: whole, pills: pills) { state.label = found }
        state.offset += UInt64(whole.count)
        seen[path] = state
        return state.label
    }

    /// The folder of the last tool path in these lines that falls in a named folder.
    static func newest(in data: Data, pills: FolderPills) -> String? {
        // A line is only parsed when it names a folder. The name alone is looked for,
        // not the path: a writer may escape the slashes between its components.
        let needles = pills.folders.map { Data($0.label.lowercased().utf8) }
        var found: String?
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let lowered = Data(String(decoding: line, as: UTF8.self).lowercased().utf8)
            guard needles.contains(where: { lowered.range(of: $0) != nil }),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line))
            else { continue }
            if let hit = toolFolder(in: obj, pills: pills, inArguments: false) { found = hit }
        }
        return found
    }

    /// Walks one transcript object. Strings count only once inside a tool call's arguments.
    private static func toolFolder(in value: Any, pills: FolderPills, inArguments: Bool) -> String? {
        var found: String?
        if let dict = value as? [String: Any] {
            for (key, child) in dict {
                let inside = inArguments || (argumentKeys.contains(key) && child is [String: Any])
                if let hit = toolFolder(in: child, pills: pills, inArguments: inside) { found = hit }
            }
        } else if let list = value as? [Any] {
            for child in list {
                if let hit = toolFolder(in: child, pills: pills, inArguments: inArguments) { found = hit }
            }
        } else if inArguments, let text = value as? String {
            found = pills.label(forToolValue: text)
        }
        return found
    }

    /// Forget transcripts no live card reads any more.
    static func retain(paths: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        seen = seen.filter { paths.contains($0.key) }
    }
}
