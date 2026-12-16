import Foundation
import RegexBuilder

/// One HTTP(S) address. Only the user's original destination is dispatched,
/// even when a model supplies an equivalent spelling.
public struct WebDestination: Hashable, Sendable, CustomStringConvertible {
    public let url: URL
    public let hasExplicitScheme: Bool
    public var host: String { url.host ?? "" }
    public var description: String { url.absoluteString }
    public var hasExplicitResource: Bool {
        (!url.path.isEmpty && url.path != "/") || url.query != nil || url.fragment != nil
    }

    public init?(_ text: String) {
        let value = Self.unwrap(text)
        guard value.utf8.count <= 2048, !value.contains("\\"),
              value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        let explicit = value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://")
        guard explicit || (value.contains(".") && !value.contains("://")) else { return nil }
        guard var parts = URLComponents(string: explicit ? value : "https://" + value),
              parts.user == nil, parts.password == nil,
              let host = parts.encodedHost?.lowercased(), Self.valid(host: host, explicit: explicit),
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.encodedHost = host
        guard let url = parts.url, url.absoluteString.utf8.count <= 2048 else { return nil }
        self.url = url
        self.hasExplicitScheme = explicit
    }

    private static func valid(host: String, explicit: Bool) -> Bool {
        if host == "localhost" { return explicit }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.utf8.count <= 253, let last = labels.last,
              labels.allSatisfy({ $0.wholeMatch(of: #/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/#) != nil })
        else { return false }
        if last.allSatisfy(\.isNumber) {
            return explicit && labels.count == 4 && labels.allSatisfy { UInt8($0) != nil && ($0.count == 1 || $0.first != "0") }
        }
        return last.hasPrefix("xn--") || (last.count >= 2 && last.allSatisfy(\.isLetter))
    }

    private static func unwrap(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, ".,!?;…".contains(last) { s.removeLast() }
        let pairs: [Character: Character] = ["(": ")", "[": "]", "<": ">", "\"": "\"", "'": "'", "“": "”", "‘": "’", "`": "`"]
        if s.count > 1, let first = s.first, pairs[first] == s.last { s = String(s.dropFirst().dropLast()) }
        return s
    }

    /// Only join standalone spoken separators between potential DNS labels.
    private static func words(_ text: String) -> [String] {
        var out: [String] = []
        let raw = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < raw.count {
            let token = raw[i].lowercased()
            if token.first == ".", let left = out.last, left.wholeMatch(of: #/[a-zA-Z0-9.-]+/#) != nil,
               token.dropFirst().wholeMatch(of: #/[a-z]{2,}\.?/#) != nil {
                out[out.count - 1] += raw[i]
                i += 1
            } else if ["dot", "punto", "."].contains(token), i + 1 < raw.count, let left = out.last,
               !["the", "a", "an", "to", "at", "on", "in", "el", "la", "en", "de", "un", "una"].contains(left.lowercased()),
               left.wholeMatch(of: #/[a-zA-Z0-9.-]+/#) != nil,
               unwrap(raw[i + 1]).wholeMatch(of: #/[a-zA-Z0-9-]+/#) != nil {
                out[out.count - 1] += "." + raw[i + 1]
                i += 2
            } else {
                out.append(raw[i])
                i += 1
            }
        }
        return out
    }

    public static func candidates(in text: String) -> [Self] {
        var seen = Set<URL>()
        return words(text).compactMap(Self.init).filter { seen.insert($0.url).inserted }
    }

    /// Only a standalone instruction takes the shortcut. Leave complex goals
    /// for the model, which can select a destination already in the request.
    public static func directRequest(_ text: String) -> Self? {
        guard text.utf8.count <= 4096 else { return nil }
        let tokens = words(text)
        let matches = tokens.indices.compactMap { i in Self(tokens[i]).map { (i, $0) } }
        guard matches.count == 1, let (index, site) = matches.first else { return nil }
        let before = DesktopRequest.fold(tokens[..<index].joined(separator: " "))
        let after = DesktopRequest.fold(tokens.dropFirst(index + 1).joined(separator: " "))
        guard after.isEmpty || ["please", "now", "thanks", "thank you", "for me", "for me please", "now please",
                               "por favor", "ahora", "gracias"].contains(after) else { return nil }
        let lead = #/(?:(?:hey|ok|okay|please|can you|could you|would you|will you|i want(?: you)? to|i (?:d|would) like to|let s|lets|por favor|puedes|podrias|quiero) )*/#
        let action = #/(navigate to|go to|take me to|head to|browse to|visit|open(?: up)?|load|pull up|bring up|navega a|ve a|ir a|vamos a|entra (?:a|en)|llevame a|visita|abre|abrir|carga)/#
        let object = #/(?: (?:the )?(?:website|site|page|url)| la pagina(?: web)?| el sitio(?: web)?| la web)?/#
        guard let m = before.wholeMatch(of: Regex { lead; action; object }) else { return nil }
        if !site.hasExplicitScheme, !site.hasExplicitResource,
           ["open", "open up", "load", "pull up", "bring up", "abre", "abrir", "carga"].contains(String(m.1)),
           let suffix = site.host.split(separator: ".").last,
           ["app", "md", "py", "sh", "zip", "mov", "rs", "pl"].contains(suffix) { return nil }
        return site
    }

    /// Compare encoded resources exactly. A model may omit a default port,
    /// add www or suggest HTTPS, but it cannot redirect or invent a path.
    public func permits(_ proposed: URL) -> Bool { permits(proposed.absoluteString) }

    public func permits(_ proposed: String) -> Bool {
        guard let other = Self(proposed), other.hasExplicitScheme,
              other.url.scheme == url.scheme || (url.scheme == "http" && other.url.scheme == "https") else { return false }
        return comparable == other.comparable
    }

    private var comparable: String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if parts.port == (parts.scheme == "http" ? 80 : 443) { parts.port = nil }
        parts.scheme = "https"
        if host.hasPrefix("www.") { parts.encodedHost = String(host.dropFirst(4)) }
        if parts.percentEncodedPath == "/" { parts.percentEncodedPath = "" }
        return parts.string
    }
}
