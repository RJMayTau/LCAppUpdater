// LCAppUpdater — canonical selected-source and aggregate target resolution.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDownloadURLPolicy.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterTargetState) {
    LCUpdaterTargetStateNoMatchedSource = 0,
    LCUpdaterTargetStateNoInstallableVersion,
    LCUpdaterTargetStateDownloadUnavailable,
    LCUpdaterTargetStateInstall,
    LCUpdaterTargetStateUpdate,
    LCUpdaterTargetStateCurrent
};

@interface LCUpdaterTargetCandidate : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, strong, nullable) NSDate *releaseDate;
@property (nonatomic, strong, nullable) NSURL *downloadURL;
@property (nonatomic, strong, nullable) LCUpdaterDownloadURLPolicyResult *downloadPolicy;
/// A parse-time rejection for a declared target whose URL could not be
/// represented as a safe resolved URL. It still ranks as unavailable rather
/// than as a missing download link.
@property (nonatomic, assign) BOOL downloadRejected;
/// Opaque source/version objects for production UI callbacks.
@property (nonatomic, strong, nullable) id originalVersion;
@end

@interface LCUpdaterTargetSource : NSObject
/// Stable selection key (URL for JSON and the existing gh: key for GitHub).
@property (nonatomic, copy) NSString *sourceKey;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy, nullable) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *appDescription;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
@property (nonatomic, copy) NSArray<LCUpdaterTargetCandidate *> *candidates;
@property (nonatomic, strong, nullable) id originalSource;
@end

@interface LCUpdaterTargetResolution : NSObject
@property (nonatomic, assign) LCUpdaterTargetState state;
@property (nonatomic, strong, nullable) LCUpdaterTargetCandidate *targetCandidate;
@property (nonatomic, strong, nullable) LCUpdaterTargetSource *targetSource;
@property (nonatomic, strong, nullable) LCUpdaterTargetSource *metadataSource;
@property (nonatomic, copy, nullable) NSString *targetSourceKey;
@property (nonatomic, copy, nullable) NSString *metadataSourceKey;
@property (nonatomic, copy, nullable) NSString *targetIdentity;
/// Coherent primary metadata, copied together from metadataSource.
@property (nonatomic, copy, nullable) NSString *metadataName;
@property (nonatomic, copy, nullable) NSString *metadataBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *metadataDeveloperName;
@property (nonatomic, strong, nullable) NSURL *metadataIconURL;
@property (nonatomic, copy, nullable) NSString *metadataSubtitle;
@property (nonatomic, copy, nullable) NSString *metadataAppDescription;
@property (nonatomic, copy, nullable) NSString *metadataSourceName;
@property (nonatomic, strong, nullable) NSURL *metadataSourceURL;
@property (nonatomic, assign) BOOL metadataIsGitHub;
@property (nonatomic, copy, nullable) NSString *metadataGitHubFullName;
@property (nonatomic, readonly) BOOL hasAllowedDownload;
@property (nonatomic, readonly) BOOL hasUpdate;
@end

/// Coherent aggregate display values produced from one resolution. Service
/// synthesis copies this object into the match consumed by Installed,
/// Updates, and Manage detail screens.
@interface LCUpdaterAggregateDisplay : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *appDescription;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
@end

FOUNDATION_EXPORT LCUpdaterTargetResolution *
LCUpdaterResolveSourceTarget(LCUpdaterTargetSource * _Nullable source,
                             NSString * _Nullable installedVersion,
                             NSString * _Nullable installedBuildVersion);

FOUNDATION_EXPORT LCUpdaterTargetResolution *
LCUpdaterResolveAggregateTarget(NSArray<LCUpdaterTargetSource *> *sources,
                                NSString * _Nullable installedVersion,
                                NSString * _Nullable installedBuildVersion);
/// As above, but release-alias lookup is keyed by the INSTALLED
/// bundle ID (the source may declare a synthetic/wrong bundle).
/// Production callers with an installed app must use these.
FOUNDATION_EXPORT LCUpdaterTargetResolution *
LCUpdaterResolveSourceTargetForInstalledBundle(
    LCUpdaterTargetSource * _Nullable source,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuildVersion);
FOUNDATION_EXPORT LCUpdaterTargetResolution *
LCUpdaterResolveAggregateTargetForInstalledBundle(
    NSArray<LCUpdaterTargetSource *> *sources,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuildVersion);

/// Stable opaque value identity for a resolved target: a SHA-256 over the
/// normalized source key, version/build and canonical download URL. No
/// credential or URL text is embedded. Callers must not reduce it to a
/// version string or use history position as identity.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterTargetIdentityForCandidate(LCUpdaterTargetSource * _Nullable source,
                                    LCUpdaterTargetCandidate * _Nullable candidate);

FOUNDATION_EXPORT LCUpdaterAggregateDisplay *
LCUpdaterSynthesizeAggregateDisplay(LCUpdaterTargetResolution *resolution,
                                    NSString * _Nullable installedDisplayName,
                                    NSString * _Nullable installedBundleIdentifier);

/// Display for a Current target: when the declared (tag) version
/// differs from the installed actual version (release alias),
/// show "actual (declared)" so "Up to date" never reads as the
/// tag being installed. Equal/unknown falls back to declared.
FOUNDATION_EXPORT NSString *LCUpdaterCurrentVersionDisplay(
    NSString * _Nullable installedVersion,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredDisplayVersion);

NS_ASSUME_NONNULL_END
