import Testing

@MainActor public func waitUntil(
    _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
    var waited = Duration.zero
    var last = ContinuousClock.now
    while !condition() {
        let now = ContinuousClock.now
        waited += min(now - last, .milliseconds(50))
        last = now
        guard waited < .seconds(20) else {
            Issue.record("Timed out waiting", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
    }
}
