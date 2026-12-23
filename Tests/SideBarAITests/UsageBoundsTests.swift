import Foundation
import Testing
@testable import SideBarAI

@Suite(.serialized)
struct UsageBoundsTests {

    @Test
    func usageModelsNormalizeWindowIdentityAndRejectUnsafePercentages() {
        let duplicate = UsageWindow(
            id: "same",
            label: "Duplicate",
            used: 1,
            limit: 10,
            unit: .percent,
            resetDate: nil,
            providerReportedPercentage: true
        )
        let snapshot = UsageSnapshot(
            windows: [
                UsageWindow(
                    id: " ",
                    label: "Unnamed",
                    used: 1,
                    limit: 10,
                    unit: .percent,
                    resetDate: nil,
                    providerReportedPercentage: true
                ),
                duplicate,
                duplicate
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            accountLabel: nil,
            planLabel: nil,
            sourceLabel: "fixture",
            savedResetCount: -1
        )

        #expect(Set(snapshot.windows.map(\.id)).count == snapshot.windows.count)
        #expect(snapshot.windows.allSatisfy { !$0.id.isEmpty })
        #expect(snapshot.savedResetCount == nil)

        let unsafe = UsageWindow(
            id: "unsafe",
            label: "Unsafe",
            used: .greatestFiniteMagnitude,
            limit: .leastNonzeroMagnitude,
            unit: .tokens,
            resetDate: nil,
            providerReportedPercentage: false
        )
        #expect(unsafe.percentUsed == nil)
        #expect(UsageNumberFormatter.roundedIntegerString(.infinity) == nil)
        #expect(UsageNumberFormatter.roundedIntegerString(.greatestFiniteMagnitude) != nil)
    }

    @Test
    func consolidatedCodexUsesMaximumUnattributedCountAndRetainsUnknownCost() {
        let makeRecord = { (id: String, unattributedCount: Int, summary: ModelUsageSummary) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: "Primary",
                        used: 10,
                        limit: 100,
                        unit: .percent,
                        resetDate: nil,
                        providerReportedPercentage: true
                    )],
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    accountLabel: id,
                    planLabel: "plus",
                    sourceLabel: "fixture",
                    modelUsage: [summary],
                    unattributedModelRequestCount: unattributedCount
                ))
            )
        }
        let priced = ModelUsageSummary(
            modelID: "gpt-5.5", requestCount: 1, inputTokens: 3, outputTokens: 0,
            cacheReadTokens: 0, cacheWriteTokens: 0, totalTokens: 3, estimatedCost: 0.25
        )
        let unpriced = ModelUsageSummary(
            modelID: "gpt-5.5", requestCount: 1, inputTokens: 0, outputTokens: 0,
            cacheReadTokens: 5, cacheWriteTokens: 0, totalTokens: 5, estimatedCost: nil
        )
        let records = [makeRecord("one", 3, priced), makeRecord("two", 7, unpriced)]

        guard case let .usage(snapshot) = ProviderRecord.consolidatedCodexPresentation(records).first?.state else {
            Issue.record("Expected consolidated usage")
            return
        }
        #expect(snapshot.unattributedModelRequestCount == 7)
        #expect(snapshot.modelUsage.count == 1)
        #expect(snapshot.modelUsage.first?.inputTokens == 3)
        #expect(snapshot.modelUsage.first?.cacheReadTokens == 5)
        #expect(snapshot.modelUsage.first?.estimatedCost == nil)
        #expect(snapshot.pricedModelCost == nil)
        #expect(snapshot.modelCostLabel == nil)
    }


    @Test
    func consolidatedResetCountsDoNotOverflow() {
        let makeRecord = { (id: String) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: "Primary",
                        used: 10,
                        limit: 100,
                        unit: .percent,
                        resetDate: nil,
                        providerReportedPercentage: true
                    )],
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    accountLabel: id,
                    planLabel: "plus",
                    sourceLabel: "fixture",
                    savedResetCount: Int.max
                ))
            )
        }

        let records = [makeRecord("one"), makeRecord("two")]
        guard case let .usage(snapshot) = ProviderRecord.consolidatedCodexPresentation(records).first?.state else {
            Issue.record("Expected consolidated usage")
            return
        }
        #expect(snapshot.savedResetCount == nil)
    }

    @Test
    func aggregationKeepsFractionalAndHugeDurationsWithoutIntegerConversion() {
        let makeRecord = { (id: String, period: Double) in
            ProviderRecord(
                recordID: id,
                provider: .chatgpt,
                state: .usage(UsageSnapshot(
                    windows: [UsageWindow(
                        id: "primary",
                        label: "Primary",
                        used: 10,
                        limit: 100,
                        unit: .percent,
                        resetDate: nil,
                        providerReportedPercentage: true,
                        periodSeconds: period
                    )],
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    accountLabel: id,
                    planLabel: "plus",
                    sourceLabel: "fixture"
                ))
            )
        }

        let records = [
            makeRecord("one", .leastNonzeroMagnitude),
            makeRecord("two", .greatestFiniteMagnitude)
        ]
        guard case let .usage(snapshot) = ProviderRecord.consolidatedCodexPresentation(records).first?.state else {
            Issue.record("Expected consolidated usage")
            return
        }
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows.contains { $0.periodSeconds == .leastNonzeroMagnitude })
        #expect(snapshot.windows.contains { $0.periodSeconds == .greatestFiniteMagnitude })
    }

}
