// LCAppUpdater — pure policy for clipboard source import/export,
// batch auto-link classification, and update-notification dedupe.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterVersionOrder.h"

NSString * const LCUpdaterSourceEntryKindKey = @"kind";
NSString * const LCUpdaterSourceEntryValueKey = @"value";
NSString * const LCUpdaterSourceEntryKeyKey = @"key";
NSString * const LCUpdaterSourceEntryKindJSON = @"json";
NSString * const LCUpdaterSourceEntryKindGitHub = @"github";
NSString * const LCUpdaterRecommendedSourceNameKey = @"name";
NSString * const LCUpdaterRecommendedSourceURLKey = @"url";

NSArray<NSDictionary<NSString *, NSString *> *> *
LCUpdaterRecommendedSources(void) {
    static NSArray<NSDictionary<NSString *, NSString *> *> *sources;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sources = @[
            @{
                LCUpdaterRecommendedSourceNameKey: @"SideStore Community",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://community-apps.sidestore.io/sidecommunity.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"AltGallery",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"CyPwn",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://ipa.cypwn.xyz/cypwn.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"Quantum Source++",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://quarksources.github.io/quantumsource++.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"WuXu",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://wuxu1.github.io/wuxu-complete-plus.json",
            },
        ];
    });
    return sources;
}

@implementation LCUpdaterSourceListParseResult
@end

@implementation LCUpdaterSourceListClassification
@end

@implementation LCUpdaterAutoLinkPlan
@end

static NSString *LCBatchTrimmed(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/// owner: alphanumerics and single inner hyphens; repo: alphanumerics
/// plus . _ - (never "." / ".."). Mirrors GitHub's own rules closely
/// enough that a typo'd line counts invalid instead of being added.
static BOOL LCBatchValidOwner(NSString *owner) {
    if (owner.length == 0 || owner.length > 39) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"];
    if ([owner rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) {
        return NO;
    }
    return ![owner hasPrefix:@"-"] && ![owner hasSuffix:@"-"] &&
        [owner rangeOfString:@"--"].location == NSNotFound;
}

static BOOL LCBatchValidRepo(NSString *repo) {
    if (repo.length == 0 || repo.length > 100 ||
        [repo isEqualToString:@"."] || [repo isEqualToString:@".."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [repo rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound;
}

static NSDictionary<NSString *, NSString *> *LCBatchGitHubEntry(
    NSString *owner, NSString *repo) {
    if ([repo.lowercaseString hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    if (!LCBatchValidOwner(owner) || !LCBatchValidRepo(repo)) {
        return nil;
    }
    NSString *value = [NSString stringWithFormat:@"%@/%@", owner, repo];
    return @{
        LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindGitHub,
        LCUpdaterSourceEntryValueKey: value,
        LCUpdaterSourceEntryKeyKey:
            [@"github:" stringByAppendingString:value.lowercaseString],
    };
}

/// Percent-encoding normalization for dedupe keys: decode triplets
/// that name a character allowed literally in the component
/// (unreserved everywhere; path sub-delims/":"/"@" in paths, so
/// quantumsource%2B%2B.json keys the same as quantumsource++.json)
/// and uppercase the hex of the rest. Reserved triplets (%2F, %3F,
/// %26 in a query, …) stay encoded, so distinct URLs stay distinct.
static NSString *LCBatchNormalizedPercentEncoding(NSString *text,
                                                  BOOL decodePathChars) {
    if (![text containsString:@"%"]) {
        return text ?: @"";
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    NSUInteger i = 0;
    while (i < text.length) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '%' && i + 2 < text.length) {
            NSString *hex = [text substringWithRange:NSMakeRange(i + 1, 2)];
            NSScanner *scanner = [NSScanner scannerWithString:hex];
            unsigned int value = 0;
            if ([scanner scanHexInt:&value] && scanner.atEnd && value < 128) {
                char decoded = (char)value;
                BOOL unreserved =
                    (decoded >= 'A' && decoded <= 'Z') ||
                    (decoded >= 'a' && decoded <= 'z') ||
                    (decoded >= '0' && decoded <= '9') ||
                    decoded == '-' || decoded == '.' ||
                    decoded == '_' || decoded == '~';
                BOOL pathChar = decodePathChars &&
                    [@"!$&'()*+,;=:@" containsString:
                        [NSString stringWithFormat:@"%c", decoded]];
                if (unreserved || pathChar) {
                    [out appendFormat:@"%c", decoded];
                } else {
                    [out appendFormat:@"%%%02X", value];
                }
                i += 3;
                continue;
            }
        }
        [out appendFormat:@"%C", ch];
        i++;
    }
    return out;
}

static NSDictionary<NSString *, NSString *> *LCBatchJSONEntry(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (!([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) ||
        url.host.length == 0) {
        return nil;
    }
    // Dedupe key: scheme/host lowercased, default port dropped,
    // trailing path slash ignored, percent-encoding normalized
    // (%2B%2B == ++); path/query otherwise exact so two tokenized
    // URLs stay distinct.
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    components.scheme = scheme;
    components.host = url.host.lowercaseString;
    components.percentEncodedPath = LCBatchNormalizedPercentEncoding(
        components.percentEncodedPath ?: @"", YES);
    if (components.percentEncodedQuery) {
        components.percentEncodedQuery = LCBatchNormalizedPercentEncoding(
            components.percentEncodedQuery, NO);
    }
    if (([scheme isEqualToString:@"http"] && components.port.integerValue == 80) ||
        ([scheme isEqualToString:@"https"] && components.port.integerValue == 443)) {
        components.port = nil;
    }
    components.fragment = nil;
    NSString *key = components.string ?: url.absoluteString;
    while (key.length > 1 && [key hasSuffix:@"/"] &&
           ![key hasSuffix:@"://"]) {
        key = [key substringToIndex:key.length - 1];
    }
    return @{
        LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindJSON,
        LCUpdaterSourceEntryValueKey: url.absoluteString,
        LCUpdaterSourceEntryKeyKey: [@"json:" stringByAppendingString:key],
    };
}

NSDictionary<NSString *, NSString *> *LCUpdaterSourceEntryFromString(
    NSString *candidate) {
    NSString *text = LCBatchTrimmed(candidate);
    // Strip list decoration a pasted list may carry.
    while ([text hasPrefix:@"- "] || [text hasPrefix:@"* "] ||
           [text hasPrefix:@"• "]) {
        text = LCBatchTrimmed([text substringFromIndex:2]);
    }
    if (text.length >= 2 &&
        (([text hasPrefix:@"\""] && [text hasSuffix:@"\""]) ||
         ([text hasPrefix:@"'"] && [text hasSuffix:@"'"]) ||
         ([text hasPrefix:@"<"] && [text hasSuffix:@">"]))) {
        text = LCBatchTrimmed([text substringWithRange:
            NSMakeRange(1, text.length - 2)]);
    }
    while ([text hasSuffix:@","] || [text hasSuffix:@";"]) {
        text = LCBatchTrimmed([text substringToIndex:text.length - 1]);
    }
    if (text.length == 0 || [text rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:text];
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        NSString *host = url.host.lowercaseString;
        if ([host isEqualToString:@"github.com"] ||
            [host isEqualToString:@"www.github.com"]) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
                if (part.length) {
                    [parts addObject:part];
                }
            }
            // Only a bare repo URL is a GitHub source; deeper paths
            // (releases, blob, …) are not silently truncated.
            if (parts.count != 2) {
                return nil;
            }
            return LCBatchGitHubEntry(parts[0], parts[1]);
        }
        return LCBatchJSONEntry(url);
    }
    if (scheme.length) {
        return nil; // ftp:, file:, altstore:, … are not batch sources
    }
    NSString *path = text;
    if ([path.lowercaseString hasPrefix:@"github.com/"]) {
        path = [path substringFromIndex:@"github.com/".length];
    } else if ([path.lowercaseString hasPrefix:@"www.github.com/"]) {
        path = [path substringFromIndex:@"www.github.com/".length];
    }
    while ([path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    if (parts.count != 2) {
        return nil;
    }
    return LCBatchGitHubEntry(parts[0], parts[1]);
}

NSString *LCUpdaterSourceEntryKey(NSString *kind, NSString *value) {
    NSDictionary<NSString *, NSString *> *entry =
        LCUpdaterSourceEntryFromString(value);
    if (!entry || ![entry[LCUpdaterSourceEntryKindKey] isEqualToString:kind]) {
        return nil;
    }
    return entry[LCUpdaterSourceEntryKeyKey];
}

static void LCBatchCollectJSONValue(id value,
                                    NSMutableArray *entries,
                                    NSUInteger *invalidCount);

static void LCBatchCollectJSONString(NSString *text,
                                     NSMutableArray *entries,
                                     NSUInteger *invalidCount) {
    NSDictionary *entry = LCUpdaterSourceEntryFromString(text);
    if (entry) {
        [entries addObject:entry];
    } else if (LCBatchTrimmed(text).length) {
        (*invalidCount)++;
    }
}

static void LCBatchCollectJSONDictionary(NSDictionary *dict,
                                         NSMutableArray *entries,
                                         NSUInteger *invalidCount) {
    // Container shapes first: {sources: [...]}, this plugin's config
    // backup {preferences: {LCAltStoreSourceURLs: [...],
    // LCAppUpdaterGitHubRepos: [{owner, repo}, …]}}, etc.
    NSArray<NSString *> *containerKeys = @[
        @"sources", @"items", @"urls", @"jsonSources", @"gitHubRepos",
        @"githubRepos", @"repos", @"LCAltStoreSourceURLs",
        @"LCAppUpdaterGitHubRepos",
    ];
    BOOL sawContainer = NO;
    for (NSString *key in containerKeys) {
        id value = dict[key];
        if ([value isKindOfClass:[NSArray class]]) {
            sawContainer = YES;
            for (id item in (NSArray *)value) {
                LCBatchCollectJSONValue(item, entries, invalidCount);
            }
        }
    }
    if ([dict[@"preferences"] isKindOfClass:[NSDictionary class]]) {
        sawContainer = YES;
        LCBatchCollectJSONDictionary(dict[@"preferences"], entries, invalidCount);
    }
    if (sawContainer) {
        return;
    }
    // {owner, repo} must win over the single-entry "repo" key below:
    // that is this plugin's own stored GitHub-repo shape, and reading
    // the bare repo name alone would count it invalid.
    id owner = dict[@"owner"];
    id repo = dict[@"repo"] ?: dict[@"name"];
    if ([owner isKindOfClass:[NSString class]] &&
        [repo isKindOfClass:[NSString class]] &&
        LCBatchTrimmed(owner).length && LCBatchTrimmed(repo).length) {
        LCBatchCollectJSONString(
            [NSString stringWithFormat:@"%@/%@", LCBatchTrimmed(owner),
                                       LCBatchTrimmed(repo)],
            entries, invalidCount);
        return;
    }
    // Single-entry object shapes.
    for (NSString *key in @[@"url", @"sourceURL", @"sourceUrl", @"link",
                            @"href", @"repo", @"fullName", @"full_name",
                            @"github", @"source"]) {
        id value = dict[key];
        if ([value isKindOfClass:[NSString class]] &&
            LCBatchTrimmed(value).length) {
            LCBatchCollectJSONString(value, entries, invalidCount);
            return;
        }
    }
    (*invalidCount)++;
}

static void LCBatchCollectJSONValue(id value,
                                    NSMutableArray *entries,
                                    NSUInteger *invalidCount) {
    if ([value isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)value) {
            LCBatchCollectJSONValue(item, entries, invalidCount);
        }
    } else if ([value isKindOfClass:[NSString class]]) {
        LCBatchCollectJSONString(value, entries, invalidCount);
    } else if ([value isKindOfClass:[NSDictionary class]]) {
        LCBatchCollectJSONDictionary(value, entries, invalidCount);
    } else if (value && ![value isKindOfClass:[NSNull class]]) {
        (*invalidCount)++;
    }
}

LCUpdaterSourceListParseResult *LCUpdaterParseSourceListText(NSString *text) {
    LCUpdaterSourceListParseResult *result =
        [[LCUpdaterSourceListParseResult alloc] init];
    NSMutableArray *entries = [NSMutableArray array];
    NSUInteger invalid = 0;
    NSString *trimmed = LCBatchTrimmed(text);
    if (trimmed.length == 0) {
        result.entries = @[];
        result.invalidCount = 0;
        return result;
    }
    if ([trimmed hasPrefix:@"["] || [trimmed hasPrefix:@"{"]) {
        id json = [NSJSONSerialization JSONObjectWithData:
            [trimmed dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:nil];
        if ([json isKindOfClass:[NSArray class]] ||
            [json isKindOfClass:[NSDictionary class]]) {
            LCBatchCollectJSONValue(json, entries, &invalid);
            result.entries = entries;
            result.invalidCount = invalid;
            return result;
        }
        // Not actually JSON: fall through to plain-token parsing so a
        // pasted fragment still yields its valid lines.
    }
    // Line-based so #-comments (whole-line and trailing) and list
    // decoration ("- https://…") are dropped as units instead of
    // their words counting as invalid entries.
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:
        @" \t,;"];
    for (NSString *rawLine in [trimmed componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *line = LCBatchTrimmed(rawLine);
        if (line.length == 0 || [line hasPrefix:@"#"]) {
            continue;
        }
        for (NSString *token in
                 [line componentsSeparatedByCharactersInSet:separators]) {
            NSString *item = LCBatchTrimmed(token);
            if (item.length == 0) {
                continue;
            }
            if ([item hasPrefix:@"#"]) {
                break; // trailing comment: rest of the line is prose
            }
            if ([item isEqualToString:@"-"] || [item isEqualToString:@"*"] ||
                [item isEqualToString:@"•"]) {
                continue; // list bullet, entry follows as next token
            }
            LCBatchCollectJSONString(item, entries, &invalid);
        }
    }
    result.entries = entries;
    result.invalidCount = invalid;
    return result;
}

LCUpdaterSourceListClassification *LCUpdaterClassifySourceEntries(
    NSArray<NSDictionary<NSString *, NSString *> *> *entries,
    NSSet<NSString *> *existingKeys) {
    LCUpdaterSourceListClassification *result =
        [[LCUpdaterSourceListClassification alloc] init];
    NSMutableArray *fresh = [NSMutableArray array];
    NSMutableSet<NSString *> *seen =
        [NSMutableSet setWithSet:existingKeys ?: [NSSet set]];
    NSUInteger duplicates = 0;
    for (NSDictionary *entry in entries ?: @[]) {
        NSString *key = entry[LCUpdaterSourceEntryKeyKey];
        if (!key.length || [seen containsObject:key]) {
            duplicates++;
            continue;
        }
        [seen addObject:key];
        [fresh addObject:entry];
    }
    result.addedEntries = fresh;
    result.duplicateCount = duplicates;
    return result;
}

NSString *LCUpdaterSourceListExportText(NSArray<NSString *> *jsonSourceURLs,
                                        NSArray<NSString *> *gitHubFullNames) {
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSString *url in jsonSourceURLs ?: @[]) {
        if ([url isKindOfClass:[NSString class]] && LCBatchTrimmed(url).length) {
            [values addObject:LCBatchTrimmed(url)];
        }
    }
    for (NSString *fullName in gitHubFullNames ?: @[]) {
        if ([fullName isKindOfClass:[NSString class]] &&
            LCBatchTrimmed(fullName).length) {
            [values addObject:LCBatchTrimmed(fullName)];
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:values
        options:NSJSONWritingPrettyPrinted error:nil];
    NSString *text = data
        ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        : nil;
    return text ?: [values componentsJoinedByString:@"\n"];
}

LCUpdaterAutoLinkPlan *LCUpdaterPlanAutoLinks(
    NSArray<NSString *> *unmatchedBundleIdentifiers,
    NSArray<NSDictionary *> *candidates,
    NSSet<NSString *> *alreadyLinkedBundleIdentifiers) {
    LCUpdaterAutoLinkPlan *plan = [[LCUpdaterAutoLinkPlan alloc] init];
    NSMutableSet<NSString *> *linked = [NSMutableSet set];
    for (NSString *bundleID in alreadyLinkedBundleIdentifiers ?: [NSSet set]) {
        if ([bundleID isKindOfClass:[NSString class]] && bundleID.length) {
            [linked addObject:bundleID.lowercaseString];
        }
    }
    // bundleID (lowercase) -> {candidateKey -> binding}
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byBundle =
        [NSMutableDictionary dictionary];
    for (NSDictionary *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *bundleID = candidate[@"bundleID"];
        NSString *key = candidate[@"key"];
        id binding = candidate[@"binding"];
        if (![bundleID isKindOfClass:[NSString class]] || !bundleID.length ||
            ![key isKindOfClass:[NSString class]] || !key.length ||
            ![binding isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *lower = bundleID.lowercaseString;
        NSMutableDictionary *distinct = byBundle[lower];
        if (!distinct) {
            distinct = [NSMutableDictionary dictionary];
            byBundle[lower] = distinct;
        }
        if (!distinct[key]) {
            distinct[key] = binding;
        }
    }
    NSMutableArray *links = [NSMutableArray array];
    NSMutableSet<NSString *> *counted = [NSMutableSet set];
    for (NSString *bundleID in unmatchedBundleIdentifiers ?: @[]) {
        if (![bundleID isKindOfClass:[NSString class]] || !bundleID.length) {
            continue;
        }
        NSString *lower = bundleID.lowercaseString;
        if ([counted containsObject:lower]) {
            continue; // same app listed twice counts once
        }
        [counted addObject:lower];
        if ([linked containsObject:lower]) {
            plan.alreadyLinkedCount++;
            continue;
        }
        NSDictionary *distinct = byBundle[lower];
        if (distinct.count == 0) {
            plan.noMatchCount++;
        } else if (distinct.count > 1) {
            plan.ambiguousCount++;
        } else {
            [links addObject:@{
                @"bundleID": bundleID,
                @"binding": distinct.allValues.firstObject,
            }];
        }
    }
    plan.links = links;
    return plan;
}

BOOL LCUpdaterVersionIsIgnored(NSString *ignoredVersion,
                               NSString *ignoredBuildVersion,
                               NSString *targetVersion,
                               NSString *targetBuildVersion) {
    if (!ignoredVersion.length || !targetVersion.length) {
        return NO;
    }
    if (LCUpdaterVersionsAreComparable(ignoredVersion, targetVersion)) {
        return LCUpdaterVersionCompare(targetVersion, targetBuildVersion,
                                       ignoredVersion, ignoredBuildVersion)
            != NSOrderedDescending;
    }
    if ([targetVersion caseInsensitiveCompare:ignoredVersion] != NSOrderedSame) {
        return NO;
    }
    if (!ignoredBuildVersion.length && !targetBuildVersion.length) {
        return YES;
    }
    return [targetBuildVersion ?: @"" caseInsensitiveCompare:
        ignoredBuildVersion ?: @""] == NSOrderedSame;
}

NSString *LCUpdaterUpdateSetFingerprint(NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    for (NSString *identifier in identifiers ?: @[]) {
        if ([identifier isKindOfClass:[NSString class]] && identifier.length) {
            [unique addObject:identifier];
        }
    }
    NSArray<NSString *> *sorted =
        [unique.allObjects sortedArrayUsingSelector:@selector(compare:)];
    return [sorted componentsJoinedByString:@"\n"];
}

BOOL LCUpdaterShouldNotifyUpdateSet(BOOL enabled,
                                    NSArray<NSString *> *identifiers,
                                    NSString *lastNotifiedFingerprint) {
    if (!enabled) {
        return NO;
    }
    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(identifiers);
    if (fingerprint.length == 0) {
        return NO;
    }
    return ![fingerprint isEqualToString:lastNotifiedFingerprint ?: @""];
}
