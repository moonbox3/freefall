import Foundation
import Testing
@testable import FreefallApp

@Test func historyDetailIgnoresASelectionHiddenBySearch() {
    let date = Date(timeIntervalSince1970: 0)
    let unrelated = TaskRecord(id: "1", title: "Shopping", state: "done", started: date, mode: "dryRun")
    let matching = TaskRecord(id: "2", title: "Draft notes", state: "done", started: date, mode: "dryRun")

    #expect(HistoryView.detailTask(from: [unrelated, matching], matching: "NOTES", selection: unrelated.id)?.id == matching.id)
    #expect(HistoryView.detailTask(from: [unrelated], matching: "notes", selection: unrelated.id) == nil)
    #expect(HistoryView.detailTask(from: [unrelated, matching], matching: "", selection: unrelated.id)?.id == unrelated.id)
}

@Test func recoveryRetainsUncertainOutcomesWithoutReplayingText() throws {
    var record = TaskRecord(id: "s_1/1", title: "Edit draft", state: "interrupted", started: Date(), mode: "background")
    record.recoveryScope = "fixture"
    record.steps = [
        Step(id: "c1", line: "type \"private words\"", text: "Typed", status: .done),
        Step(id: "c2", line: "", text: "Awaiting result", status: .waiting, ok: false)
    ]
    let copy = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(record))
    #expect(copy.recoveryScope == record.recoveryScope)
    #expect(copy.receipts == "type acknowledged, action unknown")
}
