// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DylanDownloaderCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "DylanDownloaderCore", targets: ["DylanDownloaderCore"])],
    targets: [
        .target(name: "DylanDownloaderCore", path: "DylanDownloader/Core",
                exclude: ["AudioExport.swift", "GIFFrameWriter.swift", "DownloadStore.swift", "DownloadSessionDelegate.swift", "ShareBackgroundDownloads.swift", "SharedBrowserInput.swift", "HLSVideoDownload.swift", "InstagramMusicExport.swift", "PhotoLibrarySaver.swift", "XGIFConverter.swift", "XPostExport.swift", "VideoMetadata.swift", "UgoiraGIFConverter.swift", "UgoiraZIPArchive.swift", "PixivAnimationDownload.swift"], sources: ["SoundCloudTrack.swift", "ArtworkPageScanner.swift", "PixivPostDiscovery.swift", "JoyReactorPostDiscovery.swift", "Rule34PostDiscovery.swift", "FacebookPostDiscovery.swift", "InstagramPostDiscovery.swift", "MediaExperience.swift", "DiagnosticsJournal.swift", "Models.swift", "MediaDiscovery.swift", "XPostDiscovery.swift", "YouTubeDiscovery.swift", "TikTokVideoDiscovery.swift", "RedditPostDiscovery.swift", "RedditDASHVideo.swift", "DownloadStorage.swift", "PageMediaDiscovery.swift", "SharedLinkDiscovery.swift", "HLSPlaylist.swift", "SafariPageRecovery.swift", "MediaQuality.swift", "MediaFileSize.swift"]),
        .testTarget(name: "CoreTests", dependencies: ["DylanDownloaderCore"], path: "Tests", sources: ["SoundCloudTrackTests.swift", "ArtworkPostDiscoveryTests.swift", "Rule34PostDiscoveryTests.swift", "FacebookPostDiscoveryTests.swift", "InstagramPostDiscoveryTests.swift", "ExperienceTests.swift", "CoreTests.swift", "XPostDiscoveryTests.swift", "YouTubeDiscoveryTests.swift", "TikTokVideoDiscoveryTests.swift", "RedditDiscoveryTests.swift", "PageMediaDiscoveryTests.swift", "SharedLinkDiscoveryTests.swift", "HLSPlaylistTests.swift", "SafariPageRecoveryTests.swift", "MediaQualityTests.swift", "MediaFileSizeTests.swift"])
    ],
    swiftLanguageVersions: [.v5]
)
