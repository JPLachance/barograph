#if !canImport(Darwin)
/// Linux has no Objective-C autorelease pools; the body just runs.
func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
#endif
