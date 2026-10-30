// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DylanDownloaderCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "DylanDownloaderCore", targets: ["DylanDownloaderCore"])],
    targets: [
        .target(name: "DylanDownloaderCore", path: "DylanDownloader/Core",
                exclude: ["DownloadStore.swift", "SharedBrowserInput.swift", "HLSVideoDownload.swift", "PhotoLibrarySaver.swift"], sources: ["Models.swift", "MediaDiscovery.swift", "XPostDiscovery.swift", "DownloadStorage.swift", "PageMediaDiscovery.swift", "SharedLinkDiscovery.swift", "HLSPlaylist.swift", "SafariPageRecovery.swift", "MediaQuality.swift"]),
        .testTarget(name: "CoreTests", dependencies: ["DylanDownloaderCore"], path: "Tests", sources: ["CoreTests.swift", "XPostDiscoveryTests.swift", "PageMediaDiscoveryTests.swift", "SharedLinkDiscoveryTests.swift", "HLSPlaylistTests.swift", "SafariPageRecoveryTests.swift", "MediaQualityTests.swift"])
    ],
    swiftLanguageVersions: [.v5]
)
