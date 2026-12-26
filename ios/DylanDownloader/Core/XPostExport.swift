import AVFoundation
import CoreImage
import ImageIO
import UIKit

/// Renders one selected attachment into a self-contained Photos asset.
enum XPostExport {
    enum Failure: LocalizedError {
        case missingDetails, invalidImage, animatedImage, invalidVideo, encode

        var errorDescription: String? {
            switch self {
            case .missingDetails: return "The X post details are no longer available."
            case .invalidImage: return "Kimiko couldn’t read this photo for the post card."
            case .animatedImage: return "Save this animated image by itself to keep all its frames."
            case .invalidVideo: return "Kimiko couldn’t read this video for the post card."
            case .encode: return "Kimiko couldn’t finish creating the post card."
            }
        }
    }

    static func render(_ source: URL, candidate: MediaCandidate, into directory: URL? = nil,
                       inShareExtension: Bool = false,
                       progress: (@Sendable (Double) async -> Void)? = nil,
                       diagnostic: @Sendable (String) async -> Void = { _ in }) async throws -> URL {
        let (details, avatar, preview) = try await loadDetails(for: candidate, diagnostic: diagnostic)
        return try await render(source, asPhoto: candidate.kind == .image, details: details, into: directory,
                                avatar: avatar, quotedPreview: preview, inShareExtension: inShareExtension,
                                progress: progress, diagnostic: diagnostic)
    }

    static func renderOutput(_ source: URL, candidate: MediaCandidate, into directory: URL, asGIF: Bool,
                             inShareExtension: Bool = false,
                             savePairedVideo: (@MainActor (URL) async throws -> Void)? = nil,
                             videoProgress: (@Sendable (Double) async -> Void)? = nil,
                             diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void) async throws -> URL {
        let gifProgress: @Sendable (Int, Int) -> Void = { diagnostic(.frames($0, $1)) }
        if asGIF, savePairedVideo == nil {
            return try await renderGIF(source, candidate: candidate, into: directory, diagnostic: diagnostic, progress: gifProgress).fileURL
        }
        let card = try await render(source, candidate: candidate, into: directory,
                                    inShareExtension: inShareExtension, progress: videoProgress) {
            diagnostic(.step($0))
        }
        guard let savePairedVideo else { return card }
        try await savePairedVideo(card)
        try Task.checkCancellation()
        return try await XGIFConverter.convert(card, into: directory, throttleProgress: true,
                                               diagnostic: diagnostic, progress: gifProgress).fileURL
    }

    static func renderGIF(_ source: URL, candidate: MediaCandidate, into directory: URL,
                          diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void,
                          progress: @escaping @Sendable (Int, Int) -> Void) async throws -> XGIFConverter.Result {
        let (details, avatar, preview) = try await loadDetails(for: candidate) { diagnostic(.step($0)) }
        diagnostic(.step("Preparing the GIF and post layout"))
        let video = try await VideoSource(source)
        let card = try decoration(details: details, bounds: video.bounds, avatar: avatar, quotedPreview: preview, clearMedia: true)
        return try await XGIFConverter.convert(source, into: directory, throttleProgress: true, decoration: card,
                                               diagnostic: diagnostic, progress: progress)
    }

    private static func loadDetails(for candidate: MediaCandidate,
                                    diagnostic: @Sendable (String) async -> Void) async throws -> (XPostDetails, CGImage?, CGImage?) {
        await diagnostic("Reading X post details")
        guard let details = try await XPostDiscovery.exportDetails(for: candidate) else { throw Failure.missingDetails }
        if details.quotedPost?.previewURL != nil { await diagnostic("Fetching the quoted post preview") }
        else if details.avatarURL != nil { await diagnostic("Fetching the post author’s avatar") }
        async let avatar = loadAvatar(details.avatarURL)
        async let preview = loadQuotePreview(details.quotedPost?.previewURL)
        let (authorAvatar, quotePreview) = await (avatar, preview)
        try Task.checkCancellation()
        return (details, authorAvatar, quotePreview)
    }

    static func render(_ source: URL, asPhoto: Bool, details: XPostDetails, into destination: URL? = nil, avatar: CGImage? = nil,
                       quotedPreview: CGImage? = nil, inShareExtension: Bool = false,
                       progress: (@Sendable (Double) async -> Void)? = nil,
                       diagnostic: @Sendable (String) async -> Void = { _ in }) async throws -> URL {
        guard source.isFileURL else { throw Failure.encode }
        try Task.checkCancellation()
        let directory = destination ?? FileManager.default.temporaryDirectory.appendingPathComponent("KimikoXPost-" + UUID().uuidString, isDirectory: true)
        if destination == nil { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false) }
        let output = directory.appendingPathComponent("Kimiko-X-" + details.postID).appendingPathExtension(asPhoto ? "png" : "mp4")
        do {
            if asPhoto {
                await diagnostic("Rendering the photo and post details")
                guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else { throw Failure.invalidImage }
                guard CGImageSourceGetCount(imageSource) == 1 else { throw Failure.animatedImage }
                guard let photo = thumbnail(imageSource, limit: 1_600) else { throw Failure.invalidImage }
                let size = CGSize(width: photo.width, height: photo.height)
                let card = Card(details: details, mediaSize: size, avatar: avatar, quotedPreview: quotedPreview)
                guard let png = card.image(photo: photo).pngData() else { throw Failure.encode }
                try png.write(to: output, options: .atomic)
            } else {
                try await renderVideo(source, details: details, avatar: avatar, quotedPreview: quotedPreview,
                                      to: output, inShareExtension: inShareExtension,
                                      progress: progress, diagnostic: diagnostic)
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: destination == nil ? directory : output)
            throw error
        }
    }

    private struct VideoSource {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let bounds: CGRect

        init(_ url: URL) async throws {
            guard url.isFileURL else { throw Failure.invalidVideo }
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.invalidVideo }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
            let duration = try await asset.load(.duration)
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.minX.isFinite, bounds.minY.isFinite,
                  bounds.width > 0, bounds.height > 0, duration.isNumeric, duration > .zero else { throw Failure.invalidVideo }
            self.asset = asset
            self.track = track
            self.bounds = bounds
        }
    }

    private static func decoration(details: XPostDetails, bounds: CGRect, avatar: CGImage?,
                                   quotedPreview: CGImage?, clearMedia: Bool) throws -> XGIFConverter.Decoration {
        let card = Card(details: details, mediaSize: bounds.size, avatar: avatar, quotedPreview: quotedPreview)
        // Use the smallest even canvas that fits the source in the existing card layout.
        let required = max(bounds.width / card.media.width, bounds.height / card.media.height)
        let width = min(Card.width, max(720, ceil(required * Card.width / 2) * 2))
        let layoutScale = width / Card.width
        let media = card.media.applying(CGAffineTransform(scaleX: layoutScale, y: layoutScale))
        guard let overlay = card.image(photo: nil, layoutScale: layoutScale, clearMedia: clearMedia).cgImage else { throw Failure.encode }
        let scale = min(media.width / bounds.width, media.height / bounds.height)
        let rect = CGRect(x: media.midX - bounds.width * scale / 2, y: media.midY - bounds.height * scale / 2,
                          width: bounds.width * scale, height: bounds.height * scale)
        return XGIFConverter.Decoration(overlay: overlay, mediaRect: rect, fileName: "Kimiko-X-" + details.postID)
    }

    private static func renderVideo(_ source: URL, details: XPostDetails, avatar: CGImage?,
                                    quotedPreview: CGImage?, to output: URL,
                                    inShareExtension: Bool,
                                    progress: (@Sendable (Double) async -> Void)?,
                                    diagnostic: @Sendable (String) async -> Void) async throws {
        await diagnostic("Preparing a snapshot of the post card")
        let video = try await VideoSource(source)
        let asset = video.asset
        let card = try decoration(details: details, bounds: video.bounds, avatar: avatar, quotedPreview: quotedPreview, clearMedia: false)
        let snapshot = CIImage(cgImage: card.overlay)
        let canvas = snapshot.extent
        let renderSize = canvas.size
        // UIKit measures from the top of the card and Core Image measures from the bottom.
        let media = CGRect(x: card.mediaRect.minX, y: canvas.maxY - card.mediaRect.maxY,
                           width: card.mediaRect.width, height: card.mediaRect.height)
        var contextOptions: [CIContextOption: Any] = [.cacheIntermediates: false]
        if inShareExtension { contextOptions[.memoryTarget] = 32 }
        let context = CIContext(options: contextOptions)
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            autoreleasepool {
                let frame = request.sourceImage
                let bounds = frame.extent
                let scale = min(media.width / bounds.width, media.height / bounds.height)
                let placement = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                   tx: media.midX - bounds.midX * scale,
                                                   ty: media.midY - bounds.midY * scale)
                let image = frame.transformed(by: placement).composited(over: snapshot).cropped(to: canvas)
                request.finish(with: image, context: context)
            }
        })
        composition.renderSize = renderSize
        let nominalRate = try await video.track.load(.nominalFrameRate)
        let rate = nominalRate.isFinite && nominalRate > 0 ? min(max(nominalRate, 1), 60) : 30
        composition.frameDuration = CMTime(seconds: 1 / Double(rate), preferredTimescale: 60_000)
        composition.sourceTrackIDForFrameTiming = video.track.trackID

        // Using the source asset keeps its audio in the export.
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(.mp4) else { throw Failure.encode }
        session.outputURL = output
        session.outputFileType = .mp4
        session.videoComposition = composition
        await diagnostic("Encoding the video with the post snapshot (\(Int(renderSize.width))×\(Int(renderSize.height)))")
        let reporter = progress.map { report in
            Task {
                while !Task.isCancelled {
                    await report(Double(session.progress))
                    do { try await Task.sleep(nanoseconds: 250_000_000) } catch { break }
                }
            }
        }
        defer { reporter?.cancel() }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        } onCancel: { session.cancelExport() }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? Failure.encode }
        await diagnostic("Verifying the exported video and audio")
        let written = AVURLAsset(url: output)
        guard let writtenVideo = try await written.loadTracks(withMediaType: .video).first,
              try await writtenVideo.load(.naturalSize) == renderSize else { throw Failure.encode }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio)
        if !sourceAudio.isEmpty, try await written.loadTracks(withMediaType: .audio).isEmpty { throw Failure.encode }
    }

    private static func thumbnail(_ source: CGImageSource, limit: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary)
    }

    private static func loadAvatar(_ url: URL?) async -> CGImage? {
        guard let url, XPostDiscovery.isAuthorAvatarURL(url) else { return nil }
        return await loadCardImage(url, limit: 512 * 1_024, dimension: 192)
    }

    private static func loadQuotePreview(_ url: URL?) async -> CGImage? {
        guard let url, XPostDiscovery.isQuotedPreviewURL(url) else { return nil }
        return await loadCardImage(url, limit: 3 * 1_024 * 1_024, dimension: 720)
    }

    private static let cardImageSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        configuration.urlCache = URLCache(memoryCapacity: 4 * 1_024 * 1_024, diskCapacity: 0)
        return URLSession(configuration: configuration, delegate: CardImageRequest(), delegateQueue: nil)
    }()

    private static func loadCardImage(_ url: URL, limit: Int, dimension: Int) async -> CGImage? {
        do {
            let (bytes, response) = try await cardImageSession.bytes(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  DownloadPolicy.mime(response.mimeType).hasPrefix("image/"),
                  response.expectedContentLength <= Int64(limit) else { return nil }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return thumbnail(source, limit: dimension)
        } catch { return nil }
    }

    private final class CardImageRequest: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct Card {
        static let width: CGFloat = 1_080
        static let inset: CGFloat = 42
        static let contentWidth = width - 2 * inset
        private static let quoteGap: CGFloat = 26
        private static let footerHeight: CGFloat = 192
        let details: XPostDetails
        let avatar: CGImage?
        let caption: NSAttributedString
        let captionHeight: CGFloat
        let size: CGSize
        let media: CGRect
        private let quote: QuoteCard?

        private let paper = UIColor(red: 0.05, green: 0.12, blue: 0.16, alpha: 1)
        private let panel = UIColor(red: 0.10, green: 0.20, blue: 0.25, alpha: 1)
        private let accent = UIColor(red: 0.73, green: 0.97, blue: 0.88, alpha: 1)
        private let secondary = UIColor(red: 0.74, green: 0.82, blue: 0.85, alpha: 1)

        init(details: XPostDetails, mediaSize: CGSize, avatar: CGImage?, quotedPreview: CGImage?) {
            self.details = details
            self.avatar = avatar
            caption = NSAttributedString(string: details.caption ?? "", attributes: [
                .font: UIFont.systemFont(ofSize: 37), .foregroundColor: UIColor.white
            ])
            let measured = caption.boundingRect(with: CGSize(width: Self.contentWidth, height: 1_000),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            captionHeight = caption.length == 0 ? 0 : min(ceil(measured.height), 264)
            let top = captionHeight == 0 ? 224 : 252 + captionHeight
            let quote = details.quotedPost.map { QuoteCard(post: $0, preview: quotedPreview) }
            self.quote = quote
            let quoteSpace = quote.map { Self.quoteGap + $0.height } ?? 0
            let mediaHeight = min(1_440, 2_160 - top - quoteSpace - Self.footerHeight)
            let scale = min(Self.contentWidth / mediaSize.width, mediaHeight / mediaSize.height)
            let width = max(2, floor(mediaSize.width * scale))
            let height = max(2, floor(mediaSize.height * scale))
            media = CGRect(x: floor((Self.width - width) / 2), y: top, width: width, height: height)
            size = CGSize(width: Self.width, height: ceil((media.maxY + quoteSpace + Self.footerHeight) / 2) * 2)
        }

        func canvasSize(at scale: CGFloat) -> CGSize {
            CGSize(width: (size.width * scale).rounded(), height: ceil(size.height * scale / 2) * 2)
        }

        func image(photo: CGImage?, layoutScale: CGFloat = 1, clearMedia: Bool = false) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = !clearMedia
            format.preferredRange = .standard
            let inset = Self.inset
            let canvas = canvasSize(at: layoutScale)
            return UIGraphicsImageRenderer(size: canvas, format: format).image { drawing in
                let ctx = drawing.cgContext
                paper.setFill()
                ctx.fill(CGRect(origin: .zero, size: canvas))
                ctx.scaleBy(x: layoutScale, y: layoutScale)
                accent.setFill()
                ctx.fill(CGRect(x: inset, y: 34, width: 49, height: 6))
                label("From X", at: CGRect(x: 110, y: 24, width: 260, height: 33), size: 26, weight: .semibold, color: accent)
                let avatarFrame = CGRect(x: inset, y: 77, width: 104, height: 104)
                panel.setFill()
                let avatarShape = UIBezierPath(roundedRect: avatarFrame, cornerRadius: 22)
                avatarShape.fill()
                if let avatar {
                    ctx.saveGState()
                    avatarShape.addClip()
                    UIImage(cgImage: avatar).draw(in: avatarFrame)
                    ctx.restoreGState()
                } else {
                    label(String(details.handle.prefix(2)).uppercased(), at: avatarFrame.insetBy(dx: 11, dy: 26),
                          size: 38, weight: .bold, color: accent, alignment: .center)
                }
                label(details.displayName, at: CGRect(x: 168, y: 78, width: 870, height: 59), size: 46, weight: .bold, color: .white)
                label("@" + details.handle, at: CGRect(x: 168, y: 142, width: 870, height: 39), size: 32, color: secondary)
                if captionHeight > 0 {
                    caption.draw(with: CGRect(x: inset, y: 213, width: Self.contentWidth, height: captionHeight),
                                 options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
                }
                if let photo { UIImage(cgImage: photo).draw(in: media) }
                else if clearMedia { ctx.clear(media) }
                var footerY = media.maxY
                if let quote {
                    let quoteY = footerY + Self.quoteGap
                    drawQuote(quote, top: quoteY)
                    footerY = quoteY + quote.height
                }
                let posted = details.postedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Posting date unavailable"
                label(posted, at: CGRect(x: inset, y: footerY + 22, width: Self.contentWidth, height: 39),
                      size: 30, color: secondary)
                let stats = [("Replies", details.replies), ("Reposts", details.reposts), ("Likes", details.likes), ("Views", details.views)]
                let gap: CGFloat = 12
                let cellWidth = (Self.contentWidth - 3 * gap) / 4
                for (index, (title, count)) in stats.enumerated() {
                    let cell = CGRect(x: inset + CGFloat(index) * (cellWidth + gap), y: footerY + 74, width: cellWidth, height: 90)
                    panel.setFill()
                    UIBezierPath(roundedRect: cell, cornerRadius: 16).fill()
                    label(count ?? "—", at: CGRect(x: cell.minX + 15, y: cell.minY + 10, width: cell.width - 30, height: 38),
                          size: 32, weight: .bold, color: .white)
                    label(title, at: CGRect(x: cell.minX + 15, y: cell.minY + 49, width: cell.width - 30, height: 30),
                          size: 24, color: secondary)
                }
            }
        }

        private func drawQuote(_ quote: QuoteCard, top: CGFloat) {
            let frame = CGRect(x: Self.inset, y: top, width: Self.contentWidth, height: quote.height)
            panel.setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: 20).fill()
            let x = frame.minX + QuoteCard.inset
            label(quote.post.displayName, at: CGRect(x: x, y: top + 18, width: QuoteCard.contentWidth, height: 40),
                  size: 34, weight: .bold, color: .white)
            label("@" + quote.post.handle, at: CGRect(x: x, y: top + 63, width: QuoteCard.contentWidth, height: 33),
                  size: 27, color: secondary)
            if quote.captionHeight > 0 {
                quote.caption.draw(with: CGRect(x: x, y: top + QuoteCard.headerHeight,
                                                width: QuoteCard.contentWidth, height: quote.captionHeight),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
            }
            if let preview = quote.preview {
                UIImage(cgImage: preview).draw(in: CGRect(x: frame.midX - quote.previewSize.width / 2,
                                                         y: top + quote.previewTop,
                                                         width: quote.previewSize.width, height: quote.previewSize.height))
            }
        }

        private func label(_ text: String, at rect: CGRect, size: CGFloat, weight: UIFont.Weight = .regular,
                           color: UIColor, alignment: NSTextAlignment = .left) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineBreakMode = .byTruncatingTail
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            (text as NSString).draw(in: rect, withAttributes: attributes)
        }
    }

    private struct QuoteCard {
        static let inset: CGFloat = 24
        static let contentWidth = Card.contentWidth - 2 * inset
        static let headerHeight: CGFloat = 104
        let post: XQuotedPost
        let caption: NSAttributedString
        let captionHeight: CGFloat
        let preview: CGImage?
        let previewSize: CGSize

        var previewTop: CGFloat { Self.headerHeight + captionHeight + (captionHeight > 0 && preview != nil ? 16 : 0) }
        var height: CGFloat { previewTop + previewSize.height + Self.inset }

        init(post: XQuotedPost, preview: CGImage?) {
            self.post = post
            self.preview = preview
            caption = NSAttributedString(string: post.caption ?? "", attributes: [
                .font: UIFont.systemFont(ofSize: 33), .foregroundColor: UIColor.white
            ])
            let measured = caption.boundingRect(with: CGSize(width: Self.contentWidth, height: 1_000),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            captionHeight = caption.length == 0 ? 0 : min(ceil(measured.height), 184)
            if let preview {
                let width = CGFloat(preview.width), height = CGFloat(preview.height)
                let scale = min(Self.contentWidth / width, 440 / height)
                previewSize = CGSize(width: floor(width * scale), height: floor(height * scale))
            } else {
                previewSize = .zero
            }
        }
    }
}
