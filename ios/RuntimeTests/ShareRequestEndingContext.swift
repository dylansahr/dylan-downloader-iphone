import Foundation

/// Records calls to the real public host-context APIs without a live host.
/// The fixture drives and reads this context serially on the main actor.
final class ShareRequestEndingContext: NSExtensionContext {
    private(set) var cancellationErrors: [NSError] = []
    private(set) var completions = 0

    override func cancelRequest(withError error: Error) {
        cancellationErrors.append(error as NSError)
    }

    override func completeRequest(returningItems items: [Any]?,
                                  completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        completions += 1
        completionHandler?(false)
    }
}
