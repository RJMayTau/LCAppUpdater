// LCAppUpdater — host tests for Follow / priority-alert policy.

#import <Foundation/Foundation.h>
#import "LCUpdaterFollowPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { NSLog(@"FAIL: %s", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

static LCUpdaterFollowCandidate *Candidate(NSString *bundle,
                                           NSString *version,
                                           NSString *build,
                                           BOOL installed,
                                           BOOL ignored) {
    LCUpdaterFollowCandidate *candidate =
        [[LCUpdaterFollowCandidate alloc] init];
    candidate.bundleIdentifier = bundle;
    candidate.appName = @"App";
    candidate.version = version;
    candidate.buildVersion = build;
    candidate.installed = installed;
    candidate.ignored = ignored;
    return candidate;
}

int main(void) {
    @autoreleasepool {
        // Bundle-key canonicalization.
        CHECK([LCUpdaterFollowBundleKey(@"  Com.Example.App ")
                  isEqualToString:@"com.example.app"],
              "bundle key trims and lowercases");
        CHECK(LCUpdaterFollowBundleKey(@"   ") == nil,
              "blank bundle key is nil");
        CHECK(LCUpdaterFollowBundleKey(@42) == nil,
              "non-string bundle key is nil");
        CHECK(LCUpdaterFollowBundleKey(nil) == nil,
              "nil bundle key is nil");

        // Store sanitizing: malformed dropped, case dedupe, names.
        NSDictionary *sanitized = LCUpdaterSanitizedFollowedApps(@{
            @"Com.Example.App": @{@"appName": @" Example "},
            @"com.example.app": @{},
            @"com.other": @"Other",
            @"com.bad-number": @7,
            @"com.bad-array": @[@"x"],
            @"  ": @{@"appName": @"Blank"},
            @"com.noname": @{@"appName": @9},
        });
        CHECK(sanitized.count == 3, "malformed follows dropped");
        CHECK([sanitized[@"com.example.app"][@"appName"]
                  isEqualToString:@"Example"],
              "case-variant duplicate keeps the named entry");
        CHECK([sanitized[@"com.other"][@"appName"]
                  isEqualToString:@"Other"],
              "string value read as app name");
        CHECK(((NSDictionary *)sanitized[@"com.noname"]).count == 0,
              "non-string name dropped, follow kept");
        CHECK(LCUpdaterSanitizedFollowedApps(@"junk").count == 0,
              "non-dictionary store sanitizes empty");
        CHECK(LCUpdaterSanitizedFollowedApps(nil).count == 0,
              "nil store sanitizes empty");
        // A named duplicate wins even when it sorts second.
        NSDictionary *namedSecond = LCUpdaterSanitizedFollowedApps(@{
            @"COM.EXAMPLE.APP": @{},
            @"com.example.app": @{@"appName": @"Example"},
        });
        CHECK([namedSecond[@"com.example.app"][@"appName"]
                  isEqualToString:@"Example"],
              "named duplicate wins regardless of order");
        CHECK(LCUpdaterFollowedAppsContain(sanitized,
                                           @"COM.OTHER"),
              "contain is case-insensitive");
        CHECK(!LCUpdaterFollowedAppsContain(sanitized, @"com.nope"),
              "contain rejects unknown bundle");
        CHECK(!LCUpdaterFollowedAppsContain(sanitized, nil),
              "contain rejects nil bundle");

        // Baseline sanitizing.
        NSDictionary *baselines = LCUpdaterSanitizedFollowBaselines(@{
            @"Com.Example.App": @{@"version": @"1.2", @"build": @"3"},
            @"com.example.app": @{@"version": @"9.9"},
            @"com.noversion": @{@"build": @"1"},
            @"com.bad": @"1.0",
        });
        CHECK(baselines.count == 1, "malformed baselines dropped");
        CHECK([baselines[@"com.example.app"][@"version"]
                  isEqualToString:@"1.2"],
              "baseline case duplicate collapses");

        // Identities.
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"Com.Example.App", @"1.2", @"3")
                  isEqualToString:@"follow:com.example.app|1.2|3"],
              "priority identity shape");
        CHECK([LCUpdaterOrdinaryAppIdentifier(
                  @"Com.Example.App", @"1.2", nil)
                  isEqualToString:@"app:com.example.app|1.2|"],
              "ordinary identity shape matches stored fingerprint");
        CHECK(LCUpdaterFollowNotificationIdentifier(@"", @"1", nil)
                  == nil,
              "no bundle, no identity");

        NSDictionary *followed = @{
            @"com.example.app": @{@"appName": @"Example"},
            @"com.ignored": @{@"appName": @"Ignored"},
        };
        LCUpdaterFollowCandidate *followedUpdate =
            Candidate(@"com.example.app", @"2.0", @"20", YES, NO);
        LCUpdaterFollowCandidate *ignoredFollowed =
            Candidate(@"com.ignored", @"3.0", nil, YES, YES);
        LCUpdaterFollowCandidate *plain =
            Candidate(@"com.plain", @"1.0", nil, YES, NO);
        LCUpdaterFollowCandidate *ignoredPlain =
            Candidate(@"com.quiet", @"1.0", nil, YES, YES);
        NSArray *candidates = @[followedUpdate, ignoredFollowed,
                                plain, ignoredPlain];

        // Priority partition: followed only, ignore does not block.
        NSArray *priority = LCUpdaterPriorityFollowCandidates(
            candidates, followed, @{}, @[]);
        CHECK(priority.count == 2,
              "followed updates priority-notify, ignored included");
        CHECK([priority containsObject:ignoredFollowed],
              "follow wins over ignore");

        // Dedupe: same bundle+version+build never re-notifies
        // (unfollow/refollow included — the store is separate);
        // a new version or build notifies again.
        NSString *notifiedID = LCUpdaterFollowNotificationIdentifier(
            @"com.example.app", @"2.0", @"20");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[followedUpdate], followed, @{}, @[notifiedID])
                  .count == 0,
              "same version deduped");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.1", @"21",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 1,
              "new version notifies again");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"21",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 1,
              "new build notifies again");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"COM.EXAMPLE.APP", @"2.0", @"20",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 0,
              "dedupe is bundle-case-insensitive");

        // One candidate per bundle per wave; self plugin excluded.
        LCUpdaterFollowCandidate *selfPlugin =
            Candidate(@"com.example.app", @"2.0", @"20", YES, NO);
        selfPlugin.selfPlugin = YES;
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[followedUpdate,
                    Candidate(@"com.example.app", @"2.0", @"20",
                              YES, NO)],
                  followed, @{}, @[]).count == 1,
              "duplicate bundle posts once");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[selfPlugin], followed, @{}, @[]).count == 0,
              "self plugin never priority-notifies as an app");

        // Source-only follow: baseline version is not news, a
        // later version is; once installed the same version is an
        // update and alerts despite the baseline.
        NSDictionary *baseline = @{
            @"com.example.app": @{@"version": @"2.0",
                                  @"build": @"20"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              NO, NO)],
                  followed, baseline, @[]).count == 0,
              "baseline source version does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.1", @"21",
                              NO, NO)],
                  followed, baseline, @[]).count == 1,
              "new source version alerts before install");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              YES, NO)],
                  followed, baseline, @[]).count == 1,
              "installed update alerts despite baseline");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              NO, NO)],
                  followed, @{}, @[]).count == 1,
              "no baseline: source version alerts once");

        // Ordinary partition: followed and ignored excluded, so a
        // followed update is never also counted ordinarily.
        NSArray *visible = LCUpdaterOrdinaryVisibleAppIdentifiers(
            candidates, followed);
        CHECK([visible isEqual:@[@"app:com.plain|1.0|"]],
              "ordinary set excludes followed and ignored");
        NSArray *pending = LCUpdaterPendingAppIdentifiers(candidates);
        CHECK(pending.count == 4,
              "pending set keeps followed and ignored");

        // Ordinary firing: new identifiers only. Follow/unfollow
        // churn: X seen, then followed (leaves visible), then
        // unfollowed (back in visible) — never new again.
        NSArray *seen = @[@"app:com.example.app|2.0|20",
                          @"app:com.plain|1.0|"];
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.plain|1.0|"], seen),
              "shrinking visible set does not renotify");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.0|20",
                    @"app:com.plain|1.0|"],
                  seen),
              "unfollowed same version does not renotify");
        CHECK(LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.1|21",
                    @"app:com.plain|1.0|"],
                  seen),
              "new version is new");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  NO, @[@"app:com.new|1.0|"], @[]),
              "disabled ordinary never fires");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(YES, @[], @[]),
              "empty visible set never fires");

        // Seen-set storage: still-pending followed/ignored marks
        // survive an ordinary post; disappeared marks drop so a
        // reappearing update notifies again.
        NSArray *stored = LCUpdaterOrdinarySeenIdentifiersAfterNotify(
            @[@"app:com.plain|1.0|"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.gone|1.0|",
              @"tweak:A.dylib|1.0|abc"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.plain|1.0|",
              @"tweak:A.dylib|1.0|abc"]);
        CHECK(([stored isEqual:@[@"app:com.example.app|2.0|20",
                                @"app:com.plain|1.0|",
                                @"tweak:A.dylib|1.0|abc"]]),
              "seen keeps pending, drops disappeared");

        // Priority post marks the ordinary seen set, so a later
        // unfollow of the same version stays quiet ordinarily.
        NSArray *afterPriority =
            LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
                @[@"app:com.plain|1.0|"],
                @[@"app:com.example.app|2.0|20"]);
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.0|20",
                    @"app:com.plain|1.0|"],
                  afterPriority),
              "priority-notified version quiet after unfollow");

        if (failures) {
            NSLog(@"%d follow policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Follow policy tests passed");
        return 0;
    }
}
