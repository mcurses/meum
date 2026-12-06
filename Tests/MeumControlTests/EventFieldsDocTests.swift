import Foundation
import XCTest

/// The fields each event's doc comment names (MeumEvent in ControlHandler.swift, rendered into docs/api.md) are the
/// keys meum sends: every `publish("type", [...])` and `append(("type", [...]))` literal in the sources has each
/// documented field that isn't marked `?`, and no key the doc leaves out. Events sent as a whole object built
/// elsewhere (no literal) are not checked.
final class EventFieldsDocTests: XCTestCase {
    /// `{a, b?, c}` at the start of an event's doc -> (required, optional).
    static func documentedFields(_ doc: String) -> (required: Set<String>, optional: Set<String>)? {
        guard doc.hasPrefix("`{"), let end = doc.range(of: "}`") else { return nil }
        let inner = doc[doc.index(doc.startIndex, offsetBy: 2)..<end.lowerBound]
        var req = Set<String>(), opt = Set<String>()
        for part in inner.split(separator: ",") {
            let f = part.trimmingCharacters(in: .whitespaces)
            if f.hasSuffix("?") { opt.insert(String(f.dropLast())) } else { req.insert(f) }
        }
        return (req, opt)
    }

    /// Every literal event in the sources: (type, its top-level keys, where).
    static func literalEvents() throws -> [(type: String, keys: Set<String>, at: String)] {
        let start = try NSRegularExpression(pattern: #"(?:publish\(|append\(\()"([a-z]+\.[a-zA-Z]+|notification)",\s*\["#)
        let key = try NSRegularExpression(pattern: #"^"([A-Za-z]+)":"#)
        var out: [(String, Set<String>, String)] = []
        for dir in ["Sources", "App/Sources"] {
            let base = APIDocTests.root.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for f in files {
                let s = try String(contentsOf: f, encoding: .utf8)
                let ns = s as NSString
                for m in start.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                    let type = ns.substring(with: m.range(at: 1))
                    var keys = Set<String>()
                    var depth = 1, i = m.range.location + m.range.length
                    while i < ns.length, depth > 0 {
                        let c = Character(UnicodeScalar(ns.character(at: i))!)
                        if "[({".contains(c) { depth += 1 } else if "])}".contains(c) { depth -= 1 }
                        if depth == 1, c == "\"" {
                            let rest = ns.substring(from: i)
                            if let k = key.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
                                keys.insert((rest as NSString).substring(with: k.range(at: 1)))
                                i += k.range.length
                                continue
                            }
                            // skip a string value
                            if let close = rest.dropFirst().firstIndex(of: "\"") {
                                i += rest.distance(from: rest.startIndex, to: close) + 1
                                continue
                            }
                        }
                        i += 1
                    }
                    out.append((type, keys, f.lastPathComponent))
                }
            }
        }
        return out
    }

    func testDocumentedEventFieldsAreTheSentKeys() throws {
        let text = try String(contentsOf: APIDocTests.root.appendingPathComponent("Sources/MeumControl/ControlHandler.swift"),
                              encoding: .utf8)
        var docs: [String: (required: Set<String>, optional: Set<String>)] = [:]
        for e in APIDocTests.entries(of: "MeumEvent", in: text) {
            guard let d = Self.documentedFields(e.doc) else { XCTFail("\(e.name): doc does not start with `{fields}`"); continue }
            XCTAssertFalse(d.required.union(d.optional).contains { $0.contains("…") }, "\(e.name): write the fields out, no …")
            docs[e.name] = d
        }
        let sent = try Self.literalEvents()
        XCTAssertGreaterThan(sent.count, 15)
        for (type, keys, at) in sent {
            guard let d = docs[type] else { XCTFail("\(type) (\(at)) is not documented"); continue }
            XCTAssertEqual(d.required.subtracting(keys), [], "\(type) in \(at) lacks documented fields")
            XCTAssertEqual(keys.subtracting(d.required.union(d.optional)), [], "\(type) in \(at) sends undocumented keys")
        }
        // a documented optional field is sent somewhere
        for (type, d) in docs {
            let all = sent.filter { $0.type == type }.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
            guard !all.isEmpty else { continue }
            XCTAssertEqual(d.optional.subtracting(all), [], "\(type): documented but never sent")
        }
    }
}
