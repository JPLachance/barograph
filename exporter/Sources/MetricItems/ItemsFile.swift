import Foundation

package struct ItemsError: Error, CustomStringConvertible {
    package let description: String
    init(_ description: String) { self.description = description }
}

/// The list of metrics to show, in order: a JSON file that people, scripts and the
/// menu bar all edit. Nothing is cached, so the file always wins.
///
///     { "items": ["cpu", { "label": "Load", "query": "system_load1", "unit": "number" }] }
package struct ItemsFile: Sendable {
    package static let defaults: [Item] = [.builtIn(.cpu), .builtIn(.pressure)]
    /// Each item is a query every few seconds, and the menu bar is short.
    package static let maxItems = 20

    package let path: String
    package init(path: String) { self.path = path }

    package var exists: Bool { FileManager.default.fileExists(atPath: path) }

    /// The items, or the defaults while there is no file.
    package func load() throws -> [Item] {
        guard exists else { return Self.defaults }
        do {
            return try Self.parse(Data(contentsOf: URL(fileURLWithPath: path)))
        } catch let error as DecodingError {
            throw ItemsError(Self.explain(error))
        }
    }

    /// Replaces the file in one step: a reader never sees half of it.
    package func save(_ items: [Item]) throws {
        try Self.checkCount(items)   // never write a file that load() refuses
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(Content(items: items)).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Adds a built-in metric at the end, or removes it. Says what is wanted instead of
    /// "the other way round", so a change made elsewhere in between is never reversed.
    package func set(_ builtIn: BuiltIn, shown: Bool) throws {
        let items = try load()
        guard items.contains(.builtIn(builtIn)) != shown else { return }
        try save(shown ? items + [.builtIn(builtIn)] : items.filter { $0 != .builtIn(builtIn) })
    }

    private struct Content: Codable { let items: [Item] }

    private static func parse(_ data: Data) throws -> [Item] {
        let items = try JSONDecoder().decode(Content.self, from: data).items
        try checkCount(items)
        return items
    }

    private static func checkCount(_ items: [Item]) throws {
        guard items.count <= maxItems else { throw ItemsError("\(items.count) items; the most is \(maxItems)") }
    }

    private static func explain(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return "\"\(key.stringValue)\" is missing"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
            let place = c.codingPath.map { $0.intValue.map { "item \($0 + 1)" } ?? $0.stringValue }.joined(separator: ", ")
            return place.isEmpty ? c.debugDescription : "\(place): \(c.debugDescription)"
        @unknown default: return "\(error)"
        }
    }
}
