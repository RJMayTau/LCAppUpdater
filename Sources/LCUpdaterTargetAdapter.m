// LCAppUpdater — neutral adapter from display source models to target policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterReleaseAliasPolicy.h"

NSString *LCUpdaterTargetSourceKeyForSourceApp(LCSourceApp *sourceApp) {
    if (sourceApp.isGitHub) {
        return LCUpdaterGitHubSourceKey(sourceApp.gitHubFullName) ?: @"";
    }
    // Alias-normalized space: http/https, www, proxy and
    // raw-mirror spellings of one JSON source are one source
    // for attribution and grouping.
    return LCUpdaterReleaseAliasNormalizedSourceKey(
        LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL))
        ?: @"";
}

LCUpdaterTargetSource *LCUpdaterTargetSourceFromSourceApp(LCSourceApp *sourceApp) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
    source.sourceName = sourceApp.sourceName ?: @"";
    source.appName = sourceApp.name;
    source.bundleIdentifier = sourceApp.bundleIdentifier;
    source.developerName = sourceApp.developerName;
    source.iconURL = sourceApp.iconURL;
    source.subtitle = sourceApp.subtitle;
    source.appDescription = sourceApp.appDescription;
    source.sourceURL = sourceApp.sourceURL;
    source.isGitHub = sourceApp.isGitHub;
    source.gitHubFullName = sourceApp.gitHubFullName;
    source.originalSource = sourceApp;
    NSMutableArray<LCUpdaterTargetCandidate *> *candidates = [NSMutableArray array];
    for (LCSourceVersion *version in sourceApp.versions ?: @[]) {
        LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
        candidate.version = version.version ?: @"";
        candidate.buildVersion = version.buildVersion;
        candidate.releaseDate = version.releaseDate;
        candidate.downloadURL = version.downloadURL;
        candidate.downloadPolicy = LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL,
                                                                       version.sourceURL ?: sourceApp.sourceURL,
                                                                       sourceApp.isGitHub);
        candidate.downloadRejected = version.downloadRejected;
        candidate.originalVersion = version;
        [candidates addObject:candidate];
    }
    source.candidates = candidates;
    return source;
}
