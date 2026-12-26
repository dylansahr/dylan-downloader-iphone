#!/usr/bin/env python3
"""Validate one complete local build attempt before publishing its unsigned IPA."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import zipfile

sys.dont_write_bytecode = True
import inspect_ipa
import source_manifest
import verify_photos_permission


def output(*args):
    return subprocess.check_output(args, text=True).strip()



def fixture_report(directory, label):
    path = directory / (label + ".json")
    if path.stat().st_size > 64 * 1024:
        raise ValueError("Oversized native fixture report: " + label)
    report = json.loads(path.read_text())
    if not isinstance(report, dict) or report.get("fixtureOnly") is not True:
        raise ValueError("Missing or invalid native fixture report: " + label)
    return report


def require_fields(report, expected, label):
    for key, value in expected.items():
        actual = report.get(key)
        if type(actual) is not type(value) or actual != value:
            raise ValueError("Invalid native fixture evidence: " + label + "." + key)


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def share_browser_live_evidence(directory):
    """Validate page readiness while retaining the untested account/download limits."""
    path = directory / "share-browser-live-x.json"
    if path.stat().st_size > 64 * 1024:
        raise ValueError("Oversized Share browser live-readiness report.")
    report = json.loads(path.read_text())
    if not isinstance(report, dict):
        raise ValueError("Missing Share browser live-readiness report.")
    require_fields(report, {
        "fixtureOnly": False, "requestedPostID": "2116279269261500626",
        "sameShareBrowserController": True, "lastMainResponseStatus": 200,
        "webViewAttached": True, "liveDownloadVerified": False, "accountSignInAttempted": False,
    }, "share-browser-live-x")
    commits = report.get("commits")
    if type(commits) is not int or commits < 1:
        raise ValueError("The Share browser live probe did not commit a document.")
    dom = report.get("dom")
    if (not isinstance(dom, dict) or dom.get("visibleBody") is not True
            or type(dom.get("bodyCharacters")) is not int or dom["bodyCharacters"] < 20):
        raise ValueError("The Share browser live document has no visible substantive body.")
    readiness = (report.get("exactPostRendered"), report.get("exactPostSignInViewRendered"),
                 report.get("signInRequiredAtRequestedPost"))
    if not all(type(value) is bool for value in readiness) or not any(readiness):
        raise ValueError("The Share browser did not show the requested post or a sign-in view for it.")
    if readiness[2]:
        url = report.get("committedURL")
        if (not isinstance(url, dict) or url.get("scheme") != "https"
                or url.get("host") not in {"x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"}
                or url.get("credentialsPresent") is not False or url.get("port") not in (None, 443)
                or re.fullmatch(r"/(?:[A-Za-z0-9_]{1,30}/status|i/web/status|statuses)/2116279269261500626"
                                r"(?:/(?:photo|video)/[1-9][0-9]?)?/?", url.get("path") or "") is None):
            raise ValueError("The X sign-in requirement must be shown at the requested post URL.")
        require_fields(dom, {"hasRenderedMain": True, "hasVisibleXLoginLink": True,
                             "mentionsSignIn": True, "mentionsRateLimit": False, "mentionsUnavailable": False},
                       "X sign-in requirement")
    return report


def release_fixture_evidence(directory):
    """Keep executed fixture evidence beside the exact IPA, without device claims."""
    expected = {
        'artwork-google-redirect-recovery': {'cases': 7, 'observedGoogleDestinationUsed': True, 'originalPostIdentityPreserved': True, 'lookalikeAndArbitraryOriginsRejected': True, 'automaticBrowserPresentation': False},
        'pixiv-animation-download': {'frames': 2, 'width': 6, 'height': 4, 'sourceArchiveRemoved': True, 'realAnimatedGIF': True, 'credentialFree': True, 'originRefererOnly': True, 'photosLibraryContacted': False},
        'pixiv-animation-transfer-policy': {'deniedResponseRejected': True, 'htmlRejected': True, 'invalidArchiveRejected': True, 'advertisedArchiveLimitBytes': 134217728, 'failedConversionArchiveRemoved': True, 'temporaryFilesRemoved': True},
        'pixiv-animation-redirects': {'trustedRedirectSucceeded': True, 'credentialHeadersStripped': True, 'untrustedHostRejected': True, 'differentArtworkRejected': True, 'maximumRedirects': 5},
        'pixiv-animation-transfer-cancel': {'cancelledBeforeRequest': True, 'activeRequestStopped': True, 'unknownLengthLimitEnforced': True, 'maximumArchiveBytes': 134217728, 'temporaryFilesRemoved': True},
        'artwork-google-text-input': {'signedQueriesPreserved': True, 'wrapperNotDecoded': True, 'duplicatesCollapsed': True},
        'artwork-text-input-rejection': {'unsafeSchemesRejected': True, 'ambiguousInputRejected': True},
        'artwork-browser-policy': {'persistentStoresConfigured': True, 'pixivOwnLoginAllowed': True, 'externalOAuthBlocked': True, 'joyHostFamiliesSeparated': True},
        'artwork-pixiv-gallery': {'calls': 2, 'explicitFindRequired': True, 'exactOriginalPages': 2, 'formAndAccountDataExcluded': True},
        'artwork-pixiv-ugoira': {'originalArchiveSelected': True, 'frameTimingsPreserved': True, 'previewNotSelectedAsAnimation': True, 'frames': 3},
        'artwork-pixiv-scan-rejection': {'wrongArtworkRejected': True, 'authAndRateLimitsRespected': True, 'oversizedResponseRejected': True},
        'artwork-login-challenge-guard': {'cases': 2, 'endpointCalls': 0, 'formValuesNotRead': True, 'websiteCheckNotBypassed': True},
        'artwork-browser-exact-page': {'cases': 2, 'otherArtworkNotScanned': True, 'loginPageNotScanned': True, 'blockedNavigationRetainsPage': True},
        'artwork-joy-scoped-scan': {'originalGIFSelected': True, 'commentsAndRecommendationsExcluded': True, 'avatarAndPreviewExcluded': True},
        'artwork-browser-cancellation': {'staleScanIgnored': True, 'originalPageRetained': True, 'cancellationCount': 1},
        'artwork-browser-session': {'localSessionReused': True, 'leftWebsiteBeforeClearing': True, 'localCookieRemoved': True, 'originalPageReloaded': True},
        'artwork-share-recovery': {'sites': 2, 'explicitButtonRequired': True, 'originalPageRetainedOnClose': True, 'staleDismissalIgnored': True, 'dismissalDoesNotSave': True},
        'artwork-share-result': {'verifiedSourceReturnedToChoices': True, 'browserStoppedAfterResult': True, 'automaticDownloadOrSave': False},
        'artwork-main-browser-scanner': {'explicitFindRequired': True, 'sameBoundedPixivScanner': True, 'originalSelected': True, 'pagePreviewsIgnored': True},
        'artwork-main-browser-cancellation': {'pendingRequestCancelled': True, 'lateResultIgnored': True, 'newPageDoesNotReceiveOldMedia': True},
        'pixiv-ugoira-gif': {'frames': 3, 'width': 6, 'height': 4, 'loopCount': 0, 'frameDelaysMilliseconds': [20, 10, 20], 'metadataOrderKept': True, 'storedAndRawDeflate': True, 'signedAndUnsignedDescriptors': True, 'originalBytesPreserved': True},
        'pixiv-ugoira-transparency': {'binaryAlphaPreserved': True, 'previousFrameCleared': True, 'fractionalAlphaRejectedWithoutFlattening': True},
        'pixiv-ugoira-invalid-archives': {'crcAndSizeChecked': True, 'traversalAndLinksRejected': True, 'localAndCentralHeadersCrossChecked': True, 'trailingDeflateBytesRejected': True, 'partialOutputAbsent': True, 'originalBytesPreserved': True},
        'pixiv-ugoira-resource-policy': {'invalidDelaysRejectedWithoutClamping': True, 'missingAndDuplicateFramesRejected': True, 'frameCountBounded': True, 'compressedAndInflatedBytesBounded': True, 'pixelDimensionsCheckedBeforeDecode': True, 'differentFrameDimensionsRejected': True},
        'pixiv-ugoira-cancellation': {'cancelledBeforeDecode': True, 'cancelledAfterOneEncodedFrame': True, 'partialOutputAbsent': True, 'originalBytesPreserved': True},
        "facebook-public-embed-photos": {"exactPostOnly": True, "HDSelected": True, "originalBytesPreserved": True, "audioTrackPreserved": True, "photosAssetVerified": True, "hostLoginImported": False, "physicalFacebookAppShareTested": False},
        "x-fxembed-share-photos": {"fallbackUsed": True, "exactPostPreserved": True, "originalBytesPreserved": True, "photosAssetVerified": True, "noHostLoginImported": True, "physicalXShareInvocationTested": False},
        "x-vxtwitter-share-photos": {"fallbackUsed": True, "exactPostPreserved": True, "originalBytesPreserved": True, "photosAssetVerified": True, "noHostLoginImported": True, "physicalXShareInvocationTested": False},
        "facebook-reel-cover-policy": {"coverRejected": True, "exposedVideoRetained": True, "sourceQueryPreserved": True, "optionalCoverPreserved": True, "physicalFacebookDownloadTested": False},
        "share-video-and-cover": {"bothAssetsVerified": True, "originalBytesPreserved": True, "coverBytesPreserved": True, "coverRetryDoesNotDuplicateVideo": True, "singleInvocation": True, "videoOnlyVerified": True, "coverOnlyVerified": True, "independentSelections": True},
        "share-action-configuration": {
            "embeddedActionPresent": True, "dictionaryVersion": 2,
            "extensionPoint": "com.apple.share-services", "iconSource": "containing-app",
            "appIconName": "AppIcon", "strictMatching": False, "webPageMaxCount": 1,
            "webURLMaxCount": 1, "supportsText": True, "supportsImageFiles": True, "preprocessingResourcesMatch": True,
            "physicalShareSheetVisibilityTested": False,
        },
        "shared-mixed-representations": {"signedURLPreserved": True, "unusedPreviewsRequested": False},
        "shared-page-with-previews": {"pagePreferred": True, "candidateCount": 1, "unusedAttachmentsRequested": False},
        "shared-previews-rejected": {"rejectedCases": 3},
        "hls-parallel-cancel": {"concurrentPieces": 3, "cancelledTogether": True, "partialFilesRemoved": True},
        "youtube-paired-download": {"videoSamplesUnchanged": True, "audioSamplesUnchanged": True,
                                    "bothTimelinesPreserved": True, "exactSignedURLsPreserved": True,
                                    "truncatedAudioRejected": True},
        "youtube-mobile-paired-download": {"videoSamplesUnchanged": True, "audioSamplesUnchanged": True,
                                           "bothTimelinesPreserved": True, "exactSignedURLsPreserved": True,
                                           "truncatedAudioRejected": True},
        "youtube-app-share-photos": {"shareTextAccepted": True, "signedGETUsedForCheckAndDownload": True,
                                     "originalBytesPreserved": True, "audioTrackPreserved": True,
                                     "shareClosedAfterSave": True, "refusedFormatRecovered": True, "physicalYouTubeAppShareTested": False},
        "reddit-dash-download": {"videoSamplesUnchanged": True, "audioSamplesUnchanged": True,
                                 "bothTimelinesPreserved": True, "exactSignedURLsPreserved": True,
                                 "missingAudioRejected": True},
        "x-photo-original-transfer": {"originalBytesPreserved": True, "missingOriginalRetriedOnce": True,
                                      "noRetryWhenAccessDenied": True, "appAndShareUseSamePolicy": True},
        "app-unified-hls-photos": {"sharedHLSEngine": True, "photosSaved": True, "privateOriginalRemovedAfterSave": True},
        "hls-variable-frame-timing": {"nominalDurationMismatchReproduced": True, "frames": 60,
                                        "videoSamplesUnchanged": True, "audioSamplesUnchanged": True,
                                        "frameTimestampsPreserved": True, "rawFragmentContinuityRetained": True},
        "shared-chrome-file-fallback": {"directMovieCopied": True,
                                        "brokenMoviePreviewFallsBackToURL": True, "browserCookiesImported": False},
        "share-video-and-gif": {"invocations": 2, "photoAssetsPerInvocation": 2,
            "originalVideoBytesPreserved": True, "gifFrames": 24, "partialFailureKeepsSavedVideo": True,
            "retryDoesNotDuplicateVideo": True, "staysOpenUntilBothPhotosSaves": True, "autoClosesAfterBothSaved": True},
        "app-video-and-gif-retry": {"saveCalls": ["mp4", "gif", "gif"], "originalSavedOnce": True,
            "GIFRetriedInSameSession": True, "sourceBytesPreserved": True},
        "safari-repeat-finalization": {"invocations": 3, "sameDocumentWithoutReload": True,
            "closeAndSaveCompletedOnce": True, "sameOriginalSavedTwice": True,
            "finalizePayloadMinimal": True, "documentUnchanged": True, "physicalShareSheetVisibilityTested": False},
        "x-gif-long-video": {"longFrames": 1601, "longFPS": 25,
            "fastFrames": 120, "fastFPS": 60, "sourceDimensionsKept": True, "allSourceFramesKept": True,
            "cumulativeTimingWithinCentisecond": True, "originalBytesPreserved": True, "playbackAppTimingGuaranteed": False},
        "x-gif-resource-policy": {"lowStorageRejectedBeforeCreation": True,
            "invalidTimingRejectedWithoutClamping": True, "fixedOutputByteCapRemoved": True,
            "over4096PixelsKept": True, "longFrameDelayPreserved": True},
        "x-gif-full-size-video": {"width": 3400, "height": 2160, "frames": 4,
            "originalBytesPreserved": True, "decodedAtOriginalSize": True},
        "x-gif-display-size": {"codedWidth": 768, "displayWidth": 771, "height": 720, "frames": 6,
            "displayAdjustmentReported": True, "rightEdgeFilled": True, "postDetailsVerified": True,
            "originalBytesPreserved": True},
        "x-gif-bounded-memory": {"frames": 180, "width": 720, "height": 1280, "pastFramesNotRetained": True, "localPalettesVerified": True},
        "x-gif-mid-conversion-cancel": {"encodedBeforeCancellation": 3, "originalBytesPreserved": True, "partialOutputAbsent": True},
        "x-capture-empty-timeline": {"emptyTimelineRecovered": True, "isolatedWorldBridge": True, "exactSignedURLPreserved": True},
        "x-capture-hook-transparency": {"nativeXHROpenCovered": True, "fetchIdentityPreserved": True, "errorsPreserved": True, "installationIdempotent": True},
        "x-capture-scope-rejection": {"foreignHostsRejected": True, "childPlaylistsRejected": True, "differentMediaIDRejected": True},
        "x-capture-bounds-navigation": {"boundedToTwenty": True, "expiredRejected": True, "otherPostRejected": True, "navigationClearsPreviousSources": True},
        "x-container-poster-recovery": {"mountedBlobRecovered": True, "quotedPosterIgnored": True, "countsPreserved": True},
        "x-resource-failure-evidence": {"missingDistinguished": True, "ambiguousRejected": True, "unavailableDistinguished": True, "failedDistinguished": True},
        "x-late-hls-source": {"blobInitiallyPending": True, "lateHLSPreserved": True},
        "x-poster-bound-master": {"masterRecovered": True, "signedURLPreserved": True, "playerShellCovered": True, "bothMediaFamiliesCovered": True},
        "x-resource-scope-reject": {"unrelatedRejected": True, "untrustedRejected": True, "childPlaylistsRejected": True, "partialMP4Rejected": True},
        "x-direct-source-minimal-read": {"directSourcePreserved": True, "timelineNotRead": True},
        "share-empty-close-complete": {"freshInvocations": 2, "completedOncePerInvocation": True, "photosSavesClaimed": 0, "controllersReleased": True, "physicalSafariShareSheetTested": False},
        "app-paste-and-navigation": {"pasteUsesDeliveredProviders": True, "pasteMatchesVisibleCopiedText": True, "mainTabs": ["Add link", "Downloads", "Diagnostics"], "addTabKeptAfterSave": True, "localizedVisibleSpacePackaged": True, "physicalHomeScreenAppearanceTested": False},
        "audio-format-export": {"originalBytesUnchanged": True, "formats": ["wav", "mp3", "ogg", "flac", "m4a", "m4a", "wav", "aiff"],
                                "allContainersVerified": True},
        "audio-cover-video": {"artVisibleThroughEnd": True, "audioAndVideoTracks": True,
                              "durationMatchesAudio": True, "importAndSoundCloudAAC": True},
        "instagram-reel-metadata": {"exactReelMatched": True, "videoBeforePlayback": True, "coverIgnored": True, "signedURLUnchanged": True},
        "instagram-reel-photos": {"exactReelMatched": True, "MP4BytesUnchanged": True, "photosSaved": True, "closedAfterPhotosSuccess": True},
        "instagram-story-safari": {"exactStoryMatched": True, "adjacentVideosExcluded": True,
                                  "signedURLUnchanged": True, "nonMediaTextOmitted": True},
        "instagram-full-frame-safari": {"width": 1440, "height": 1920, "squarePreviewRejected": True, "signedURLUnchanged": True, "nonMediaTextOmitted": True},
        "photos-webp-full-frame": {"width": 16, "height": 24, "sourceBytesPreserved": True, "convertedToPNG": True, "pngFilenameVerified": True},
        "photos-avif-share-png": {"width": 16, "height": 24, "pngResourceVerified": True, "exactPhotoLookup": True, "closedAfterPhotosSuccess": True, "alphaPreserved": True},
        "photos-png-conversion-policy": {"otherStillFormatConverted": True, "animationNotFlattened": True, "brokenInputRejected": True, "originalsUnchanged": True},
        "share-batch-gif": {"selectedItems": 2, "GIFAssets": 2, "framesPerGIF": 24, "unselectedRequests": 0, "closedAfterAllSaves": True,
                            "recognizedAnimationsSaveAsGIFByDefault": True},
        "share-batch-combined-retry": {"selectedItems": 3, "separateAssets": 6, "originalsSavedOnce": True, "earlierItemsNotRepeated": True, "remainingPairsContinued": True, "closedAfterAllSaves": True,
                                       "nextVideoStartsBeforeGIFConversion": True, "allThreeStartedBeforeGIFConversion": True},
        "share-batch-gif-originals": {"selectedItems": 3, "originalGIFsUnchanged": 2, "convertedVideos": 1, "allAssetsAnimated": True, "closedAfterAllSaves": True},
        "share-batch-gif-cancel": {"savedItems": 1, "nextTransferStopped": True, "alreadySavedNotRepeated": True, "completedOnce": True},
        "app-batch-gif": {"savedItems": 3, "convertedVideos": 2, "originalGIFNotReconverted": True, "allPhotosSavesSucceeded": True,
                          "recognizedAnimationAutoConverted": True},
        "share-batch-originals": {"itemsSaved": 2, "videoBytesUnchanged": True, "gifBytesUnchanged": True, "singleInvocation": True, "completedOnce": True},
        "share-batch-retry": {"savedItems": 2, "firstRequests": 1, "secondRequests": 2, "alreadySavedNotRepeated": True},
        "share-batch-cancel": {"savedItems": 1, "activeTransferStopped": True, "temporaryFilesRemoved": True, "completedOnce": True},
        "share-parallel-photo-batch": {"initialConcurrentDownloads": 3, "photosSavedInOrder": True,
                                       "completedDownloadsReused": True, "closedAfterAllSaves": True,
                                       "refilledDuringSave": True},
        "share-parallel-photo-cancel": {"activeDownloadsStopped": 3, "unselectedRequests": 0,
                                        "temporaryFilesRemoved": True, "closedOnce": True},
        "share-selected-auto-close": {"itemsSaved": 1, "unselectedRequests": 0, "completedOnce": True, "savedControlsDisabled": True},
        "share-download-menus": {"foregroundFormats": 6, "backgroundFormats": 6, "opensOnTap": True,
                                 "coverExcludesGIF": True, "stablePositionWhenSelectingCover": True, "choiceStatusIsNotAnError": True},
        "share-post-details-formats": {"postDetailsFormats": 4, "savedPhotosAssets": 5,
                                        "videosRetainedAudio": True, "GIFsHadAll24Frames": True,
                                        "postDetailsCanvasVerified": True, "postSnapshotAndVideoPixelsVerified": True},
        "app-local-video-gif": {"frames": 24, "infiniteLoop": True, "inputFilesPreserved": True,
                               "extensionlessPhotoMovieConverted": True, "photosGIFBytesVerified": True,
                               "selectedVideos": 3, "gifFiles": 2, "failedVideos": 1, "duplicateNamesHandled": True},
        "share-auto-close-after-save": {"failureKeptOpen": True, "pendingKeptOpen": True, "successClosedOnce": True, "temporaryMediaRemoved": True},
        "share-gif-photos-roundtrip": {"freshInvocations": 3, "framesPerGIF": 24, "photoAssetCreated": True, "gifResourceVerified": True, "originalMP4Preserved": True, "staysOpenUntilPhotosSuccess": True, "autoClosesAfterSuccess": True, "ordinaryVideoConversionVerified": True, "sharedLocalVideoConverted": True, "animationFormatChoicesClear": True},
        "chrome-link-auth-browser": {"linkOnlyInput": True, "originalURLRequested": True, "ownedPageReturnedToSaveScreen": True, "extraPublicLookups": 0, "hostLoginImported": False, "actualChromeHostTested": False},
        "share-selection-stable-layout": {"reselectionCount": 5, "previewLoads": 1, "saveButtonFrameUnchanged": True, "animationRemainsSelected": True},
        "x-gif-conversion": {"frames": 24, "width": 160, "height": 90, "loopCount": 0,
                              "originalBytesPreserved": True, "repeatedFramesAndTimingPreserved": True,
                              "reusedAcrossEncodingPairs": True},
        "x-gif-cancellation": {"cancelledBeforeDecode": True, "originalBytesPreserved": True,
                                "partialOutputAbsent": True},
        "shared-native-text-link": {"representations": 9, "signedQueryPreserved": True, "contentTextSupported": True, "facebookMediaLinksVerified": True, "instagramPhotoLinksVerified": True},
        "shared-native-text-precedence": {"typedURLPreferred": True, "textPreviewLoaded": False, "signedQueryPreserved": True},
        "shared-native-text-rejected": {"rejectedCases": 12, "lookalikeHostsRejected": True, "multipleLinksRejected": True},
        "shared-native-text-bounds": {"maximumTextBytes": 32768, "duplicatesCollapsed": True, "crossProviderAmbiguityRejected": True},
        "shared-native-text-cancellation": {"cancelled": True, "timedOut": True, "nextShareSucceeded": True},
        "share-transfer-recovery": {"failureReleased": True, "nextOriginalBytesPreserved": True,
                                    "completionCounts": [1, 1], "credentialFree": True},
        "share-direct-background-download": {"closedBeforeResponse": True, "originalBytesPreserved": True,
                                             "downloadTimePreserved": True, "importedOnce": True,
                                             "credentialFree": True, "photosSavedBeforeEventCompletion": True,
                                             "physicalDeviceTested": False},
        "share-background-reconciliation": {"respectedExtensionOwner": True, "pendingWasNotActive": True,
            "recoveredCompletedFile": True, "missingTaskBecameRetryable": True, "noStaleBadge": True},
        "share-background-wake-handoff": {"waitedForShareOwner": True, "savedDuringBackgroundWake": True,
            "completedOnce": True, "originalBytesPreserved": True},
        "share-background-processing-identifier": {"prefersInstalledBundleDeclaration": True,
            "acceptsExplicitOriginalDeclaration": True, "requiresExplicitProcessingIdentifier": True},
        "share-memory-warning-burst": {"receivedWarnings": 200, "recordsWritten": 2,
            "firstWarningRecordedImmediately": True, "totalReportedOnClose": True},
        "share-background-gif-processing": {"gifOnly": True, "videoAndGIF": True,
            "videoSavedDuringTransferWake": True, "conversionDeferredToProcessingWindow": True,
            "gifFrames": 24, "recoveredPartialOutput": True, "originalVideoSavedOnce": True,
            "originalGIFSavedByExtension": True, "originalGIFBytesPreserved": True,
            "postDetailsFormats": 3, "postDetailsCanvasVerified": True, "postDetailsGIFRetriedWithoutSavingVideoTwice": True,
            "physicalDeviceTested": False},
        "share-extension-cancel": {"requestStopped": True, "temporaryFilesRemoved": True,
                                   "closedUIStayedClosed": True, "physicalShareSheetVisibilityTested": False},
        "share-extension-retry": {"freshTransferAfterFailure": True, "requestCount": 2, "inputReadCount": 1,
                                  "filesDestinationRemoved": True, "originalBytesPreserved": True,
                                  "physicalShareSheetVisibilityTested": False},
        "share-post-lookup-recovery": {"explicitButtonRequired": True, "ownedXBrowserPresented": True, "originalURLRequested": True,
                                       "publicLookupCount": 1, "browserDismissalIsNotSaveResult": True,
                                       "accountSignInAttempted": False, "liveXDownloadVerified": False},
        "share-post-reopen": {"sameSharedPostRetained": True, "newOwnedBrowserPresented": True,
                               "publicLookupCount": 1, "closeRestoredRecovery": True,
                               "interactiveDismissalCallbackHandled": True, "staleCallbacksIgnored": True,
                               "physicalSwipeGestureTested": False,
                               "accountSignInAttempted": False, "liveXDownloadVerified": False},
        "share-post-cancel": {"ownedBrowserDismissed": True, "lateCallbacksIgnored": True,
                               "closedUIStayedClosed": True, "physicalShareSheetVisibilityTested": False,
                               "accountSignInAttempted": False, "liveXDownloadVerified": False},
        "share-post-lookup-policy": {"publicSuccessKeptDirect": True,
                                      "rateLimitNotAutomaticallyRetried": True,
                                      "browserNotAutomaticallyPresented": True, "cases": 2,
                                      "accountSignInAttempted": False, "liveXDownloadVerified": False},
        "share-safari-page-handoff": {"freshPagePayloadParsed": True,
                                               "currentPostOwnershipPreserved": True,
                                               "photosActionAvailable": True, "filesActionAvailable": False,
                                               "explicitDownloadActionRequired": True,
                                               "browserNotAutomaticallyPresented": True,
                                               "physicalShareSheetInvocationTested": False,
                                               "accountSignInAttempted": False, "liveXDownloadVerified": False},
        "owned-x-document-start-capture": {"installedBeforeDocumentEnd": True,
            "exactSignedMasterReturned": True, "diagnosticsPreserved": True, "accountSignInTested": False},
        "owned-x-session-reset": {"persistentStoreConfigured": True,
            "sessionReusedAcrossControllerInstances": True, "fixtureCookieRemoved": True,
            "leftXBeforeClearing": True, "originalPostReloaded": True, "accountSignInTested": False},
        "owned-x-photo-scope": {"ownedPhotoReturned": True, "quotedPhotoRejected": True,
            "avatarRejected": True, "accountSignInTested": False},
        "share-post-browser": {"exactPostVideoAccepted": True, "mediaURLUnchanged": True,
                                "callbackCount": 1, "visibleWebView": True},
        "share-post-browser-media": {"hlsCanUseExistingAssembler": True,
                                      "gifIsMP4Animation": True, "cases": 2},
        "share-post-browser-ownership": {"quotedMediaRejected": True, "otherPostRejected": True,
                                          "originalPostRetained": True},
        "share-post-browser-recovery": {"pendingPlayerCanRetry": True,
                                         "navigationFailureCanReload": True,
                                         "terminatedPageCanReload": True,
                                         "activeCancellationStopsLoading": True,
                                         "staleCancellationIgnored": True,
                                         "completedPageSurvivesCancellation": True},
        "share-post-browser-stop": {"lateScannerCompletionIgnored": True, "idempotentStop": True,
                                     "webViewDetached": True},
        "share-post-browser-lifecycle": {"returnInvalidatesOldScan": True,
                                          "returnKeepsOriginalPost": True, "cancellationCount": 1},
        "share-post-browser-policy": {"persistentStoreConfigured": True,
                                       "fixtureStoreNonpersistent": True, "nativeCompatibilityUA": True,
                                       "onlyXMainFramesAllowed": True, "loginPageNotScanned": True,
                                       "externalSignInGuidance": True, "accountSignInTested": False},
        "x-source-precedence": {"cases": 2, "signedQueryPreserved": True},
        "x-lazy-player": {"cases": 2, "quotedPlayersExcluded": True, "passwordExcluded": True},
        "x-post-ownership": {"cases": 5, "hiddenDuplicateHandled": True},
        "x-delayed-source": {"candidateCount": 1, "completionCount": 1},
        "x-bounded-retry": {"cases": 2, "navigationKeptOriginalPost": True},
        "safari-discovery-recovery": {
            "streamCandidatePreserved": True, "failedLookupDidNotErasePlayer": True, "observedPlayers": 1,
        },
        "safari-extension-installation": {
            "missingIncludedAndIncompleteDistinguished": True, "enabledShareDestinationsInspected": False,
        },
        "photos-save-ui-state": {
            "duplicateTapsSuppressed": True, "successRemembered": True, "photoLibraryAccessed": False,
        },
        "generic-quality-choices": {
            "candidateCount": 5, "videoCount": 4, "knownResolutions": [1080, 720, 480],
            "mergedFPS": 60, "layoutDimensionsIgnored": True, "signedQueryPreserved": True,
        },
    }
    reports = {label: fixture_report(directory, label) for label in expected}
    for label, fields in expected.items():
        require_fields(reports[label], fields, label)
    duration = reports["x-gif-long-video"].get("longDuration")
    if not finite_number(duration) or not math.isclose(duration, 64.04, rel_tol=0, abs_tol=1e-9):
        raise ValueError("Invalid long GIF fixture duration.")
    representations = reports["shared-mixed-representations"].get("representations")
    if type(representations) is not int or representations < 2:
        raise ValueError("The mixed-representation Share fixture did not exercise preview types.")

    photos = {kind: fixture_report(directory, label) for kind, label in {
        "gif": "photos-gif-original", "video": "photos-video-original", "policy": "photos-save-policy"
    }.items()}
    for kind in ("gif", "video"):
        report = photos[kind]
        require_fields(report, {"originalBytesPreserved": True, "originalFilenamePreserved": True,
                                "sourceStillExists": True}, "photos-" + kind + "-original")
        if type(report.get("bytes")) is not int or report["bytes"] <= 0:
            raise ValueError("The Photos fixture is missing its original resource byte count: " + kind)
        if not isinstance(report.get("sha256"), str) or re.fullmatch(r"[0-9a-f]{64}", report["sha256"]) is None:
            raise ValueError("The Photos fixture is missing a valid original resource digest: " + kind)
    require_fields(photos["gif"], {
        "bytes": 219, "sha256": "56f088fc1fec64d945f9098741ab7889e06dcdedff4c95da2e5c132ff7c3da22", "frames": 3
    }, "photos-gif-original")
    delays = photos["gif"].get("frameDelays")
    if (not isinstance(delays, list) or len(delays) != 3
            or not all(finite_number(actual) and abs(actual - expected) < 0.000001
                       for actual, expected in zip(delays, (0.1, 0.2, 0.3)))):
        raise ValueError("The Photos GIF fixture did not retain its frame delays.")
    require_fields(photos["video"], {"width": 160, "height": 90}, "photos-video-original")
    duration = photos["video"].get("duration")
    if not finite_number(duration) or abs(duration - 2) > 0.12:
        raise ValueError("The Photos MP4 fixture did not retain its complete duration.")
    require_fields(photos["policy"], {"remoteImportRejected": True, "cancelledBeforeCommit": True},
                   "photos-save-policy")

    driver = json.loads((directory / "driver-summary.json").read_text())
    require_fields(driver, {"xcodebuildExitCode": 0, "driverExitCode": 0, "missingReports": []},
                   "browser-runtime-driver")
    scheme = driver.get("scheme")
    if scheme not in ("BrowserRuntimeTests", "BrowserRuntimeDiagnostics"):
        raise ValueError("The local build requires a complete native runtime test suite.")
    labels = {report.get("label") for report in driver.get("reports", []) if isinstance(report, dict)}
    required = set(expected) | {"photos-gif-original", "photos-video-original", "photos-save-policy", "hls-vod-passthrough", "hls-offset-bframes-passthrough",
                                "photos-fixture-authorization"}
    if scheme == "BrowserRuntimeDiagnostics":
        required.update({"legacy-default-wk-x-baseline", "production-https-control",
                         "production-reported-x-post", "share-browser-live-x", "youtube-live-audio-video"})
    if not required.issubset(labels):
        raise ValueError("The successful native driver is missing required release fixtures.")
    return photos, reports, driver


def file_digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def local_evidence(run_directory, root):
    manifest = source_manifest.verify_manifest(run_directory / "source-manifest.json", root)
    runtime = run_directory / "BrowserRuntime"
    preparation = verify_photos_permission.validate(runtime)
    if json.loads((runtime / "photos-permission-preparation.json").read_text()) != preparation:
        raise ValueError("Photos permission preparation evidence does not match its current-run log.")
    driver = json.loads((runtime / "driver-summary.json").read_text())
    scheme = driver.get("scheme")
    if scheme not in ("BrowserRuntimeTests", "BrowserRuntimeDiagnostics"):
        raise ValueError("Unknown native runtime test suite.")
    native_log_path = runtime / "xcodebuild-browser-runtime.log"
    native_text = native_log_path.read_text(errors="replace")
    native_summary = source_manifest.xctest_summary(
        native_text, source_manifest.XCTEST_COUNTS[scheme], "native runtime"
    )
    require_fields(driver, {
        "runID": manifest["runID"], "sourceTreeSHA256": manifest["sourceTreeSHA256"],
        "logSHA256": file_digest(native_log_path), "testSummary": native_summary,
        "testSummaryError": None, "xcodebuildExitCode": 0, "driverExitCode": 0,
        "missingReports": [], "scheme": scheme,
    }, "current local native run")

    # Every JSON fixture must come from this run's captured test output. Files
    # copied from an earlier directory cannot silently supplement missing logs.
    decoded = {}
    decoder = json.JSONDecoder()
    for match in re.finditer(r"BROWSER_RUNTIME_REPORT ([A-Za-z0-9_-]+) (?=\{)", native_text):
        try:
            report, _ = decoder.raw_decode(native_text, match.end())
        except json.JSONDecodeError:
            # Match the native driver's handling of interleaved WebKit output;
            # every required complete report must still be present and equal.
            continue
        if isinstance(report, dict):
            decoded[match.group(1)] = report
    labels = {entry.get("label") for entry in driver.get("reports", []) if isinstance(entry, dict)}
    if labels != set(decoded):
        raise ValueError("Native report labels do not match the captured current-run log.")
    for label, report in decoded.items():
        if json.loads((runtime / (label + ".json")).read_text()) != report:
            raise ValueError("Native report does not match the current-run log: " + label)

    verify_log = run_directory / "verify.log"
    verify_text = verify_log.read_text(errors="replace")
    portable_summary = source_manifest.xctest_summary(
        verify_text, source_manifest.XCTEST_COUNTS["CoreTests"], "portable core"
    )
    if verify_text.count("** BUILD SUCCEEDED **") != 2:
        raise ValueError("Both the simulator and device compilation results are required in the current verification log.")
    return manifest, native_summary, portable_summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--run-directory", required=True, type=Path)
    args = parser.parse_args()
    ipa, run_directory = args.ipa.resolve(), args.run_directory.resolve()
    root = Path(__file__).resolve().parent.parent
    manifest, native_summary, portable_summary = local_evidence(run_directory, root)
    runtime = run_directory / "BrowserRuntime"
    info = inspect_ipa.validate(ipa)
    digest = file_digest(ipa)
    production_sources = sorted(
        list((root / "DylanDownloader").rglob("*.swift"))
        + list((root / "DylanDownloaderSafari").glob("*.swift"))
        + [path for path in (root / "KimikoCapture").rglob("*") if path.is_file()]
        + list((root / "DylanDownloader/Resources").glob("*.js"))
    )
    icon_directory = root / "DylanDownloader/Assets.xcassets/AppIcon.appiconset"
    native_icon_directory = root / "DylanDownloader/AppIcon.icon"
    icon_assets = sorted(list(icon_directory.glob("*.png"))
                         + [icon_directory / "Contents.json", root / "resources/AppIcon-source.png",
                            root / "resources/AppIcon-foreground.png", native_icon_directory / "icon.json"]
                         + [p for p in (native_icon_directory / "Assets").rglob("*") if p.is_file()])
    record = {
        "app": "Kimiko’s Downloader", "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"], "signed": False, "signing": "ad-hoc-app-group",
        "embeddedVideoHelper": {"bundleIdentifier": "app.dylan.downloader.video-helper", "minimumOS": "18.0", "extensionPoint": "com.apple.Safari.web-extension", "activationOnPhysicalIPhoneVerified": False},
        "embeddedAction": {"name": "Save with Kimiko", "bundleIdentifier": "app.dylan.downloader.safari-action",
                           "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
                           "extensionPoint": "com.apple.share-services", "iconSource": "containing-app"},
        "photoLibraryPrivacyDeclarations": {"appAndExtensionHaveAddPurpose": True, "readPurposePresent": False},
        "createdUTC": datetime.now(timezone.utc).isoformat(),
        "artifact": ipa.name, "sha256": digest,
        "source": {"kind": "local-source-snapshot", "runID": manifest["runID"],
                   "sourceTreeSHA256": manifest["sourceTreeSHA256"], "manifest": "source-manifest.json",
                   "manifestSHA256": file_digest(run_directory / "source-manifest.json")},
        "xcode": output("xcodebuild", "-version"),
        "swift": output("xcrun", "swift", "--version"),
        "iPhoneSDK": output("xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
        "testCounts": {"portable": portable_summary, "native": native_summary},
        "photosPermissionPreparation": verify_photos_permission.validate(runtime),
        "simulator": json.loads((runtime / "runtime-selection.json").read_text()),
        "checksPassed": ["project metadata", "portable core tests", "iOS simulator app and Share extension compile", "unsigned iOS device app and Share extension compile", "IPA structural validation", "embedded Share extension and matching shared JavaScript/privacy resources", "compiled primary app icon and catalog metadata", "iOS simulator browser runtime tests", "native shared-item input, cancellation and video-selection fixture tests", "native system-browser recovery lifecycle and fresh-page handoff fixtures"],
        "checksNotPerformed": ["live Pixiv/JoyReactor artwork downloads", "actual Pixiv account sign-in in the new artwork browser", "physical iPhone runtime behavior", "physical iPhone Home Screen Automatic dark-mode switching and Clear appearance", "personal signing and installation with the extension retained", "Chrome and Safari Share-menu activation on the user's iPhone", "Chrome and Safari media download, Photos saving and Files export on the user's iPhone", "Chrome delivery of webpage preprocessing results", "X account sign-in success in the embedded browser", "X account sign-in success in the system browser", "reuse of an existing Safari sign-in session", "production-binary browser Share invocation on a physical iPhone", "download of reported X post 2116279269261500626 through the system-browser recovery flow", "live Instagram Reel download"],
        "sourceSHA256": {p.relative_to(root).as_posix(): file_digest(p) for p in production_sources},
        "iconSHA256": {p.relative_to(root).as_posix(): file_digest(p) for p in icon_assets},
        "evidenceSHA256": {name: file_digest(run_directory / name) for name in (
            "verify.log", "BrowserRuntime/xcodebuild-browser-runtime.log", "BrowserRuntime/driver-summary.json",
            "BrowserRuntime/xcodebuild-photos-permission.log", "BrowserRuntime/photos-permission-preparation.json",
            "icon-previews/icon-preview-record.json", "icon-previews/compiled-icon-record.json",
        )},
    }
    hls_report = fixture_report(runtime, "hls-vod-passthrough")
    if (hls_report.get("videoSamplesUnchanged") is not True
            or hls_report.get("highestAdvertisedVariantSelected") is not True
            or hls_report.get("allRequestsCredentialFree") is not True
            or hls_report.get("videoTracks") != 1 or hls_report.get("audioTracks") != 1
            or not hls_report.get("inputVideoSamples")
            or hls_report.get("inputVideoSamples") != hls_report.get("outputVideoSamples")
            or not isinstance(hls_report.get("inputVideoSampleSHA256"), str)
            or re.fullmatch(r"[0-9a-f]{64}", hls_report["inputVideoSampleSHA256"]) is None
            or hls_report.get("inputVideoSampleSHA256") != hls_report.get("outputVideoSampleSHA256")):
        raise ValueError("The native HLS passthrough fixture evidence is missing or invalid.")
    record["hlsPassthroughFixture"] = hls_report
    offset = fixture_report(runtime, "hls-offset-bframes-passthrough")
    require_fields(offset, {
        "videoFrames": 60, "inputVideoSamples": 60, "outputVideoSamples": 60,
        "videoSamplesUnchanged": True, "audioSamplesUnchanged": True,
        "videoTimestampsPreserved": True, "audioTimestampsPreserved": True,
        "width": 160, "height": 90,
    }, "hls-offset-bframes-passthrough")
    origin = offset.get("sourceOrigin")
    if not finite_number(origin) or origin <= 7:
        raise ValueError("The offset HLS fixture must exercise a nonzero source timeline.")
    for key, expected, tolerance in (
        ("videoDuration", 2.002, 0.0001),
        ("frameRate", 30000 / 1001, 0.001),
    ):
        if not finite_number(offset.get(key)) or abs(offset[key] - expected) > tolerance:
            raise ValueError("The offset HLS fixture did not preserve " + key + ".")
    for kind in ("Video", "Audio"):
        for metric in ("Samples", "Bytes"):
            before, after = offset.get("input" + kind + metric), offset.get("output" + kind + metric)
            if type(before) is not int or before <= 0 or type(after) is not int or before != after:
                raise ValueError("The offset HLS fixture changed encoded " + kind.lower() + " " + metric.lower() + ".")
        before, after = offset.get("input" + kind + "SampleSHA256"), offset.get("output" + kind + "SampleSHA256")
        if not isinstance(before, str) or re.fullmatch(r"[0-9a-f]{64}", before) is None or before != after:
            raise ValueError("The offset HLS fixture changed encoded " + kind.lower() + " sample bytes.")
        before, after = offset.get("input" + kind + "Duration"), offset.get("output" + kind + "Duration")
        if (not finite_number(before) or not finite_number(after) or before <= 0
                or abs(before - after) > 0.0001):
            raise ValueError("The offset HLS fixture changed the " + kind.lower() + " presentation span.")
        before, after = offset.get("input" + kind + "Start"), offset.get("output" + kind + "Start")
        if (not finite_number(before) or not finite_number(after)
                or abs((before - origin) - after) > 0.0001):
            raise ValueError("The offset HLS fixture did not preserve synchronized " + kind.lower() + " timing.")
    record["hlsOffsetBFramesFixture"] = offset
    photos, discovery, driver = release_fixture_evidence(runtime)
    record["photosOriginalResourceFixtures"] = photos
    record["shareDiscoveryFixtures"] = discovery
    record["browserRuntimeDriver"] = driver
    if driver["scheme"] == "BrowserRuntimeDiagnostics":
        record["sharePostBrowserLiveReadiness"] = share_browser_live_evidence(runtime)
        record["checksPassed"].append("Share-post WebKit live page readiness in the iOS simulator")
    else:
        record["checksNotPerformed"].append("live media-site diagnostics")
    record["checksPassed"].extend([
        "separate real Photos system-permission UI preparation on the exact disposable simulator",
        "native HLS VOD assembly with separate audio and compressed-video sample preservation",
        "nonzero-origin HLS with B frames, fractional FPS, encoded audio/video preservation and sample timing comparisons",
        "native X/YouTube text-share intake and transfer/controller cancellation and retry fixtures",
        "native Photos original GIF and MP4 resource byte and filename roundtrips",
        "native Photos pre-commit cancellation and duplicate-save UI state",
        "version-2 Share extension metadata and mixed webpage/URL representation fixtures",
        "exact-post lazy-player detection, HLS source preference and bounded source hydration",
        "discovery recovery preserves observed player and stream state",
        "generic quality choices retain source-reported resolution, FPS and signed URLs",
        "release app and Share extension declare add-only Photos access without a read-purpose string",
    ])
    evidence = run_directory / "icon-previews"
    compiled_icon = json.loads((evidence / "compiled-icon-record.json").read_text())
    with zipfile.ZipFile(ipa) as archive:
        catalog_digest = hashlib.sha256(archive.read("Payload/DylanDownloader.app/Assets.car")).hexdigest()
    if compiled_icon.get("status") != "passed" or compiled_icon.get("catalogSHA256") != catalog_digest:
        raise ValueError("A successful compiled native-icon check for this exact IPA is required.")
    record["compiledIcon"] = compiled_icon
    record["checksPassed"].append("compiled native AppIcon stack and dark rendition")
    previews = json.loads((evidence / "icon-preview-record.json").read_text())
    expected_sources = {p.relative_to(native_icon_directory).as_posix(): file_digest(p)
                        for p in native_icon_directory.rglob("*") if p.is_file()}
    renditions = {"Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"}
    rendered = previews.get("previews", [])
    if (previews.get("status") != "passed" or previews.get("sourceSHA256") != expected_sources
            or not isinstance(rendered, list) or len(rendered) != 6
            or {entry.get("rendition") for entry in rendered if isinstance(entry, dict)} != renditions):
        raise ValueError("All six native icon previews must be complete and match the current source.")
    for entry in rendered:
        name = entry["rendition"] + ".png"
        if (entry.get("file") != name or entry.get("width") != 1024 or entry.get("height") != 1024
                or entry.get("sha256") != file_digest(evidence / name)
                or entry.get("bytes") != (evidence / name).stat().st_size):
            raise ValueError("A native icon preview is missing or does not match its render record: " + name)
    record["nativeIconPreviews"] = previews
    record["checksPassed"].append("six native iOS icon appearance renders")
    source_manifest.verify_manifest(run_directory / "source-manifest.json", root)
    (ipa.parent / "source-manifest.json").write_bytes((run_directory / "source-manifest.json").read_bytes())
    (ipa.parent / "build-record.json").write_text(json.dumps(record, indent=2) + "\n")
    (ipa.parent / "SHA256SUMS").write_text(digest + "  " + ipa.name + "\n")
    print("Validated this local build and staged its record, source manifest and checksum beside the IPA.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print("Build record validation failed: " + str(error), file=sys.stderr)
        sys.exit(1)
