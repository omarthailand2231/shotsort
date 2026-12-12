import Foundation

struct Bin: Equatable {
    let letter: String
    let keyCode: UInt16
    let name: String
    let path: String
    let management: Bool

    var title: String { management ? "Management / \(name)" : name }
}

let allBins: [Bin] = [
    Bin(letter: "Q", keyCode: 12, name: "Cinematic", path: "Cinematic", management: false),
    Bin(letter: "W", keyCode: 13, name: "Cool", path: "Cool", management: false),
    Bin(letter: "E", keyCode: 14, name: "Funny", path: "Funny", management: false),
    Bin(letter: "R", keyCode: 15, name: "Discard", path: "Discard", management: false),
    Bin(letter: "A", keyCode: 0, name: "Cinematic", path: "Management/Cinematic", management: true),
    Bin(letter: "S", keyCode: 1, name: "Cool", path: "Management/Cool", management: true),
    Bin(letter: "D", keyCode: 2, name: "Funny", path: "Management/Funny", management: true),
    Bin(letter: "F", keyCode: 3, name: "Discard", path: "Management/Discard", management: true),
]

struct Undone {
    let item: Int
    let bin: Bin?
    let from: URL
    let to: URL
}

final class Sorter {
    static let imageExtensions: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "dng", "raf", "orf", "rw2",
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff",
    ]
    static let reservedFolders: Set<String> = ["cinematic", "cool", "funny", "discard", "management"]

    let root: URL
    private(set) var items: [URL]
    var index = 0
    private var history: [(item: Int, from: URL, to: URL)] = []
    private let binFolders: [String]

    init(root: URL, include: ((URL, Bin?) -> Bool)? = nil) {
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        let folders = allBins.map { resolved.appendingPathComponent($0.path, isDirectory: true).standardizedFileURL.path }
        self.root = resolved
        self.binFolders = folders
        var keep: [URL] = []
        for raw in Sorter.scan(resolved) {
            let url = raw.resolvingSymlinksInPath().standardizedFileURL
            let parent = url.deletingLastPathComponent().path
            let bin = folders.firstIndex(of: parent).map { allBins[$0] }
            let rel = url.path.hasPrefix(resolved.path + "/") ? String(url.path.dropFirst(resolved.path.count + 1)) : url.lastPathComponent
            let top = rel.split(separator: "/").first.map { String($0).lowercased() } ?? ""
            let underReserved = rel.contains("/") && Sorter.reservedFolders.contains(top)
            if let include {
                if include(url, bin) { keep.append(url) }
            } else if bin == nil && !underReserved {
                keep.append(url)
            }
        }
        self.items = keep
    }

    static func scan(_ root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                if walker.level == 1, ["exports", "edited"].contains(url.lastPathComponent.lowercased()) {
                    walker.skipDescendants()
                }
                continue
            }
            if imageExtensions.contains(url.pathExtension.lowercased()) {
                found.append(url)
            }
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func freeURL(for name: String, in dir: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    var current: URL? { index < items.count ? items[index] : nil }
    var undoCount: Int { history.count }

    func folder(for bin: Bin) -> URL {
        root.appendingPathComponent(bin.path, isDirectory: true)
    }

    func binFor(_ url: URL) -> Bin? {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        guard let slot = binFolders.firstIndex(of: parent) else { return nil }
        return allBins[slot]
    }

    func bin(at i: Int) -> Bin? {
        guard i >= 0, i < items.count else { return nil }
        let parent = items[i].deletingLastPathComponent().standardizedFileURL.path
        guard let slot = binFolders.firstIndex(of: parent) else { return nil }
        return allBins[slot]
    }

    var unsortedCount: Int {
        items.indices.reduce(0) { $0 + (bin(at: $1) == nil ? 1 : 0) }
    }

    func count(in bin: Bin) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(for: bin), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { Sorter.imageExtensions.contains($0.pathExtension.lowercased()) }.count
    }

    @discardableResult
    func send(to target: Bin) throws -> (from: URL, to: URL)? {
        guard index < items.count else { return nil }
        if bin(at: index) == target {
            index += 1
            return nil
        }
        let from = items[index]
        let dir = folder(for: target)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = Sorter.freeURL(for: from.lastPathComponent, in: dir)
        try FileManager.default.moveItem(at: from, to: to)
        items[index] = to
        history.append((index, from, to))
        index += 1
        return (from, to)
    }

    func undo() throws -> Undone? {
        guard let last = history.popLast() else { return nil }
        let undoneBin = bin(at: last.item)
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: last.from.deletingLastPathComponent(), withIntermediateDirectories: true)
            let back = fm.fileExists(atPath: last.from.path)
                ? Sorter.freeURL(for: last.from.lastPathComponent, in: last.from.deletingLastPathComponent())
                : last.from
            try fm.moveItem(at: last.to, to: back)
            items[last.item] = back
            index = last.item
            return Undone(item: last.item, bin: undoneBin, from: last.to, to: back)
        } catch {
            history.append(last)
            throw error
        }
    }

    func skip() {
        if index < items.count { index += 1 }
    }

    func back() {
        if index > 0 { index -= 1 }
    }
}
