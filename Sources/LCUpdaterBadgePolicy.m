// LCAppUpdater — badge aggregation policy. See the header.

#import "LCUpdaterBadgePolicy.h"

@implementation LCUpdaterBadgePolicyEntry
@end

BOOL LCUpdaterBadgeEntryIsStale(LCUpdaterBadgePolicyEntry *entry) {
    if (!entry.currentFingerprint) {
        return YES;
    }
    return entry.resultFingerprint.length &&
        ![entry.resultFingerprint isEqualToString:entry.currentFingerprint];
}

BOOL LCUpdaterBadgeKeyIsSelfPlugin(NSString *relativePath,
                                   NSString *ownRelativePath) {
    if (ownRelativePath.length) {
        return [relativePath isEqualToString:ownRelativePath] ||
            [relativePath isEqualToString:
                [ownRelativePath stringByAppendingString:@".disabled"]];
    }
    if ([relativePath containsString:@"/"]) {
        return NO;
    }
    NSString *base = relativePath.lowercaseString;
    return [base isEqualToString:@"lcappupdater.dylib"] ||
        [base isEqualToString:@"lcappupdater.dylib.disabled"];
}

/// Percent-decoded, lowercased path components of a source URL.
/// Parsing host + path (instead of substring-matching the raw
/// string) is what closes the spellings that used to bypass
/// the self-plugin exclusion: an explicit port
/// (github.com:443/…), percent-encoded owner/repo
/// (%52ainHuih/…), a trailing-dot host (github.com./… is the
/// same DNS name), and the raw/jsDelivr mirrors of the repo.
/// A schemeless "github.com/owner/repo" still parses.
static NSArray<NSString *> *LCUpdaterDecodedPathComponents(
    NSString *urlString, NSString **outHost) {
    NSString *text = [urlString
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return @[];
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!url.host.length && ![text containsString:@"://"]) {
        url = [NSURL URLWithString:
            [@"https://" stringByAppendingString:text]];
    }
    if (outHost) {
        NSString *host = url.host.lowercaseString ?: @"";
        // A trailing dot is the DNS root label: github.com.
        // resolves exactly like github.com, so it must not
        // slip past the host comparisons below.
        while ([host hasSuffix:@"."]) {
            host = [host substringToIndex:host.length - 1];
        }
        *outHost = host;
    }
    NSString *path = url.path ?: @"";
    NSString *decoded =
        [path stringByRemovingPercentEncoding] ?: path;
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in
         [decoded componentsSeparatedByString:@"/"]) {
        if (component.length) {
            [components addObject:component.lowercaseString];
        }
    }
    return components;
}

/// Repo path component, normalized: a jsDelivr "@version"
/// suffix and a ".git" suffix are not part of the repo name;
/// anything else (LCAppUpdater2, LCAppUpdater.json) is a
/// different repo and must not match.
static NSString *LCUpdaterNormalizedRepoComponent(
    NSString *component) {
    NSString *repo = component ?: @"";
    NSRange at = [repo rangeOfString:@"@"];
    if (at.location != NSNotFound) {
        repo = [repo substringToIndex:at.location];
    }
    if ([repo hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    return repo;
}

static BOOL LCUpdaterComponentsNameSelfRepo(
    NSArray<NSString *> *components, NSUInteger ownerIndex) {
    if (components.count <= ownerIndex + 1) {
        return NO;
    }
    return [components[ownerIndex]
               isEqualToString:@"rainhuih"] &&
        [LCUpdaterNormalizedRepoComponent(
             components[ownerIndex + 1])
            isEqualToString:@"lcappupdater"];
}

BOOL LCUpdaterAppMatchIsSelfPlugin(NSString *gitHubFullName,
                                   NSString *sourceURLString) {
    NSString *repo = [gitHubFullName stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if ([repo isEqualToString:@"rainhuih/lcappupdater"] ||
        [repo isEqualToString:@"rainhuih/lcappupdater.git"]) {
        return YES;
    }
    NSString *host = nil;
    NSArray<NSString *> *components =
        LCUpdaterDecodedPathComponents(sourceURLString, &host);
    if (!host.length || components.count < 2) {
        return NO;
    }
    if ([host isEqualToString:@"github.com"] ||
        [host isEqualToString:@"www.github.com"] ||
        [host isEqualToString:@"raw.githubusercontent.com"] ||
        [host isEqualToString:@"raw.github.com"] ||
        [host isEqualToString:@"codeload.github.com"]) {
        // /<owner>/<repo>/…
        return LCUpdaterComponentsNameSelfRepo(components, 0);
    }
    if ([host isEqualToString:@"api.github.com"]) {
        // /repos/<owner>/<repo>/…
        return [components[0] isEqualToString:@"repos"] &&
            LCUpdaterComponentsNameSelfRepo(components, 1);
    }
    if ([host isEqualToString:@"cdn.jsdelivr.net"] ||
        [host hasSuffix:@".jsdelivr.net"]) {
        // /gh/<owner>/<repo>@<version>/…
        return [components[0] isEqualToString:@"gh"] &&
            LCUpdaterComponentsNameSelfRepo(components, 1);
    }
    return NO;
}

@implementation LCUpdaterSourceIdentity
+ (instancetype)identityWithGitHubFullName:(NSString *)gitHubFullName
                         sourceURLString:(NSString *)sourceURLString {
    LCUpdaterSourceIdentity *identity =
        [[LCUpdaterSourceIdentity alloc] init];
    identity.gitHubFullName = gitHubFullName;
    identity.sourceURLString = sourceURLString;
    return identity;
}
@end

BOOL LCUpdaterAnySourceIdentityIsSelfPlugin(
    NSArray<LCUpdaterSourceIdentity *> *identities) {
    for (id entry in identities ?: @[]) {
        if (![entry isKindOfClass:[LCUpdaterSourceIdentity class]]) {
            continue;
        }
        LCUpdaterSourceIdentity *identity =
            (LCUpdaterSourceIdentity *)entry;
        if (LCUpdaterAppMatchIsSelfPlugin(identity.gitHubFullName,
                                          identity.sourceURLString)) {
            return YES;
        }
    }
    return NO;
}

NSUInteger LCUpdaterBadgeTweakUpdateCount(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries,
    NSString *ownRelativePath) {
    NSUInteger count = 0;
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (!entry.available || entry.disabled ||
            LCUpdaterBadgeKeyIsSelfPlugin(entry.relativePath, ownRelativePath) ||
            LCUpdaterBadgeEntryIsStale(entry)) {
            continue;
        }
        count++;
    }
    return count;
}

NSArray<NSString *> *LCUpdaterBadgeStaleKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

NSArray<NSString *> *LCUpdaterBadgeMergeStoreKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *freshEntries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in freshEntries) {
        if (!LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

BOOL LCUpdaterBadgeShouldNotifyAfterPrune(NSArray<NSString *> *staleKeys) {
    return staleKeys.count > 0;
}

NSString *LCUpdaterTweakPathByStrippingDisabled(NSString *relativePath) {
    NSString *path = relativePath ?: @"";
    if ([path.lowercaseString hasSuffix:@".disabled"]) {
        path = [path substringToIndex:path.length - @".disabled".length];
    }
    return path;
}

NSString *LCUpdaterTweakUpdateIdentifier(NSString *relativePath,
                                         NSString *version,
                                         NSString *sha256) {
    NSString *path =
        LCUpdaterTweakPathByStrippingDisabled(relativePath);
    NSString *trimmedVersion = [(version ?: @"")
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *trimmedSHA = [[(sha256 ?: @"")
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        lowercaseString];
    NSArray<NSString *> *components =
        @[path, trimmedVersion, trimmedSHA];
    NSCharacterSet *special = [NSCharacterSet
        characterSetWithCharactersInString:@"%|\n\r"];
    BOOL escape = NO;
    for (NSString *component in components) {
        if ([component rangeOfCharacterFromSet:special].location !=
            NSNotFound) {
            escape = YES;
            break;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in components) {
        NSString *part = component;
        if (escape) {
            part = [part stringByReplacingOccurrencesOfString:@"%"
                                                   withString:@"%25"];
            part = [part stringByReplacingOccurrencesOfString:@"|"
                                                   withString:@"%7C"];
            part = [part stringByReplacingOccurrencesOfString:@"\n"
                                                   withString:@"%0A"];
            part = [part stringByReplacingOccurrencesOfString:@"\r"
                                                   withString:@"%0D"];
        }
        [parts addObject:part];
    }
    return [NSString stringWithFormat:@"tweak:%@",
        [parts componentsJoinedByString:@"|"]];
}
