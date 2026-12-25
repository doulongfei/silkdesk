import Foundation
import CryptoKit
import Darwin

// All methods that touch storage run on HTTPFileIO. A task never resolves a
// Finder ticket a second time, including when the display or login ID changes.
struct TransferDirectory: Sendable, Codable {
    let url: URL
    let device: dev_t
    let inode: ino_t

    init(_ url: URL) throws {
        self.url = url.standardizedFileURL
        var st = stat()
        guard lstat(self.url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              self.url.resolvingSymlinksInPath().path == self.url.path else { throw TransferAPI.target }
        device = st.st_dev
        inode = st.st_ino
    }

    func check() throws {
        let now = try TransferDirectory(url)
        guard device == now.device, inode == now.inode else { throw TransferAPI.target }
    }

    func open() throws -> Int32 {
        try check()
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var st = stat()
        guard fd >= 0, fstat(fd, &st) == 0, device == st.st_dev, inode == st.st_ino else {
            if fd >= 0 { Darwin.close(fd) }
            throw TransferAPI.target
        }
        return fd
    }

    func checkSpace(_ size: Int) throws {
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
           let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value,
           free < Int64(size) + 64 * 1024 * 1024 { throw TransferAPI.space }
    }
}

struct TransferManifestItem: Codable, Equatable, Sendable {
    let path: String
    let directory: Bool
    let size: Int

    static func prepare(_ manifest: [Self], total: Int, directory: TransferDirectory,
                        platform: PlatformTransfer, batch: String, destination: String,
                        allowed: @Sendable () -> Bool) throws -> [TransferSlot] {
        try directory.check()
        try directory.checkSpace(total)
        var sum = 0
        let parsed = try manifest.map { row -> [String] in
            guard row.size >= 0, row.size <= TransferAPI.limit - sum, !row.directory || row.size == 0,
                  let path = PlatformTransfer.parseSafeRelativePath(row.path, percentDecode: false)
            else { throw TransferAPI.invalid }
            sum += row.size
            return path
        }
        guard sum == total else { throw TransferAPI.invalid }
        var folders = [String: TransferDirectory]()
        var result = [TransferSlot]()
        for (row, parts) in zip(manifest, parsed) {
            guard allowed() else { throw TransferAPI.interrupted }
            var current = directory
            var key = ""
            for segment in parts.prefix(row.directory ? parts.count : parts.count - 1) {
                let top = key.isEmpty
                key += "/" + segment
                if let folder = folders[key] {
                    current = folder
                    continue
                }
                try current.check()
                let child: URL
                if top {
                    let name = try platform.resolveOrReserveTopDir(in: directory.url, destination: destination,
                                                                 transferId: batch, requestedTopDir: segment)
                    child = directory.url.appendingPathComponent(name, isDirectory: true)
                } else {
                    child = try PlatformTransfer.ensureSafeSubdirectories(under: current.url, segments: [segment])
                }
                current = try TransferDirectory(child)
                folders[key] = current
            }
            let leaf = row.directory ? current.url.lastPathComponent : parts.last!
            let root = folders["/" + parts[0]] ?? current
            result.append(TransferSlot(item: row, parent: current, root: root, name: leaf))
        }
        return result
    }
}

// The crash journal is only a cleanup index. It never restores an authorization
// or allows an old process to resume. Never follow a renamed directory or link.
struct TransferPart: Codable, Sendable {
    let id: UUID
    let parent: TransferDirectory
    let device: dev_t
    let inode: ino_t
    let birth: Int
    let pid: Int32
    var name: String { ".silkdesk-\(id.uuidString).part" }
    private static var journal: URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SilkDeskParts", isDirectory: true)
    }
    private var record: URL { Self.journal.appendingPathComponent(id.uuidString) }

    static func create(_ parent: TransferDirectory, fd: Int32) throws -> TransferPart {
        let id = UUID()
        let name = ".silkdesk-\(id.uuidString).part"
        let file = openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw errno == ENOSPC ? TransferAPI.space : TransferAPI.target }
        defer { Darwin.close(file) }
        var st = stat()
        guard fstat(file, &st) == 0 else { throw TransferAPI.target }
        let part = Self(id: id, parent: parent, device: st.st_dev, inode: st.st_ino,
                        birth: st.st_birthtimespec.tv_sec, pid: getpid())
        do {
            try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            _ = try TransferDirectory(journal)
            try JSONEncoder().encode(part).write(to: part.record, options: .atomic)
            return part
        } catch {
            part.discard()
            throw TransferAPI.space
        }
    }

    func matches(_ st: stat) -> Bool {
        st.st_mode & S_IFMT == S_IFREG && st.st_dev == device && st.st_ino == inode &&
            st.st_birthtimespec.tv_sec == birth && st.st_nlink == 1
    }

    func verify(fd: Int32) throws {
        var st = stat()
        guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0, matches(st) else { throw TransferAPI.target }
    }

    func forget() { _ = Darwin.unlink(record.path) }

    func discard() {
        guard let fd = try? parent.open() else { return }
        defer { Darwin.close(fd) }
        if (try? verify(fd: fd)) != nil { _ = unlinkat(fd, name, 0) }
        forget()
    }

    static func reap() {
        guard (try? TransferDirectory(journal)) != nil,
              let records = try? FileManager.default.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
        else { return }
        for record in records {
            guard let id = UUID(uuidString: record.lastPathComponent),
                  let bytes = try? Data(contentsOf: record),
                  let part = try? JSONDecoder().decode(Self.self, from: bytes), part.id == id,
                  part.pid > 0, kill(part.pid, 0) != 0, errno == ESRCH else { continue }
            part.discard()
        }
    }
}

struct TransferStamp: Sendable, Equatable {
    let size: Int
    private let msec, mnsec, csec, cnsec: Int
    init(fd: Int32) throws {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= 0 else { throw TransferAPI.target }
        size = Int(st.st_size)
        msec = st.st_mtimespec.tv_sec
        mnsec = st.st_mtimespec.tv_nsec
        csec = st.st_ctimespec.tv_sec
        cnsec = st.st_ctimespec.tv_nsec
    }
}

// A short write may change ctime even after truncate. Only trust a new
// stamp when we independently verify the entire acknowledged prefix.
struct RolledBackWrite: Error {
    let stamp: TransferStamp
}

struct TransferSlot: Sendable {
    let item: TransferManifestItem
    let parent: TransferDirectory
    let root: TransferDirectory
    let name: String
    var offset = 0
    var chain = ""
    var part: TransferPart?
    var stamp: TransferStamp?
    var receipt: String?

    func rollback(_ handle: FileHandle) throws -> TransferStamp {
        try handle.truncate(atOffset: UInt64(offset))
        let restored = try TransferStamp(fd: handle.fileDescriptor)
        guard restored.size == offset else { throw TransferAPI.corrupt }
        try handle.seek(toOffset: 0)
        var verified = ""
        var remaining = offset
        while remaining > 0 {
            let count = min(remaining, TransferAPI.block)
            guard let block = try handle.read(upToCount: count), block.count == count else { throw TransferAPI.corrupt }
            verified = TransferAPI.hash(Data((verified + TransferAPI.hash(block)).utf8))
            remaining -= count
        }
        guard verified == chain, try TransferStamp(fd: handle.fileDescriptor) == restored else { throw TransferAPI.corrupt }
        return restored
    }

    // The in-memory commitment is SHA256(previous hex || block SHA256 hex).
    // Never append unverified bytes or infer an offset from the file length.
    func apply(bytes: Data?, digest: String, expected: String,
               allowed: @Sendable () -> Bool) throws -> Self {
        guard receipt == nil, allowed() else { throw TransferAPI.interrupted }
        var next = self
        if let bytes {
            guard !item.directory, offset < item.size, bytes.count == min(TransferAPI.block, item.size - offset),
                  TransferAPI.hash(bytes) == digest else { throw TransferAPI.corrupt }
            next.chain = TransferAPI.hash(Data((chain + digest).utf8))
            next.offset += bytes.count
        } else if offset != item.size { throw TransferAPI.invalid }
        guard expected == next.chain else { throw TransferAPI.corrupt }
        try root.check()
        let fd = try parent.open()
        defer { Darwin.close(fd) }
        if item.directory {
            next.receipt = name
            return next
        }
        if let bytes { try parent.checkSpace(bytes.count) }
        let tmp = try part ?? TransferPart.create(parent, fd: fd)
        next.part = tmp
        var success = false
        defer { if !success && part == nil { tmp.discard() } }
        let file = openat(fd, tmp.name, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { throw TransferAPI.target }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(file, &st) == 0, tmp.matches(st), st.st_size == offset else { throw TransferAPI.target }
        if let stamp, try TransferStamp(fd: file) != stamp { throw TransferAPI.target }
        guard allowed() else { throw TransferAPI.interrupted }
        if let bytes {
            try handle.seek(toOffset: UInt64(offset))
            do {
                try handle.write(contentsOf: bytes)
                next.stamp = try TransferStamp(fd: file)
                guard next.stamp?.size == next.offset else { throw TransferAPI.space }
            } catch {
                guard part != nil else { throw TransferAPI.space }
                guard let stamp = try? rollback(handle) else { throw TransferAPI.corrupt }
                throw RolledBackWrite(stamp: stamp)
            }
        } else {
            try handle.synchronize()
            try parent.check()
            try tmp.verify(fd: fd)
            guard allowed() else { throw TransferAPI.interrupted }
            let published = try PlatformTransfer.reserveFile(in: parent.url, filename: name) { url -> URL? in
                guard allowed() else { throw TransferAPI.interrupted }
                if renameatx_np(fd, tmp.name, fd, url.lastPathComponent, UInt32(RENAME_EXCL)) == 0 { return url }
                if errno == EEXIST { return nil }
                throw TransferAPI.target
            }
            next.receipt = published.lastPathComponent
            next.part = nil
            tmp.forget()
        }
        success = true
        return next
    }
}

// A single descriptor pins the original file or the one coordinated ZIP.
// A changed version, even at the same path and size, invalidates the range.
struct TransferSource: Sendable {
    let file: HTTPFileBody
    let stamp: TransferStamp
    let tag = "\"\(UUID().uuidString)\""
    init(_ file: HTTPFileBody) throws {
        self.file = file
        stamp = try TransferStamp(fd: file.handle.fileDescriptor)
        guard stamp.size == file.count else { throw TransferAPI.source }
    }
    func read(from start: Int, through last: Int) throws -> Data {
        let fd = file.handle.fileDescriptor
        guard start >= 0, start <= last, last < file.count, last - start < TransferAPI.block,
              try TransferStamp(fd: fd) == stamp else { throw TransferAPI.source }
        let size = last - start + 1
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, size, off_t(start)) }
        guard count == size, try TransferStamp(fd: fd) == stamp else { throw TransferAPI.source }
        return data
    }
}
