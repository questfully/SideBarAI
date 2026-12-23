import Darwin
import Foundation
import Testing
@testable import SideBarAI

struct LocalUsageTests {
    /// 2023-11-14 22:13:20 UTC: older than any fixture file, so no file is skipped for its age.
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let utc = calendar("UTC")

    @Test
    func ompRequestsBelongToTheLoginPinnedBeforeThem() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let identity = OMPAccountIdentity(provider: "openai-codex", accountID: "target")
        let hash = try #require(identity.credentialPinHash)
        try write(lines(
            ompMessage(model: "before-pin", at: now, usage: #"{"input":4}"#),
            ompMessage(model: "stored-login", at: now, usage: #"{"input":5}"#, extra: #","credentialId":7"#),
            #"{"type":"credential_pin","provider":"OpenAI-Codex","hash":"\#(hash.uppercased())"}"#,
            ompMessage(model: "pinned", at: now, usage: #"{"input":7}"#, extra: #","credentialId":7"#),
            ompMessage(provider: "anthropic", model: "other-provider", at: now, usage: #"{"input":17}"#)
        ), to: home.appendingPathComponent("project/one.jsonl"))
        try write(lines(
            ompMessage(model: "other-session", at: now, usage: #"{"input":19}"#)
        ), to: home.appendingPathComponent("project/two.jsonl"))

        let report = await makeIndex(.omp, home).report(now: now, calendar: utc)
        let owners = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.model, $0.owner) })
        let expected: [String: String?] = [
            "before-pin": nil, "stored-login": "cred:openai-codex:7", "pinned": "pin:\(hash)",
            "other-provider": nil, "other-session": nil
        ]
        #expect(owners == expected)
        #expect(report.rows.first { $0.model == "other-provider" }?.provider == .claude)
        let owned = report.owned(by: ["pin:\(hash)"])
        #expect(owned.rows.map(\.model) == ["pinned"])
        #expect(owned.totals().tokens == 7)
        #expect(report.owned(by: []).rows.isEmpty)
    }

    @Test
    func ompCostsAreRepricedAndUnpriceableRequestsAreCountedApart() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let astra = #"{"input":1000,"output":100,"cacheRead":2000,"cacheWrite":50,"totalTokens":3150,"cost":{"total":999}}"#
        try write(lines(
            ompMessage(model: "gpt-6-astra", at: now, usage: astra),
            ompMessage(model: "gpt-6-astra", at: now, usage: #"{"input":"1000","output":100,"cacheRead":2000,"cacheWrite":50,"totalTokens":3150,"cost":{"total":0}}"#),
            ompMessage(model: "gpt-6-luna", at: now, usage: #"{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0}"#),
            ompMessage(model: "gpt-5.3-codex-spark", at: now, usage: #"{"input":100,"output":10,"cacheRead":0,"cacheWrite":0,"totalTokens":110,"cost":{"total":0.5}}"#),
            ompMessage(model: "gpt-5.6-sol", at: now, usage: #"{"totalTokens":50,"cost":{"total":0.25}}"#),
            ompMessage(model: "gpt-5.6-luna", at: now, usage: #"{"input":1000000,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":1000000}"#),
            ompMessage(model: "gpt-5.6-luna", at: now, usage: #"{"input":9,"output":1,"cacheRead":0,"cacheWrite":0,"totalTokens":0}"#)
        ), to: home.appendingPathComponent("session.jsonl"))

        let report = await makeIndex(.omp, home).report(now: now, calendar: utc)
        let models = report.totals(by: \.model)
        let priced = try #require(models["gpt-6-astra"])
        #expect(priced.requests == 2)
        #expect(priced.tokens == 6_300)
        #expect(isClose(priced.cost, 0.034))
        #expect(models["gpt-6-luna"]?.unpricedRequests == 0)
        #expect(models["gpt-5.3-codex-spark"]?.costLabel == nil)
        #expect(models["gpt-5.6-sol"]?.tokens == 50)
        #expect(models["gpt-5.6-sol"]?.unpricedRequests == 1)
        #expect(models["gpt-5.6-luna"]?.requests == 2)
        #expect(models["gpt-5.6-luna"]?.unpricedRequests == 1)
        #expect(isClose(models["gpt-5.6-luna"]?.cost, 0.2))
        #expect(report.totals().unpricedRequests == 3)
        #expect(report.totals().costLabel?.hasPrefix("≥ $0.23") == true)
        #expect(priced.costLabel?.hasPrefix("≈ $0.03") == true)
    }

    @Test
    func ompTierChangesApplyUntilTheNextOneInTheSameSession() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let usage = #"{"input":1000,"output":100,"cacheRead":2000,"cacheWrite":50,"totalTokens":3150}"#
        let astra = ompMessage(model: "gpt-6-astra", at: now, usage: usage)
        try write(lines(
            astra,
            #"{"type":"service_tier_change","serviceTier":{"openai":"priority"}}"#, astra,
            ompMessage(model: "gpt-6-sol", at: now, usage: usage, extra: #","serviceTier":"default""#),
            ompMessage(provider: "anthropic", model: "claude-opus-5-5", at: now, usage: usage),
            #"{"type":"service_tier_change","serviceTier":null}"#, astra,
            #"{"type":"service_tier_change","serviceTier":{"openai":"unrecognized"}}"#,
            ompMessage(model: "gpt-5.6-sol", at: now, usage: usage),
            #"{"type":"service_tier_change","serviceTier":{"openai":"fast","anthropic":"priority"}}"#, astra,
            ompMessage(provider: "anthropic", model: "claude-opus-5-6", at: now, usage: usage)
        ), to: home.appendingPathComponent("first.jsonl"))
        try write(lines(astra), to: home.appendingPathComponent("second.jsonl"))

        let models = await makeIndex(.omp, home).report(now: now, calendar: utc).totals(by: \.model)
        #expect(models["gpt-6-astra"]?.requests == 5)
        #expect(isClose(models["gpt-6-astra"]?.cost, 0.119))
        #expect(isClose(models["gpt-6-sol"]?.cost, 0.0034))
        #expect(models["gpt-5.6-sol"]?.unpricedRequests == 1)
        // 1,000 input, 50 cache writes, 2,000 cache reads and 100 output tokens, then twice that.
        #expect(isClose(models["claude-opus-5-5"]?.cost, 0.00665))
        #expect(isClose(models["claude-opus-5-6"]?.cost, 0.0133))
    }

    @Test
    func ompOneHourCacheWritesCostTwiceTheInput() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(lines(
            ompMessage(provider: "anthropic", model: "claude-fable-5-2", at: now,
                usage: #"{"input":4,"output":258,"cacheRead":0,"cacheWrite":56344,"totalTokens":56606,"cttl":{"ephemeral1h":56344}}"#),
            ompMessage(provider: "anthropic", model: "claude-opus-5-5", at: now,
                usage: #"{"input":0,"output":0,"cacheRead":0,"cacheWrite":1000000,"totalTokens":1000000}"#),
            ompMessage(provider: "anthropic", model: "claude-opus-5", at: now,
                usage: #"{"input":0,"output":0,"cacheRead":0,"cacheWrite":10,"totalTokens":10,"cttl":{"ephemeral1h":11}}"#)
        ), to: home.appendingPathComponent("session.jsonl"))

        let models = await makeIndex(.omp, home).report(now: now, calendar: utc).totals(by: \.model)
        // Matches the $0.911856 OMP recorded for this real Fable 5.2 request.
        #expect(isClose(models["claude-fable-5-2"]?.cost, 0.911856))
        // No lifetime recorded: 5-minute rate.
        #expect(isClose(models["claude-opus-5-5"]?.cost, 5))
        #expect(models["claude-opus-5"]?.unpricedRequests == 1)
    }

    @Test
    func providersWithoutARateCardUseTheCostOMPRecorded() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(lines(
            ompMessage(provider: "openrouter", model: "some/model", at: now, usage: #"{"input":5,"output":5,"cost":{"total":0.25}}"#),
            ompMessage(provider: "openrouter", model: "some/model", at: now, usage: #"{"input":5,"output":5,"cost":{"total":0}}"#)
        ), to: home.appendingPathComponent("session.jsonl"))

        let report = await makeIndex(.omp, home).report(now: now, calendar: utc)
        #expect(report.totals() == LocalUsageTotals(requests: 2, tokens: 20, cost: 0.25, unpricedRequests: 1))
        #expect(report.rows.map(\.provider) == [Provider(ompID: "openrouter")])
    }

    @Test
    func ompUsesTheAssistantTimeThenTheEntryTime() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let later = Int(now.timeIntervalSince1970) + 1_800
        try write("""
        {"type":"message","timestamp":1700000000,"message":{"role":"toolResult","provider":"openai-codex","model":"m","usage":{"totalTokens":1}}}
        {"type":"message","timestamp":1700000000,"message":{"role":"assistant","timestamp":\(later),"provider":"openai-codex","model":"m","usage":{"totalTokens":2}}}

        not json at all, "type":"message", "usage"
        {"type":"message","timestamp":"2023-11-14T22:13:20Z","message":{"role":"assistant","timestamp":"invalid","provider":"openai-codex","model":"m","usage":{"totalTokens":4}}}
        {"type":"message","timestamp":1700000000,"message":{"role":"assistant","provider":"openai-codex","model":"m","usage":{"totalTokens":8}}}
        {"type":"model_usage","timestamp":"2023-11-14T22:13:20.000Z","provider":"openai-codex","model":"m","usage":{"totalTokens":16}}

        """, to: home.appendingPathComponent("session.jsonl"))

        #expect(await makeIndex(.omp, home).report(now: now, calendar: utc).totals().tokens == 28)
    }

    @Test
    func forkedAndResumedRequestsCountOnceAcrossScansAndRestarts() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent("local-usage.plist")
        let message = #"{"type":"message","id":"a","timestamp":"2023-11-14T22:00:00Z","message":{"role":"assistant","provider":"local","model":"m","responseId":"same","usage":{"totalTokens":2}}}"#
        let claude = claudeMessage(id: "m", at: now)
        let sessions: [LocalUsageSource: String] = [
            .omp: lines(
                request("b", 1),
                // Another request, although the server repeated its response ID.
                message, message.replacingOccurrences(of: "22:00", with: "22:01")
            ),
            .claudeCode: lines(claude, claude.replacingOccurrences(of: "req_m", with: "req_other")),
            .codex: lines(codexLine("token_usage_record", #"{"response_id":"shared","usage":{"total_tokens":7}}"#, at: now))
        ]
        let roots = sessions.keys.map {
            LocalUsageIndex.Root(source: $0, directory: home.appendingPathComponent($0.rawValue), owner: nil)
        }
        func copySessions(_ name: String) throws {
            for root in roots {
                try write(try #require(sessions[root.source]), to: root.directory.appendingPathComponent("\(name).jsonl"))
            }
        }

        try copySessions("original")
        try copySessions("fork")
        let index = LocalUsageIndex(roots: roots, cacheURL: cache)
        let first = await index.report(now: now, calendar: utc)
        #expect(first.totals(by: \.source).mapValues(\.requests) == [.omp: 3, .claudeCode: 2, .codex: 1])
        #expect(first.totals().tokens == 5 + 2 * 1_110 + 7)

        try copySessions("resumed")
        #expect(await index.report(now: now, calendar: utc) == first)
        await index.save()
        try copySessions("later")
        let restarted = LocalUsageIndex(roots: roots, cacheURL: cache)
        #expect(await restarted.report(now: now, calendar: utc) == first)
    }

    @Test
    func requestsWithoutIDsAlwaysCount() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let anonymous = ompMessage(model: "m", at: now, usage: #"{"totalTokens":3}"#)
        let numbered = #"{"type":"message","id":7,"timestamp":"2023-11-14T22:00:00Z","message":{"id":7,"role":"assistant","provider":"local","model":"m","usage":{"totalTokens":4}}}"#
        try write(lines(anonymous, anonymous, numbered, numbered), to: home.appendingPathComponent("one.jsonl"))
        try write(lines(anonymous), to: home.appendingPathComponent("two.jsonl"))
        #expect(await makeIndex(.omp, home).report(now: now, calendar: utc).totals().tokens == 17)
    }

    @Test
    func aForkLeavesSharedRequestsToTheSessionThatMadeThem() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func session(_ account: String, _ requests: [String: Int]) -> String {
            requests.sorted { $0.key < $1.key }.reduce(
                codexLine("session_meta", #"{"creator_account_id":"\#(account)","cwd":"/work/\#(account)"}"#, at: now) + "\n"
            ) { log, request in
                let record = #"{"response_id":"\#(request.key)","usage":{"total_tokens":\#(request.value)}}"#
                return log + codexLine("token_usage_record", record, at: now) + "\n"
            }
        }
        try write(session("first", ["a": 7]), to: home.appendingPathComponent("14/rollout-1.jsonl"))
        // Longer, so it is read first.
        try write(session("second", ["a": 7, "b": 5]) + filler, to: home.appendingPathComponent("13/rollout-2.jsonl"))

        let report = await makeIndex(.codex, home).report(now: now, calendar: utc)
        #expect(report.totals(by: \.project).mapValues(\.tokens) == ["first": 7, "second": 5])
        #expect(report.owned(by: ["chatgpt:first"]).totals().tokens == 7)
    }

    @Test
    func copiesCountWhenTheirOriginalIsDeleted() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent("logs")
        let cache = home.appendingPathComponent("local-usage.plist")
        let original = logs.appendingPathComponent("1.jsonl")
        try write(lines(request("a", 10)), to: original)
        try write(lines(request("a", 10), request("b", 5)), to: logs.appendingPathComponent("2.jsonl"))
        let index = makeIndex(.omp, logs, cacheURL: cache)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 15)
        await index.save()

        try FileManager.default.removeItem(at: original)
        for index in [index, makeIndex(.omp, logs, cacheURL: cache)] {
            #expect(await index.report(now: now, calendar: utc).totals().tokens == 15)
        }
    }

    @Test
    func aCopyMadeJustBeforeTheOriginalIsRewrittenCounts() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let original = home.appendingPathComponent("1.jsonl")
        try write(lines(request("a", 10)), to: original)
        let index = makeIndex(.omp, home)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)

        try write(lines(request("a", 10)), to: home.appendingPathComponent("2.jsonl"))
        // The same file, longer than before.
        try write(lines(request("b", 5)) + filler, to: original)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 15)
    }

    @Test
    func aFileThatCannotBeReadKeepsItsCounts() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("1.jsonl")
        try write(lines(request("a", 10)), to: file)
        let index = makeIndex(.omp, home)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)

        try append(lines(request("b", 5)), to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 15)
    }

    @Test
    func claudeCodeRepeatsCountOnceWithinAndAcrossRefreshes() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("project/session.jsonl")
        let first = claudeMessage(id: "msg_1", at: now)
        let second = claudeMessage(id: "msg_2", at: now)
        try write(lines(
            first, first, second,
            claudeMessage(id: "msg_3", model: "<synthetic>", at: now),
            #"{"type":"user","timestamp":"2023-11-14T22:00:00Z","message":{"role":"user","content":"hi"},"toolUseResult":{"usage":{"input_tokens":9}}}"#
        ), to: file)

        let index = makeIndex(.claudeCode, home, owner: "claude:.claude")
        let report = await index.report(now: now, calendar: utc)
        #expect(report.totals().requests == 2)
        #expect(report.totals().tokens == 2 * 1_110)
        #expect(report.rows.map(\.owner) == ["claude:.claude"])
        #expect(report.rows.map(\.provider) == [.claude])
        #expect(report.rows.map(\.source) == [.claudeCode])

        try append(lines(second, first, claudeMessage(id: "msg_4", at: now)), to: file)
        #expect(await index.report(now: now, calendar: utc).totals().requests == 3)
    }

    @Test
    func claudeCodeFastAndUSOnlyRequestsCostMore() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func million(_ id: String, _ model: String, speed: String = "standard", geo: String = "global") -> String {
            claudeMessage(id: id, model: model, at: now, usage: """
            {"input_tokens":1000000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"inference_geo":"\(geo)","speed":"\(speed)"}
            """)
        }
        try write(lines(
            million("a", "claude-opus-5-6"),
            million("b", "claude-opus-5-5", speed: "fast"),
            million("c", "claude-sonnet-5-6", geo: "us"),
            million("d", "claude-fable-5-2", speed: "fast", geo: "us"),
            million("e", "claude-sonnet-5-5", speed: "fast")
        ), to: home.appendingPathComponent("session.jsonl"))

        let models = await makeIndex(.claudeCode, home).report(now: now, calendar: utc).totals(by: \.model)
        #expect(isClose(models["claude-opus-5-6"]?.cost, 4))
        #expect(isClose(models["claude-opus-5-5"]?.cost, 8))
        #expect(isClose(models["claude-sonnet-5-6"]?.cost, 2.2))
        #expect(isClose(models["claude-fable-5-2"]?.cost, 17.6))
        #expect(models["claude-sonnet-5-5"]?.unpricedRequests == 1)
    }

    @Test
    func haikuLongPromptsArePricedPerRequest() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func haiku(_ id: String, write: Int) -> String {
            claudeMessage(id: id, model: "claude-haiku-5-5", at: now, usage: """
            {"input_tokens":90000,"cache_creation_input_tokens":\(write),"cache_read_input_tokens":10000,"output_tokens":1000}
            """)
        }
        // Two prompts of exactly 100,000 tokens stay at the low rate although they add up to more.
        try write(lines(haiku("a", write: 0), haiku("b", write: 0)), to: home.appendingPathComponent("short.jsonl"))
        let index = makeIndex(.claudeCode, home)
        let short = await index.report(now: now, calendar: utc).totals()
        #expect(isClose(short.cost, 2 * 0.0096))

        try write(lines(haiku("c", write: 1_000)), to: home.appendingPathComponent("long.jsonl"))
        let all = await index.report(now: now, calendar: utc).totals()
        #expect(isClose(all.cost, 2 * 0.0096 + 0.048625))
    }

    @Test
    func codexRecordsReplaceTokenCountsAndCachedInputCountsOnce() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(lines(
            codexLine("session_meta", #"{"creator_account_id":"account-1","cwd":"/work/App"}"#, at: now),
            codexLine("session_meta", #"{"creator_account_id":"account-2","cwd":"/work/Parent"}"#, at: now),
            codexLine("turn_context", #"{"model":"gpt-6-astra","cwd":"/work/App"}"#, at: now),
            codexLine("token_usage_record", #"{"usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100,"total_tokens":1100}}"#, at: now),
            codexLine("event_msg", codexTokenCount(input: 1_000, cached: 800, output: 100, sessionTotal: 1_100), at: now)
        ), to: home.appendingPathComponent("2023/session.jsonl"))

        let report = await makeIndex(.codex, home).report(now: now, calendar: utc)
        let row = try #require(report.rows.first)
        #expect(report.rows.count == 1)
        #expect(row.provider == .chatgpt)
        #expect(row.owner == "chatgpt:account-1")
        #expect(row.project == "App")
        #expect(row.model == "gpt-6-astra")
        #expect(row.totals.requests == 1)
        #expect(row.totals.tokens == 1_100)
        #expect(isClose(row.totals.cost, 0.0078))
    }

    @Test
    func olderCodexFilesCountTokenCountsWithoutRepeats() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let first = codexLine("event_msg", codexTokenCount(input: 1_000, cached: 0, output: 100, sessionTotal: 1_100), at: now)
        let file = home.appendingPathComponent("session.jsonl")
        try write(lines(
            codexLine("turn_context", #"{"model":"gpt-6-sol","cwd":"/work/App"}"#, at: now),
            codexLine("event_msg", #"{"type":"token_count","info":null}"#, at: now),
            first, first,
            codexLine("event_msg", #"{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}"#, at: now),
            codexLine("event_msg", codexTokenCount(input: 1_000, cached: 0, output: 100, sessionTotal: 2_200), at: now)
        ), to: file)

        let index = makeIndex(.codex, home)
        let totals = await index.report(now: now, calendar: utc).totals()
        #expect(totals.requests == 2)
        #expect(totals.tokens == 2_200)
        // $0.003 at the standard speed, then twice that.
        #expect(isClose(totals.cost, 0.009))

        try append(lines(
            codexLine("event_msg", codexTokenCount(input: 1_000, cached: 0, output: 100, sessionTotal: 2_200), at: now)
        ), to: file)
        #expect(await index.report(now: now, calendar: utc).totals().requests == 2)
    }

    @Test
    func changedReplacedAndDeletedFilesAreFollowed() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("session.jsonl")
        let firstHash = String(repeating: "a", count: 64)
        let secondHash = String(repeating: "b", count: 64)
        let header = #"{"type":"credential_pin","provider":"openai-codex","hash":"\#(firstHash)"}"# + "\n"
        try write(header + event(10), to: file)
        let index = makeIndex(.omp, home)
        func tokens(_ hash: String) async -> Double {
            await index.report(now: now, calendar: utc).owned(by: ["pin:\(hash)"]).totals().tokens
        }
        #expect(await tokens(firstHash) == 10)

        // A line without its newline is still being written.
        let next = event(20)
        try append(String(next.prefix(30)), to: file)
        #expect(await tokens(firstHash) == 10)
        try append(String(next.dropFirst(30).dropLast()), to: file)
        #expect(await tokens(firstHash) == 10)
        try append("\n", to: file)
        #expect(await tokens(firstHash) == 30)

        // Same size and restored modification time must not hide a new account pin.
        var info = stat()
        try #require(fstatat(AT_FDCWD, file.path, &info, 0) == 0)
        var times = [info.st_atimespec, info.st_mtimespec]
        try overwriteStart(of: file, with: header.replacingOccurrences(of: firstHash, with: secondHash))
        try #require(utimensat(AT_FDCWD, file.path, &times, 0) == 0)
        #expect(await tokens(firstHash) == 0)
        #expect(await tokens(secondHash) == 30)

        try Data((header + event(5)).utf8).write(to: file, options: .atomic)
        #expect(await tokens(firstHash) == 5)
        #expect(await tokens(secondHash) == 0)
        try FileManager.default.removeItem(at: file)
        #expect(await tokens(firstHash) == 0)
        try write(header + event(15), to: home.appendingPathComponent("new.jsonl"))
        #expect(await tokens(firstHash) == 15)
    }

    @Test
    func sameSizeRewriteBeforeTheTailRecountsTheFilesOwnRequests() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("session.jsonl")
        let first = request("a", 10)
        try write(lines(first) + filler, to: file)
        let index = makeIndex(.omp, home)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)

        let changed = request("a", 20)
        try overwriteStart(of: file, with: changed)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 20)
        try FileManager.default.removeItem(at: file)
        let moved = home.appendingPathComponent("moved.jsonl")
        try write(lines(first), to: moved)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)

        // This one grew, but no longer ends where reading stopped.
        try overwriteStart(of: moved, with: changed)
        try append(event(3), to: moved)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 23)
    }

    @Test
    func appendedLinesAreReadWithoutReadingTheStartAgain() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("session.jsonl")
        try write(event(10) + filler, to: file)
        let index = makeIndex(.omp, home)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)

        try overwriteStart(of: file, with: String(repeating: "x", count: event(10).utf8.count - 1))
        try append(event(20), to: file)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 30)
    }

    @Test
    func linesLongerThanTheReadBufferAreCounted() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let long = ompMessage(model: "model", at: now, usage: #"{"totalTokens":7}"#,
            extra: #","content":"\#(String(repeating: "y", count: 3_000_000))""#)
        try write(event(1) + long + "\n" + event(2), to: home.appendingPathComponent("session.jsonl"))
        #expect(await makeIndex(.omp, home).report(now: now, calendar: utc).totals().tokens == 10)
    }

    @Test
    func oversizedLinesAreSkippedThroughTheirNewline() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("session.jsonl")
        let limit = event(1).utf8.count - 1
        let index = LocalUsageIndex(
            roots: [.init(source: .omp, directory: home, owner: nil)], cacheURL: nil, maxLineBytes: limit
        )
        let oversized = ompMessage(model: "m", at: now, usage: #"{"totalTokens":9}"#,
            extra: #","content":"\#(String(repeating: "x", count: limit * 4))""#)
        try write(event(1) + oversized, to: file)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 1)
        try append("\n" + event(2) + event(33) + event(4), to: file)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 7)
        try append(event(8), to: file)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 15)
    }

    @Test
    func theCacheSurvivesARestartAndADamagedOneIsRebuilt() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent("logs")
        let file = logs.appendingPathComponent("session.jsonl")
        let cache = home.appendingPathComponent("Caches/local-usage.plist")
        let pin = #"{"type":"credential_pin","provider":"openai-codex","hash":"abc"}"# + "\n"
        try write(pin + event(10) + filler, to: file)
        let first = makeIndex(.omp, logs, cacheURL: cache)
        _ = await first.report(now: now, calendar: utc)
        await first.save()
        let mode = try #require(FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)

        // The start is now unreadable, so its tokens and login can only come from the cache.
        let start = pin + event(10)
        try overwriteStart(of: file, with: String(repeating: "x", count: start.utf8.count - 1))
        try append(event(20), to: file)
        let second = makeIndex(.omp, logs, cacheURL: cache)
        #expect(await second.report(now: now, calendar: utc).owned(by: ["pin:abc"]).totals().tokens == 30)
        await second.save()

        try overwriteStart(of: file, with: start)
        let saved = try Data(contentsOf: cache)
        for damaged in [Data("not a property list".utf8), saved.prefix(saved.count / 2), Data()] {
            try damaged.write(to: cache)
            let rebuilt = makeIndex(.omp, logs, cacheURL: cache)
            #expect(await rebuilt.report(now: now, calendar: utc).totals().tokens == 30)
        }
    }

    @Test
    func invalidCachedNumbersRebuildFromLogs() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent("local-usage.plist")
        try write(event(10), to: home.appendingPathComponent("session.jsonl"))
        let first = await makeIndex(.omp, home, cacheURL: cache).report(now: now, calendar: utc)
        let data = try Data(contentsOf: cache)
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil)
        var plist = try #require(decoded as? [String: Any])
        for damaged in [
            LocalUsageSums(requests: 1_000_000_001, tokens: 10),
            LocalUsageSums(requests: -1, tokens: 10),
            LocalUsageSums(requests: 1, tokens: .nan),
            LocalUsageSums(requests: 1, tokens: -1),
            LocalUsageSums(requests: 1, tokens: 42, recordedCost: .infinity)
        ] {
            plist["bucketSums"] = withUnsafeBytes(of: damaged) { Data($0) }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: cache)
            let rebuilt = makeIndex(.omp, home, cacheURL: cache)
            #expect(await rebuilt.report(now: now, calendar: utc) == first)
        }
    }

    @Test
    func erasingDeletesTheCacheAndAnyInterruptedWrite() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent("logs")
        let cache = home.appendingPathComponent("local-usage.plist")
        try write(event(10), to: logs.appendingPathComponent("session.jsonl"))
        let index = makeIndex(.omp, logs, cacheURL: cache)
        _ = await index.report(now: now, calendar: utc)
        let temporary = cache.appendingPathExtension("tmp")
        try FileManager.default.copyItem(at: cache, to: temporary)
        await index.erase()
        await index.save()
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)
    }

    @Test
    func aCancelledReportDoesNotSpoilTheNextOne() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(event(10), to: home.appendingPathComponent("session.jsonl"))
        let index = makeIndex(.omp, home)
        let cancelled = Task { await index.report(now: now, calendar: utc) }
        cancelled.cancel()
        async let shared = index.report(now: now, calendar: utc)
        _ = await cancelled.value
        let report = await shared
        #expect(report.totals().tokens == 10)
        #expect(await index.report(now: now, calendar: utc).totals().tokens == 10)
    }

    @Test
    func linkedFoldersCountOnceAndToolsInstalledLaterAreFound() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(lines(claudeMessage(id: "msg_1", at: now)), to: home.appendingPathComponent(".claude/projects/p/a.jsonl"))
        try write(lines(claudeMessage(id: "msg_2", at: now)), to: home.appendingPathComponent(".claude-work/projects/p/b.jsonl"))
        let linked = home.appendingPathComponent(".claude-personal")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: linked.appendingPathComponent("projects"),
            withDestinationURL: home.appendingPathComponent(".claude/projects")
        )
        let codexUsage = lines(
            codexLine("event_msg", codexTokenCount(input: 10, cached: 0, output: 1, sessionTotal: 11), at: now)
        )
        try write(codexUsage, to: home.appendingPathComponent(".codex/sessions/ignored.jsonl"))

        let roots = LocalUsageIndex.defaultRoots(
            home: home, environment: ["CODEX_HOME": home.appendingPathComponent("codex-home").path]
        )
        let index = LocalUsageIndex(roots: roots, cacheURL: nil)
        let report = await index.report(now: now, calendar: utc)
        #expect(report.rows.compactMap(\.owner) == ["claude:.claude", "claude:.claude-work"])
        #expect(report.totals().requests == 2)

        try write(codexUsage, to: home.appendingPathComponent("codex-home/sessions/c.jsonl"))
        try write(event(5), to: home.appendingPathComponent(".omp/agent/sessions/project/d.jsonl"))
        let later = await index.report(now: now, calendar: utc).totals(by: \.source)
        #expect(later[.codex]?.tokens == 11)
        #expect(later[.omp]?.tokens == 5)
        #expect(later[.claudeCode]?.requests == 2)
    }

    @Test
    func utcTimestampsMatchTheFormatter() throws {
        let formatter = ISO8601DateFormatter()
        // About every 37 days from 1970 to 2375, at changing times of day.
        for step in 0..<4_000 {
            let date = Date(timeIntervalSince1970: TimeInterval(step) * 3_203_717)
            #expect(LogTimestamp.utcDate(formatter.string(from: date)) == date)
        }
        for text in [
            "2000-02-29T12:00:00Z", "2024-02-29T23:59:59Z", "2024-03-01T00:00:00Z", "2100-03-01T00:00:00Z",
            "2023-12-31T23:59:59.999Z", "2024-01-01T00:00:00+00:00", "2024-01-01T00:00:00.001+00:00"
        ] {
            let expected = try #require(UsageDateParser.iso8601(text))
            let date = try #require(LogTimestamp.utcDate(text))
            #expect(abs(date.timeIntervalSince(expected)) < 0.0005, "\(text)")
        }

        let base = try #require(LogTimestamp.utcDate("2024-01-01T00:00:59Z"))
        #expect(LogTimestamp.utcDate("2024-01-01T00:00:60Z") == base)
        for (text, fraction) in ["2024-01-01T00:00:59.5Z": 0.5, "2024-01-01T00:00:59.123456789Z": 0.123456789] {
            let date = try #require(LogTimestamp.utcDate(text))
            #expect(abs(date.timeIntervalSince(base) - fraction) < 1e-6, "\(text)")
        }
    }

    @Test
    func invalidAndOffsetTimestampsAreLeftToTheFormatter() async throws {
        for text in [
            "", "2023-02-29T00:00:00Z", "2100-02-29T00:00:00Z", "2024-04-31T00:00:00Z", "2024-00-10T00:00:00Z",
            "2024-13-01T00:00:00Z", "2024-01-00T00:00:00Z", "2024-01-01T24:00:00Z", "2024-01-01T00:60:00Z",
            "2024-01-01T00:00:61Z", "2024-01-01T00:00:00", "2024-01-01 00:00:00Z", "2024-01-01T00:00:00.Z",
            "2024-01-01T00:00:00.1234567890Z", "2024-01-01T00:00:00.12", "2024-01-01T00:00:00Zx",
            "2024-01-01T00:00:00+05:45", "2024-01-01T00:00:00-00:30", "2O24-01-01T00:00:00Z"
        ] {
            #expect(LogTimestamp.utcDate(text) == nil, "\(text)")
        }

        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // 00:30 on 15 November in Kathmandu is still 14 November in UTC.
        try write(lines(
            #"{"type":"model_usage","provider":"openai-codex","model":"m","timestamp":"2023-11-15T00:30:00+05:45","usage":{"totalTokens":3}}"#
        ), to: home.appendingPathComponent("session.jsonl"))
        #expect(await makeIndex(.omp, home).report(now: now, calendar: utc).totals(lastDays: 1).tokens == 3)
    }

    @Test
    func everyDayIsListedAndOldOrFutureRequestsAreLeftOut() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let day: TimeInterval = 24 * 60 * 60
        try write(
            event(1) + event(2, at: now.addingTimeInterval(-3 * day)) + event(4, at: now.addingTimeInterval(-29 * day))
                + event(8, at: now.addingTimeInterval(-30 * day)) + event(16, at: now.addingTimeInterval(900)),
            to: home.appendingPathComponent("session.jsonl")
        )
        let index = makeIndex(.omp, home)
        let report = await index.report(now: now, calendar: utc)
        #expect(report.days.count == 30)
        #expect(report.days.last == utc.startOfDay(for: now))
        #expect(zip(report.days, report.days.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == day })
        #expect(report.rows.map(\.day) == [report.days[0], report.days[26], report.days[29]])
        #expect(report.totals().tokens == 7)
        #expect(report.totals(lastDays: 1).tokens == 1)
        #expect(report.totals(lastDays: 4).tokens == 3)
        #expect(report.totals(lastDays: 4, by: \.day)[report.days[26]]?.tokens == 2)

        // The same readings move with the clock, without a file change.
        #expect(await index.report(now: now.addingTimeInterval(900), calendar: utc).totals().tokens == 23)
        #expect(await index.report(now: now.addingTimeInterval(day), calendar: utc).totals().tokens == 19)
    }

    @Test
    func daysFollowTheCalendarInAQuarterHourTimeZone() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Midnight in Kathmandu (+05:45) is 18:15 UTC.
        let midnight = try #require(ISO8601DateFormatter().date(from: "2023-11-14T18:15:00Z"))
        try write(
            event(1, at: midnight.addingTimeInterval(-1)) + event(2, at: midnight),
            to: home.appendingPathComponent("session.jsonl")
        )
        let report = await makeIndex(.omp, home).report(now: now, calendar: calendar("Asia/Kathmandu"))
        #expect(report.days.last == midnight)
        #expect(report.totals(lastDays: 1).tokens == 2)
        #expect(report.totals(lastDays: 2).tokens == 3)
    }

    @Test
    func projectsAreNamedAfterTheirFolder() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let names = [
            "/work/App": "App",
            "/work/App/": "App",
            "/work/App/.claude/worktrees/fix-1": "App",
            "/work/Tool/.codex/worktrees/abc/Tool": "Tool",
            NSHomeDirectory(): "Home",
            "/tmp": "Temporary",
            "/private/tmp/scratch": "Temporary",
            "/var/folders/ab/T/run": "Temporary",
            "/private/var/folders/ab/T/run": "Temporary",
            "/tmpfiles/Site": "Site"
        ]
        for (path, name) in names {
            #expect(LocalUsageParser.projectName(path) == name, "\(path)")
        }

        try write(event(1) + #"{"type":"session","cwd":"/work/App"}"# + "\n" + event(2),
                  to: home.appendingPathComponent("session.jsonl"))
        let report = await makeIndex(.omp, home).report(now: now, calendar: utc)
        #expect(report.totals(by: \.project).mapValues(\.tokens) == ["Unknown": 1, "App": 2])
    }

    @Test
    func codexRatesSeparateCachedInputAndExcludeCacheWriteCharges() {
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-6-astra", input: 1_000, output: 100,
            cacheRead: 2_000, cacheWrite: 5_000, serviceTier: .standard
        ), 0.017))
    }

    @Test
    func codexChatGPTSignInHasNoLongContextSurcharge() {
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-5.6-sol", input: 1_000, output: 100,
            cacheRead: 271_001, cacheWrite: 0, serviceTier: .standard
        ), 0.1435005))
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-6-astra", input: 1_000, output: 100,
            cacheRead: 271_001, cacheWrite: 0, serviceTier: .standard
        ), 0.286001))
    }

    @Test
    func codexFastMultipliersFollowTheProductRatherThanAPIPrice() {
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-5.6-luna", input: 1_000, output: 500,
            cacheRead: 200, cacheWrite: 0, serviceTier: .fast
        ), 0.001608))
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-5.4", input: 1_000, output: 500,
            cacheRead: 200, cacheWrite: 0, serviceTier: .fast
        ), 0.0201))
    }

    @Test
    func codexPricingRejectsUnpublishedModelsTiersAndInvalidCounts() {
        #expect(CodexModelPricing.estimate(modelID: "gpt-5.3-codex-spark", input: 100, output: 10,
            cacheRead: 0, cacheWrite: 0, serviceTier: .standard) == nil)
        #expect(CodexModelPricing.estimate(modelID: "gpt-5.3-codex", input: 100, output: 10,
            cacheRead: 0, cacheWrite: 0, serviceTier: .fast) == nil)
        #expect(CodexModelPricing.estimate(modelID: "gpt-6-astra", input: -1, output: 10,
            cacheRead: 0, cacheWrite: 0, serviceTier: .standard) == nil)
        #expect(CodexModelPricing.estimate(modelID: "gpt-6-astra", input: 100, output: .infinity,
            cacheRead: 0, cacheWrite: 0, serviceTier: .standard) == nil)
    }

    @Test
    func gpt61SolIsPricedAtItsOwnCachedRate() {
        // 100k each of input, cached input and output: $0.20 + $0.01 + $1; Fast doubles it.
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-6.1-sol", input: 100_000, output: 100_000,
            cacheRead: 100_000, cacheWrite: 0, serviceTier: .standard
        ), 1.21))
        #expect(isClose(CodexModelPricing.estimate(
            modelID: "gpt-6.1-sol", input: 100_000, output: 100_000,
            cacheRead: 100_000, cacheWrite: 0, serviceTier: .fast
        ), 2.42))
    }

    @Test
    func claudeRatesPriceCacheSeparatelyAndRejectUnlistedModels() {
        // Opus 5.5 cache hits are 0.05x input, not the usual 0.1x.
        #expect(isClose(ClaudeModelPricing.estimate(
            modelID: "claude-opus-5-5", input: 1_000, output: 500, cacheRead: 10_000, cacheWrite: 2_000
        ), 0.026))
        #expect(isClose(ClaudeModelPricing.estimate(
            modelID: "claude-haiku-4-5-20251001", input: 1_000, output: 100, cacheRead: 0, cacheWrite: 0
        ), 0.0015))
        #expect(ClaudeModelPricing.estimate(
            modelID: "claude-unlisted-9", input: 100, output: 10, cacheRead: 0, cacheWrite: 0
        ) == nil)
    }

    /// One OMP request of `tokens` tokens, newline included.
    private func event(_ tokens: Int, at date: Date? = nil) -> String {
        let seconds = Int((date ?? now).timeIntervalSince1970)
        return #"{"type":"model_usage","provider":"openai-codex","model":"model","timestamp":\#(seconds),"usage":{"totalTokens":\#(tokens)}}"# + "\n"
    }
}

private func request(_ id: String, _ tokens: Int) -> String {
    #"{"type":"model_usage","id":"\#(id)","timestamp":"2023-11-14T22:00:00Z","provider":"local","model":"m","usage":{"totalTokens":\#(tokens)}}"#
}

/// An ignored line longer than the 1 KB that is compared before a file is read further.
private let filler = #"{"type":"custom","text":"\#(String(repeating: "z", count: 2_000))"}"# + "\n"

private func calendar(_ timeZone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timeZone)!
    return calendar
}

private func makeIndex(
    _ source: LocalUsageSource, _ directory: URL, owner: String? = nil, cacheURL: URL? = nil
) -> LocalUsageIndex {
    LocalUsageIndex(roots: [.init(source: source, directory: directory, owner: owner)], cacheURL: cacheURL)
}

private func isClose(_ value: Double?, _ expected: Double) -> Bool {
    value.map { abs($0 - expected) < 1e-9 } ?? false
}

private func lines(_ lines: String...) -> String {
    lines.map { $0 + "\n" }.joined()
}

private func append(_ text: String, to file: URL) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

/// Changes bytes in place: same file, same size.
private func overwriteStart(of file: URL, with text: String) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.write(contentsOf: Data(text.utf8))
}

private func ompMessage(
    provider: String = "openai-codex", model: String, at date: Date, usage: String, extra: String = ""
) -> String {
    let milliseconds = Int(date.timeIntervalSince1970 * 1_000)
    return """
    {"type":"message","message":{"role":"assistant","provider":"\(provider)","model":"\(model)","timestamp":\(milliseconds),"usage":\(usage)\(extra)}}
    """
}

private func claudeMessage(
    id: String, model: String = "claude-opus-5-5", at date: Date,
    usage: String = #"{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":900,"output_tokens":100,"cache_creation":{"ephemeral_1h_input_tokens":100}}"#
) -> String {
    """
    {"parentUuid":null,"type":"assistant","requestId":"req_\(id)","timestamp":"\(date.ISO8601Format())","cwd":"/work/App","message":{"id":"\(id)","model":"\(model)","role":"assistant","usage":\(usage)}}
    """
}

private func codexLine(_ type: String, _ payload: String, at date: Date) -> String {
    """
    {"timestamp":"\(date.ISO8601Format())","ordinal":0,"type":"\(type)","payload":\(payload)}
    """
}

private func codexTokenCount(input: Int, cached: Int, output: Int, sessionTotal: Int) -> String {
    """
    {"type":"token_count","info":{"last_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"total_tokens":\(input + output)},"total_token_usage":{"total_tokens":\(sessionTotal)}}}
    """
}
