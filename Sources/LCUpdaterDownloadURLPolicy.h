// LCAppUpdater — compatible archive-download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterDownloadURLDecision) {
    LCUpdaterDownloadURLDecisionAllowed = 0,
    LCUpdaterDownloadURLDecisionMissing,
    LCUpdaterDownloadURLDecisionRelative,
    LCUpdaterDownloadURLDecisionUnsupportedScheme,
    LCUpdaterDownloadURLDecisionInvalidHost,
    LCUpdaterDownloadURLDecisionLocalFileNotAllowed
};

@interface LCUpdaterDownloadURLPolicyResult : NSObject
@property (nonatomic, assign, readonly) BOOL allowed;
@property (nonatomic, assign, readonly) LCUpdaterDownloadURLDecision decision;
@property (nonatomic, strong, nullable, readonly) NSURL *resolvedURL;
@property (nonatomic, copy, readonly) NSString *reason;
@end

/// Classify an archive download URL after relative resolution.
/// HTTP and HTTPS remain supported; file is supported only when the selected
/// source is an absolute local JSON file URL, never for remote or GitHub sources.
FOUNDATION_EXPORT LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateArchiveDownloadURL(NSURL * _Nullable downloadURL,
                                    NSURL * _Nullable sourceURL,
                                    BOOL sourceIsGitHub);

/// Resolve a raw JSON/GitHub download value against its source URL first,
/// then apply the same archive-download policy.
FOUNDATION_EXPORT LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateRawArchiveDownloadURL(id _Nullable rawValue,
                                       NSURL * _Nullable sourceURL,
                                       BOOL sourceIsGitHub);

/// Diagnostic-only source origin for log lines. Userinfo, query, and fragment
/// are removed so exported diagnostics cannot expose credentials or signed
/// query values. This is a display/log sanitizer, not a scheme policy.
FOUNDATION_EXPORT NSString *LCUpdaterDiagnosticSourceOrigin(NSURL * _Nullable url);

NS_ASSUME_NONNULL_END
