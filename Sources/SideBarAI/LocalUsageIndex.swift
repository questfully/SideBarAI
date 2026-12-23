import Darwin
import Foundation

/// Counts requests in the session logs of OMP, Claude Code and Codex, reading only what was added since last time.
actor LocalUsageIndex {
    struct Root: Hashable, Sendable {
        let source: LocalUsageSource
        let directory: URL
        let owner: String?
    }

    private struct Scan {
        let id: Int
        let task: Task<Void, Never>
        var waiters = 0
    }

    private static let saveInterval: TimeInterval = 600
    private static let largeScanBytes: Int64 = 64 << 20

    private let roots: [Root]
    private let cacheURL: URL?
    private var files: [String: LocalUsageFile] = [:]
    private var hasLoadedCache = false
    private var hasUnsavedChanges = false
    private var savedAt: Date?
    private var scan: Scan?
    private var scanCount = 0

    init(roots: [Root], cacheURL: URL?) {
        self.roots = roots
        self.cacheURL = cacheURL
    }

    static func live() -> LocalUsageIndex {
        LocalUsageIndex(
            roots: defaultRoots(
                home: FileManager.default.homeDirectoryForCurrentUser,
                environment: ProcessInfo.processInfo.environment
            ),
            cacheURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("com.icelemontees.SideBarAI/local-usage.plist")
        )
    }

    /// Every folder that may hold logs, there or not: a scan skips missing ones, so a tool installed later is counted.
    static func defaultRoots(home: URL, environment: [String: String]) -> [Root] {
        func directory(_ variable: String, default path: String) -> URL {
            if let configured = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !configured.isEmpty {
                return URL(fileURLWithPath: configured, isDirectory: true)
            }
            return home.appendingPathComponent(path, isDirectory: true)
        }
        let omp = directory("PI_CODING_AGENT_DIR", default: ".omp/agent")
        let codex = directory("CODEX_HOME", default: ".codex")
        let extraClaudeFolders = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [])
            .filter { $0.hasPrefix(".claude-") }
            .sorted()

        var roots = [Root(source: .omp, directory: omp.appendingPathComponent("sessions"), owner: nil)]
        roots += ([".claude"] + extraClaudeFolders).map { folder in
            Root(
                source: .claudeCode,
                directory: home.appendingPathComponent(folder).appendingPathComponent("projects"),
                owner: "claude:\(folder)"
            )
        }
        roots += ["sessions", "archived_sessions"].map { folder in
            Root(source: .codex, directory: codex.appendingPathComponent(folder), owner: nil)
        }
        return roots
    }

    func report(now: Date = Date(), calendar: Calendar = .current) async -> LocalUsageReport {
        let today = calendar.startOfDay(for: now)
        let days = (0..<LocalUsageReport.lookbackDays).reversed().compactMap { age in
            calendar.date(byAdding: .day, value: -age, to: today).map { calendar.startOfDay(for: $0) }
        }
        await refresh(modifiedSince: days.first ?? today)
        return makeReport(days: days, now: now)
    }

    func save() {
        guard hasUnsavedChanges, let cacheURL else { return }
        savedAt = Date()
        hasUnsavedChanges = !LocalUsageCache(files).write(to: cacheURL)
    }

    func erase() {
        scan?.task.cancel()
        scan = nil
        files = [:]
        hasLoadedCache = true
        hasUnsavedChanges = false
        savedAt = nil
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }

    /// Callers during a scan share it; it stops early only when all of them are cancelled.
    private func refresh(modifiedSince cutoff: Date) async {
        var current = scan ?? startScan(modifiedSince: cutoff)
        current.waiters += 1
        scan = current
        let (id, task) = (current.id, current.task)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.leaveScan(id) }
        }
    }

    private func startScan(modifiedSince cutoff: Date) -> Scan {
        scanCount += 1
        let id = scanCount
        return Scan(id: id, task: Task(priority: .utility) { await self.runScan(id, modifiedSince: cutoff) })
    }

    private func leaveScan(_ id: Int) {
        guard var current = scan, current.id == id else { return }
        current.waiters -= 1
        scan = current
        if current.waiters == 0 {
            current.task.cancel()
            scan = nil
        }
    }

    private func runScan(_ id: Int, modifiedSince cutoff: Date) async {
        if !hasLoadedCache {
            hasLoadedCache = true
            files = cacheURL.flatMap(LocalUsageCache.files(at:)) ?? [:]
        }
        let result = await LogScanner.scan(roots: roots, known: files, modifiedSince: cutoff)
        // An abandoned or erased scan must not bring its files back.
        guard scan?.id == id else { return }
        scan = nil
        guard let result else { return }
        files = result.files
        if result.hasChanges { hasUnsavedChanges = true }
        if savedAt.map({ Date().timeIntervalSince($0) >= Self.saveInterval }) ?? true { save() }
        // The allocator otherwise keeps over 100 MB of freed memory after a first scan.
        if result.bytesRead > Self.largeScanBytes { malloc_zone_pressure_relief(nil, 0) }
    }

    private func makeReport(days: [Date], now: Date) -> LocalUsageReport {
        struct RowKey: Hashable {
            let day: Int
            let source: LocalUsageSource
            let providerID: String
            let owner: String?
            let model: String
            let project: String
        }

        let dayStarts = days.map { Int(($0.timeIntervalSince1970 / 900).rounded(.up)) }
        let lastQuarterHour = LocalUsageKey.quarterHour(of: now)
        var totals: [RowKey: LocalUsageTotals] = [:]
        for file in files.values {
            for (key, sums) in file.buckets where key.quarterHour <= lastQuarterHour {
                guard let day = dayStarts.lastIndex(where: { $0 <= key.quarterHour }) else { continue }
                let requests = Int(sums.requests)
                let cost = sums.cost(for: key)
                let row = RowKey(
                    day: day, source: file.parser.source, providerID: key.providerID,
                    owner: key.owner, model: key.model, project: key.project
                )
                totals[row, default: LocalUsageTotals()] += LocalUsageTotals(
                    requests: requests, tokens: sums.tokens, cost: cost ?? 0,
                    unpricedRequests: cost == nil ? requests : 0
                )
            }
        }
        let rows = totals.map { key, totals in
            LocalUsageRow(
                day: days[key.day], source: key.source, provider: Provider(ompID: key.providerID),
                owner: key.owner, model: key.model, project: key.project, totals: totals
            )
        }
        return LocalUsageReport(days: days, rows: rows.sorted(by: Self.isOrderedBefore))
    }

    private static func isOrderedBefore(_ lhs: LocalUsageRow, _ rhs: LocalUsageRow) -> Bool {
        if lhs.day != rhs.day { return lhs.day < rhs.day }
        return (lhs.source.rawValue, lhs.provider.rawValue, lhs.owner ?? "", lhs.model, lhs.project)
            < (rhs.source.rawValue, rhs.provider.rawValue, rhs.owner ?? "", rhs.model, rhs.project)
    }
}

/// What is known about one log file, and where to go on reading it.
private struct LocalUsageFile: Sendable {
    var stamp: LogFileStamp
    /// False when the file changed while it was read.
    var isSettled = false
    /// Just after the last complete line parsed.
    var offset: Int64 = 0
    var tailHash: Int64 = 0
    var parser: LocalUsageParser
    var buckets: [LocalUsageKey: LocalUsageSums] = [:]
}

/// Size and modification time alone miss same-size rewrites and replacements.
/// Written to the cache file byte for byte, so all fields have one width.
private struct LogFileStamp: Equatable, Sendable {
    let device: Int64
    let inode: Int64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64

    init?(descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(_ info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = Int64(info.st_dev)
        inode = Int64(bitPattern: UInt64(info.st_ino))
        size = Int64(info.st_size)
        modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
        changedSeconds = Int64(info.st_ctimespec.tv_sec)
        changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
    }

    var modifiedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(modifiedSeconds) + TimeInterval(modifiedNanoseconds) / 1e9)
    }
}

private enum LogScanner {
    struct Result: Sendable {
        let files: [String: LocalUsageFile]
        let hasChanges: Bool
        let bytesRead: Int64
    }

    struct Candidate: Sendable {
        let path: String
        let root: LocalUsageIndex.Root
        let stamp: LogFileStamp
        let known: LocalUsageFile?

        var isUnchanged: Bool {
            guard let known else { return false }
            return known.isSettled && known.stamp == stamp
        }

        var unreadBytes: Int64 {
            guard let known, known.offset <= stamp.size else { return stamp.size }
            return stamp.size - known.offset
        }
    }

    /// nil when cancelled.
    static func scan(
        roots: [LocalUsageIndex.Root], known: [String: LocalUsageFile], modifiedSince cutoff: Date
    ) async -> Result? {
        var files: [String: LocalUsageFile] = [:]
        var lanes: [[Candidate]] = [[], []]
        var laneBytes: [Int64] = [0, 0]
        for candidate in candidates(in: roots, known: known, modifiedSince: cutoff)
            .sorted(by: { $0.unreadBytes > $1.unreadBytes }) {
            if candidate.isUnchanged {
                files[candidate.path] = candidate.known
            } else {
                let lane = laneBytes[0] <= laneBytes[1] ? 0 : 1
                lanes[lane].append(candidate)
                laneBytes[lane] += candidate.unreadBytes
            }
        }

        let read = await withTaskGroup(of: [String: LocalUsageFile].self) { group in
            for lane in lanes where !lane.isEmpty {
                group.addTask(priority: .utility) { readFiles(lane) }
            }
            var merged: [String: LocalUsageFile] = [:]
            for await batch in group { merged.merge(batch) { _, new in new } }
            return merged
        }
        guard !Task.isCancelled else { return nil }
        files.merge(read) { _, new in new }
        return Result(
            files: files, hasChanges: lanes.contains { !$0.isEmpty } || files.count != known.count,
            bytesRead: laneBytes[0] + laneBytes[1]
        )
    }

    private static func candidates(
        in roots: [LocalUsageIndex.Root], known: [String: LocalUsageFile], modifiedSince cutoff: Date
    ) -> [Candidate] {
        var found: [Candidate] = []
        var seen: Set<String> = []
        for root in roots {
            // nil for a missing folder. Folders linked to each other count once, for the first root.
            guard let directory = realpath(root.directory.path, nil) else { continue }
            defer { free(directory) }
            guard seen.insert(String(cString: directory)).inserted else { continue }
            // Several times faster than FileManager, and it brings the stat along.
            var arguments: [UnsafeMutablePointer<CChar>?] = [directory, nil]
            guard let walk = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { continue }
            defer { fts_close(walk) }
            while let entry = fts_read(walk)?.pointee {
                if Task.isCancelled { return [] }
                let length = Int(entry.fts_pathlen)
                // A file last written before the lookback holds nothing inside it.
                guard Int32(entry.fts_info) == FTS_F, length > 6, let name = entry.fts_path,
                      memcmp(name + (length - 6), ".jsonl", 6) == 0,
                      let info = entry.fts_statp, let stamp = LogFileStamp(info.pointee),
                      stamp.modifiedAt >= cutoff else { continue }
                let path = String(cString: name)
                let file = known[path].flatMap {
                    $0.parser.source == root.source && $0.parser.rootOwner == root.owner ? $0 : nil
                }
                found.append(Candidate(path: path, root: root, stamp: stamp, known: file))
            }
        }
        return found
    }

    private static func readFiles(_ candidates: [Candidate]) -> [String: LocalUsageFile] {
        let reader = LogFileReader()
        var files: [String: LocalUsageFile] = [:]
        for candidate in candidates {
            guard !Task.isCancelled else { break }
            files[candidate.path] = autoreleasepool { reader.file(for: candidate) }
        }
        return files
    }
}

/// Reads instead of mapping: a mapped file crashes the app when its writer truncates it.
private final class LogFileReader {
    private static let tailLength: Int64 = 1_024
    private static let initialCapacity = 1 << 20

    private let decoder = JSONDecoder()
    private var capacity = LogFileReader.initialCapacity
    private var buffer = LogFileReader.map(LogFileReader.initialCapacity)

    deinit {
        munmap(buffer, capacity)
    }

    /// Mapped, not allocated: malloc keeps freed blocks of this size, over 100 MB after a full scan.
    private static func map(_ byteCount: Int) -> UnsafeMutableRawPointer {
        guard let memory = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              memory != MAP_FAILED else { fatalError("Out of memory") }
        return memory
    }

    /// nil when the file cannot be read or the scan was cancelled.
    func file(for candidate: LogScanner.Candidate) -> LocalUsageFile? {
        let descriptor = open(candidate.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let stamp = LogFileStamp(descriptor: descriptor) else { return nil }

        var file: LocalUsageFile
        if let known = candidate.known,
           known.stamp.device == stamp.device, known.stamp.inode == stamp.inode, known.offset <= stamp.size,
           tailHash(descriptor, before: known.offset) == known.tailHash {
            file = known
            file.stamp = stamp
        } else {
            file = LocalUsageFile(
                stamp: stamp, parser: LocalUsageParser(source: candidate.root.source, rootOwner: candidate.root.owner)
            )
        }

        let end = readLines(descriptor, from: file.offset) { line in
            if let entry = file.parser.parse(line, decoder: decoder) {
                file.buckets[entry.key, default: LocalUsageSums()] += entry.sums
            }
        }
        guard let end, let hash = tailHash(descriptor, before: end) else { return nil }
        file.offset = end
        file.tailHash = hash
        file.isSettled = LogFileStamp(descriptor: descriptor) == stamp
        return file
    }

    /// Returns the offset after the last complete line; a line without a newline is still being written.
    private func readLines(
        _ descriptor: Int32, from start: Int64, body: (UnsafeRawBufferPointer) -> Void
    ) -> Int64? {
        var lineOffset = start
        var filled = 0
        while true {
            guard !Task.isCancelled else { return nil }
            if filled == capacity { grow() }
            let count = pread(descriptor, buffer + filled, capacity - filled, off_t(lineOffset + Int64(filled)))
            guard count >= 0 else { return nil }
            guard count > 0 else { return lineOffset }

            var lineStart = 0
            var searchStart = filled
            filled += count
            while let newline = memchr(buffer + searchStart, 0x0A, filled - searchStart) {
                let lineEnd = newline - buffer
                body(UnsafeRawBufferPointer(start: buffer + lineStart, count: lineEnd - lineStart))
                lineStart = lineEnd + 1
                searchStart = lineStart
            }
            lineOffset += Int64(lineStart)
            filled -= lineStart
            if lineStart > 0, filled > 0 { memmove(buffer, buffer + lineStart, filled) }
        }
    }

    private func grow() {
        let larger = Self.map(capacity * 2)
        larger.copyMemory(from: buffer, byteCount: capacity)
        munmap(buffer, capacity)
        buffer = larger
        capacity *= 2
    }

    /// FNV-1a over the last bytes before `offset`; enough to notice a rewritten file.
    private func tailHash(_ descriptor: Int32, before offset: Int64) -> Int64? {
        let length = Int(min(offset, Self.tailLength))
        guard pread(descriptor, buffer, length, off_t(offset) - off_t(length)) == length else { return nil }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in UnsafeRawBufferPointer(start: buffer, count: length) {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Int64(bitPattern: hash)
    }
}

/// The index on disk: one string table and flat arrays, so tens of thousands of buckets load quickly.
private struct LocalUsageCache: Codable {
    private struct File: Codable {
        let path: String
        let parser: LocalUsageParser
    }

    // Both records are stored byte for byte; equal field widths keep them free of padding.
    private struct FileRecord {
        let stamp: LogFileStamp
        let isSettled: Int64
        let offset: Int64
        let tailHash: Int64
        let bucketCount: Int64
    }

    private struct BucketRecord {
        let quarterHour: Int32
        let owner: Int32
        let providerID: Int32
        let model: Int32
        let project: Int32
        let priceClass: Int32
    }

    private static let currentVersion = 2

    private let version: Int
    private let strings: [String]
    private let files: [File]
    private let fileRecords: Data
    private let bucketRecords: Data
    private let bucketSums: Data

    init(_ indexed: [String: LocalUsageFile]) {
        var strings: [String] = []
        var positions: [String: Int32] = [:]
        func position(of string: String) -> Int32 {
            if let known = positions[string] { return known }
            let new = Int32(strings.count)
            strings.append(string)
            positions[string] = new
            return new
        }

        var files: [File] = []
        var fileRecords: [FileRecord] = []
        var bucketRecords: [BucketRecord] = []
        var bucketSums: [LocalUsageSums] = []
        for (path, file) in indexed {
            files.append(File(path: path, parser: file.parser))
            fileRecords.append(FileRecord(
                stamp: file.stamp, isSettled: file.isSettled ? 1 : 0, offset: file.offset,
                tailHash: file.tailHash, bucketCount: Int64(file.buckets.count)
            ))
            for (key, sums) in file.buckets {
                bucketRecords.append(BucketRecord(
                    quarterHour: Int32(key.quarterHour), owner: key.owner.map { position(of: $0) } ?? -1,
                    providerID: position(of: key.providerID), model: position(of: key.model),
                    project: position(of: key.project), priceClass: Int32(key.priceClass.rawValue)
                ))
                bucketSums.append(sums)
            }
        }
        version = Self.currentVersion
        self.strings = strings
        self.files = files
        self.fileRecords = Self.pack(fileRecords)
        self.bucketRecords = Self.pack(bucketRecords)
        self.bucketSums = Self.pack(bucketSums)
    }

    static func files(at url: URL) -> [String: LocalUsageFile]? {
        guard let data = try? Data(contentsOf: url),
              let cache = try? PropertyListDecoder().decode(LocalUsageCache.self, from: data) else { return nil }
        return cache.restored()
    }

    /// The file holds project names, so only its owner may read it, from the moment it exists.
    func write(to url: URL) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(self) else { return false }
        let manager = FileManager.default
        let temporary = url.appendingPathExtension("tmp")
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: temporary)
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              (try? data.write(to: temporary)) != nil,
              rename(temporary.path, url.path) == 0 else {
            try? manager.removeItem(at: temporary)
            return false
        }
        return true
    }

    /// nil when anything does not add up: the index is then rebuilt from the logs.
    private func restored() -> [String: LocalUsageFile]? {
        guard version == Self.currentVersion,
              let fileRecords = Self.unpack(self.fileRecords, as: FileRecord.self), fileRecords.count == files.count,
              let bucketRecords = Self.unpack(self.bucketRecords, as: BucketRecord.self),
              let bucketSums = Self.unpack(self.bucketSums, as: LocalUsageSums.self),
              bucketRecords.count == bucketSums.count else { return nil }
        func string(_ position: Int32) -> String? {
            strings.indices.contains(Int(position)) ? strings[Int(position)] : nil
        }

        var result: [String: LocalUsageFile] = [:]
        var next = 0
        for (file, record) in zip(files, fileRecords) {
            guard record.offset >= 0, record.bucketCount >= 0,
                  record.bucketCount <= Int64(bucketRecords.count - next) else { return nil }
            let end = next + Int(record.bucketCount)
            var buckets: [LocalUsageKey: LocalUsageSums] = [:]
            buckets.reserveCapacity(end - next)
            for index in next..<end {
                let bucket = bucketRecords[index]
                let owner = string(bucket.owner)
                guard owner != nil || bucket.owner == -1,
                      let providerID = string(bucket.providerID), let model = string(bucket.model),
                      let project = string(bucket.project),
                      Int(exactly: bucketSums[index].requests) != nil else { return nil }
                let key = LocalUsageKey(
                    quarterHour: Int(bucket.quarterHour), owner: owner, providerID: providerID, model: model,
                    project: project, priceClass: PriceClass(rawValue: UInt8(truncatingIfNeeded: bucket.priceClass))
                )
                buckets[key] = bucketSums[index]
            }
            next = end
            result[file.path] = LocalUsageFile(
                stamp: record.stamp, isSettled: record.isSettled == 1, offset: record.offset,
                tailHash: record.tailHash, parser: file.parser, buckets: buckets
            )
        }
        return result
    }

    private static func pack<Record>(_ records: [Record]) -> Data {
        records.withUnsafeBytes { Data($0) }
    }

    /// Copies, because the bytes of a decoded `Data` may not be aligned.
    private static func unpack<Record>(_ data: Data, as type: Record.Type) -> [Record]? {
        let stride = MemoryLayout<Record>.stride
        guard data.count.isMultiple(of: stride) else { return nil }
        return [Record](unsafeUninitializedCapacity: data.count / stride) { buffer, count in
            count = data.copyBytes(to: buffer) / stride
        }
    }
}
