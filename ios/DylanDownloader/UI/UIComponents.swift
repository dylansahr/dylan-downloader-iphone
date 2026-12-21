import SwiftUI
import UIKit

enum DDTheme {
    static let background = Color(red: 7 / 255, green: 22 / 255, blue: 33 / 255)
    static let panel = Color(red: 16 / 255, green: 36 / 255, blue: 49 / 255)
    static let inset = Color(red: 10 / 255, green: 27 / 255, blue: 39 / 255)
    static let mint = Color(red: 180 / 255, green: 244 / 255, blue: 209 / 255)
    static let text = Color(red: 243 / 255, green: 247 / 255, blue: 245 / 255)
    static let muted = Color(red: 159 / 255, green: 175 / 255, blue: 186 / 255)
    static let line = Color.white.opacity(0.10)
    static let warning = Color(red: 255 / 255, green: 204 / 255, blue: 139 / 255)
}

struct DDPanel<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DDTheme.panel, in: RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24).strokeBorder(DDTheme.line)
            }
    }
}

struct DDPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(DDTheme.background)
            .background(DDTheme.mint.opacity(isEnabled ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

struct DDSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .foregroundStyle(DDTheme.text)
            .background(DDTheme.inset, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(DDTheme.line)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
    }
}

@MainActor
struct DownloadSelectionButton: View {
    @EnvironmentObject private var downloads: DownloadStore
    let selection: [MediaCandidate]
    var isSubmitting = false
    var savesAsGIF = false
    let action: () -> Void

    private var title: String {
        if isSubmitting { return "Adding to Downloads…" }
        if selection.isEmpty { return "Choose media to download" }
        return downloads.offersBackgroundDownload(for: selection) ? "Download in Background" : "Download with Kimiko Open"
    }

    var body: some View {
        let showsGIFTitle = savesAsGIF && !selection.isEmpty && !isSubmitting
        Button(action: action) {
            HStack(spacing: 10) {
                if isSubmitting { ProgressView().tint(DDTheme.background) }
                else { Image(systemName: "arrow.down.to.line") }
                VStack(spacing: 3) {
                    Text(showsGIFTitle ? "GIF" : title)
                    if showsGIFTitle {
                        Text(title).font(.caption)
                    }
                }
            }
            .multilineTextAlignment(.center)
        }
        .buttonStyle(DDPrimaryButtonStyle())
        .disabled(selection.isEmpty || isSubmitting)
        .accessibilityLabel(Text(showsGIFTitle ? "GIF" : title))
        .accessibilityHint(Text(showsGIFTitle ? title : ""))
        .accessibilityIdentifier("DownloadSelection")
    }
}

struct DDInfoNote: View {
    let icon: String
    let title: String
    let message: String
    var color: Color = DDTheme.muted

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DDTheme.text)
                Text(message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            }
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }
}

struct DDNotice: View {
    let message: String

    var body: some View {
        Label {
            Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle")
        }
        .foregroundStyle(DDTheme.warning)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DDTheme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

extension MediaKind {
    var ddSymbol: String {
        switch self {
        case .video: return "play.rectangle"
        case .audio: return "waveform"
        case .image: return "photo"
        case .file: return "doc"
        case .stream: return "antenna.radiowaves.left.and.right"
        }
    }

    var ddLabel: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .image: return "Image"
        case .file: return "File"
        case .stream: return "Stream"
        }
    }
}

extension MediaCandidate {
    var ddTitle: String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        let filename = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        return filename.isEmpty ? "\(kind.ddLabel) from \(url.host ?? "this page")" : filename
    }

    var ddTypeLabel: String {
        if isCover == true { return "Cover image · separate photo" }
        if savesAsGIFByDefault { return "GIF animation" }
        let format = formatLabel
        return format.caseInsensitiveCompare(kind.ddLabel) == .orderedSame
            ? kind.ddLabel : "\(kind.ddLabel) · \(format)"
    }
}

struct MediaCandidateRow: View {
    let candidate: MediaCandidate
    let isSelected: Bool
    let toggle: () -> Void
    @State private var checkedByteCount: Int64?
    @State private var checkedSize = false

    private var sizeLabel: String {
        if let bytes = MediaFileSize.knownBytes(for: candidate) ?? checkedByteCount { return MediaFileSize.label(bytes) }
        if !MediaFileSize.needsLookup(candidate) || checkedSize { return "Size unavailable" }
        return "Checking size…"
    }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 13) {
                MediaPreview(candidate: candidate)
                VStack(alignment: .leading, spacing: 6) {
                    Text(candidate.ddTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DDTheme.text)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(candidate.ddTypeLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(!candidate.isDownloadable ? DDTheme.warning : DDTheme.mint)
                    if let quality = candidate.quality {
                        Text(quality.compactLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DDTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    Text(sizeLabel)
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                        .lineLimit(1)
                    if candidate.kind == .stream {
                        Text(candidate.isDownloadable ? "Video and audio are assembled into an MP4." : "Unsupported stream format.").font(.caption2)
                    }

                }
                Spacer(minLength: 0)
                Image(systemName: !candidate.isDownloadable ? "minus.circle" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.title3)
                    .foregroundStyle(isSelected ? DDTheme.mint : DDTheme.muted)
                    .padding(.top, 10)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? DDTheme.mint.opacity(0.065) : DDTheme.panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).strokeBorder(isSelected ? DDTheme.mint.opacity(0.65) : DDTheme.line)
            }
        }
        .buttonStyle(.plain)
        .disabled(!candidate.isDownloadable)
        .accessibilityLabel("\(candidate.ddTitle), \(candidate.ddTypeLabel), \(candidate.quality?.displayLabel ?? ""), \(sizeLabel)")
        .accessibilityValue(!candidate.isDownloadable ? "Unsupported playback stream" : (isSelected ? "Selected" : "Not selected"))
        .accessibilityHint(!candidate.isDownloadable ? "This stream format is unsupported." : "Double tap to change selection.")
        .task(id: candidate) {
            checkedByteCount = nil
            checkedSize = false
            guard MediaFileSize.needsLookup(candidate) else { return }
            let bytes = await MediaFileSizeCache.shared.bytes(for: candidate)
            guard !Task.isCancelled else { return }
            checkedByteCount = bytes
            checkedSize = true
        }
        .contextMenu {
            Button {
                UIPasteboard.general.url = candidate.url
            } label: {
                Label("Copy source link", systemImage: "link")
            }
        }
    }
}

struct CandidateSelectionList: View {
    let candidates: [MediaCandidate]
    @Binding var selectedIDs: Set<String>

    private var supported: [MediaCandidate] { candidates.filter { $0.isDownloadable } }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Available sources").font(.headline)
                Spacer()
                if supported.count > 1 {
                    Button(selectedIDs.count == supported.count ? "Deselect all" : "Select all") {
                        selectedIDs = selectedIDs.count == supported.count ? [] : Set(supported.map(\.id))
                    }
                    .font(.caption.weight(.semibold))
                    .tint(DDTheme.mint)
                    .frame(minHeight: 44)
                }
            }
            ForEach(MediaQuality.orderedCandidates(candidates)) { candidate in
                MediaCandidateRow(candidate: candidate, isSelected: selectedIDs.contains(candidate.id)) {
                    if selectedIDs.contains(candidate.id) { selectedIDs.remove(candidate.id) }
                    else { selectedIDs.insert(candidate.id) }
                }
            }
        }
    }
}

func ddBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
}


struct MediaPreview: View {
    let candidate: MediaCandidate
    var localVideo: URL? = nil
    var allowRemoteVideo = true
    @State private var image: UIImage?
    private var source: MediaPreviewSource {
        MediaPreviewSource(candidate, localVideo: localVideo, allowRemoteVideo: allowRemoteVideo)
    }
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: candidate.kind.ddSymbol).foregroundStyle(DDTheme.mint).frame(maxWidth: .infinity, maxHeight: .infinity).background(DDTheme.inset) }
        }
        .frame(width: 88, height: 66).clipped().clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("Media preview")
        .task(id: source) {
            image = nil
            let result = await MediaPreviewLoader.shared.image(for: source)
            if !Task.isCancelled { image = result }
        }
    }
}
