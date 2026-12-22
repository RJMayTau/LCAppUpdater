// LCAppUpdater — Update All batch selection policy (Jia fork).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Pure Foundation logic for the restored "Update All" flow:
// which installed-app matches join the batch, which are excluded
// (ignored / locked / no allowed download), and how failure names
// are summarized. The UI layer maps LCAppUpdateMatch objects to
// candidates and runs the existing single-app download pipeline
// per eligible candidate; nothing here touches UIKit or disk.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One installed app considered for Update All, reduced to the
/// facts selection needs. `locked` mirrors the matched source
/// app's lock flag; `hasAllowedDownload` mirrors the target
/// resolution's allowed-download verdict (the same gate the
/// single-app Update action checks). A locked listing whose
/// download is nevertheless allowed (unlocked fetch) is
/// eligible, exactly like single-app update.
@interface LCUpdaterUpdateAllCandidate : NSObject
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, assign) BOOL hasUpdate;
@property (nonatomic, assign) BOOL ignored;
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) BOOL hasAllowedDownload;
@end

/// Selection result. Indexes refer to the candidate array as
/// passed in, in input order (the Installed page's order), so
/// the batch downloads in the order the user sees.
@interface LCUpdaterUpdateAllPlan : NSObject
@property (nonatomic, copy) NSArray<NSNumber *> *eligibleIndexes;
/// Has an update, not ignored, but locked with no allowed
/// download: excluded, never unlock-bypassed, and named in the
/// confirmation list so the exclusion is visible.
@property (nonatomic, assign) NSUInteger lockedExcludedCount;
/// Has an update but the user ignored this app: excluded
/// silently from the batch (same as badge/Updates filter).
@property (nonatomic, assign) NSUInteger ignoredExcludedCount;
/// Has an update, not ignored/locked, but no allowed download
/// (e.g. unsupported link): excluded and counted.
@property (nonatomic, assign) NSUInteger unavailableExcludedCount;
@end

/// Plan a batch. Duplicate bundle IDs (case-insensitive) keep
/// only their first occurrence, so one app never downloads or
/// installs twice in one batch. Candidates without a bundle ID
/// or without an update are never eligible.
LCUpdaterUpdateAllPlan *LCUpdaterPlanUpdateAll(
    NSArray<LCUpdaterUpdateAllCandidate *> * _Nullable candidates);

/// "A, B, C +2" style summary of failed app names for the
/// post-download report: at most `maxShown` names verbatim
/// (blank names dropped, order kept), the rest counted.
/// Empty input yields an empty string.
NSString *LCUpdaterUpdateAllSummarizeNames(
    NSArray<NSString *> * _Nullable names, NSUInteger maxShown);

/// A persisted pending-install queue entry is usable only with
/// the identity + local archive fields the resume flow needs.
/// (URL canonicalization/sanitization stays in the UI layer,
/// which owns the archive-provenance helpers.)
BOOL LCUpdaterUpdateAllQueueEntryIsValid(
    NSDictionary * _Nullable entry);

NS_ASSUME_NONNULL_END
