import AVFAudio
import Darwin
import Foundation

actor PageStore {
    private enum Folder: String { case pages, trash }

    enum StoreError: LocalizedError {
        case invalidAudio, invalidRecord, conflict, unsupportedVersion

        var errorDescription: String? {
            switch self {
            case .invalidAudio: "请选择可正常播放的音频文件。"
            case .invalidRecord: "记录不完整。原文件未更改。"
            case .conflict: "记录已更改。请重新打开后重试。"
            case .unsupportedVersion: "请更新早页后再打开此记录。"
            }
        }
    }

    private struct Entry: Codable {
        let version: Int
        let page: JournalPage

        init(_ page: JournalPage) {
            version = 1
            self.page = page
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if !fields.contains(.version) {
                self.init(try JournalPage(from: decoder))
                return
            }
            guard try fields.decode(Int.self, forKey: .version) == 1 else {
                throw StoreError.unsupportedVersion
            }
            self.init(try fields.decode(JournalPage.self, forKey: .page))
        }
    }

    private let root: URL
    private let files = FileManager.default
    private var prepared: [UUID: JournalPage] = [:]
    private var trashSnapshots: [UUID: TrashSnapshot] = [:]

    private struct TrashSnapshot: Equatable {
        let directory: FileIdentity
        let files: [String: FileIdentity]
    }

    private struct FileIdentity: Equatable {
        let number: UInt64
        let size: UInt64
        let modified: Date

        init(_ url: URL, type: FileAttributeType) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type,
                  type == .typeDirectory || (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
                  let number = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else {
                throw StoreError.invalidRecord
            }
            self.number = number.uint64Value
            self.size = size.uint64Value
            self.modified = modified
        }
    }

    init(root: URL? = nil) {
        self.root = root ?? URL.applicationSupportDirectory.appendingPathComponent("DayPage", isDirectory: true)
    }

    func load() throws -> [JournalPage] { try read(.pages) }
    func trashed() throws -> [JournalPage] { try read(.trash) }

    func remove(_ page: JournalPage) throws {
        if page.kind == .recording {
            let directory = try location(of: page.id)
            guard try Self.type(at: directory) == .typeDirectory else { throw StoreError.conflict }
            if prepared[page.id] == page {
                if rmdir(directory.path) == 0 {
                    prepared[page.id] = nil
                    return
                }
                guard errno == ENOTEMPTY else { throw StoreError.conflict }
            }
            let metadata = directory.appendingPathComponent("page.json")
            if try Self.type(at: metadata) == nil,
               try Self.type(at: directory.appendingPathComponent("previous.json")) == nil {
                try save(page)
            }
        }
        let destination = try move(page.id, from: .pages, to: .trash)
        prepared[page.id] = nil
        trashSnapshots[page.id] = try? snapshot(page, in: destination)
    }

    func restore(_ page: JournalPage) throws {
        _ = try move(page.id, from: .trash, to: .pages)
        trashSnapshots[page.id] = nil
    }

    func deletePermanently(_ page: JournalPage) throws {
        let active = root.appendingPathComponent(Folder.pages.rawValue, isDirectory: true)
        let trash = root.appendingPathComponent(Folder.trash.rawValue, isDirectory: true)
        let directory = trash.appendingPathComponent(page.id.uuidString, isDirectory: true)
        guard let expected = trashSnapshots[page.id],
              try Self.type(at: root) == .typeDirectory,
              try Self.type(at: active) == .typeDirectory,
              try Self.type(at: trash) == .typeDirectory,
              try Self.type(at: active.appendingPathComponent(page.id.uuidString)) == nil,
              try snapshot(page, in: directory) == expected else { throw StoreError.conflict }

        let stored = try metadata("page.json", in: directory)
        guard stored.audioFilename.map(validFilename) ?? true,
              stored == page || displayed(stored, in: directory) == page else { throw StoreError.conflict }
        if expected.files["previous.json"] != nil {
            let previous = try metadata("previous.json", in: directory)
            guard previous.createdAt == stored.createdAt, previous.kind == stored.kind,
                  previous.audioFilename == stored.audioFilename else { throw StoreError.conflict }
        }
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw StoreError.conflict }
        defer { _ = close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, UInt64(status.st_ino) == expected.directory.number,
              try snapshot(page, in: directory) == expected else { throw StoreError.conflict }
        try Task.checkCancellation()
        let attachments = expected.files.keys.filter { $0 != "page.json" }
        for name in attachments + ["page.json"] {
            guard fstatat(descriptor, name, &status, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(status.st_ino) == expected.files[name]?.number, status.st_nlink == 1,
                  unlinkat(descriptor, name, 0) == 0 else { throw StoreError.conflict }
        }
        guard try FileIdentity(directory, type: .typeDirectory).number == expected.directory.number,
              rmdir(directory.path) == 0 else { throw StoreError.conflict }
        trashSnapshots[page.id] = nil
    }

    private func snapshot(_ page: JournalPage, in directory: URL) throws -> TrashSnapshot {
        let identity = try FileIdentity(directory, type: .typeDirectory)
        var contents: [String: FileIdentity] = [:]
        let names = try files.contentsOfDirectory(atPath: directory.path)
        guard names.contains("page.json") else { throw StoreError.invalidRecord }
        for name in names {
            guard name == "page.json" || name == "previous.json" ||
                    (name == page.audioFilename && validFilename(name)) else { throw StoreError.invalidRecord }
            contents[name] = try FileIdentity(directory.appendingPathComponent(name), type: .typeRegular)
        }
        return TrashSnapshot(directory: identity, files: contents)
    }

    func save(_ page: JournalPage) throws {
        guard page.duration.isFinite, page.duration >= 0,
              page.audioFilename.map(validFilename) ?? true else { throw StoreError.invalidRecord }
        let directory = try location(of: page.id)
        let trash = try location(of: page.id, in: .trash)
        guard try Self.type(at: trash) == nil else { throw StoreError.conflict }
        if try Self.type(at: directory) == nil {
            let staging = try makeStagingDirectory(for: directory)
            defer { try? files.removeItem(at: staging) }
            try publish(page, staging: staging, destination: directory)
            return
        }
        let old = try readPage(in: directory)
        guard old.kind == page.kind, old.createdAt == page.createdAt,
              old.audioFilename == page.audioFilename,
              old.original.isEmpty || old.original == page.original else { throw StoreError.conflict }
        let metadata = directory.appendingPathComponent("page.json")
        if try Self.type(at: metadata) != nil {
            try write(old, to: directory.appendingPathComponent("previous.json"))
        }
        try write(page, to: metadata)
        prepared[page.id] = nil
    }

    func unfinishedText() throws -> String {
        let url = try folder(.pages).appendingPathComponent(".entry.txt")
        guard let type = try Self.type(at: url) else { return "" }
        guard type == .typeRegular else { throw StoreError.invalidRecord }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func saveUnfinishedText(_ text: String) throws {
        let url = try folder(.pages).appendingPathComponent(".entry.txt")
        let type = try Self.type(at: url)
        guard type == nil || type == .typeRegular else { throw StoreError.invalidRecord }
        if type == nil && text.isEmpty { return }
        #if os(iOS)
        try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data(text.utf8).write(to: url, options: .atomic)
        #endif
    }

    func createRecording() throws -> (page: JournalPage, url: URL) {
        let directory = try location(of: UUID())
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let page = try recording(in: directory)
        prepared[page.id] = page
        return (page, directory.appendingPathComponent("audio.caf"))
    }

    private func recording(in directory: URL) throws -> JournalPage {
        guard let id = UUID(uuidString: directory.lastPathComponent),
              let date = try directory.resourceValues(forKeys: [.creationDateKey]).creationDate else {
            throw StoreError.invalidRecord
        }
        return recording(id: id, createdAt: date)
    }

    private func recording(id: UUID, createdAt date: Date) -> JournalPage {
        JournalPage(
            id: id, createdAt: date, title: JournalPage.recordingTitle(at: date), kind: .recording,
            audioFilename: "audio.caf"
        )
    }

    func importAudio(from url: URL) async throws -> JournalPage {
        try Task.checkCancellation()
        guard url.isFileURL else { throw StoreError.invalidAudio }
        let ext = url.pathExtension
        let name = ext.isEmpty ? "audio" : "audio.\(ext)"
        guard validFilename(name) else { throw StoreError.invalidAudio }
        let title = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        var page = JournalPage(
            title: title.isEmpty ? "未命名音频" : title, kind: .imported, audioFilename: name
        )
        let directory = try location(of: page.id)
        let staging = try makeStagingDirectory(for: directory)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent(name)
        page.duration = try await Self.copyAudio(from: url, to: copy)
        try publish(page, staging: staging, destination: directory)
        return page
    }

    func audioURL(for page: JournalPage) -> URL? {
        guard let directory = try? location(of: page.id) else { return nil }
        return attachment(for: page, in: directory)
    }

    private func attachment(for page: JournalPage, in directory: URL) -> URL? {
        guard let name = page.audioFilename, validFilename(name),
              (try? Self.type(at: directory)) == .typeDirectory else { return nil }
        let url = directory.appendingPathComponent(name)
        return (try? Self.type(at: url)) == .typeRegular ? url : nil
    }

    private func validFilename(_ name: String) -> Bool {
        let ext = name.dropFirst("audio.".count)
        return name == "audio" || (name.hasPrefix("audio.") && (1...16).contains(ext.count)
            && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    private func read(_ location: Folder) throws -> [JournalPage] {
        let base = try folder(location)
        let entries = try files.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var pages: [JournalPage] = []
        if location == .trash { trashSnapshots = [:] }
        for directory in entries {
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let stored = try? readPage(in: directory),
                  let page = displayed(stored, in: directory) else { continue }
            if location == .trash { trashSnapshots[page.id] = try? snapshot(page, in: directory) }
            pages.append(page)
        }
        return pages.sorted { $0.createdAt > $1.createdAt }
    }

    private func displayed(_ stored: JournalPage, in directory: URL) -> JournalPage? {
        var page = stored
        if page.kind == .recording, page.stage == .pending, page.duration == 0,
           page.original.isEmpty, page.correction == nil, page.plan.isEmpty {
            if let url = attachment(for: page, in: directory),
               let duration = try? Self.duration(of: url) {
                page.duration = duration
            } else if page == recording(id: page.id, createdAt: page.createdAt),
                      prepared[page.id] != nil ||
                      (try? files.contentsOfDirectory(atPath: directory.path)) == ["page.json"] {
                return nil
            }
        }
        return page
    }

    private func metadata(_ filename: String, in directory: URL) throws -> JournalPage {
        let url = directory.appendingPathComponent(filename)
        guard try Self.type(at: url) == .typeRegular else { throw StoreError.invalidRecord }
        let page = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url)).page
        guard page.id.uuidString == directory.lastPathComponent else { throw StoreError.invalidRecord }
        return page
    }

    private func readPage(in directory: URL) throws -> JournalPage {
        guard try Self.type(at: directory) == .typeDirectory else { throw StoreError.invalidRecord }
        func read(_ filename: String) throws -> JournalPage {
            var page = try metadata(filename, in: directory)
            if let name = page.audioFilename, !validFilename(name) { page.audioFilename = nil }
            return page
        }
        if try Self.type(at: directory.appendingPathComponent("page.json")) == nil {
            if try Self.type(at: directory.appendingPathComponent("previous.json")) != nil {
                return try read("previous.json")
            }
            let page = try recording(in: directory)
            if let initial = prepared[page.id] { return initial }
            guard attachment(for: page, in: directory) != nil else { throw StoreError.invalidRecord }
            return page
        }
        do {
            return try read("page.json")
        } catch is DecodingError {
            return try read("previous.json")
        }
    }

    private func write(_ page: JournalPage, to url: URL) throws {
        if let type = try Self.type(at: url), type != .typeRegular { throw StoreError.invalidRecord }
        let data = try JSONEncoder().encode(Entry(page))
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    private func publish(_ page: JournalPage, staging: URL, destination: URL) throws {
        try write(page, to: staging.appendingPathComponent("page.json"))
        try Task.checkCancellation()
        try files.moveItem(at: staging, to: destination)
    }

    private func move(_ id: UUID, from source: Folder, to target: Folder) throws -> URL {
        let current = try location(of: id, in: source)
        let destination = try location(of: id, in: target)
        guard try Self.type(at: current) == .typeDirectory, try Self.type(at: destination) == nil else {
            throw StoreError.conflict
        }
        try files.moveItem(at: current, to: destination)
        return destination
    }

    private func makeStagingDirectory(for directory: URL) throws -> URL {
        let staging = directory.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        return staging
    }

    private func location(of id: UUID, in section: Folder = .pages) throws -> URL {
        try folder(section).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func folder(_ location: Folder) throws -> URL {
        let directory = root.appendingPathComponent(location.rawValue, isDirectory: true)
        for var url in [root, directory] {
            if try Self.type(at: url) == nil {
                try files.createDirectory(at: url, withIntermediateDirectories: true)
                #if os(iOS)
                try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                        ofItemAtPath: url.path)
                #endif
            }
            guard try Self.type(at: url) == .typeDirectory else { throw StoreError.invalidRecord }
            if url == root, try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try url.setResourceValues(flags)
            }
        }
        return directory
    }

    private static func type(at url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    @concurrent
    private static func copyAudio(from source: URL, to destination: URL) async throws -> TimeInterval {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do {
                try Task.checkCancellation()
                guard try type(at: url) == .typeRegular else { throw StoreError.invalidAudio }
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        try Task.checkCancellation()
        guard try type(at: destination) == .typeRegular else { throw StoreError.invalidAudio }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: destination.path)
        #endif
        do {
            return try duration(of: destination)
        } catch {
            throw StoreError.invalidAudio
        }
    }

    private static func duration(of url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0, (1...32).contains(format.channelCount),
              format.sampleRate.isFinite, format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else {
            throw StoreError.invalidAudio
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw StoreError.invalidAudio }
        return Double(file.length) / format.sampleRate
    }
}
