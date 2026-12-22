// LCAppUpdater — compatible archive-download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDownloadURLPolicy.h"

@interface LCUpdaterDownloadURLPolicyResult ()
@property (nonatomic, assign, readwrite) BOOL allowed;
@property (nonatomic, assign, readwrite) LCUpdaterDownloadURLDecision decision;
@property (nonatomic, strong, nullable, readwrite) NSURL *resolvedURL;
@property (nonatomic, copy, readwrite) NSString *reason;
@end

@implementation LCUpdaterDownloadURLPolicyResult
@end

static LCUpdaterDownloadURLPolicyResult *LCUpdaterDownloadPolicyResult(
    LCUpdaterDownloadURLDecision decision,
    NSURL *resolvedURL,
    NSString *reason) {
    LCUpdaterDownloadURLPolicyResult *result = [[LCUpdaterDownloadURLPolicyResult alloc] init];
    result.decision = decision;
    result.resolvedURL = resolvedURL;
    result.reason = reason ?: @"";
    result.allowed = decision == LCUpdaterDownloadURLDecisionAllowed;
    return result;
}

static BOOL LCUpdaterDownloadPolicyIsLocalFileHost(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    return host.length == 0 || [host isEqualToString:@"localhost"];
}

static NSString *LCUpdaterDownloadPolicyString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateArchiveDownloadURL(NSURL *downloadURL,
                                    NSURL *sourceURL,
                                    BOOL sourceIsGitHub) {
    if (![downloadURL isKindOfClass:[NSURL class]] || downloadURL.absoluteString.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionMissing, nil, @"missing");
    }
    NSURL *absolute = downloadURL.absoluteURL;
    NSString *scheme = absolute.scheme.lowercaseString;
    if (scheme.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative,
                                             absolute, @"relative");
    }
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        if (absolute.host.length == 0) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionInvalidHost,
                                                 absolute, @"invalid-host");
        }
        // D03: upgrade plaintext archive downloads to https
        // (loopback exempt for local testing).
        if ([scheme isEqualToString:@"http"] &&
            ![absolute.host.lowercaseString isEqualToString:@"localhost"] &&
            ![absolute.host isEqualToString:@"127.0.0.1"]) {
            NSURLComponents *c = [NSURLComponents componentsWithURL:absolute resolvingAgainstBaseURL:NO];
            c.scheme = @"https";
            if (c.URL) { absolute = c.URL; }
        }
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionAllowed,
                                             absolute, @"http");
    }
    if ([scheme isEqualToString:@"file"]) {
        BOOL sourceIsLocalFile = !sourceIsGitHub &&
            [sourceURL isKindOfClass:[NSURL class]] &&
            sourceURL.isFileURL &&
            [sourceURL.scheme.lowercaseString isEqualToString:@"file"] &&
            LCUpdaterDownloadPolicyIsLocalFileHost(sourceURL) &&
            sourceURL.path.length > 0 &&
            [sourceURL.path hasPrefix:@"/"];
        BOOL downloadIsAbsoluteFile = absolute.isFileURL &&
            [absolute.scheme.lowercaseString isEqualToString:@"file"] &&
            LCUpdaterDownloadPolicyIsLocalFileHost(absolute) &&
            absolute.path.length > 0 &&
            [absolute.path hasPrefix:@"/"];
        if (sourceIsLocalFile && downloadIsAbsoluteFile) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionAllowed,
                                                 absolute, @"file");
        }
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionLocalFileNotAllowed,
                                             absolute, @"local-file-not-allowed");
    }
    return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionUnsupportedScheme,
                                         absolute, @"unsupported-scheme");
}

LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateRawArchiveDownloadURL(id rawValue,
                                       NSURL *sourceURL,
                                       BOOL sourceIsGitHub) {
    NSURL *direct = [rawValue isKindOfClass:[NSURL class]] ? (NSURL *)rawValue : nil;
    if (direct) {
        if (direct.scheme.length == 0 && sourceURL) {
            direct = [NSURL URLWithString:direct.relativeString relativeToURL:sourceURL].absoluteURL;
        }
        return LCUpdaterEvaluateArchiveDownloadURL(direct, sourceURL, sourceIsGitHub);
    }
    NSString *text = LCUpdaterDownloadPolicyString(rawValue);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Sources sometimes emit unencoded spaces in download URLs;
    // NSURL URLWithString: rejects them outright, so percent-encode
    // literal spaces first (existing %20 sequences are untouched).
    text = [text stringByReplacingOccurrencesOfString:@" " withString:@"%20"];
    if (text.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionMissing, nil, @"missing");
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!url) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, nil, @"malformed");
    }
    if (url.scheme.length == 0) {
        if (!sourceURL || ![sourceURL isKindOfClass:[NSURL class]]) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, nil, @"relative");
        }
        url = [NSURL URLWithString:text relativeToURL:sourceURL].absoluteURL;
        if (url.scheme.length == 0) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, url, @"relative");
        }
    }
    return LCUpdaterEvaluateArchiveDownloadURL(url, sourceURL, sourceIsGitHub);
}

/// Lowercase alphanumeric-only form of a query item name, so
/// access_token / accessToken / X-Amz-Signature compare alike.
static NSString *LCUpdaterCredentialNameNormalized(NSString *name) {
    NSMutableString *out = [NSMutableString string];
    NSString *lower = name.lowercaseString ?: @"";
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static BOOL LCUpdaterCredentialItemName(NSString *name) {
    NSString *normalized = LCUpdaterCredentialNameNormalized(name);
    if (normalized.length == 0) {
        return NO;
    }
    static NSSet<NSString *> *exact = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exact = [NSSet setWithObjects:
            @"token", @"accesstoken", @"refreshtoken", @"authtoken",
            @"idtoken", @"sessiontoken", @"privatetoken",
            @"downloadtoken", @"auth", @"authorization", @"apikey",
            @"secret", @"password", @"passwd", @"pwd", @"signature",
            @"sig", @"xamzsignature", @"xamzcredential",
            @"xgoogsignature", @"xgoogcredential", @"awsaccesskeyid",
            @"googleaccessid", @"keypairid", @"credential",
            @"credentials", @"jwt", @"code", @"udid", @"session",
            @"sessionid", @"policy", nil];
    });
    if ([exact containsObject:normalized]) {
        return YES;
    }
    // Compound spellings (download_token, authToken, fileSignature):
    // a credential word as the name's tail counts.
    for (NSString *tail in @[@"token", @"signature", @"secret",
                             @"password", @"apikey"]) {
        if ([normalized hasSuffix:tail]) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCUpdaterCredentialPairsCarry(NSString *pairs) {
    for (NSString *pair in [pairs componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound ||
            eq.location + 1 >= pair.length) {
            continue; // no value: nothing to leak
        }
        NSString *name = [[pair substringToIndex:eq.location]
            stringByRemovingPercentEncoding];
        if (LCUpdaterCredentialItemName(name)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterURLCarriesCredentials(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return NO;
    }
    if (components.user.length || components.password.length) {
        return YES;
    }
    for (NSURLQueryItem *item in components.queryItems ?: @[]) {
        if (item.value.length &&
            LCUpdaterCredentialItemName(item.name)) {
            return YES;
        }
    }
    // OAuth-implicit style fragment credentials ride in the
    // archived request URL just like query ones.
    NSString *fragment = components.percentEncodedFragment;
    return fragment.length &&
        LCUpdaterCredentialPairsCarry(fragment);
}

NSString *LCUpdaterDiagnosticSourceOrigin(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return @"unknown source";
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return @"unknown source";
    }
    components.user = nil;
    components.password = nil;
    components.query = nil;
    components.fragment = nil;
    if ([components.scheme.lowercaseString isEqualToString:@"file"]) {
        return @"file://<local>";
    }
    NSString *sanitized = components.string;
    return sanitized.length ? sanitized : @"unknown source";
}

static NSURL *LCUpdaterStrippedSourceBaseURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]] ||
        url.absoluteString.length == 0) {
        return nil;
    }
    NSURL *absolute = url.absoluteURL;
    NSString *scheme = absolute.scheme.lowercaseString;
    BOOL web = [scheme isEqualToString:@"http"] ||
        [scheme isEqualToString:@"https"];
    BOOL file = [scheme isEqualToString:@"file"];
    if ((!web && !file) || (web && absolute.host.length == 0) ||
        (file && absolute.path.length == 0)) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:absolute
                  resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    components.user = nil;
    components.password = nil;
    components.query = nil;
    components.fragment = nil;
    return components.URL;
}

NSURL *LCUpdaterSourceRedirectBaseURL(NSURL *responseURL,
                                      NSURL *configuredURL) {
    return LCUpdaterStrippedSourceBaseURL(responseURL) ?:
        LCUpdaterStrippedSourceBaseURL(configuredURL);
}
