import Darwin
import Foundation

/// A persistent, per-CA secret. Unlike local.key this survives application exit.
/// File permissions isolate users, not processes running under the same uid.
struct GatewayKeyFile: Sendable {
    let home: URL  // Application Support/SilkDesk
    let id: UUID
    var directory: URL { home.appendingPathComponent("Security", isDirectory: true) }
    var url: URL { directory.appendingPathComponent(id.uuidString + ".key") }
    var marker: String { "gatewayFileKey." + id.uuidString }

    private func checkDirectory(_ path: URL, create: Bool, privateMode: Bool) throws -> Bool {
        var info = stat()
        if create && Darwin.mkdir(path.path, 0o700) != 0 && errno != EEXIST {
            throw LANHTTPS.Failure("key-file-io")
        }
        guard Darwin.lstat(path.path, &info) == 0 else {
            if !create && errno == ENOENT { return false }
            throw LANHTTPS.Failure("key-file-io")
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              privateMode ? info.st_mode & 0o777 == 0o700 : info.st_mode & 0o022 == 0 else {
            throw LANHTTPS.Failure("key-file-permissions")
        }
        return true
    }

    // Only ENOENT means absent. Never fall back to a different key on an
    // unsafe, inaccessible or malformed file.
    func read() throws -> Data? {
        guard try checkDirectory(home, create: false, privateMode: false),
              try checkDirectory(directory, create: false, privateMode: true) else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw LANHTTPS.Failure(errno == ELOOP ? "key-file-permissions" : "key-file-io")
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o777 == 0o600 else {
            throw LANHTTPS.Failure("key-file-permissions")
        }
        guard info.st_size == 32 else { throw LANHTTPS.Failure("key-file-invalid") }
        guard let data = try? file.read(upToCount: 33), data.count == 32 else {
            throw LANHTTPS.Failure("key-file-io")
        }
        return data
    }

    func validate(_ key: Data) throws {
        guard let stored = try read() else { throw LANHTTPS.Failure("key-file-missing") }
        guard stored == key else { throw LANHTTPS.Failure("key-file-invalid") }
    }

    func install(_ key: Data) throws {
        guard key.count == 32 else { throw LANHTTPS.Failure("key-file-invalid") }
        _ = try checkDirectory(home, create: true, privateMode: false)
        _ = try checkDirectory(directory, create: true, privateMode: true)
        do {
            try writeAtomicPrivateFile(key, to: url, replaceExisting: false)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            // Concurrent migrations may agree on the same old key. Verify below.
        } catch {
            throw LANHTTPS.Failure("key-file-io")
        }
        try validate(key)
        // A lost local key is not an invitation to generate a new CA or query
        // the login keychain again.
        UserDefaults.standard.set(true, forKey: marker)
    }
}
