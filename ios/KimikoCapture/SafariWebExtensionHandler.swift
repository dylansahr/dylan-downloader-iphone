import Foundation

/// The helper uses a bounded DOM bridge to the existing Share extension.
/// It has no native-messaging, cookie, storage or background permissions.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        context.completeRequest(returningItems: [], completionHandler: nil)
    }
}
