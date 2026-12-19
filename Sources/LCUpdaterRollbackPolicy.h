// LCAppUpdater — pre-update backup and rollback eligibility policy
// (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// An installed app cannot be extracted back into an IPA, so an app
// "backup" is only ever an archive that already exists in Downloads
// for the exact installed bundle ID + version. This policy decides
// which archive that is, which archived older version a one-tap
// rollback installs, and when the pre-update backup's protection
// from automatic pruning/cleanup ends. It never fabricates a
// backup: no exact-version archive means no backup, and the UI
// says so. Bundle identity always comes from the archive index,
// never from a file name or display name, so an unindexed archive
// (unknown bundle ID) is eligible for neither role.
//
// Protection semantics: while an update (or rollback) install is
// pending, the designated backup is exempt from per-app keep-count
// pruning, the global size cap, and Clear All. Manual deletion of
// that one file stays available. Protection ends only when the
// install is confirmed successful (verified usable, uniquely
// attributed — see LCUpdaterArchivePolicy); a finished-but-failed
// signing, a cancelled handoff, or an ambiguous overlap keeps it.
// After confirmation the ordinary retention rule applies again:
// keep 1-3 returns the backup to pruning, keep 0 deletes it (the
// same confirmed-install cleanup that removes the installed IPA).
//
// A rollback is an explicit install of an older archive. It is not
// an update: it never counts toward the update badge and never
// sets or clears the app's ignore state. After a rollback the
// newer version legitimately shows as an available update again
// (unless the app is ignored, which rollback leaves untouched).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Archive-index fields marking the designated pre-update backup.
/// Stored on the backup's own index entry; the directory scan stays
/// authoritative for what exists.
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupForVersionIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupSinceIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupHandoffDateIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupUpdateFileIndexKey;

/// One archived IPA, reduced to what selection needs.
@interface LCUpdaterRollbackArchiveCandidate : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong, nullable) NSDate *modifiedDate;
@property (nonatomic, assign) int64_t size;
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(nullable NSString *)bundleIdentifier
                          version:(NSString *)version
                     modifiedDate:(nullable NSDate *)modifiedDate
                             size:(int64_t)size;
@end

/// YES when an install from `currentVersion` to `targetVersion`
/// replaces the installed version, so a pre-update backup status
/// applies. Fresh installs (no current version) and reinstalls of
/// the same version have no backup status.
FOUNDATION_EXPORT BOOL LCUpdaterInstallReplacesInstalledVersion(
    NSString * _Nullable currentVersion,
    NSString * _Nullable targetVersion);

/// The archive to keep as the pre-update backup: same bundle ID
/// (trimmed, case-insensitive) and a version matching the installed
/// version, excluding the file being installed. Among duplicates
/// (same version from several sources) the newest wins. Nil when
/// no such archive exists — there is no backup to keep.
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable currentVersion,
    NSString * _Nullable excludingPath);

/// YES when `version` is a comparable version strictly older than
/// the installed version. Equal, newer, missing and incomparable
/// versions are never labelled rollback.
FOUNDATION_EXPORT BOOL LCUpdaterArchiveVersionIsRollback(
    NSString * _Nullable version,
    NSString * _Nullable installedVersion);

/// The one-tap rollback target: same bundle ID, strictly older
/// than installed, highest such version first (the previous
/// version), newest copy among duplicates. Nil when no previous
/// version is archived.
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable installedVersion);

/// Parse the backup-protection fields of one archive index entry.
/// Returns YES only for a well-formed flag; malformed companion
/// fields are dropped individually rather than trusted. A nil
/// handoff date means the install has not been handed to
/// LiveContainer yet (download/confirm still pending).
FOUNDATION_EXPORT BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
    NSDictionary * _Nullable entry,
    NSString * _Nullable * _Nullable outForVersion,
    NSDate * _Nullable * _Nullable outDesignatedSince,
    NSDate * _Nullable * _Nullable outHandoffDate,
    NSString * _Nullable * _Nullable outUpdateFile);

typedef NS_ENUM(NSInteger, LCUpdaterBackupRetentionAction) {
    /// Install not confirmed successful (or attribution ambiguous):
    /// the backup stays protected from automatic cleanup/prune.
    LCUpdaterBackupRetentionKeepProtected = 0,
    /// Confirmed, keep 1-3: protection ends, ordinary keep-count
    /// and cap pruning applies to the backup again.
    LCUpdaterBackupRetentionReleaseToPruning,
    /// Confirmed, keep 0: delete the backup, mirroring the
    /// confirmed-install auto-delete of the installed IPA.
    LCUpdaterBackupRetentionDeleteAfterConfirm
};

FOUNDATION_EXPORT LCUpdaterBackupRetentionAction
LCUpdaterBackupRetentionActionAfterInstall(NSUInteger keepCount,
                                           BOOL installConfirmedSucceeded,
                                           BOOL attributionAmbiguous);

/// A designation that never reached the install handoff (app killed
/// mid-download, confirm sheet abandoned) expires after 24 hours so
/// a stale flag cannot exempt an archive from retention forever.
/// Once handed off there is no expiry: protection lasts until the
/// install is confirmed successful, superseded by the next update
/// of the same app, or the user deletes the backup manually.
FOUNDATION_EXPORT BOOL LCUpdaterPreUpdateBackupDesignationExpired(
    NSDate * _Nullable designatedSince,
    NSDate * _Nullable handoffDate,
    NSDate *now);

NS_ASSUME_NONNULL_END
