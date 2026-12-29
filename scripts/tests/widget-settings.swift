// Checks that what a person picks in "Edit Widget" reaches the widget. widget-app-test.sh
// links it with the compiled widget and gives it the metadata file.
//
// It calls the function that macOS calls in the widget's process, in a program without an
// Apple Team ID, as the widget is. That function is private to Apple, so this is a test
// only, and only for the macOS versions that widget-app-test.sh names.
//
// Usage: <a bundle with this program> <extract.actionsdata>
import Foundation

/// AppIntents.AppContext, by the names that its binary exports.
final class Context {
    @_silgen_name("$s10AppIntents0A7ContextCACycfC") class func make() -> Context
    @_silgen_name("$s10AppIntents0A7ContextC16resolveParameter14withIdentifier6action10auditToken010connectionG0So7LNValueCSgSS_So8LNActionCSo0I8_token_taSo8NSNumberCSgtYaKF")
    func resolve(_ parameter: String, action: NSObject, auditToken: audit_token_t, connection: NSNumber?) async throws -> NSObject?
    @_silgen_name("$s10AppIntents0A7ContextC12fetchOptions6action0F8Metadata09parameterG024optionsProviderReference10searchTerm16localeIdentifier010connectionO0yXlSgAL_A6LtYaKF")
    func options(action: AnyObject?, metadata: AnyObject?, parameter: AnyObject?, provider: AnyObject?, search: AnyObject?,
                 locale: AnyObject?, connection: AnyObject?) async throws -> AnyObject?
    @_silgen_name("$s10AppIntents0A7ContextC32fetchParameterOptionDefaultValue6action0I8Metadata19parameterIdentifier010connectionL0yXlSgAI_AISSAItYaKF")
    func preset(action: AnyObject?, metadata: AnyObject?, parameter: String, connection: AnyObject?) async throws -> AnyObject?
}
func makeContext() -> Context {
    guard let type = _typeByName("10AppIntents0A7ContextC") as? AnyClass else { fail("no AppContext in this macOS") }
    return unsafeBitCast(type, to: Context.Type.self).make()
}

func fail(_ why: String) -> Never { print("widget settings: \(why)"); exit(1) }

func make(_ name: String, _ initializer: String, _ arguments: [AnyObject?]) -> NSObject {
    typealias Two = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Unmanaged<NSObject>
    typealias Three = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?) -> Unmanaged<NSObject>
    let selector = NSSelectorFromString(initializer)
    guard let type = NSClassFromString(name), let new = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
          let code = new.method(for: selector) else { fail("no \(name) in this macOS") }
    if arguments.count == 2 { return unsafeBitCast(code, to: Two.self)(new, selector, arguments[0], arguments[1]).takeUnretainedValue() }
    return unsafeBitCast(code, to: Three.self)(new, selector, arguments[0], arguments[1], arguments[2]).takeUnretainedValue()
}

/// The description of the intent, read by Apple's own reader.
func decode(_ intent: Any) throws -> NSObject {
    typealias Read = @convention(c) (AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> Unmanaged<NSObject>?
    let selector = NSSelectorFromString("decodedActionMetadataFromJSON:error:")
    guard let reader = NSClassFromString("LNMetadataProvider"),
          let code = class_getMethodImplementation(object_getClass(reader), selector) else { fail("no metadata reader in this macOS") }
    let text = String(decoding: try JSONSerialization.data(withJSONObject: intent), as: UTF8.self)
    var error: NSError?
    guard let metadata = unsafeBitCast(code, to: Read.self)(reader, selector, text as NSString, &error)?.takeUnretainedValue() else {
        fail("macOS cannot read the metadata: \(error.map { "\($0)" } ?? "?")")
    }
    return metadata
}

guard CommandLine.arguments.count == 2,
      let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as? [String: Any],
      let intent = (json["actions"] as? [String: Any])?["ShowMetric"] as? [String: Any],
      let type = intent["mangledTypeName"] as? String else { fail("usage: widget-settings <extract.actionsdata>") }
let metadata = try decode(intent), context = makeContext()
func action(_ properties: [NSObject]) -> NSObject {
    make("LNAction", "initWithMetadata:mangledTypeName:parameters:", [metadata, type as NSString, properties as NSArray])
}

guard let parameters = metadata.value(forKey: "parameters") as? [NSObject], !parameters.isEmpty else { fail("no settings") }
for parameter in parameters {
    guard let name = parameter.value(forKey: "name") as? String else { fail("a setting without a name") }
    let menu = try await context.options(action: action([]), metadata: metadata, parameter: parameter, provider: nil, search: nil,
                                         locale: "en" as NSString, connection: nil) as? NSObject
    let options = (menu?.value(forKeyPath: "sections.@unionOfArrays.options") as? [NSObject] ?? []).compactMap { $0.value(forKey: "value") as? NSObject }
    guard options.count > 1 else { fail("\(name): the menu has \(options.count) choices") }
    for picked in options {
        let saved = make("LNProperty", "initWithIdentifier:value:", [name as NSString, picked])
        let arrived = try await context.resolve(name, action: action([saved]), auditToken: audit_token_t(), connection: nil)
        let (want, got) = (picked.value(forKey: "value") as? String, arrived?.value(forKey: "value") as? String)
        guard let want, want == got else { fail("\(name): picked \(want ?? "?"), the widget got \(got ?? "nothing")") }
    }
    // A new widget starts with this. Without it, it shows "Choose a metric".
    let preset = try await context.preset(action: action([]), metadata: metadata, parameter: name, connection: nil) as? NSObject
    guard let first = preset?.value(forKeyPath: "value.value") as? String else { fail("\(name): a new widget has no value") }
    let names = options.compactMap { $0.value(forKey: "value") as? String }
    guard names.contains(first) else { fail("\(name): a new widget has \(first), which is not in the menu") }
    print("\(name): \(names.joined(separator: ", ")); a new widget has \(first)")
}
