import Foundation
import Darwin

struct GatewayLaunch: Encodable, Sendable {
    let cidrs: [String]
    let tunnels: [String: GatewayTunnel]
    let hostname: String
    let port: UInt16
    let backend: UInt16
    let directory: String
    let key: Data
    let secret: String
    let pin: Data?
}

final class GatewayProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let channel = DispatchQueue(label: "org.eu.doufei.silkdesk.gateway.ipc")

    init(binary: URL, launch: GatewayLaunch) throws {
        process.executableURL = binary
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["HOME": NSHomeDirectory(), "GOMEMLIMIT": "96MiB"]
        var data = try JSONEncoder().encode(launch)
        data.append(10)
        try process.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try input.fileHandleForWriting.write(contentsOf: data) }
        catch { process.terminate(); throw error }
    }

    var running: Bool { process.isRunning }
    func stop() async {
        try? input.fileHandleForWriting.close()
        await Task.detached { [self] in
            for _ in 0..<100 {
                if !process.isRunning { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if process.isRunning { process.terminate() }
            for _ in 0..<50 {
                if !process.isRunning { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }.value
    }

    func exchange(_ update: GatewayUpdate?) async throws -> GatewayReply {
        let timeout = DispatchWorkItem { [weak self] in
            if let self, self.process.isRunning { self.process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timeout)
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { cont in
            channel.async { [self] in
                do {
                    if let update {
                        var frame = try JSONEncoder().encode(update)
                        frame.append(10)
                        try input.fileHandleForWriting.write(contentsOf: frame)
                    }
                    var data = Data()
                    while data.count < 65536 {
                        let bytes = output.fileHandleForReading.availableData
                        if bytes.isEmpty { throw LANHTTPS.Failure("Gateway offline") }
                        data.append(bytes)
                        if data.contains(10) { break }
                    }
                    cont.resume(returning: try JSONDecoder().decode(GatewayReply.self, from: data))
                } catch { cont.resume(throwing: error) }
            }
        }
    }
}
