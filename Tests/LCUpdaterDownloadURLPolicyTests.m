// LCAppUpdater — macOS tests for archive download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterDownloadURLPolicy.h"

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

static BOOL LCEvaluate(NSString *download,
                       NSString *source,
                       BOOL github,
                       BOOL expectedAllowed,
                       LCUpdaterDownloadURLDecision expectedDecision,
                       NSString *expectedResolved) {
    NSURL *downloadURL = download ? [NSURL URLWithString:download] : nil;
    NSURL *sourceURL = source ? [NSURL URLWithString:source] : nil;
    LCUpdaterDownloadURLPolicyResult *result =
        LCUpdaterEvaluateArchiveDownloadURL(downloadURL, sourceURL, github);
    return result.allowed == expectedAllowed &&
        result.decision == expectedDecision &&
        (expectedResolved == nil ||
         [result.resolvedURL.absoluteString isEqualToString:expectedResolved]);
}

int main(void) {
    int failures = 0;

    failures += LCCheck(LCEvaluate(@"https://downloads.example/app.ipa",
                                   @"https://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTPS download from HTTPS source is allowed");
    failures += LCCheck(LCEvaluate(@"HTTP://downloads.example/app.ipa",
                                   @"https://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTP downloads remain allowed and scheme matching is case-insensitive");
    failures += LCCheck(LCEvaluate(@"https://downloads.example/app.ipa",
                                   @"http://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTP JSON source may advertise an HTTPS download");

    NSURL *remoteBase = [NSURL URLWithString:@"https://source.example/feeds/apps.json"];
    LCUpdaterDownloadURLPolicyResult *relative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"../assets/app.ipa", remoteBase, NO);
    failures += LCCheck(relative.allowed &&
                        [relative.resolvedURL.absoluteString isEqualToString:
                            @"https://source.example/assets/app.ipa"],
                        @"relative download resolves against the source before classification");

    LCUpdaterDownloadURLPolicyResult *spaced =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"https://downloads.example/My App 1.0.ipa",
                                               remoteBase, NO);
    failures += LCCheck(spaced.allowed &&
                        [spaced.resolvedURL.absoluteString isEqualToString:
                            @"https://downloads.example/My%20App%201.0.ipa"],
                        @"unencoded spaces in download URL are percent-encoded");
    LCUpdaterDownloadURLPolicyResult *spacedRelative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"../assets/My App.ipa", remoteBase, NO);
    failures += LCCheck(spacedRelative.allowed &&
                        [spacedRelative.resolvedURL.absoluteString isEqualToString:
                            @"https://source.example/assets/My%20App.ipa"],
                        @"unencoded spaces in relative download URL are percent-encoded");
    LCUpdaterDownloadURLPolicyResult *preEncoded =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"https://downloads.example/My%20App.ipa",
                                               remoteBase, NO);
    failures += LCCheck(preEncoded.allowed &&
                        [preEncoded.resolvedURL.absoluteString isEqualToString:
                            @"https://downloads.example/My%20App.ipa"],
                        @"existing %20 in download URL is not double-encoded");

    NSURL *localBase = [NSURL URLWithString:@"file:///sources/apps.json"];
    LCUpdaterDownloadURLPolicyResult *localRelative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"ipas/app.ipa", localBase, NO);
    failures += LCCheck(localRelative.allowed &&
                        [localRelative.resolvedURL.absoluteString isEqualToString:
                            @"file:///sources/ipas/app.ipa"],
                        @"relative file download from an explicit local JSON source remains supported");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"file:///sources/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"absolute local file asset from local JSON source is allowed");
    failures += LCCheck(LCEvaluate(@"file://localhost/Volumes/Shared/app.ipa",
                                   @"file://localhost/sources/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"file://localhost is the same local file and is allowed");
    failures += LCCheck(LCEvaluate(@"file://evil.example/Volumes/Shared/app.ipa",
                                   @"file:///sources/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file://host/path download is rejected");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"file://evil.example/sources/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file://host/path source cannot enable local files");

    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"remote HTTP JSON source cannot request a local file");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"https://github.com/owner/repo",
                                   YES, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"GitHub source cannot request a local file");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   nil,
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file download without a local source is rejected");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"custom://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"custom-scheme source cannot enable local files");

    const char *blockedSchemes[] = {"data:text/plain,hello", "javascript:alert(1)",
                                    "ftp://downloads.example/app.ipa",
                                    "custom://downloads.example/app.ipa"};
    for (NSUInteger i = 0; i < sizeof(blockedSchemes) / sizeof(blockedSchemes[0]); i++) {
        NSString *url = [NSString stringWithUTF8String:blockedSchemes[i]];
        failures += LCCheck(LCEvaluate(url, @"https://source.example/apps.json", NO, NO,
                                      LCUpdaterDownloadURLDecisionUnsupportedScheme, nil),
                            [@"non-HTTP scheme rejected: " stringByAppendingString:url]);
    }

    failures += LCCheck(LCEvaluate(@"relative/app.ipa", @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionRelative, nil),
                        @"unresolved relative URL is rejected by the scheme policy");
    LCUpdaterDownloadURLPolicyResult *unresolved =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"relative/app.ipa", nil, NO);
    failures += LCCheck(!unresolved.allowed &&
                        unresolved.decision == LCUpdaterDownloadURLDecisionRelative,
                        @"raw relative URL with no source is rejected");
    failures += LCCheck(LCEvaluate(@"https:///missing-host.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionInvalidHost, nil),
                        @"HTTP download without a host is rejected");
    failures += LCCheck(LCEvaluate(nil, @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionMissing, nil),
                        @"missing download URL is reported separately");
    LCUpdaterDownloadURLPolicyResult *missing =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"   \n", remoteBase, NO);
    failures += LCCheck(!missing.allowed &&
                        missing.decision == LCUpdaterDownloadURLDecisionMissing,
                        @"blank raw download URL is a missing target");

    LCUpdaterDownloadURLPolicyResult *sourceUnchanged =
        LCUpdaterEvaluateArchiveDownloadURL([NSURL URLWithString:@"https://downloads.example/app.ipa"],
                                            [NSURL URLWithString:@"custom://source.example/apps.json"],
                                            NO);
    failures += LCCheck(sourceUnchanged.allowed,
                        @"policy classifies downloads without excluding HTTP from custom source metadata");

    NSString *sanitizedOrigin = LCUpdaterDiagnosticSourceOrigin(
        [NSURL URLWithString:@"https://user:pass@alpha.example/apps.json?signature=signed-secret#fragment"]);
    failures += LCCheck([sanitizedOrigin isEqualToString:@"https://alpha.example/apps.json"] &&
                        ![sanitizedOrigin containsString:@"user"] &&
                        ![sanitizedOrigin containsString:@"pass"] &&
                        ![sanitizedOrigin containsString:@"signed-secret"] &&
                        ![sanitizedOrigin containsString:@"fragment"],
                        @"diagnostic origin strips userinfo, query, and fragment");
    failures += LCCheck([LCUpdaterDiagnosticSourceOrigin(
                            [NSURL URLWithString:@"file:///tmp/apps.json?token=signed-secret#fragment"])
                            isEqualToString:@"file://<local>"] &&
                        [LCUpdaterDiagnosticSourceOrigin(nil) isEqualToString:@"unknown source"],
                        @"diagnostic origin handles local files and missing URLs safely");

    return failures == 0 ? 0 : 1;
}
