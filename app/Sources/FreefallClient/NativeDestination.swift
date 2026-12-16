import Foundation
import FreefallCore

/// One local binding for the native open command. The wire string is a
/// description, never authority to launch an arbitrary URL or application.
enum NativeDestination {
    case application(AppDestination)
    case web(WebDestination)

    var name: String {
        switch self {
        case .application(let app): return app.name
        case .web(let site): return site.url.absoluteString
        }
    }

    var identity: String {
        switch self {
        case .application(let app): return app.bundleID
        case .web(let site): return site.url.absoluteString
        }
    }

    func summary(in mode: InputMode) -> String {
        switch self {
        case .application(let app): return mode == .drive ? "Switch to " + app.name : app.summary
        case .web(let site): return "Open " + site.host
        }
    }

    var line: ParsedLine? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(name),
              let parsed = CommandParser.parse("open " + String(decoding: data, as: UTF8.self)),
              parsed.command == .open(target: name) else { return nil }
        return parsed
    }
}
