import Foundation

actor HistoryStore {
    static let shared = HistoryStore()

    private let maxItems = 40
    private let fileManager = FileManager.default

    private var mediaDirectory: URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = base.appendingPathComponent("X2GIF/media", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var metadataURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = base.appendingPathComponent("X2GIF", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    nonisolated func fileURL(for fileName: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("X2GIF/media", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    func gifOutputURL(tweetID: String, mediaID: String, preset: GIFExportPreset) -> URL {
        let safeMedia = sanitize(mediaID)
        return mediaDirectory.appendingPathComponent("x2gif_\(tweetID)_\(safeMedia)_\(preset.rawValue).gif")
    }

    func videoOutputURL(tweetID: String, mediaID: String) -> URL {
        let safeMedia = sanitize(mediaID)
        return mediaDirectory.appendingPathComponent("x2video_\(tweetID)_\(safeMedia).mp4")
    }

    func loadItems() -> [SavedHistoryItem] {
        guard let data = try? Data(contentsOf: metadataURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = (try? decoder.decode([SavedHistoryItem].self, from: data)) ?? []
        return items.filter { fileManager.fileExists(atPath: fileURL(for: $0.fileName).path) }
    }

    func record(_ item: SavedHistoryItem) -> [SavedHistoryItem] {
        var items = loadItems()
        items.removeAll { $0.fileName == item.fileName }
        items.insert(item, at: 0)
        if items.count > maxItems {
            let overflow = items.suffix(from: maxItems)
            for old in overflow {
                try? fileManager.removeItem(at: fileURL(for: old.fileName))
            }
            items = Array(items.prefix(maxItems))
        }
        save(items)
        return items
    }

    func delete(_ item: SavedHistoryItem) -> [SavedHistoryItem] {
        var items = loadItems()
        items.removeAll { $0.id == item.id }
        try? fileManager.removeItem(at: fileURL(for: item.fileName))
        save(items)
        return items
    }

    func clearAll() {
        let items = loadItems()
        for item in items {
            try? fileManager.removeItem(at: fileURL(for: item.fileName))
        }
        save([])
    }

    private func save(_ items: [SavedHistoryItem]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    private func sanitize(_ raw: String) -> String {
        raw.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }
}
