// LCAppUpdater — canonical archive provenance and origin-bound slot identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterArchiveIndexSchemaKey;
FOUNDATION_EXPORT const NSInteger LCUpdaterArchiveProvenanceSchemaVersion;

/// Canonical absolute URL used only for equality and hashing. Scheme and host
/// are lowercased, default HTTP/HTTPS ports and dot path segments are removed,
/// and the fragment is ignored. Path case is kept. Userinfo and the query can
/// select different bytes, so they still distinguish identities, but only as
/// SHA-256 markers; credential text itself is never returned or persisted.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterCanonicalArchiveURLString(NSURL * _Nullable url);
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterCanonicalArchiveURLStringFromString(NSString * _Nullable string);
/// Canonical, credential-free source identity. GitHub keys are always
/// lowercase `gh:owner/repo`; JSON keys are canonical URL strings.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterGitHubSourceKey(NSString * _Nullable fullName);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterNormalizedSourceKey(NSString * _Nullable sourceKey);
/// Source key derived from an archive record's canonical source
/// URL, for archives committed before the index persisted
/// sourceKey: a source URL of exactly github.com/owner/repo is
/// the GitHub key gh:owner/repo, any other canonical source URL
/// (including a JSON file hosted under a repo path) already is
/// the JSON source key. Nil when nothing usable is recorded.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterSourceKeyFromCanonicalSourceURL(
    NSString * _Nullable canonicalSourceURL);
/// Declared metadata is advisory. Only a positive integral size and a valid
/// 64-hex SHA-256 survive normalization; anything else is dropped.
FOUNDATION_EXPORT NSNumber * _Nullable LCUpdaterNormalizedDeclaredSize(id _Nullable value);
/// Declared download size from a source app/version dictionary,
/// for download verification (the expected size): only the
/// canonical `size` key, normalized. The alternate spellings
/// some sources use (`fileSize`, `downloadSize`) have unverified
/// semantics — installed size, another variant's size — so they
/// must never reach the strict equality check that rejects a
/// download; they are display-only (below).
FOUNDATION_EXPORT NSNumber * _Nullable LCUpdaterDeclaredSizeFromDictionary(
    NSDictionary * _Nullable dictionary);
/// Declared size for display only: `size` first, then the
/// alternate spellings (`fileSize`, `downloadSize`), each
/// normalized so an invalid value falls through to a valid
/// alternate. Never feed this into download verification.
FOUNDATION_EXPORT NSNumber * _Nullable
LCUpdaterDisplayDeclaredSizeFromDictionary(
    NSDictionary * _Nullable dictionary);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterNormalizedDeclaredSHA256(id _Nullable value);
/// Pure binding/source identity predicate used by LCUpdaterService.
FOUNDATION_EXPORT BOOL LCUpdaterBindingMatchesSource(NSDictionary * _Nullable binding,
                                                     BOOL isGitHub,
                                                     NSString * _Nullable gitHubFullName,
                                                     NSURL * _Nullable sourceURL,
                                                     NSString * _Nullable appName);
/// Return a credential-free copy of one persisted app binding. JSON source
/// URLs become canonical hash-marker identities, URL-shaped display names
/// collapse to their host, GitHub repo URLs collapse to owner/repo, and any
/// other URL-shaped string (including nested values) is canonicalized or
/// replaced by a digest. Idempotent; nil for a non-dictionary binding.
FOUNDATION_EXPORT NSDictionary * _Nullable LCUpdaterSanitizedAppBinding(
    NSDictionary * _Nullable binding);
/// Sanitize every stored app binding (bundle ID -> binding), dropping
/// malformed non-dictionary entries. Used to migrate bindings persisted
/// before credential redaction existed, on both load and save.
FOUNDATION_EXPORT NSDictionary *LCUpdaterSanitizedAppBindings(
    NSDictionary * _Nullable bindings);

typedef NS_ENUM(NSInteger, LCUpdaterArchiveProvenanceMatch) {
    LCUpdaterArchiveProvenanceMatchNo = 0,
    LCUpdaterArchiveProvenanceMatchExact,
    LCUpdaterArchiveProvenanceMatchLegacy,
    LCUpdaterArchiveProvenanceMatchUnknownSchema,
    LCUpdaterArchiveProvenanceMatchTupleMismatch,
    LCUpdaterArchiveProvenanceMatchOriginMismatch,
    LCUpdaterArchiveProvenanceMatchSlotMismatch,
    LCUpdaterArchiveProvenanceMatchMalformed
};

/// Request-bound archive identity. appName/version are sanitized tuple values;
/// sourceURL and downloadURL are canonicalized independently so two sources
/// advertising the same asset cannot share a slot.
@interface LCUpdaterArchiveIdentity : NSObject <NSCopying>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *canonicalSourceURL;
@property (nonatomic, copy) NSString *canonicalDownloadURL;
/// Archive download scheme decision ("http", "https", or "file").
@property (nonatomic, copy) NSString *downloadScheme;
/// Alias-recording metadata carried into the index record at
/// commit (source key, source-declared version/build, asset
/// identity = canonical download URL). Deliberately NOT part of
/// the provenance digest/slot or record comparison: adding it
/// must never orphan archives committed without it.
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, copy, nullable) NSString *declaredVersion;
@property (nonatomic, copy, nullable) NSString *declaredBuild;
@property (nonatomic, copy, nullable) NSString *assetKey;
/// The IPA's actual internal identity, read from the staged
/// package at commit. Backup/rollback selection must compare
/// the installed app against this, never the declared tag
/// (#32: tag 1.2.7, internal 1.1.5). Like the alias metadata,
/// deliberately NOT part of the provenance digest/slot.
@property (nonatomic, copy, nullable) NSString *actualBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *actualVersion;
@property (nonatomic, copy, nullable) NSString *actualBuild;
@property (nonatomic, readonly) BOOL isValid;
+ (nullable instancetype)identityWithAppName:(NSString *)appName
                            bundleIdentifier:(nullable NSString *)bundleIdentifier
                                     version:(NSString *)version
                                 sourceURL:(nullable NSURL *)sourceURL
                               downloadURL:(nullable NSURL *)downloadURL
                              downloadScheme:(nullable NSString *)downloadScheme;
- (NSString *)provenanceDigest;
- (NSString *)slotFileName;
@end

/// Versioned index record. Declared facts come from the source; actual facts
/// are computed from the completed staged bytes before publication.
@interface LCUpdaterArchiveRecord : NSObject
@property (nonatomic, assign) NSInteger schemaVersion;
@property (nonatomic, copy) NSString *file;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *canonicalSourceURL;
@property (nonatomic, copy) NSString *canonicalDownloadURL;
@property (nonatomic, copy) NSString *downloadScheme;
@property (nonatomic, strong, nullable) NSNumber *declaredSize;
@property (nonatomic, copy, nullable) NSString *declaredSHA256;
@property (nonatomic, strong, nullable) NSNumber *actualSize;
@property (nonatomic, copy, nullable) NSString *actualSHA256;
/// Alias-recording metadata (see identity): persisted so a
/// Downloads reinstall can record the release alias. Optional
/// in the index; legacy records without it still parse/reuse.
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, copy, nullable) NSString *declaredVersion;
@property (nonatomic, copy, nullable) NSString *declaredBuild;
@property (nonatomic, copy, nullable) NSString *assetKey;
/// Actual internal identity (see identity): persisted so
/// backup/rollback selection compares actual versions.
/// Optional; legacy records without it still parse/reuse and
/// selection falls back to reading the package.
@property (nonatomic, copy, nullable) NSString *actualBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *actualVersion;
@property (nonatomic, copy, nullable) NSString *actualBuild;
- (NSDictionary *)dictionaryValue;
@end

/// Decode a persisted index entry without migrating or repairing it.
FOUNDATION_EXPORT LCUpdaterArchiveRecord * _Nullable
LCUpdaterArchiveRecordFromDictionary(id _Nullable value);

/// Strictly compare one persisted record to an expected identity and derived
/// slot. A mismatch is a cache miss; callers must never turn it into deletion
/// or verification-failure cleanup.
FOUNDATION_EXPORT LCUpdaterArchiveProvenanceMatch
LCUpdaterCompareArchiveRecord(id _Nullable rawRecord,
                              LCUpdaterArchiveIdentity *expectedIdentity,
                              NSString *expectedSlot);

/// The exact origin-bound slot for an identity; nil for an invalid identity.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterArchiveSlotFileName(LCUpdaterArchiveIdentity * _Nullable identity);

NS_ASSUME_NONNULL_END
