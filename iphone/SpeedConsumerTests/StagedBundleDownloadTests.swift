import Foundation
import OSLog
import UIKit
import XCTest
@testable import SpeedConsumer

private final class BundleDownloadTestFiles: FileManager, @unchecked Sendable {
    private let support: URL

    init(support: URL) {
        self.support = support
        super.init()
    }

    override func url(for directory: SearchPathDirectory, in domain: SearchPathDomainMask,
                      appropriateFor url: URL?, create shouldCreate: Bool) throws -> URL {
        if directory == .applicationSupportDirectory {
            if shouldCreate { try createDirectory(at: support, withIntermediateDirectories: true) }
            return support
        }
        return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
    }
}

/// Serves a locally verified draft manifest. The ordinary URLSession downloads
/// the actual release assets over HTTPS through their temporary GitHub CDN URLs.
private final class StagedManifestProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var documents: [URL: Data] = [:]
    static let host = "staged-manifests.invalid"

    static func register(_ data: Data, for url: URL) {
        lock.withLock { documents[url] = data }
    }

    static func reset() {
        lock.withLock { documents.removeAll() }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let data = Self.lock.withLock({ Self.documents[url] }),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class StagedBundleDownloadTests: XCTestCase {
    private static let logger = Logger(subsystem: "de.youspeed.SpeedConsumer", category: "staged-bundle-test")
    private func stageSmallArtifact(_ input: Any?, name: String, endpoint: URL, session: URLSession) async throws -> Any? {
        guard var artifact = input as? [String: Any],
              let size = artifact["bytes"] as? Int, (1...(16 * 1024 * 1024)).contains(size),
              let value = artifact["url"] as? String, let url = URL(string: value) else { return input }
        let (data, response) = try await session.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, name)
        XCTAssertEqual(data.count, size, name)
        let local = endpoint.deletingLastPathComponent().appendingPathComponent(name)
        StagedManifestProtocol.register(data, for: local)
        artifact["url"] = local.absoluteString
        return artifact
    }

    @MainActor
    func testDownloadStagedGenerationsOverHTTPS() async throws {
        let idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled }
        let files = FileManager.default
        let documents = try files.url(for: .documentDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: false)
        let fixtures = documents.appendingPathComponent("staged-bundle-downloads.json")
        guard files.fileExists(atPath: fixtures.path) else {
            throw XCTSkip("No staged release manifests supplied")
        }
        let manifests = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures)) as? [[String: Any]])
        XCTAssertFalse(manifests.isEmpty)
        let resumeWorkspace = (manifests.first?["device_test_resume_workspace"] as? String).flatMap(UUID.init(uuidString:))
        let root = files.temporaryDirectory.appendingPathComponent((resumeWorkspace ?? UUID()).uuidString)
        Self.logger.notice("Staged device test has existing checkpoint workspace: \(files.fileExists(atPath: root.path))")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StagedManifestProtocol.self]
        let session = URLSession(configuration: config)
        var allDownloadsPassed = false
        defer {
            session.invalidateAndCancel()
            StagedManifestProtocol.reset()
            if allDownloadsPassed || resumeWorkspace == nil { try? files.removeItem(at: root) }
        }
        let manager = V3BundleManager(fileManager: BundleDownloadTestFiles(support: root), session: session)

        for (index, input) in manifests.enumerated() {
            var manifest = input
            let region = try XCTUnwrap(manifest["region"] as? String)
            let version = try XCTUnwrap(manifest["bundle_version"] as? String)
            let endpoint = try XCTUnwrap(URL(string: "https://\(StagedManifestProtocol.host)/\(index)/manifest.json"))
            // Download short-lived draft assets on the phone before the large context transfer.
            manifest["penalty_rules"] = try await stageSmallArtifact(manifest["penalty_rules"], name: "rules.json", endpoint: endpoint, session: session)
            if var packedBase = manifest["packed_base"] as? [String: Any] {
                for part in ["roads", "nodes"] {
                    packedBase[part] = try await stageSmallArtifact(packedBase[part], name: part, endpoint: endpoint, session: session)
                }
                manifest["packed_base"] = packedBase
            }
            StagedManifestProtocol.register(try JSONSerialization.data(withJSONObject: manifest), for: endpoint)
            let result = try await manager.syncFromManifestURL(endpoint) { progress in
                if progress.stage == .preparing || progress.stage == .validating || progress.detail.hasPrefix("Resuming multipart assembly") {
                    Self.logger.notice("Staged device test stage=\(progress.stage.rawValue, privacy: .public) bytes=\(progress.completedBytes)")
                }
                if progress.detail.hasPrefix("Resuming multipart assembly") {
                    print("STAGED_BUNDLE_RESUMED \(region) \(progress.completedBytes) bytes")
                }
                if progress.detail == "Reusing cached assembled database" {
                    print("STAGED_BUNDLE_RESUMED \(region) \(progress.completedBytes) bytes")
                }
                if progress.stage == .validating || progress.stage == .completed {
                    print("STAGED_BUNDLE_STAGE \(region) \(progress.stage.rawValue) \(Date().timeIntervalSince1970)")
                }
            }
            let active = try await manager.activeState()
            XCTAssertEqual(result.mode, .fullDownload, region)
            XCTAssertEqual(result.bundleVersion, version, region)
            XCTAssertEqual(active?.region, region)
            XCTAssertTrue(files.fileExists(atPath: result.dbPath), region)
            let removed = try await manager.removeDownloadedBundles(forManifestRegion: region)
            XCTAssertEqual(removed, 1, region)
            print("STAGED_BUNDLE_DOWNLOADED \(region) \(version)")
        }
        allDownloadsPassed = true
    }
}
