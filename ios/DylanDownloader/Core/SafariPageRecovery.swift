import Foundation

/// One bounded, anonymous exact-post lookup can recover a public file when
/// Safari's player has not exposed a usable source. Observed page evidence is
/// retained if that lookup fails; it must never become a false "no video".
enum SafariPageRecovery {
    static func needsPublicVideoLookup(_ page: PageMediaResult) -> Bool {
        guard page.mode == .xPost, XPostDiscovery.isPostURL(page.pageURL),
              !page.candidates.contains(where: isDownloadableVideo) else { return false }
        return page.candidates.isEmpty || page.xVideoCount > 0
            || page.candidates.contains(where: { $0.kind == .stream })
    }

    static func resolve(
        _ page: PageMediaResult,
        lookup: @Sendable (URL) async throws -> PageMediaResult = { try await SharedLinkDiscovery.inspect($0) }
    ) async throws -> PageMediaResult {
        try Task.checkCancellation()
        if RedditPostDiscovery.isWebsiteURL(page.pageURL) { return try await lookup(page.pageURL) }
        guard needsPublicVideoLookup(page), let postID = XPostDiscovery.postID(for: page.pageURL) else { return page }
        do {
            let found = try await lookup(page.pageURL)
            try Task.checkCancellation()
            guard found.mode == .xPost, XPostDiscovery.postID(for: found.pageURL) == postID else { return page }
            // Reuse the exact-post, trusted-CDN validation even for an injected
            // lookup. A thumbnail or another post cannot replace this player.
            let checked = try SharedLinkDiscovery.result(from: found.candidates, requestedURL: page.pageURL)
            guard checked.candidates.contains(where: isDownloadableVideo) else { return page }
            return PageMediaResult(pageURL: page.pageURL, candidates: checked.candidates,
                                   mode: .xPost, explanation: checked.explanation, capped: checked.capped,
                                   xVideoState: page.xVideoState, xVideoCount: page.xVideoCount, xDiscovery: page.xDiscovery)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return PageMediaResult(pageURL: page.pageURL, candidates: page.candidates, mode: page.mode,
                                   explanation: page.explanation + " Public lookup: " + SharedLinkDiscovery.message(for: error),
                                   capped: page.capped, xVideoState: page.xVideoState, xVideoCount: page.xVideoCount, xDiscovery: page.xDiscovery)
        }
    }

    private static func isDownloadableVideo(_ candidate: MediaCandidate) -> Bool {
        candidate.kind == .video || HLSDownloadPolicy.canDownload(candidate)
    }
}
