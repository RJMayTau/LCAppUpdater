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
/// version are dropped; case-variant duplicates collapse to
/// the newest baseline (never merely the spelling that sorts
/// first — that could lower the floor and re-alert).
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowBaselines(id _Nullable raw);

/// YES when the (sanitized) followed store contains this bundle ID
/// in any case/spelling.
BOOL LCUpdaterFollowedAppsContain(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSString * _Nullable bundleIdentifier);

/// Whether a Follow/Unfollow entry may be shown at all: a stable
/// (non-blank) bundle ID and not LCAppUpdater itself. A blank
/// bundle ID has no identity to follow by, and the plugin is
/// announced by the self-update check, so both get no entry
/// instead of a dead one. Detail and Manage pages share this gate.
BOOL LCUpdaterFollowEntryVisible(NSString * _Nullable bundleIdentifier,
                                 BOOL selfPlugin);

/// Equivalent bundle keys for one app under manual source
/// bindings: installed X bound to a source listing bundle Y is
/// the same app under both IDs, so following either must behave
/// as following the app (never double-notify, never show Follow
/// on the other identity's page). `bindingPairs` holds
/// two-element arrays of bundle IDs (any spelling); the result
/// is the transitive closure containing `bundleIdentifier`'s
/// key, sorted, or empty when it has no key.
NSArray<NSString *> *LCUpdaterFollowEquivalentBundleKeys(
    NSString * _Nullable bundleIdentifier,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs);

/// Followed store with every given bundle key removed (any
/// spelling): unfollowing one identity of a binding-equivalent
/// app unfollows the app, so a dual follow recorded under both
/// X and Y never leaves the other identity still following.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowedAppsRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Baselines with every given bundle key removed: the baseline
/// goes with the follow, for every equivalent identity at once.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Seed-pending keys with every given bundle key removed (any
/// spelling), canonicalized and deduped: unfollowing an app
/// must also drop its pending baseline seed, or a later
/// re-follow inherits the stale pending entry and its first
/// source version is silently swallowed as the baseline.
NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Seed-pending keys still awaiting a seed after a restore
/// reconciliation: only keys whose app is still followed
/// (under its own ID or a binding equivalent) and still has
/// no baseline (under any equivalent). Residue for apps the
/// restore unfollowed, or that gained a baseline, drops
/// instead of unioning forever.
NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs);

/// Baselines after applying a seed/advance to a whole
/// equivalent group: the newest baseline wins — among the
/// group's existing baselines and the proposed version/build —
/// and is written under every key in the group, so dual
/// follows can never diverge (a seed from an older respelling
/// never lowers the floor, an advance under one identity
/// raises both). A nil/blank proposed version reconciles the
/// existing baselines across the group without adding one.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesByApplyingBaseline(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Baselines reconciled across equivalent groups (each group
/// is the bundle keys naming one app): per group the newest
/// existing baseline is written under every key in the group.
/// Groups with no baseline are left alone.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesReconciledAcrossGroups(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable groups);

/// Config-restore reconciliation of the follows+baselines
/// pair, which must never restore as two independent keys:
/// `restoredFollows` / `restoredBaselines` are nil when the
/// backup does not carry that key. The effective follows are
/// the restored ones when present, else the existing ones.
/// Baselines for non-followed apps drop (an orphan baseline
/// would suppress a later follow's alerts); a baseline under
/// a binding equivalent of a followed app transfers to it
/// (newest wins across equivalents). A followed app with no
/// baseline keeps its existing baseline only when it was
/// already followed before the restore and the backup carried
/// no baselines key; otherwise it seeds from `currentVersions`
/// ({bundleKey: {version, build?}}, the newest downloadable
/// source version) so the version current at restore does not
/// alert immediately, or — when no current version is known
/// yet — is reported in `outSeedPendingKeys` for seeding when
/// the source first appears, instead of inheriting a stale
/// orphan baseline. Neither key in the backup leaves both
/// stores untouched (sanitized).
void LCUpdaterReconcileRestoredFollowState(
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable currentVersions,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outBaselines,
    NSArray<NSString *> * _Nullable * _Nullable outSeedPendingKeys);

/// Whether a notification can actually be seen under the
/// current system settings: authorized (authorized /
/// provisional / ephemeral) AND at least one presentation
/// surface enabled — provisional delivery counts on its own
/// (quiet Notification Center delivery), otherwise a banner
/// (alert), Notification Center, or lock-screen entry must be
/// on. Authorized with every surface off must not post (and
/// must not burn dedupe): the alert would be recorded unseen.
BOOL LCUpdaterNotificationSettingsPresentable(
    BOOL authorized, BOOL provisional, BOOL alertEnabled,
    BOOL notificationCenterEnabled, BOOL lockScreenEnabled);

/// One source version reduced to what source-only follow
/// selection needs. `downloadable` is per-version: the owning
/// source app is not locked and this version's download passes
/// the download-URL policy (a locked app's older version, or a
/// rejected download on the newest version, must not hide a
/// downloadable version elsewhere in the list).
@interface LCUpdaterFollowSourceVersion : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Other bundle IDs naming this same app through a manual
/// source binding (installed X bound to source bundle Y).
/// Following, dedupe, baseline and ordinary exclusion all
/// resolve through the aliases, so following Y alerts the
/// installed X update once (never also ordinarily / as a
/// source-only app), and a version announced under one
/// identity dedupes under the other.
@property (nonatomic, copy, nullable)
    NSArray<NSString *> *aliasBundleIdentifiers;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, assign) BOOL downloadable;
@end

/// Newest source versions by the shared version comparator
/// across ALL versions of every matching source app — never
/// just each app's date-ordered latestVersion, where a hotfix
/// published after a major (or a locked newest) hides the
/// major / an older downloadable version.
@interface LCUpdaterFollowSourceSelection : NSObject
/// Newest downloadable version, or nil when none downloads.
@property (nonatomic, strong, nullable)
    LCUpdaterFollowSourceVersion *newestDownloadable;
/// Newest version overall, downloadable or not.
@property (nonatomic, strong, nullable)
    LCUpdaterFollowSourceVersion *newestOverall;
@end

LCUpdaterFollowSourceSelection *LCUpdaterSelectFollowSourceVersions(
    NSArray<LCUpdaterFollowSourceVersion *> * _Nullable versions);

/// One app update reduced to what notification partitioning needs.
/// Installed candidates come from snapshot update matches;
/// not-installed candidates are the newest source version of a
/// followed app that is not installed (a followed source app
/// alerts on new source versions even before it is installed).
@interface LCUpdaterFollowCandidate : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Other bundle IDs naming this same app through a manual
/// source binding (installed X bound to source bundle Y).
/// Following, dedupe, baseline and ordinary exclusion all
/// resolve through the aliases, so following Y alerts the
/// installed X update once (never also ordinarily / as a
/// source-only app), and a version announced under one
/// identity dedupes under the other.
@property (nonatomic, copy, nullable)
    NSArray<NSString *> *aliasBundleIdentifiers;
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
/// Source-only candidate whose newest source version cannot be
/// downloaded (locked/paid, download rejected, or no download
/// URL). Skipped for priority without burning dedupe or claiming
/// the bundle, so the same version alerts once it becomes
/// downloadable and an older downloadable version in the same
/// wave can still alert; it stays pending (below), so an
/// ordinary seen mark for it survives while it is locked.
@property (nonatomic, assign) BOOL sourceDownloadUnavailable;
@end

/// Stable priority-dedupe identity: "follow:<bundle>|<version>|<build>"
/// with the bundle lowercased and version/build in the shared
/// canonical form (LCUpdaterVersionCanonicalComponent — the
/// comparator's own parse, so ordering and dedupe agree):
/// "v2.0", "2" and "2.0.0" are all "2.0", build "020.0" is
/// "20", "2.0:beta" / "2.0-Beta" are "2.0-beta",
/// "2.0-beta.1" / "2.0-beta1" / "2.0-Beta01" are
/// "2.0-beta.1", a numeric build's suffix drops ("20a" and
/// "20b" are both "20"), and a non-numeric "Beta01" matches
/// "beta1". A respelling
/// of the same version therefore dedupes instead of
/// re-notifying, and a stored legacy mark in any of those
/// spellings canonicalizes to the same identity. Build is kept
/// when known (a new build re-notifies), but dedupe matching
/// treats an unknown build on either side as the same update,
/// so build unknown -> known (or known -> unknown) does not
/// re-notify. Version/
/// build are the stable target identity (never display text, which
/// carries asset names and localized tags). Nil without a bundle
/// ID. A component containing '%', '|' or a newline is
/// percent-escaped (%25/%7C/%0A/%0D, applied to every component),
/// so a crafted version/build/bundle can neither collide with a
/// different update's identity nor break newline-joined storage;
/// ordinary components keep the exact stored shape they have
/// always had.
NSString * _Nullable LCUpdaterFollowNotificationIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Ordinary-set identity for one app update:
/// "app:<bundle>|<version>|<build>", bundle lowercased — the same
/// shape (and escaping) as the priority identity, so a stored set
/// from before follows existed parses unchanged.
NSString * _Nullable LCUpdaterOrdinaryAppIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Ordinary-set identity for the plugin update: "plugin:<version>"
/// (trimmed, escaped like the identities above).
NSString *LCUpdaterPluginUpdateIdentifier(
    NSString * _Nullable version);

/// Canonical form of a stored notification identifier
/// (app:/follow:/tweak:/plugin:), for migrating stored sets:
/// escapes are decoded, version/build trimmed, then the identity
/// is rebuilt — so a legacy mark stored with a padded version or
/// an unescaped '%' still matches the current candidate. An
/// identifier whose component count is ambiguous (a legacy
/// crafted '|' inside a component) is returned unchanged; the
/// alias checks below still match it where feasible.
NSString *LCUpdaterCanonicalizedNotificationIdentifier(
    NSString *identifier);

/// Candidates that should post a priority notification now:
/// followed, not the self plugin, downloadable, identity not
/// already in `notifiedIdentifiers` (legacy unescaped/padded
/// spellings of the same identity count as notified), and — for
/// a not-installed candidate with a follow baseline — strictly
/// newer than the baseline under the shared version comparator
/// (a respelling like "v2.0" vs "2.0", a whitespace-padded build,
/// or a downgrade past the baseline is not news). One candidate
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

/// Every pending app identifier (installed and source-only,
/// followed, ignored and download-unavailable included, self
/// plugin excluded). Used to prune the ordinary seen set:
/// identifiers still pending stay seen across follow/unfollow
/// and ignore/restore, so moving an app in or out of the
/// ordinary set never re-fires the ordinary notification — a
/// priority-announced source version that locks keeps its mark
/// while unavailable instead of re-firing ordinarily when it
/// returns after an unfollow; identifiers that disappeared are
/// dropped, so the same update reappearing later notifies again
/// (unless the follow dedupe store already announced it: see
/// LCUpdaterOrdinaryNewIdentifiersWithFollowNotified).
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

/// Ordinary-new identifiers also consulting the follow
/// (priority) dedupe store: a version already announced by a
/// priority notification is never new ordinarily, even when its
/// ordinary seen mark was pruned while the version had
/// disappeared or locked and the app was unfollowed meanwhile.
/// Follow identifiers match their ordinary-shape equivalents
/// (normalized spelling, unknown build either side).
NSArray<NSString *> *
LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers,
    NSArray<NSString *> * _Nullable followNotifiedIdentifiers);

/// LCUpdaterShouldNotifyOrdinarySet with the follow dedupe
/// store consulted as above.
BOOL LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
    BOOL enabled,
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers,
    NSArray<NSString *> * _Nullable followNotifiedIdentifiers);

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

/// Seen set pruned by an authoritative evaluation (every leg of
/// the wave finished successfully, so the pending set is whole):
/// previously seen identifiers that are still pending survive —
/// in canonical form, matched against legacy spellings too —
/// and disappeared identifiers drop, so the same update
/// reappearing later notifies again. Applied on every
/// authoritative evaluation, even when nothing posts or only
/// priority notifications post; otherwise a disappeared update's
/// mark would linger and suppress its return. `markVisibleSeen`
/// additionally unions the visible identifiers and is only for
/// evaluations where the ordinary notification is enabled and
/// nothing visible is new (the visible set was already seen):
/// marking unseen visible identifiers without posting would
/// suppress the notification when the user later enables alerts
/// or grants permission. Sorted, unique.
NSArray<NSString *> *
LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable pendingIdentifiers,
    BOOL markVisibleSeen);

NS_ASSUME_NONNULL_END
