import Foundation
import Testing
@testable import FreefallCore

@Suite struct WebDestinationTests {
    func url(_ text: String) -> String? { WebDestination(text)?.url.absoluteString }

    @Test func parsesDomainsAndURLs() {
        #expect(url("bing.com") == "https://bing.com")
        #expect(url("Bing.COM") == "https://bing.com")
        #expect(url("www.bing.com") == "https://www.bing.com")
        #expect(url("bbc.co.uk") == "https://bbc.co.uk")
        #expect(url("bing.com/search?q=Cats&form=QBLH#top") == "https://bing.com/search?q=Cats&form=QBLH#top")
        #expect(url("HTTPS://Example.org/A/b?x=1") == "https://example.org/A/b?x=1")
        #expect(url("http://example.org") == "http://example.org")
        #expect(url("example.org:8080/x") == "https://example.org:8080/x")
        #expect(url("http://localhost:3000/app") == "http://localhost:3000/app")
        #expect(url("http://192.168.1.1/") == "http://192.168.1.1/")
        #expect(url("xn--bcher-kva.de") == "https://xn--bcher-kva.de")
        #expect(url("Bücher.de/über") == "https://xn--bcher-kva.de/%C3%BCber")
        #expect(WebDestination("bing.com")?.hasExplicitScheme == false)
        #expect(WebDestination("https://bing.com")?.hasExplicitScheme == true)
        #expect(WebDestination("bing.com/")?.hasExplicitResource == false)
        #expect(WebDestination("bing.com/news")?.hasExplicitResource == true)
    }

    @Test func trimsSurroundingPunctuation() {
        #expect(url("bing.com.") == "https://bing.com")
        #expect(url("bing.com?") == "https://bing.com")
        #expect(url("\"bing.com\",") == "https://bing.com")
        #expect(url("(https://bing.com/a?b=1).") == "https://bing.com/a?b=1")
        #expect(url("<https://bing.com>") == "https://bing.com")
        #expect(url("“bing.com”!") == "https://bing.com")
    }

    @Test func rejectsUnsafeOrImplausible() {
        for text in [
            "", "bing", "localhost", "192.168.1.1", "1.2", "file.", ".com", "bing..com", "-bing.com", "bing-.com",
            "bing.c", "bing.123", "user@bing.com", "https://user:pass@bing.com", "https://bing.com@evil.com",
            "https://example.org:0", "https://example.org:65536", "https://example.org:abc", "https://example.org\\foo",
            "javascript:alert(1)", "mailto:a@b.com", "file:///etc/passwd", "ftp://bing.com", "myapp://open",
            "freefall:bing.com", "https://", "https://bing com", "http://[::1]/", "https://999.1.1.1"
        ] {
            #expect(WebDestination(text) == nil, "\(text)")
        }
    }

    @Test func extractsCandidates() {
        let found = WebDestination.candidates(in: "compare bing.com with https://duckduckgo.com/?q=x and bing.com")
        #expect(found.map(\.description) == ["https://bing.com", "https://duckduckgo.com/?q=x"])
        #expect(WebDestination.candidates(in: "open the notes app").isEmpty)
        // Extraction does not judge intent: a compound request still yields its destination.
        #expect(WebDestination.candidates(in: "go to bing.com and search cats").map(\.host) == ["bing.com"])
    }

    @Test func joinsSpokenDots() {
        #expect(WebDestination.candidates(in: "go to bing dot com").map(\.description) == ["https://bing.com"])
        #expect(WebDestination.candidates(in: "go to BBC dot co dot uk.").map(\.description) == ["https://bbc.co.uk"])
        #expect(WebDestination.candidates(in: "ve a wikipedia punto org").map(\.description) == ["https://wikipedia.org"])
        #expect(WebDestination.candidates(in: "go to the dot com").isEmpty)
        #expect(WebDestination.candidates(in: "draw a dot").isEmpty)
    }

    @Test func recognizesDirectRequests() {
        let cases: [(String, String)] = [
            ("navigate to bing.com", "https://bing.com"),
            ("Navigate to bing.com.", "https://bing.com"),
            ("go to bing dot com", "https://bing.com"),
            ("Go to Bing .com.", "https://bing.com"),
            ("go to bing . com", "https://bing.com"),
            ("Can you please take me to bing.com?", "https://bing.com"),
            ("hey, could you open https://bing.com/search?q=cats please", "https://bing.com/search?q=cats"),
            ("I'd like to visit the website example.org", "https://example.org"),
            ("let's head to news.ycombinator.com/item?id=1#c2", "https://news.ycombinator.com/item?id=1#c2"),
            ("open up www.bing.com now", "https://www.bing.com"),
            ("pull up example.org/docs for me", "https://example.org/docs"),
            ("Llévame a bing punto com, por favor", "https://bing.com"),
            ("abre la página example.org", "https://example.org"),
            ("go to https://notes.app", "https://notes.app"),
            ("navigate to notes.app", "https://notes.app")
        ]
        for (text, expected) in cases {
            #expect(WebDestination.directRequest(text)?.description == expected, "\(text)")
        }
    }

    @Test func declinesNonDirectRequests() {
        for text in [
            "bing.com",                                      // no request verb
            "what is bing.com",                              // question
            "don't go to bing.com",                          // negated
            "go to bing.com and search for cats",            // compound
            "go to bing.com then open mail",                 // compound
            "open bing.com in a new tab",                    // extra instruction
            "go to bing.com or google.com",                  // two destinations
            "go to bing.com, bing.com",                      // repeated
            "search bing.com for cats",                      // not navigation
            "send bing.com to Alice",                        // not navigation
            "open notes.app",                                // likely an app bundle
            "open readme.md",                                // likely a file
            "go to the settings",                            // no destination
            "navigate to javascript:alert(1)",               // unsafe scheme
            "go to https://user:pw@bing.com"                 // credentials
        ] {
            #expect(WebDestination.directRequest(text) == nil, "\(text)")
        }
    }

    @Test func permitsOnlyTheNamedDestination() throws {
        let bare = try #require(WebDestination.directRequest("navigate to bing.com"))
        #expect(bare.permits("https://bing.com"))
        #expect(bare.permits("https://bing.com/"))
        #expect(bare.permits("https://www.bing.com"))
        #expect(bare.permits("HTTPS://BING.COM"))
        #expect(bare.permits(URL(string: "https://bing.com")!))
        #expect(!bare.permits("bing.com"))                          // proposal must be a full URL
        #expect(!bare.permits("http://bing.com"))                   // no downgrade
        #expect(!bare.permits("https://bing.com.evil.com"))
        #expect(!bare.permits("https://evilbing.com"))
        #expect(!bare.permits("https://google.com"))
        #expect(!bare.permits("https://bing.com/search?q=x"))       // added query
        #expect(!bare.permits("https://bing.com/#frag"))
        #expect(!bare.permits("https://bing.com:8443"))
        #expect(!bare.permits("https://user@bing.com"))
        #expect(!bare.permits("myapp://bing.com"))

        let full = try #require(WebDestination("bing.com/search?q=cats#r"))
        #expect(full.permits("https://www.bing.com/search?q=cats#r"))
        #expect(!full.permits("https://bing.com/search?q=dogs#r"))
        #expect(!full.permits("https://bing.com/search?q=cats"))
        #expect(!full.permits("https://bing.com/Search?q=cats#r"))
        #expect(!full.permits("https://bing.com"))

        let insecure = try #require(WebDestination("http://example.org"))
        #expect(insecure.permits("http://example.org"))
        #expect(insecure.permits("https://example.org"))           // upgrade is fine
        #expect(!insecure.permits("http://example.org:8080"))

        let ported = try #require(WebDestination("example.org:443"))
        #expect(ported.permits("https://example.org"))
        #expect(try #require(WebDestination("bücher.de")).permits("https://xn--bcher-kva.de"))
    }
}
