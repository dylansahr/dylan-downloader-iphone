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
        if XPostDiscovery.isGIFVideoURL(url) { return "X GIF · MP4 original" }
        if url.pathExtension.lowercased() == "gif" || mimeType?.lowercased() == "image/gif" { return "GIF image" }
        let format = formatLabel
        return format.caseInsensitiveCompare(kind.ddLabel) == .orderedSame
            ? kind.ddLabel : "\(kind.ddLabel) · \(format)"
    }
}

struct MediaCandidateRow: View {
    let candidate: MediaCandidate
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 13) {
                Image(systemName: candidate.kind.ddSymbol)
                    .font(.title3)
                    .foregroundStyle(candidate.kind == .stream ? DDTheme.warning : DDTheme.mint)
                    .frame(width: 43, height: 43)
                    .background(DDTheme.inset, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(candidate.ddTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DDTheme.text)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(candidate.ddTypeLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(candidate.kind == .stream ? DDTheme.warning : DDTheme.mint)
                    if let quality = candidate.quality {
                        Text(quality.displayLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DDTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    } else if candidate.kind == .video || candidate.kind == .stream {
                        Text("Resolution not reported")
                            .font(.caption)
                            .foregroundStyle(DDTheme.muted)
                    }
                    Text(candidate.url.host ?? candidate.url.scheme ?? "Source")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                        .lineLimit(1)
                    Text(candidate.url.path.isEmpty ? candidate.url.absoluteString : candidate.url.path)
                        .font(.caption2)
                        .foregroundStyle(DDTheme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if candidate.kind == .stream {
                        Text(HLSDownloadPolicy.canDownload(candidate)
                             ? "Save this X stream from Safari: tap Share, then Dylan’s Kimiko icon. This download list accepts complete files."
                             : "This download list accepts complete files. Some playback sources do not expose a supported download.")
                            .font(.caption)
                            .foregroundStyle(DDTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: candidate.kind == .stream ? "minus.circle" : (isSelected ? "checkmark.circle.fill" : "circle"))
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
        .disabled(candidate.kind == .stream)
        .accessibilityLabel("\(candidate.ddTitle), \(candidate.ddTypeLabel), \(candidate.quality?.displayLabel ?? ""), \(candidate.url.host ?? "source")")
        .accessibilityValue(candidate.kind == .stream ? "Playback stream" : (isSelected ? "Selected" : "Not selected"))
        .accessibilityHint(candidate.kind == .stream ? "Use Safari’s Share menu to check supported X streams." : "Double tap to change selection.")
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

    private var supported: [MediaCandidate] { candidates.filter { $0.kind != .stream } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            Text("Higher reported resolutions appear first. Choose the file you want; quality labels describe the source and do not change it.")
                .font(.footnote)
                .foregroundStyle(DDTheme.muted)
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
