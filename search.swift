// Reads the words in each screenshot, on this Mac only, so they can be searched.
import AppKit
import Vision

final class WordIndex {
    private struct Entry: Codable { let size: Int; let modified: Date; let text: String }
    private var entries: [String: Entry] = [:]
    private var queued: Set<String> = []
    private let queue = DispatchQueue(label: "words", qos: .utility)
    private let file: URL
    /// How many screenshots are still to be read. Called on the main thread.
    var onProgress: (Int) -> Void = { _ in }

    init() {
        let env = ProcessInfo.processInfo.environment["SHELF_INDEX"]
        let folder = env.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Screenshot Shelf")
        // Only this user can open it: screenshots can hold private text.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = folder.appendingPathComponent("words.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    func text(_ shot: Shot) -> String { entries[shot.id]?.text ?? "" }

    /// Reads what is new or changed, newest first, and forgets files that are gone.
    func update(_ shots: [Shot]) {
        let ids = Set(shots.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        for shot in shots where ["png", "jpg", "jpeg", "heic", "tiff", "gif"].contains(shot.url.pathExtension.lowercased()) {
            let old = entries[shot.id]
            if queued.contains(shot.id) || (old?.size == shot.size && old?.modified == shot.modified) { continue }
            queued.insert(shot.id)
            queue.async {
                let text = Self.read(shot.url)
                DispatchQueue.main.async {
                    self.queued.remove(shot.id)
                    // A file that couldn't be read (still downloading, say) is tried again next time.
                    if let text { self.entries[shot.id] = Entry(size: shot.size, modified: shot.modified, text: text) }
                    if self.queued.count % 20 == 0 { self.save() }
                    self.onProgress(self.queued.count)
                }
            }
        }
        onProgress(queued.count)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static func read(_ url: URL) -> String? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
    }

    /// True when every typed word is somewhere in the screenshot, its name or its date.
    func matches(_ shot: Shot, _ query: String) -> Bool {
        let all = [text(shot), shot.url.lastPathComponent, shot.date.formatted(date: .long, time: .omitted)].joined(separator: "\n")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
