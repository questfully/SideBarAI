import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
struct UsageCommandTests {
    @Test
    func executableSearchIgnoresWorkingDirectoryEntries() {
        let path = ":.:bin:../tools:/opt/bin::/usr/bin:"
        #expect(ProcessUsageCommandRunner.absoluteDirectories(in: path) == ["/opt/bin", "/usr/bin"])
    }

    @Test
    func ompProcessTimeoutTerminatesAStuckCommand() async throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SideBarAI-stuck-\(UUID().uuidString).sh")
        try Data("#!/bin/sh\nwhile :; do :; done\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        do {
            _ = try await ProcessUsageCommandRunner(
                executableURL: scriptURL,
                timeout: 0.1
            ).run()
            Issue.record("Expected a stuck OMP command to time out")
        } catch let error as UsageCommandError {
            #expect(error == .timedOut)
        } catch {
            Issue.record("Expected timedOut, got \(error)")
        }
    }

    @Test
    func executableInstalledAfterLaunchIsFound() async throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SideBarAI-late-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let runner = ProcessUsageCommandRunner(executableName: scriptURL.path)
        await #expect(throws: UsageCommandError.executableNotFound) { _ = try await runner.run() }

        try Data("#!/bin/sh\nprintf installed\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let output = try await runner.run()
        #expect(String(decoding: output, as: UTF8.self) == "installed")
    }

    @Test
    func sharedDateParserHandlesConcurrentFormats() async {
        let cases: [(String, Double?)] = [
            ("2027-01-15T08:00:00.123Z", 1_800_000_000.123),
            ("2027-01-15T09:00:00+01:00", 1_800_000_000),
            (" 2027-01-15T08:00:00Z \n", 1_800_000_000),
            ("invalid", nil), ("", nil)
        ]
        let correct = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    for _ in 0..<20 {
                        for (input, expected) in cases {
                            let actual = UsageDateParser.iso8601(input)?.timeIntervalSince1970
                            if let expected {
                                guard let actual, abs(actual - expected) < 0.000001 else { return false }
                            } else if actual != nil { return false }
                        }
                    }
                    return true
                }
            }
            for await result in group where !result { return false }
            return true
        }
        #expect(correct)
    }

    @Test
    func backgroundCommandCannotLaunchAnotherExecutable() async throws {
        let shell = URL(fileURLWithPath: "/bin/bash")
        let command = """
        if /usr/bin/true; then printf launched; else printf blocked; fi
        if /usr/bin/security help >/dev/null 2>&1; then printf :keychain; fi
        """
        let unrestricted = try await ProcessUsageCommandRunner(
            arguments: ["-c", command], executableURL: shell
        ).run()
        #expect(String(decoding: unrestricted, as: UTF8.self) == "launched:keychain")

        let restricted = try await ProcessUsageCommandRunner(
            arguments: ["-c", command], executableURL: shell,
            isolatedWorkingDirectory: true, preventsApplicationLaunches: true
        ).run()
        #expect(String(decoding: restricted, as: UTF8.self) == "blocked:keychain")
    }

    @Test
    func processRunnerRejectsOutputBeyondOneMiB() async throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SideBarAI-output-limit-\(UUID().uuidString).sh")
        try Data("#!/bin/sh\n/bin/dd if=/dev/zero bs=1048577 count=1 2>/dev/null\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        do {
            _ = try await ProcessUsageCommandRunner(
                executableURL: scriptURL,
                timeout: 1
            ).run()
            Issue.record("Expected output beyond the runner limit to fail")
        } catch let error as UsageCommandError {
            #expect(error == .outputTooLarge)
        } catch {
            Issue.record("Expected outputTooLarge, got \(error)")
        }
    }
}
