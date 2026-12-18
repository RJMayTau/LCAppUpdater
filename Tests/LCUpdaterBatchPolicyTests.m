// LCAppUpdater — macOS tests for clipboard source import/export,
// batch auto-link classification, and notification dedupe policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterBatchPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

int main(void) {
    int failures = 0;

    // Single-candidate validation.
    NSDictionary *json = LCUpdaterSourceEntryFromString(
        @"https://example.com/apps.json");
    failures += LCCheck(
        [json[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindJSON],
        @"https URL parses as JSON source");
    NSDictionary *repo = LCUpdaterSourceEntryFromString(@"Owner/Repo");
    failures += LCCheck(
        [repo[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindGitHub] &&
        [repo[LCUpdaterSourceEntryValueKey] isEqualToString:@"Owner/Repo"],
        @"owner/repo parses as GitHub source");
    NSDictionary *repoURL = LCUpdaterSourceEntryFromString(
        @"https://github.com/Owner/Repo.git");
    failures += LCCheck(
        [repoURL[LCUpdaterSourceEntryKeyKey]
            isEqualToString:repo[LCUpdaterSourceEntryKeyKey]],
        @"github.com repo URL dedupes with owner/repo");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(
            @"https://github.com/Owner/Repo/releases") == nil,
        @"deep github.com path is invalid, not truncated");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"ftp://example.com/apps.json") == nil,
        @"non-http scheme is invalid");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"not a source") == nil,
        @"free text is invalid");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"-bad/repo") == nil,
        @"invalid owner is rejected");

    // Plain-lines parsing with duplicates and junk.
    LCUpdaterSourceListParseResult *plain = LCUpdaterParseSourceListText(
        @"https://example.com/apps.json\n"
        @"Owner/Repo\n"
        @"# comment\n"
        @"garbage!!\n"
        @"https://EXAMPLE.com/apps.json/\n");
    failures += LCCheck(plain.entries.count == 3 && plain.invalidCount == 1,
                        @"plain lines parse with invalid counted");
    LCUpdaterSourceListParseResult *decorated = LCUpdaterParseSourceListText(
        @"- https://example.com/apps.json # main source\n"
        @"* Owner/Repo\n");
    failures += LCCheck(decorated.entries.count == 2 &&
                        decorated.invalidCount == 0,
                        @"list decoration and trailing comment are ignored");
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(plain.entries, [NSSet set]);
    failures += LCCheck(classified.addedEntries.count == 2 &&
                        classified.duplicateCount == 1,
                        @"within-import duplicate is deduped");

    // Dedupe against existing sources.
    NSString *existingKey = LCUpdaterSourceEntryKey(
        LCUpdaterSourceEntryKindGitHub, @"owner/repo");
    LCUpdaterSourceListClassification *againstExisting =
        LCUpdaterClassifySourceEntries(plain.entries,
                                       [NSSet setWithObject:existingKey]);
    failures += LCCheck(againstExisting.addedEntries.count == 1 &&
                        againstExisting.duplicateCount == 2,
                        @"existing source counts as duplicate");

    // JSON array of strings and objects.
    LCUpdaterSourceListParseResult *jsonArray = LCUpdaterParseSourceListText(
        @"[\"https://example.com/a.json\","
        @" {\"url\": \"https://example.com/b.json\"},"
        @" {\"owner\": \"acme\", \"repo\": \"app\"},"
        @" {\"fullName\": \"acme/other\"}, 42]");
    failures += LCCheck(jsonArray.entries.count == 4 &&
                        jsonArray.invalidCount == 1,
                        @"JSON array strings/objects parse");

    // Config-backup shape.
    LCUpdaterSourceListParseResult *backup = LCUpdaterParseSourceListText(
        @"{\"preferences\": {"
        @"\"LCAltStoreSourceURLs\": [\"https://example.com/a.json\"],"
        @"\"LCAppUpdaterGitHubRepos\": [{\"owner\": \"acme\", \"repo\": \"app\"}]}}");
    failures += LCCheck(backup.entries.count == 2 && backup.invalidCount == 0,
                        @"config backup shape parses");

    // Export round-trips through the parser.
    NSString *exported = LCUpdaterSourceListExportText(
        @[@"https://example.com/apps.json"], @[@"Owner/Repo"]);
    LCUpdaterSourceListParseResult *roundTrip =
        LCUpdaterParseSourceListText(exported);
    failures += LCCheck(roundTrip.entries.count == 2 &&
                        roundTrip.invalidCount == 0,
                        @"export text round-trips");

    // Auto-link classification: one exact, one ambiguous, one
    // no-match, one already linked; duplicate candidate from the
    // same source is not ambiguity.
    NSArray *candidates = @[
        @{@"bundleID": @"com.example.one", @"key": @"json:a|one",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"COM.EXAMPLE.ONE", @"key": @"json:a|one",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"com.example.two", @"key": @"json:a|two",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"com.example.two", @"key": @"github:acme/two",
          @"binding": @{@"kind": @"github"}},
        @{@"bundleID": @"com.example.four", @"key": @"github:acme/four",
          @"binding": @{@"kind": @"github"}},
    ];
    LCUpdaterAutoLinkPlan *plan = LCUpdaterPlanAutoLinks(
        @[@"com.example.one", @"com.example.two", @"com.example.three",
          @"com.example.four"],
        candidates,
        [NSSet setWithObject:@"com.example.four"]);
    failures += LCCheck(plan.links.count == 1 &&
                        [plan.links.firstObject[@"bundleID"]
                            isEqualToString:@"com.example.one"],
                        @"single exact match links");
    failures += LCCheck(plan.ambiguousCount == 1,
                        @"multiple distinct sources are ambiguous");
    failures += LCCheck(plan.noMatchCount == 1,
                        @"no candidate counts as no match");
    failures += LCCheck(plan.alreadyLinkedCount == 1,
                        @"already linked is never overwritten");

    // Notification dedupe.
    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(
        @[@"app:b|2", @"app:a|1", @"app:a|1"]);
    failures += LCCheck(
        [fingerprint isEqualToString:@"app:a|1\napp:b|2"],
        @"fingerprint is order-free and deduped");
    failures += LCCheck(
        LCUpdaterShouldNotifyUpdateSet(YES, @[@"app:a|1"], nil),
        @"new set notifies when enabled");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(YES, @[@"app:a|1"], @"app:a|1"),
        @"same set does not renotify");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(NO, @[@"app:a|1"], nil),
        @"disabled never notifies");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(YES, @[], nil),
        @"empty set never notifies");

    // Ignored-version comparison.
    failures += LCCheck(
        LCUpdaterVersionIsIgnored(@"2.0", nil, @"2.0", nil),
        @"ignored target stays ignored");
    failures += LCCheck(
        LCUpdaterVersionIsIgnored(@"2.0", nil, @"1.9", nil),
        @"older target stays ignored");
    failures += LCCheck(
        !LCUpdaterVersionIsIgnored(@"2.0", nil, @"2.1", nil),
        @"newer target reappears");
    failures += LCCheck(
        !LCUpdaterVersionIsIgnored(@"2.0", @"100", @"2.0", @"101"),
        @"newer build reappears");
    failures += LCCheck(
        LCUpdaterVersionIsIgnored(@"nightly", nil, @"nightly", nil) &&
        !LCUpdaterVersionIsIgnored(@"nightly", nil, @"beta", nil),
        @"non-comparable versions ignore only on exact match");
    failures += LCCheck(
        !LCUpdaterVersionIsIgnored(nil, nil, @"2.0", nil),
        @"no ignored entry never ignores");

    if (failures > 0) {
        fprintf(stderr, "%d batch policy tests failed\n", failures);
        return 1;
    }
    printf("All batch policy tests passed\n");
    return 0;
}
