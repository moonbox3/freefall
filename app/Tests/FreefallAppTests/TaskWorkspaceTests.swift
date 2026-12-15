import Foundation
import Testing
@testable import FreefallApp

private func record(_ name: String, _ scope: String = "A", state: String = "queued") -> TaskRecord {
    TaskRecord(id: name, title: "Fixture", state: state, started: Date(), mode: "dry-run", recoveryScope: scope)
}

@Suite struct TaskWorkspaceTests {
    @Test func explicitReconciliationSurvivesRestartAndKeepsSecretsLocal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.json")
        var interrupted = record("previous", state: "interrupted")
        interrupted.steps = [Step(id: "c1", line: "type \"private words\"", text: "", status: .waiting, ok: false)]
        try HistoryStore.save([interrupted], to: url)
        var saved = try #require(HistoryStore.load(from: url).first)
        #expect(throws: TaskCheckpoint.Failure.unknown) {
            try saved.continuation(scope: "A", memory: nil, withImage: false)
        }
        try saved.resolve(.applied)
        try HistoryStore.save([saved], to: url)
        let reopened = try #require(HistoryStore.load(from: url).first)
        let receipts = try reopened.continuation(scope: "A", memory: nil, withImage: false).0
        #expect(receipts.contains("user-verified-applied"))
        #expect(!receipts.contains("private words"))
        #expect(throws: TaskCheckpoint.Failure.wrongScope) {
            try reopened.continuation(scope: "B", memory: nil, withImage: false)
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func selectionUsesStableIDsAndScopeAndOldestPending() throws {
        let tasks = [record("new"), record("old"), record("other", "B")]
        #expect(try TaskSelection.index(in: tasks, scope: "A", selector: nil, states: ["queued"], oldest: true) == 1)
        #expect(try TaskSelection.index(in: tasks, scope: "A", selector: tasks[0].shortID) == 0)
        #expect(throws: TaskCheckpoint.Failure.wrongScope) {
            try TaskSelection.index(in: tasks, scope: "A", selector: tasks[2].shortID)
        }
        let history = (1...240).map { record(String($0), state: "done") }
        let retained = HistoryStore.retained(history + tasks)
        #expect(retained.count == 203)
        #expect(Array(retained.suffix(3)) == tasks)
    }

    @Test func userFilesAreBoundedAndSnapshotsAreExplicit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("fixture.txt")
        let link = root.appendingPathComponent("link")
        try Data("expected".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: TaskCheckpoint.Failure.notText) { try TaskCheckpoint.textFile(link) }
        #expect(throws: TaskCheckpoint.Failure.notText) { try TaskCheckpoint.textFile(root) }
        var row = record("original")
        row.changed()
        row.checkpoint?.files["fixture.txt"] = try TaskCheckpoint.textFile(file)
        row.checkpoint?.referenceJPEG = Data([1, 2, 3])
        try Data(repeating: 65, count: 4097).write(to: file)
        #expect(throws: TaskCheckpoint.Failure.notText) { try TaskCheckpoint.textFile(file) }
        let textOnly = try row.continuation(scope: "A", memory: nil, withImage: false)
        #expect(textOnly.0.contains("expected") && textOnly.1 == nil)
        #expect(!textOnly.0.contains(root.path))
        #expect(try row.continuation(scope: "A", memory: nil, withImage: true).1 == Data([1, 2, 3]))
        row.checkpoint?.referenceJPEG = Data(repeating: 0, count: 65537)
        #expect(throws: TaskCheckpoint.Failure.noImage) { try row.continuation(scope: "A", memory: nil, withImage: true) }
    }

    @Test func lineageAndContextAreBounded() throws {
        var task = record("original")
        task.changed()
        task.checkpoint?.notes = ["brief"]
        task.steps = (0..<44).map { Step(id: String($0), line: "click 1 2", text: "", status: .done) }
        var child = record("next", state: "active")
        task.transfer(to: &child)
        #expect(task.state == "continued")
        #expect(task.checkpoint?.notes == [])
        #expect(child.checkpoint?.parent == "original")
        #expect(child.checkpoint?.revision == 2)
        #expect(child.checkpoint?.notes == ["brief"])
        #expect(child.journal.count == 32)
        #expect(throws: TaskCheckpoint.Failure.oversized) {
            try child.continuation(scope: "A", memory: String(repeating: "x", count: 8192), withImage: false, steering: true)
        }
        child.checkpoint?.version = 99
        #expect(throws: TaskCheckpoint.Failure.unsupported) { try child.continuation(scope: "A", memory: nil, withImage: false, steering: true) }
    }

    @Test func memoryIsIsolatedAndCanBeRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("memory.json")
        try HistoryStore.remember("example", scope: "A", file: url)
        #expect(try HistoryStore.memory(scope: "B", file: url) == nil)
        #expect(try HistoryStore.memory(scope: "A", file: url) == "example")
        try HistoryStore.remember(nil, scope: "A", file: url)
        #expect(try HistoryStore.memory(scope: "A", file: url) == nil)
        #expect(throws: TaskCheckpoint.Failure.oversized) {
            try HistoryStore.remember(String(repeating: "X", count: 1025), scope: "A", file: url)
        }
    }
}

@Test func nativeVoiceParentsRequireMatchingScopeAndKnownDelivery() {
    var old = record("session/1", state: "stopped")
    old.checkpoint = TaskCheckpoint(notes: ["Remember the draft"])
    var history = [old]
    var other = record("session/2", "B", state: "active")
    #expect(!TaskSelection.inherit(parent: old.id, into: &other, history: &history))
    var active = record("session/3", state: "active")
    history[0].steps = [Step(id: "c", line: "press enter", text: "Pending", status: .waiting, ok: false)]
    #expect(!TaskSelection.inherit(parent: old.id, into: &active, history: &history))
    #expect(history[0].unresolved?.id == "c")
    history[0].steps = []
    #expect(TaskSelection.inherit(parent: old.id, into: &active, history: &history))
    #expect(active.checkpoint?.notes == ["Remember the draft"])
    #expect(active.checkpoint?.parent == old.id)
    #expect(history[0].state == "continued")
}

@Test func malformedAndNewerCheckpointsArePreserved() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("history.json")
    var task = record("unsupported")
    task.checkpoint = TaskCheckpoint(version: 2)
    try HistoryStore.save([task], to: file)
    let raw = try Data(contentsOf: file)
    #expect(throws: TaskCheckpoint.Failure.unsupported) { try HistoryStore.load(from: file) }
    #expect(try Data(contentsOf: file) == raw)
    try Data([0]).write(to: file)
    #expect(throws: DecodingError.self) { try HistoryStore.load(from: file) }
}
