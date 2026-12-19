// LCAppUpdater — Follow / priority-alert policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Following an app is its own opt-in, independent of the ordinary
// Update Alerts toggle: a followed app's update posts exactly one
// priority notification (naming the app and version) and is never
// also counted in the ordinary notification. Follow wins over
// ignore for notifications; the badge is untouched by following.
//
// This file is the pure decision layer (storage sanitizing,
// candidate partitioning, dedupe/seen-set arithmetic) so the
// follow/unfollow churn, ignore interaction and malformed-backup
// cases have host tests (Tests/LCUpdaterFollowPolicyTests.m).
// LCUpdaterNotifications owns persistence and posting.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Canonical follow key for a bundle ID: trimmed, lowercased, or
/// nil when the value is not a non-empty string. Bundle IDs are
/// case-insensitive everywhere in the plugin, follows included.
NSString * _Nullable LCUpdaterFollowBundleKey(id _Nullable bundleIdentifier);

/// Sanitize a stored/imported followed-apps value into the
/// canonical store: {lowercaseBundleID: {appName?}}. Malformed
/// entries are dropped (non-string/blank bundle IDs, values that
/// are neither a dictionary nor a name string); a string value is
/// read as the app name. Case-variant duplicates collapse to one
/// entry, preferring one that carries a name. Non-dictionary input
/// yields an empty dictionary.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowedApps(id _Nullable raw);

/// Sanitize followed-app baselines: {lowercaseBundleID:
/// {version, build?}}. A baseline records the source version that
/// was current when a not-yet-installed app was followed, so only
/// a later version alerts. Entries without a non-empty string
/// version are dropped; case-variant duplicates collapse.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowBaselines(id _Nullable raw);

/// YES when the (sanitized) followed store contains this bundle ID
/// in any case/spelling.
BOOL LCUpdaterFollowedAppsContain(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSString * _Nullable bundleIdentifier);

/// One app update reduced to what notification partitioning needs.
/// Installed candidates come from snapshot update matches;
/// not-installed candidates are the newest source version of a
/// followed app that is not installed (a followed source app
/// alerts on new source versions even before it is installed).
@interface LCUpdaterFollowCandidate : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
/// Installed-app update match (vs. source-only latest version).
@property (nonatomic, assign) BOOL installed;
/// Per-app ignore. Ignored + followed still priority-notifies
/// (follow wins); ignored alone stays out of the ordinary set.
@property (nonatomic, assign) BOOL ignored;
/// LCAppUpdater itself bound/added as an app source: announced
/// once as the plugin update, never as an app update.
@property (nonatomic, assign) BOOL selfPlugin;
@end

/// Stable priority-dedupe identity: "follow:<bundle>|<version>|<build>"
/// with the bundle lowercased. Version/build are the stable target
/// identity (never display text, which carries asset names and
/// localized tags). Nil without a bundle ID.
NSString * _Nullable LCUpdaterFollowNotificationIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Ordinary-set identity for one app update:
/// "app:<bundle>|<version>|<build>", bundle lowercased — the same
/// shape the ordinary fingerprint has always stored, so a stored
/// set from before follows existed parses unchanged.
NSString * _Nullable LCUpdaterOrdinaryAppIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Candidates that should post a priority notification now:
/// followed, not the self plugin, identity not already in
/// `notifiedIdentifiers`, and — for a not-installed candidate —
/// not the version recorded as its follow baseline. One candidate
/// per bundle ID (the first wins) so an app never posts twice in
/// one wave. Ignored candidates are included (follow wins).
NSArray<LCUpdaterFollowCandidate *> *LCUpdaterPriorityFollowCandidates(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable notifiedIdentifiers);

/// Ordinary-visible app identifiers: installed, not followed, not
/// ignored, not the self plugin. Followed apps are excluded here
/// because their priority notification is the announcement; they
/// are never also counted in the ordinary body.
NSArray<NSString *> *LCUpdaterOrdinaryVisibleAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps);

/// Every pending installed app identifier (followed and ignored
/// included, self plugin excluded). Used to prune the ordinary
/// seen set: identifiers still pending stay seen across
/// follow/unfollow and ignore/restore, so moving an app in or out
/// of the ordinary set never re-fires the ordinary notification;
/// identifiers that disappeared are dropped, so the same update
/// reappearing later notifies again.
NSArray<NSString *> *LCUpdaterPendingAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates);

/// Identifiers in `visibleIdentifiers` not present in the stored
/// seen set. The ordinary notification fires on new identifiers,
/// not on any set change: a shrinking set (an update installed, an
/// app followed/ignored) never renotifies the rest.
NSArray<NSString *> *LCUpdaterOrdinaryNewIdentifiers(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers);

/// Whether the ordinary notification should post: alerts enabled
/// and at least one visible identifier is new.
BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers);

/// Seen set to store after the ordinary notification posts: the
/// visible identifiers plus previously seen identifiers that are
/// still pending (followed/ignored apps keep their seen mark, so
/// unfollowing/restoring the same version does not renotify).
/// Sorted, unique.
NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterNotify(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable pendingIdentifiers);

/// Seen set after priority notifications post: previous seen plus
/// the ordinary-shape identifiers of the priority-notified
/// updates, so unfollowing the same version later does not make
/// it a "new" ordinary update. Sorted, unique.
NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable priorityOrdinaryIdentifiers);

NS_ASSUME_NONNULL_END
