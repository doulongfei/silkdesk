import Foundation
import XCTest
@testable import TailRemote

extension UpdaterMenuTests {
    func testSignedFeedBoundaries() throws {
        let key = fixtureSigner.publicKey.rawRepresentation
        let bytes = manifestJSON(version: "1.0.0-beta.3", channel: "beta")
        let verified = try SignedUpdate.verify(bytes, key: key, channel: "beta")
        XCTAssertEqual(verified.version, "1.0.0-beta.3")
        XCTAssertTrue(verified.platforms["macos-x86_64"]?.url?.hasSuffix("-x86_64.zip") == true)
        let wrongArch = manifestJSON(version: "1.2.0", channel: "stable", badIntel: true)
        XCTAssertThrowsError(try SignedUpdate.verify(wrongArch, key: key, channel: "stable"))
        XCTAssertThrowsError(try SignedUpdate.verify(bytes, key: Product.updateKey, channel: "beta"))
        XCTAssertThrowsError(try SignedUpdate.verify(bytes, key: key, channel: "stable"))
        let bad = manifestJSON(version: "1.0.0", channel: "beta", foreign: true)
        XCTAssertThrowsError(try SignedUpdate.verify(bad, key: key, channel: "beta"))
        let envelope = try JSONDecoder().decode(SignedUpdate.Envelope.self, from: bytes)
        let changed = SignedUpdate.Envelope(payload: envelope.payload + Data([32]), signature: envelope.signature)
        XCTAssertThrowsError(try SignedUpdate.verify(JSONEncoder().encode(changed), key: key, channel: "beta"))
        XCTAssertThrowsError(try SignedUpdate.verify(envelope.payload, key: key, channel: "beta"))
    }

    func testBetaToStableHandoff() throws {
        let key = fixtureSigner.publicKey.rawRepresentation
        let bridge = manifestJSON(version: "1.0.0", channel: "beta")
        let stable = manifestJSON(version: "1.0.0", channel: "stable")
        let offeredVersion = try XCTUnwrap(SignedUpdate.verify(bridge, key: key, channel: "beta").version)
        XCTAssertTrue(SemVer.isNewer(offeredVersion, than: "1.0.0-beta.2"))
        let stableVersion = try XCTUnwrap(SignedUpdate.verify(stable, key: key, channel: "stable").version)
        XCTAssertEqual(stableVersion, offeredVersion)
        XCTAssertFalse(SemVer.isNewer(stableVersion, than: offeredVersion))
        XCTAssertThrowsError(try SignedUpdate.verify(bridge, key: key, channel: "stable"))
        XCTAssertThrowsError(try SignedUpdate.verify(stable, key: key, channel: "beta"))
        let prerelease = manifestJSON(version: "1.1.0-beta.1", channel: "stable")
        XCTAssertThrowsError(try SignedUpdate.verify(prerelease, key: key, channel: "stable"))
    }

    func testSemVerStrictness() {
        XCTAssertTrue(SemVer.isNewer("1.0.0-beta.10", than: "1.0.0-beta.2"))
        XCTAssertTrue(SemVer.isNewer("1.0.0", than: "1.0.0-beta.10"))
        XCTAssertFalse(SemVer.isNewer("1.0.0-beta.10", than: "1.0.0"))
        XCTAssertFalse(SemVer.isNewer("1.0.0-beta.1", than: "1.0.0-beta.1"))
        XCTAssertFalse(SemVer.isNewer("1.0.0-beta.xyz", than: "0.0.1"))
        XCTAssertFalse(SemVer.isNewer("2.0.0", than: "2.0.0"))
        XCTAssertFalse(SemVer.isNewer("1.9.9", than: "2.0.0"))
        XCTAssertTrue(SemVer.isNewer("2.0.1", than: "2.0.0"))
        XCTAssertTrue(SemVer.isNewer("v2.1.0", than: "2.0.0"))
        XCTAssertFalse(SemVer.isNewer("2.0.0", than: ""))
        XCTAssertFalse(SemVer.isNewer("2.0.0", than: "unknown"))
        XCTAssertFalse(SemVer.isNewer("2.0.0", than: "1..0"))
        XCTAssertFalse(SemVer.isNewer("2.0.0", than: "garbage"))
        XCTAssertFalse(SemVer.isNewer("garbage", than: "2.0.0"))
    }

    func testExecutableSymlinkResolutionAndEqualVersionRejection() async throws {
        let fm = FileManager.default
        let realAppsDir = fixtureRoot.appendingPathComponent("RealApps", isDirectory: true)
        let realApp = try createAppBundle(
            at: realAppsDir.appendingPathComponent("SilkDesk.app", isDirectory: true),
            version: "2.0.0"
        )
        let realExec = realApp.appendingPathComponent("Contents/MacOS/SilkDesk")
        let brewBin = fixtureRoot.appendingPathComponent("homebrew/bin", isDirectory: true)
        try fm.createDirectory(at: brewBin, withIntermediateDirectories: true)

        // Direct symlink from homebrew/bin/silkdesk -> RealApps/SilkDesk.app/Contents/MacOS/SilkDesk
        let directLink = brewBin.appendingPathComponent("silkdesk")
        try fm.createSymbolicLink(at: directLink, withDestinationURL: realExec)

        // Chained symlink
        let chainedLink = brewBin.appendingPathComponent("silkdesk-chain")
        try fm.createSymbolicLink(at: chainedLink, withDestinationURL: directLink)

        // Symlinked .app parent directory
        let linkedAppsDir = fixtureRoot.appendingPathComponent("LinkedApps", isDirectory: true)
        try fm.createSymbolicLink(at: linkedAppsDir, withDestinationURL: realAppsDir)
        let viaLinkedApp = linkedAppsDir.appendingPathComponent("SilkDesk.app/Contents/MacOS/SilkDesk")

        let expectedCanonicalApp = try XCTUnwrap(InstalledAppBundle.resolve(executableURL: realExec))
        for candidate in [directLink, chainedLink, viaLinkedApp] {
            let resolved = InstalledAppBundle.resolve(executableURL: candidate)
            XCTAssertEqual(resolved, expectedCanonicalApp)
            XCTAssertEqual(resolved?.version, "2.0.0")
        }

        let symlinkUpdater = makeTestUpdater(executableURL: directLink)
        XCTAssertEqual(symlinkUpdater.currentVersion, "2.0.0")

        // Equal version (2.0.0) must stay idle
        let equalManifest = manifestJSON(version: "2.0.0")
        StubUpdaterURLProtocol.installHandler { _, proto in
            proto.respond(headers: ["Content-Type": "application/json"], data: equalManifest)
        }
        await symlinkUpdater.checkForUpdates(manual: false, showAlerts: false)
        XCTAssertEqual(symlinkUpdater.state, .idle)

        // Newer version (2.1.0) must become available
        let newerManifest = manifestJSON(version: "2.1.0")
        StubUpdaterURLProtocol.installHandler { _, proto in
            proto.respond(headers: ["Content-Type": "application/json"], data: newerManifest)
        }
        await symlinkUpdater.checkForUpdates(manual: false, showAlerts: false)
        XCTAssertEqual(symlinkUpdater.availableRelease?.version, "2.1.0")
    }

    func testOrdinaryDirectoryAndMalformedBundlesAreRejected() async throws {
        let fm = FileManager.default
        let brewBin = fixtureRoot.appendingPathComponent("ordinary/homebrew/bin", isDirectory: true)
        try fm.createDirectory(at: brewBin, withIntermediateDirectories: true)
        let standaloneExec = brewBin.appendingPathComponent("silkdesk")
        let brewSentinel = brewBin.appendingPathComponent("brew")
        let gitSentinel = brewBin.appendingPathComponent("git")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: standaloneExec)
        try Data("brew-sentinel".utf8).write(to: brewSentinel)
        try Data("git-sentinel".utf8).write(to: gitSentinel)

        XCTAssertNil(InstalledAppBundle.resolve(executableURL: standaloneExec))
        let standaloneUpdater = makeTestUpdater(executableURL: standaloneExec)
        XCTAssertNotEqual(standaloneUpdater.currentVersion, "1.0.0")

        let networkHit = Locked(false)
        StubUpdaterURLProtocol.installHandler { _, proto in
            networkHit.value = true
            proto.respond(headers: ["Content-Type": "application/json"], data: Data())
        }

        // Automatic check stays quietly .idle without hitting network
        await standaloneUpdater.checkForUpdates(manual: false, showAlerts: false)
        XCTAssertEqual(standaloneUpdater.state, .idle)
        XCTAssertFalse(networkHit.value)

        // Manual check returns clear error without hitting network
        let manualError = await standaloneUpdater.checkForUpdates(manual: true, showAlerts: false)
        XCTAssertNotNil(manualError)
        XCTAssertEqual(standaloneUpdater.state, .idle)
        XCTAssertFalse(networkHit.value)

        // Direct install fails immediately before download and leaves sentinel files untouched
        let fakeRelease = UpdateRelease(
            version: "99.0.0",
            notes: "",
            urls: [URL(string: "https://example.invalid/downloads/SilkDesk-99.0.0.zip")!],
            sha256: String(repeating: "a", count: 64)
        )
        standaloneUpdater.install(release: fakeRelease)
        if case .error = standaloneUpdater.state {} else {
            XCTFail("Expected .error when installing outside valid SilkDesk.app, got \(standaloneUpdater.state)")
        }
        XCTAssertFalse(networkHit.value)
        XCTAssertEqual(try String(contentsOf: brewSentinel, encoding: .utf8), "brew-sentinel")
        XCTAssertEqual(try String(contentsOf: gitSentinel, encoding: .utf8), "git-sentinel")

        // Malformed bundles must be rejected
        let wrongID = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("WrongID.app", isDirectory: true),
            bundleID: "com.example.other"
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: wrongID))

        let wrongType = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("WrongType.app", isDirectory: true),
            packageType: "FMWK"
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: wrongType))

        let traversalExec = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("TraversalExec.app", isDirectory: true),
            executableName: "../MacOS/SilkDesk",
            actualExecutableName: "SilkDesk"
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: traversalExec))

        let missingVersion = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("MissingVer.app", isDirectory: true),
            version: nil
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: missingVersion))

        let badVersion = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("BadVer.app", isDirectory: true),
            version: "not-a-semver"
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: badVersion))

        // Symlinked Info.plist must be rejected
        let symlinkPlistApp = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("SymlinkPlist.app", isDirectory: true)
        )
        let realPlistCopy = fixtureRoot.appendingPathComponent("external-Info.plist")
        let plistPath = symlinkPlistApp.appendingPathComponent("Contents/Info.plist")
        try fm.moveItem(at: plistPath, to: realPlistCopy)
        try fm.createSymbolicLink(at: plistPath, withDestinationURL: realPlistCopy)
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: symlinkPlistApp))

        // Symlinked .app bundle itself must be rejected by validate()
        let symlinkedApp = fixtureRoot.appendingPathComponent("Symlinked.app")
        try fm.createSymbolicLink(
            at: symlinkedApp,
            withDestinationURL: fixtureRoot.appendingPathComponent("Applications/SilkDesk.app")
        )
        XCTAssertNil(InstalledAppBundle.validate(appBundleURL: symlinkedApp))
    }

    func testSwapHelperRejectsOrdinaryDirectorySymlinkAndWrongBundleID() throws {
        let fm = FileManager.default
        let target = try createAppBundle(at: fixtureRoot.appendingPathComponent("valid/SilkDesk.app"))
        let next = try createAppBundle(at: fixtureRoot.appendingPathComponent("new/SilkDesk.app"), version: "2.1.0")
        let link = fixtureRoot.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let ordinary = fixtureRoot.appendingPathComponent("homebrew/bin", isDirectory: true)
        try fm.createDirectory(at: ordinary, withIntermediateDirectories: true)
        let sentinel = ordinary.appendingPathComponent("brew")
        try Data("ok".utf8).write(to: sentinel)
        let wrong = try createAppBundle(at: fixtureRoot.appendingPathComponent("Other.app"),
                                        bundleID: "com.example.other")
        for invalid in [ordinary, link, wrong] {
            XCTAssertThrowsError(try UpdateReplacement.replace(
                target: invalid, incoming: next, expected: "2.1.0", verify: { _ in true },
                open: { _ in XCTFail("Must not launch an invalid target"); return false }))
        }
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "ok")
        XCTAssertEqual(InstalledAppBundle.validate(appBundleURL: target)?.version, "2.0.0")
        XCTAssertTrue(fm.fileExists(atPath: wrong.appendingPathComponent("Contents/Info.plist").path))
    }

    func testAtomicContentsSwapPreservesAppDirectoryAndCLILink() throws {
        let fm = FileManager.default
        let apps = fixtureRoot.appendingPathComponent("Applications", isDirectory: true)
        let target = try createAppBundle(at: apps.appendingPathComponent("SilkDesk.app"))
        let next = try createAppBundle(at: fixtureRoot.appendingPathComponent("new/SilkDesk.app"), version: "2.1.0")
        let link = fixtureRoot.appendingPathComponent("silkdesk-cli")
        try fm.createSymbolicLink(at: link, withDestinationURL: target.appendingPathComponent("Contents/MacOS/SilkDesk"))
        let sentinel = apps.appendingPathComponent("other")
        try Data("unrelated".utf8).write(to: sentinel)
        let identity = try fileID(target)
        let prior = try fileID(target.appendingPathComponent("Contents"))
        var opened: [URL] = []
        try UpdateReplacement.replace(target: target, incoming: next, expected: "2.1.0",
                                      verify: { _ in true }, open: { url in
            opened.append(url)
            XCTAssertEqual(try? self.fileID(target), identity)
            XCTAssertEqual((try? fm.contentsOfDirectory(atPath: apps.path))?.filter { $0.hasSuffix(".app") }, ["SilkDesk.app"])
            return true
        })
        XCTAssertEqual(opened, [target])
        XCTAssertEqual(try fileID(target), identity)
        XCTAssertNotEqual(try fileID(target.appendingPathComponent("Contents")), prior)
        XCTAssertEqual(InstalledAppBundle.resolve(executableURL: link)?.version, "2.1.0")
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "unrelated")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: apps.path).sorted(), ["SilkDesk.app","other"])
    }

    func testSwapRollsBackOnFailedLaunchOrPostSwapVerification() throws {
        for failVerify in [true, false] {
            let apps = fixtureRoot.appendingPathComponent("apps-\(failVerify)", isDirectory: true)
            let target = try createAppBundle(at: apps.appendingPathComponent("SilkDesk.app"))
            let next = try createAppBundle(at: fixtureRoot.appendingPathComponent("new-\(failVerify)/SilkDesk.app"), version: "2.1.0")
            let identity = try fileID(target)
            let contents = try fileID(target.appendingPathComponent("Contents"))
            var opened: [String] = []
            XCTAssertThrowsError(try UpdateReplacement.replace(
                target: target, incoming: next, expected: "2.1.0",
                verify: { url in
                    !(failVerify && url == target && InstalledAppBundle.validate(appBundleURL: url)?.version == "2.1.0")
                }, open: { url in
                    let version = InstalledAppBundle.validate(appBundleURL: url)?.version ?? "invalid"
                    opened.append(version)
                    return version == "2.0.0"
                }))
            XCTAssertEqual(opened, failVerify ? ["2.0.0"] : ["2.1.0", "2.0.0"])
            XCTAssertEqual(try fileID(target), identity)
            XCTAssertEqual(try fileID(target.appendingPathComponent("Contents")), contents)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: apps.path), ["SilkDesk.app"])
        }
    }

    func testStartupReceiptFailureSemantics() throws {
        for earlyExit in [true, false] {
            let apps = fixtureRoot.appendingPathComponent("startup-\(earlyExit)", isDirectory: true)
            let target = try createAppBundle(at: apps.appendingPathComponent("SilkDesk.app"))
            let next = try createAppBundle(at: fixtureRoot.appendingPathComponent("next-\(earlyExit)/SilkDesk.app"), version: "2.1.0")
            let identity = try fileID(target)
            var launches = 0
            XCTAssertThrowsError(try UpdateReplacement.replace(target: target, incoming: next, expected: "2.1.0",
                verify: { _ in true }, confirm: { _ in earlyExit ? .exited : .unknown },
                open: { _ in launches += 1; return true }))
            XCTAssertEqual(launches, earlyExit ? 2 : 1)
            XCTAssertEqual(try fileID(target), identity)
            XCTAssertEqual(InstalledAppBundle.validate(appBundleURL: target)?.version, earlyExit ? "2.0.0" : "2.1.0")
            let backups = try FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".silkdesk-") }
            XCTAssertEqual(backups.count, earlyExit ? 0 : 1)
            if let backup = backups.first {
                XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("recovery.json").path))
                XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("Contents/Info.plist").path))
            }
        }
    }

    func testCopyAndVersionFailuresRelaunchOnlyTheIntactApp() throws {
        let fm = FileManager.default
        let apps = fixtureRoot.appendingPathComponent("apps", isDirectory: true)
        let target = try createAppBundle(at: apps.appendingPathComponent("SilkDesk.app"))
        let next = try createAppBundle(at: fixtureRoot.appendingPathComponent("new/SilkDesk.app"), version: "2.1.0")
        let file = next.appendingPathComponent("Contents/no-read")
        try Data("cannot copy".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        var opened: [String] = []
        for version in ["2.1.0", "2.2.0"] {
            XCTAssertThrowsError(try UpdateReplacement.replace(
                target: target, incoming: next, expected: version, verify: { _ in true },
                open: { url in
                    opened.append(InstalledAppBundle.validate(appBundleURL: url)?.version ?? "missing")
                    return true
                }))
        }
        XCTAssertEqual(opened, ["2.0.0", "2.0.0"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: apps.path), ["SilkDesk.app"])
        XCTAssertNotEqual(UpdateReplacement.runChild(["test", UpdateReplacement.command, "../bad", "2.1.0", "0"]), 0)
    }

    private func fileID(_ url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value
    }

    func testVerifyAndStageUpdateAcceptsSignedNewerAppAndRejectsInvalidArchive() throws {
        let fm = FileManager.default
        let installedAppURL = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("archive-test/Installed/SilkDesk.app", isDirectory: true),
            version: "2.0.0",
            adHocSign: true
        )
        let installed = try XCTUnwrap(InstalledAppBundle.validate(appBundleURL: installedAppURL))

        // Valid ad-hoc signed 2.1.0 archive
        let validApp = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("archive-test/ValidSrc/SilkDesk.app", isDirectory: true),
            version: "2.1.0",
            adHocSign: true
        )
        let validZip = fixtureRoot.appendingPathComponent("archive-test/valid.zip")
        try zipDirectory(validApp, to: validZip)
        let validHex = try sha256Hex(of: validZip)
        XCTAssertThrowsError(try AppUpdater.verifyAndStageUpdate(zipURL: validZip, expectedHex: validHex, installedApp: installed, expectedVersion: "2.1.1"))
        let staged = try AppUpdater.verifyAndStageUpdate(zipURL: validZip, expectedHex: validHex, installedApp: installed, expectedVersion: "2.1.0")
        defer { try? fm.removeItem(at: staged.stageDir) }
        XCTAssertEqual(InstalledAppBundle.validate(appBundleURL: staged.extractedApp)?.version, "2.1.0")

        // Wrong bundle ID archive must be rejected
        let wrongIDApp = try createAppBundle(
            at: fixtureRoot.appendingPathComponent("archive-test/WrongIDSrc/SilkDesk.app", isDirectory: true),
            version: "2.1.0",
            bundleID: "com.example.imposter",
            adHocSign: true
        )
        let wrongIDZip = fixtureRoot.appendingPathComponent("archive-test/wrong-id.zip")
        try zipDirectory(wrongIDApp, to: wrongIDZip)
        let wrongIDHex = try sha256Hex(of: wrongIDZip)
        XCTAssertThrowsError(try AppUpdater.verifyAndStageUpdate(zipURL: wrongIDZip, expectedHex: wrongIDHex, installedApp: installed))

        // Symlinked .app inside archive must be rejected
        let symlinkSrcDir = fixtureRoot.appendingPathComponent("archive-test/SymlinkSrc", isDirectory: true)
        try fm.createDirectory(at: symlinkSrcDir, withIntermediateDirectories: true)
        let symlinkedApp = symlinkSrcDir.appendingPathComponent("SilkDesk.app")
        try fm.createSymbolicLink(at: symlinkedApp, withDestinationURL: validApp)
        let symlinkZip = fixtureRoot.appendingPathComponent("archive-test/symlink.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = symlinkSrcDir
        zipProc.arguments = ["-y", symlinkZip.path, "SilkDesk.app"]
        try zipProc.run()
        zipProc.waitUntilExit()
        XCTAssertEqual(zipProc.terminationStatus, 0, "Expected zip -y to preserve symlink entry")
        let symlinkHex = try sha256Hex(of: symlinkZip)
        XCTAssertThrowsError(try AppUpdater.verifyAndStageUpdate(zipURL: symlinkZip, expectedHex: symlinkHex, installedApp: installed))
    }
}
