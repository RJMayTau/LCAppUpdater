// LCAppUpdater — diagnostics bundle redaction policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDiagnosticsPolicy.h"
#import <math.h>

const NSUInteger LCUpdaterDiagnosticsLogLineLimit = 300;

NSString *LCUpdaterDiagnosticsRedactedURLString(NSString *rawURL) {
    if (![rawURL isKindOfClass:[NSString class]]) {
        return @"<redacted-url>";
    }
    NSString *trimmed = [rawURL stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *components =
        [NSURLComponents componentsWithString:trimmed];
    NSString *scheme = components.scheme.lowercaseString;
    if (!scheme.length) {
        return @"<redacted-url>";
    }
    if ([scheme isEqualToString:@"file"]) {
        return @"file://<local>";
    }
    NSString *host = components.host.lowercaseString;
    if (!host.length) {
        return [NSString stringWithFormat:@"%@://<redacted>", scheme];
    }
    // IPv6 hosts come back bracketed from NSURLComponents on some
    // systems and bare on others; normalize to bracketed.
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    NSNumber *port = components.port;
    if (port) {
        return [NSString stringWithFormat:@"%@://%@:%@",
                scheme, host, port];
    }
    return [NSString stringWithFormat:@"%@://%@", scheme, host];
}

/// One regex replacement pass. Patterns are compiled once; a pattern
/// that fails to compile is skipped rather than crashing an export.
static NSString *LCDiagnosticsReplace(NSString *text, NSString *pattern,
                                      NSString *template) {
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSRegularExpression *regex;
    @synchronized (cache) {
        regex = cache[pattern];
        if (!regex) {
            regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                                     options:NSRegularExpressionCaseInsensitive
                                       error:nil];
            if (regex) {
                cache[pattern] = regex;
            }
        }
    }
    if (!regex) {
        return text;
    }
    return [regex stringByReplacingMatchesInString:text
                                           options:0
                                             range:NSMakeRange(0, text.length)
                                      withTemplate:template];
}

/// Replace every URL-looking run with its redacted form. Trailing
/// sentence punctuation is kept outside the URL.
static NSString *LCDiagnosticsRedactURLsInText(NSString *text) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression
            regularExpressionWithPattern:
                @"\\b[a-zA-Z][a-zA-Z0-9+.-]*://[^\\s<>\"'\\)\\]]+"
                                 options:0
                                   error:nil];
    });
    if (!regex) {
        return text;
    }
    NSMutableString *result = [NSMutableString string];
    NSUInteger cursor = 0;
    NSArray<NSTextCheckingResult *> *matches =
        [regex matchesInString:text
                       options:0
                         range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in matches) {
        NSRange range = match.range;
        [result appendString:
            [text substringWithRange:NSMakeRange(cursor,
                                                 range.location - cursor)]];
        NSString *url = [text substringWithRange:range];
        NSString *trailing = @"";
        while (url.length &&
               [@".,;:!?" containsString:
                   [url substringFromIndex:url.length - 1]]) {
            trailing = [[url substringFromIndex:url.length - 1]
                stringByAppendingString:trailing];
            url = [url substringToIndex:url.length - 1];
        }
        [result appendString:LCUpdaterDiagnosticsRedactedURLString(url)];
        [result appendString:trailing];
        cursor = range.location + range.length;
    }
    [result appendString:[text substringFromIndex:cursor]];
    return result;
}

NSString *LCUpdaterDiagnosticsScrubbedTextWithSecrets(
        NSString *text, NSArray<NSString *> *secrets) {
    if (![text isKindOfClass:[NSString class]] || !text.length) {
        return @"";
    }
    NSString *result = text;
    // Exact known secrets first: pattern rules below are the safety
    // net for shapes, this removes the actual saved values even if
    // they have an unusual shape.
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [secret length] >= 4) {
            result = [result stringByReplacingOccurrencesOfString:secret
                                                       withString:@"***"];
        }
    }
    // Container / home paths carry per-install UUIDs and usernames.
    result = LCDiagnosticsReplace(result,
        @"(/private)?/var/(mobile/)?[Cc]ontainers/[^/\\s]+/[^/\\s]+"
        @"(?:/[0-9A-Fa-f-]{36})?",
        @"~");
    result = LCDiagnosticsReplace(result, @"/Users/[^/\\s]+", @"~");
    // Credential-bearing URLs anywhere in the text.
    result = LCDiagnosticsRedactURLsInText(result);
    // Authorization headers and bearer tokens.
    result = LCDiagnosticsReplace(result,
        @"\\b(authorization\\s*[:=]\\s*)(?:bearer\\s+|basic\\s+)?[^\\s,;]+",
        @"$1***");
    result = LCDiagnosticsReplace(result,
        @"\\bbearer\\s+[A-Za-z0-9._~+/=-]{8,}", @"Bearer ***");
    // Cookie headers carry session credentials to end of line.
    result = LCDiagnosticsReplace(result,
        @"\\b(cookie|set-cookie)(\\s*[:=]\\s*)[^\\r\\n]+", @"$1$2***");
    // Space-separated UDID / unlock code ("udid 00008110-…",
    // "unlock code ABC-123"): the assignment patterns below need
    // ':' or '=', so cover the bare form too. Values under 4
    // characters are prose ("udid and …"), not identifiers.
    result = LCDiagnosticsReplace(result,
        @"\\b(udid|(?:unlock|verification)[_\\- ]?code)(\\s+)"
        @"[A-Za-z0-9][A-Za-z0-9._-]{3,}",
        @"$1$2***");
    // JSON-style credential fields: "token": "value".
    result = LCDiagnosticsReplace(result,
        @"(\"[^\"]*(?:token|api[_-]?key|secret|password|passwd|udid|"
        @"unlock|credential)[^\"]*\"\\s*:\\s*\")[^\"]*(\")",
        @"$1***$2");
    // key=value / key: value assignments. Bare "code" is excluded so
    // "error code: 404" stays readable; unlock/verification codes
    // and query-style code= are covered separately.
    result = LCDiagnosticsReplace(result,
        @"\\b(token|api[_-]?key|apikey|secret|password|passwd|pwd|udid|"
        @"(?:unlock|verification)[_\\- ]?code|credential|"
        @"private[_-]?key|access[_-]?key)(\\s*[:=]\\s*\"?)[^\\s\"',;&]+",
        @"$1$2***");
    result = LCDiagnosticsReplace(result,
        @"([?&](?:udid|code|token|key|secret|password|auth)=)[^&\\s]+",
        @"$1***");
    // Known token shapes (GitHub, OpenAI-style, Slack, AWS, Google).
    result = LCDiagnosticsReplace(result,
        @"\\bgh[pousr]_[A-Za-z0-9]{20,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bgithub_pat_[A-Za-z0-9_]{20,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bAKIA[0-9A-Z]{16}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bAIza[0-9A-Za-z_-]{20,}\\b", @"***");
    // JWTs.
    result = LCDiagnosticsReplace(result,
        @"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\."
        @"[A-Za-z0-9_-]{8,}\\b",
        @"***");
    // UDIDs: modern grouped form, then legacy 40-hex (a SHA-1 in a
    // log line is redacted too — conservative, hashes of payloads
    // are 64-hex SHA-256 and stay).
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{40}\\b", @"***");
    // UUIDs (container / install identifiers).
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-"
        @"[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\b",
        @"<uuid>");
    // E-mail addresses.
    result = LCDiagnosticsReplace(result,
        @"\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b",
        @"<email>");
    return result;
}

NSString *LCUpdaterDiagnosticsScrubbedText(NSString *text) {
    return LCUpdaterDiagnosticsScrubbedTextWithSecrets(text, nil);
}

/// YES when a dictionary key names a credential. Checked at every
/// depth of the settings tree, whitelist or not.
static BOOL LCDiagnosticsKeyLooksSecret(NSString *key) {
    NSString *lower = key.lowercaseString;
    for (NSString *needle in @[@"token", @"apikey", @"api_key",
                               @"api-key", @"secret", @"password",
                               @"passwd", @"udid", @"unlockcode",
                               @"unlock_code", @"credential",
                               @"authorization", @"privatekey",
                               @"private_key"]) {
        if ([lower containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

static id LCDiagnosticsSanitizedValue(id value, NSUInteger depth) {
    if (depth > 6) {
        return nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        return LCUpdaterDiagnosticsScrubbedText(value);
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return isfinite([value doubleValue]) ? value : nil;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            if (items.count >= 500) {
                break;
            }
            id sanitized = LCDiagnosticsSanitizedValue(item, depth + 1);
            if (sanitized) {
                [items addObject:sanitized];
            }
        }
        return items;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *entries = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)value) {
            if (![key isKindOfClass:[NSString class]] ||
                LCDiagnosticsKeyLooksSecret(key)) {
                continue;
            }
            id sanitized = LCDiagnosticsSanitizedValue(
                ((NSDictionary *)value)[key], depth + 1);
            if (sanitized) {
                entries[key] = sanitized;
            }
        }
        return entries;
    }
    return nil;
}

NSDictionary<NSString *, id> *LCUpdaterDiagnosticsSanitizedSettings(
        NSDictionary<NSString *, id> *values,
        NSDictionary<NSString *, Class> *whitelist) {
    NSMutableDictionary<NSString *, id> *result =
        [NSMutableDictionary dictionary];
    if (![values isKindOfClass:[NSDictionary class]] ||
        ![whitelist isKindOfClass:[NSDictionary class]]) {
        return result;
    }
    for (NSString *key in whitelist) {
        if (LCDiagnosticsKeyLooksSecret(key)) {
            continue;
        }
        id value = values[key];
        Class expected = whitelist[key];
        if (!value || ![value isKindOfClass:expected]) {
            continue;
        }
        id sanitized = LCDiagnosticsSanitizedValue(value, 0);
        if (sanitized) {
            result[key] = sanitized;
        }
    }
    return result;
}

static NSString *LCDiagnosticsInfoString(NSDictionary *info,
                                         NSString *key) {
    id value = info[key];
    return [value isKindOfClass:[NSString class]] && [value length]
        ? value : nil;
}

NSString *LCUpdaterDiagnosticsBundleText(NSDictionary<NSString *, id> *info) {
    NSDictionary *safeInfo =
        [info isKindOfClass:[NSDictionary class]] ? info : @{};
    NSArray<NSString *> *secrets =
        [safeInfo[@"secrets"] isKindOfClass:[NSArray class]]
            ? safeInfo[@"secrets"] : nil;
    NSMutableString *bundle = [NSMutableString string];
    [bundle appendString:@"LCAppUpdater Diagnostics\n"];
    [bundle appendString:@"========================\n"];
    [bundle appendFormat:@"Plugin version: %@\n",
        LCDiagnosticsInfoString(safeInfo, @"pluginVersion") ?: @"unknown"];
    NSString *exportedAt = LCDiagnosticsInfoString(safeInfo, @"exportedAt");
    if (exportedAt) {
        [bundle appendFormat:@"Exported: %@\n", exportedAt];
    }
    NSString *ios = LCDiagnosticsInfoString(safeInfo, @"iosVersion");
    NSString *model = LCDiagnosticsInfoString(safeInfo, @"deviceModel");
    if (ios || model) {
        [bundle appendFormat:@"iOS: %@%@\n", ios ?: @"unknown",
            model ? [NSString stringWithFormat:@" (%@)", model] : @""];
    }
    NSString *hostVersion = LCDiagnosticsInfoString(safeInfo, @"hostVersion");
    NSString *hostBuild = LCDiagnosticsInfoString(safeInfo, @"hostBuild");
    NSString *hostBundle =
        LCDiagnosticsInfoString(safeInfo, @"hostBundleIdentifier");
    if (hostVersion || hostBundle) {
        [bundle appendFormat:@"Host app: %@%@%@\n",
            hostBundle ?: @"unknown",
            hostVersion
                ? [NSString stringWithFormat:@" %@", hostVersion] : @"",
            hostBuild
                ? [NSString stringWithFormat:@" (%@)", hostBuild] : @""];
    }

    [bundle appendString:@"\nCounts\n------\n"];
    NSDictionary *counts =
        [safeInfo[@"counts"] isKindOfClass:[NSDictionary class]]
            ? safeInfo[@"counts"] : @{};
    NSArray<NSArray<NSString *> *> *countRows = @[
        @[@"sources", @"Sources"],
        @[@"jsonSources", @"JSON sources"],
        @[@"gitHubSources", @"GitHub sources"],
        @[@"installedApps", @"Installed apps"],
        @[@"tweaks", @"Tweaks"],
        @[@"downloads", @"Downloads"],
        @[@"archivedIPAs", @"Archived IPAs"],
    ];
    BOOL anyCount = NO;
    for (NSArray<NSString *> *row in countRows) {
        id value = counts[row[0]];
        if ([value isKindOfClass:[NSNumber class]]) {
            [bundle appendFormat:@"%@: %@\n", row[1], value];
            anyCount = YES;
        }
    }
    if (!anyCount) {
        [bundle appendString:@"(unavailable)\n"];
    }

    [bundle appendString:@"\nSources (hosts only; GitHub owner/repo)\n"
                          "---------------------------------------\n"];
    NSArray *sources =
        [safeInfo[@"sources"] isKindOfClass:[NSArray class]]
            ? safeInfo[@"sources"] : @[];
    NSUInteger shown = 0;
    for (id entry in sources) {
        if (shown >= 200) {
            [bundle appendFormat:@"… and %lu more\n",
                (unsigned long)(sources.count - shown)];
            break;
        }
        if (![entry isKindOfClass:[NSString class]] ||
            ![entry length]) {
            continue;
        }
        NSString *line = [entry containsString:@"://"]
            ? LCUpdaterDiagnosticsRedactedURLString(entry)
            : LCUpdaterDiagnosticsScrubbedText(entry);
        [bundle appendFormat:@"- %@\n", line];
        shown++;
    }
    if (!shown) {
        [bundle appendString:@"(none)\n"];
    }

    [bundle appendString:@"\nSettings (whitelisted, sanitized)\n"
                          "---------------------------------\n"];
    NSDictionary *settings =
        [safeInfo[@"settings"] isKindOfClass:[NSDictionary class]]
            ? safeInfo[@"settings"] : @{};
    // Sanitize again here: the caller filtered by whitelist, this
    // pass drops credential-looking keys and scrubs values even if
    // a future caller forgets.
    NSMutableDictionary *sanitized = [NSMutableDictionary dictionary];
    for (NSString *key in settings) {
        if (LCDiagnosticsKeyLooksSecret(key)) {
            continue;
        }
        id value = LCDiagnosticsSanitizedValue(settings[key], 0);
        if (value) {
            sanitized[key] = value;
        }
    }
    NSData *json = sanitized.count
        ? [NSJSONSerialization dataWithJSONObject:sanitized
                                          options:NSJSONWritingPrettyPrinted |
                                                  NSJSONWritingSortedKeys
                                            error:nil]
        : nil;
    NSString *jsonText = json
        ? [[NSString alloc] initWithData:json
                                encoding:NSUTF8StringEncoding]
        : nil;
    [bundle appendString:jsonText.length ? jsonText : @"{}"];
    [bundle appendString:@"\n"];

    NSString *log = LCDiagnosticsInfoString(safeInfo, @"log") ?: @"";
    NSArray<NSString *> *lines =
        [log componentsSeparatedByString:@"\n"];
    // A trailing newline yields a final empty component; drop it so
    // the line count matches what the reader sees.
    if (lines.count && ![(NSString *)lines.lastObject length]) {
        lines = [lines subarrayWithRange:NSMakeRange(0, lines.count - 1)];
    }
    NSUInteger totalLines = lines.count;
    if (totalLines > LCUpdaterDiagnosticsLogLineLimit) {
        lines = [lines subarrayWithRange:
            NSMakeRange(totalLines - LCUpdaterDiagnosticsLogLineLimit,
                        LCUpdaterDiagnosticsLogLineLimit)];
    }
    [bundle appendFormat:
        @"\nRecent log (last %lu of %lu lines, scrubbed)\n"
        @"--------------------------------------------\n",
        (unsigned long)lines.count, (unsigned long)totalLines];
    [bundle appendString:lines.count
        ? [lines componentsJoinedByString:@"\n"]
        : @"(log is empty)"];
    [bundle appendString:@"\n"];

    // Final pass over the whole bundle with the exact secrets: no
    // section (counts, sources, settings, log) can bypass redaction.
    return LCUpdaterDiagnosticsScrubbedTextWithSecrets(bundle, secrets);
}
