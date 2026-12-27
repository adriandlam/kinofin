import Testing

/// Swift 6.4's optimiser loses what a task group's child returns as `do { return (id, try await …) } catch { … }`: the group
/// ends empty (swiftlang/swift#94708, mended in 6.5). Tests aren't optimised, the released app is. There a sign-in approved
/// for another device read as failed, and the remote had no devices until a server sent them by itself (26 December 2026).
/// The answer first, then the pair.
@Test func noAnswerIsAwaitedInsideThePairItReturns() throws {
    let offenders = try lines(in: "../../Sources", skipping: nil) { $0.contains(/return \(.*\btry await\b/) }
    #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
}
