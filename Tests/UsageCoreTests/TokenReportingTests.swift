import Foundation
import Testing
@testable import UsageCore

struct TokenReportingTests {
    private func chat(_ records: [[String: Any]]) throws -> ChatSession {
        let head = Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"invented-token-chat\",\"source\":\"cli\"}}\n".utf8)
        var tail = Data()
        for record in records { tail.append(try JSONSerialization.data(withJSONObject: record)); tail.append(10) }
        return try #require(SessionMetadata.parse(head: head, tail: tail, modifiedAt: Date(), fallbackTitle: "Fixture"))
    }
    private var usage: [String: Any] {
        ["type": "event_msg", "payload": ["type": "token_count", "info": [
            "total_token_usage": ["total_tokens": 9000000],
            "last_token_usage": ["total_tokens": 40000, "input_tokens": 30000, "cached_input_tokens": 20000,
                                 "cache_write_input_tokens": 5000, "output_tokens": 10000, "reasoning_output_tokens": 5000],
            "model_context_window": 272000]]]
    }
    @Test func tokenMeasurementsRejectBooleansFractionsAndUnsafeIntegers() throws {
        for invalid: Any in [true, false, -1, 2.5, NSNull(), "40000", Double.infinity, Double.nan, 1e30, 9_007_199_254_740_992.0] {
            let reading = ContextTokenReading(tokens: invalid, capacity: invalid)
            #expect(reading.tokens == nil && reading.capacity == nil)
        }
        let zero = ContextTokenReading(tokens: 0, capacity: 0)
        #expect(zero.tokens == 0 && zero.capacity == nil)
        let malformed = try chat([["type": "event_msg", "payload": ["type": "token_count", "info": [
            "last_token_usage": ["total_tokens": true], "model_context_window": false]]]])
        #expect(malformed.tokens == nil && malformed.capacity == nil && malformed.contextPercent == nil)
    }
    @Test func latestModelUsesLastTotalWithoutAddingCachedOrReasoningTokensAgain() throws {
        let value = try chat([["type": "turn_context", "payload": ["model": "gpt-6.3-astra"]], usage,
                              ["type": "event_msg", "payload": ["type": "turn_started"]]])
        #expect(value.model == "gpt-6.3-astra" && value.tokens == 40000 && value.capacity == 272000)
        #expect(value.contextPercent == Double(40000) / 272000 * 100 && value.runState == .running)
        let totalOnly = try chat([["type": "event_msg", "payload": ["type": "token_count", "info": [
            "total_token_usage": ["total_tokens": 9000000], "model_context_window": 272000]]]])
        #expect(totalOnly.tokens == nil && totalOnly.contextPercent == nil)
        let future = ChatSession(id: "fixture", title: "Fixture", client: "CLI", tokens: 100, capacity: 100,
                                 observedAt: Date().addingTimeInterval(600))
        #expect(future.recommendation() == "Old reading · refresh before deciding")
    }
    @Test func modelChangesAndCompactionInvalidateOldContextUntilRemeasured() throws {
        let model: [String: Any] = ["type": "turn_context", "payload": ["model": "gpt-6.3-astra"]]
        let changed = try chat([model, usage, ["type": "turn_context", "payload": ["model": "gpt-6.2-sol"]]])
        #expect(changed.model == "gpt-6.2-sol" && changed.tokens == nil && changed.capacity == nil)
        for event in [["type": "compacted", "payload": [:]] as [String: Any],
                      ["type": "event_msg", "payload": ["type": "context_compacted"]]] {
            let compacted = try chat([model, usage, event])
            #expect(compacted.tokens == nil && compacted.capacity == nil)
            let measured = try chat([model, usage, event, usage])
            #expect(measured.tokens == 40000 && measured.capacity == 272000)
        }
        let same = try chat([model, usage, model, ["type": "event_msg", "payload": ["type": "turn_complete"]]])
        #expect(same.tokens == 40000 && same.runState == .idle)
    }
}
