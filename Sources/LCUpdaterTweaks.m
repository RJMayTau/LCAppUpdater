// LCAppUpdater — Tweaks takeover: scan, enable/disable, delete, rename,
// sign, update sources, check/install updates, import.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTweaks.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterDeb.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterService.h"
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <objc/message.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterTweakSourcesDefaultsKey = @"LCAppUpdaterTweakSources";
NSString * const LCUpdaterTweakUpdatesDidChangeNotification = @"LCUpdaterTweakUpdatesDidChange";

typedef id (*LCTweakIdImp)(id, SEL);
typedef id (*LCTweakSignFilesImp)(id, SEL, NSArray *, void (^)(BOOL, NSError *));

static NSError *LCTweakError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.Tweaks" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"Unknown Error")}];
}

// ---------------------------------------------------------------------------
// rpath patch (best-effort)
// ---------------------------------------------------------------------------
// Signatures verified against LiveContainer's LCMachOUtils.h:
//   NSString *LCParseMachO(const char *path, bool readOnly,
//                          LCParseMachOCallback callback);
//   void LCPatchAddRPath(const char *path, struct mach_header_64 *header);
// Both are resolved from the host binary at runtime. If LiveContainer ever
// stops exporting them, patching is skipped silently — the file still
// imports and signs; only CydiaSubstrate-linked tweaks might then fail to
// load, exactly as with a manual import through LC's Tweaks page.

typedef void (^LCTweakParseMachOCallback)(const char *path, struct mach_header_64 *header, int fd, void *filePtr);
typedef NSString * (*LCTweakParseMachOImp)(const char *, bool, LCTweakParseMachOCallback);
typedef void (*LCTweakPatchAddRPathImp)(const char *, struct mach_header_64 *);

static void LCTweakTryPatchRPath(NSString *path) {
    LCTweakParseMachOImp parse = (LCTweakParseMachOImp)dlsym(RTLD_DEFAULT, "LCParseMachO");
    LCTweakPatchAddRPathImp patch = (LCTweakPatchAddRPathImp)dlsym(RTLD_DEFAULT, "LCPatchAddRPath");
    if (!parse || !patch) {
        return;
    }
    @try {
        parse(path.fileSystemRepresentation, false, ^(const char *p, struct mach_header_64 *header, int fd, void *filePtr) {
            if (p && header) {
                patch(p, header);
            }
        });
    } @catch (NSException *exception) {
        // Patching is best-effort; never fail an import over it.
    }
}

// ---------------------------------------------------------------------------
// LCUpdaterTweakItem
// ---------------------------------------------------------------------------

@implementation LCUpdaterTweakItem
- (BOOL)isGlobal {
    return [self.relativePath rangeOfString:@"/"].location == NSNotFound;
}
@end

@implementation LCUpdaterTweakUpdateInfo
@end

// ---------------------------------------------------------------------------
// LCUpdaterTweakManager
// ---------------------------------------------------------------------------

@interface LCUpdaterTweakManager ()
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath
                                           notify:(BOOL)notify;
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
    preserveCachedResultOnFailure:(BOOL)preserve
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion;
- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
    preserveCachedResultsOnFailure:(BOOL)preserve
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion;
@end

@implementation LCUpdaterTweakManager {
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_sharedUpdateResults;
    // Results held by an open confirm dialog or a running install (#7).
    // A recheck may replace the cache entry, but a pinned result's
    // extraction dir must survive until the confirm/install releases it.
    NSMutableSet<LCUpdaterTweakUpdateInfo *> *_pinnedUpdateResults;
    // 1.5.21: background badge check throttle / re-entry guard.
    BOOL _backgroundTweakCheckRunning;
    // YES only when the last finished background check succeeded
    // (no errors; nothing checkable counts), including a persisted
    // result restored after relaunch. An interval-skip with no
    // restored result and a check with errors both leave it NO, so
    // an empty update set is never mistaken for authoritative.
    BOOL _backgroundTweakCheckSucceeded;
    // Identifiers from the persisted last successful check, used
    // until a real check in this launch replaces them.
    NSArray<NSString *> *_restoredTweakUpdateIdentifiers;
    BOOL _restoredTweakCheckResultLoaded;
}

static NSString * const kLastTweakCheckResultKey =
    @"LCAppUpdaterLastTweakCheckResult";

/// Restore the persisted last background-check result once: the
/// succeeded flag and its available-update identifiers. Without
/// this, an interval-skip after relaunch had no result at all —
/// marking the leg completed anyway false-cleared the notification
/// dedupe fingerprint.
- (void)restorePersistedTweakCheckResultIfNeeded {
    if (_restoredTweakCheckResultLoaded) {
        return;
    }
    _restoredTweakCheckResultLoaded = YES;
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kLastTweakCheckResultKey];
    if (![stored[@"succeeded"] respondsToSelector:@selector(boolValue)] ||
        ![stored[@"succeeded"] boolValue]) {
        return;
    }
    _backgroundTweakCheckSucceeded = YES;
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (id item in [stored[@"identifiers"] isKindOfClass:[NSArray class]]
             ? stored[@"identifiers"] : @[]) {
        if ([item isKindOfClass:[NSString class]] &&
            [(NSString *)item hasPrefix:@"tweak:"]) {
            [identifiers addObject:item];
        }
    }
    _restoredTweakUpdateIdentifiers = [identifiers copy];
}

- (void)persistTweakCheckResultSucceeded:(BOOL)succeeded
                             identifiers:(NSArray<NSString *> *)identifiers {
    [[NSUserDefaults standardUserDefaults] setObject:@{
        @"succeeded": @(succeeded),
        @"identifiers": succeeded ? (identifiers ?: @[]) : @[],
    } forKey:kLastTweakCheckResultKey];
}

/// Enabled/disabled tweak paths (".disabled" stripped, lowercase)
/// across root + per-app folders, for filtering cached results of
/// tweaks the user has since disabled.
- (void)scanEnabledPaths:(NSMutableSet<NSString *> **)enabledOut
           disabledPaths:(NSMutableSet<NSString *> **)disabledOut {
    NSMutableSet<NSString *> *enabled = [NSMutableSet set];
    NSMutableSet<NSString *> *disabled = [NSMutableSet set];
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [self scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[self scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    for (LCUpdaterTweakItem *item in all) {
        NSString *path = LCUpdaterTweakPathByStrippingDisabled(
            item.relativePath).lowercaseString;
        if (item.isEnabled) {
            [enabled addObject:path];
        } else {
            [disabled addObject:path];
        }
    }
    if (enabledOut) { *enabledOut = enabled; }
    if (disabledOut) { *disabledOut = disabled; }
}

- (BOOL)pathIsDisabled:(NSString *)relativePath
          enabledPaths:(NSSet<NSString *> *)enabled
         disabledPaths:(NSSet<NSString *> *)disabled {
    if ([relativePath.lowercaseString hasSuffix:@".disabled"]) {
        return YES;
    }
    NSString *path = LCUpdaterTweakPathByStrippingDisabled(
        relativePath).lowercaseString;
    // Conflict pair (Foo.dylib + Foo.dylib.disabled): the enabled
    // file is the live tweak, so it still counts.
    return [disabled containsObject:path] &&
           ![enabled containsObject:path];
}

+ (instancetype)sharedManager {
    static LCUpdaterTweakManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterTweakManager alloc] init];
    });
    return instance;
}

- (NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)sharedUpdateResults {
    if (!_sharedUpdateResults) {
        _sharedUpdateResults = [NSMutableDictionary dictionary];
    }
    return _sharedUpdateResults;
}

- (NSMutableSet<LCUpdaterTweakUpdateInfo *> *)pinnedUpdateResults {
    if (!_pinnedUpdateResults) {
        _pinnedUpdateResults = [NSMutableSet set];
    }
    return _pinnedUpdateResults;
}

- (void)pinUpdateResult:(LCUpdaterTweakUpdateInfo *)info {
    if (info) {
        [[self pinnedUpdateResults] addObject:info];
    }
}

- (void)unpinUpdateResult:(LCUpdaterTweakUpdateInfo *)info {
    if (info) {
        [[self pinnedUpdateResults] removeObject:info];
    }
}

/// Removes the cached results for a path — and, for folders, every
/// result underneath it — deleting extraction temp dirs unless the result
/// is pinned by an in-flight confirm/install (#6, #7). All cache removal
/// must go through here (or the UI's discard helper, which delegates).
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath {
    [self discardCachedUpdateResultsForRelativePath:relativePath notify:YES];
}

- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath
                                           notify:(BOOL)notify {
    if (!relativePath.length) {
        return;
    }
    NSString *childPrefix = [relativePath stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in self.sharedUpdateResults) {
        if ([key isEqualToString:relativePath] || [key hasPrefix:childPrefix]) {
            [keys addObject:key];
        }
    }
    for (NSString *key in keys) {
        LCUpdaterTweakUpdateInfo *old = self.sharedUpdateResults[key];
        if (old.extractionTempDir.length && ![[self pinnedUpdateResults] containsObject:old]) {
            [[NSFileManager defaultManager] removeItemAtPath:old.extractionTempDir error:nil];
        }
        [self.sharedUpdateResults removeObjectForKey:key];
    }
    if (notify && keys.count) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

/// Stores a fresh check result, discarding (pin-aware) whatever it
/// replaces (#8: results live in the shared cache independently of the
/// initiating controller's lifetime).
- (void)storeUpdateResult:(LCUpdaterTweakUpdateInfo *)info forRelativePath:(NSString *)relativePath {
    if (!info || !relativePath.length) {
        return;
    }
    [self discardCachedUpdateResultsForRelativePath:relativePath notify:NO];
    self.sharedUpdateResults[relativePath] = info;
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
}

+ (NSString *)fingerprintForSource:(LCUpdaterTweakSource *)source {
    if (!source) {
        return @"";
    }
    return [source identityFingerprint];
}

// Original payload hashes, keyed by relative path. The registry's
// installedSHA256 means "hash of the downloaded payload" (that's what
// direct/.deb checks compare against), NOT the hash of the file on disk
// after rpath patching + signing. Imports record the payload hash here
// so a later source save uses it instead of hashing the patched file.
static NSString * const LCUpdaterTweakOriginalSHA256DefaultsKey = @"LCAppUpdaterTweakOriginalPayloadSHA256";

- (nullable NSString *)originalPayloadHashForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    if (![value isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *sha = LCSafeString(value[relativePath]);
    return sha.length ? sha : nil;
}

- (void)noteOriginalPayloadHash:(NSString *)sha forRelativePath:(NSString *)relativePath {
    if (!sha.length || !relativePath.length) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [[defaults objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey] mutableCopy];
    if (!all) {
        all = [NSMutableDictionary dictionary];
    }
    all[relativePath] = sha;
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
}

- (void)migrateOriginalHashesFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [[defaults objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey] mutableCopy];
    if (!all) {
        return;
    }
    NSString *childPrefix = [oldPrefix stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if ([key isEqualToString:oldPrefix] || [key hasPrefix:childPrefix]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        NSString *rest = [key isEqualToString:oldPrefix] ? @"" : [key substringFromIndex:childPrefix.length];
        NSString *newKey = rest.length ? [newPrefix stringByAppendingFormat:@"/%@", rest] : newPrefix;
        all[newKey] = all[key];
        [all removeObjectForKey:key];
    }
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
}

- (void)removeOriginalHashesWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [[defaults objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey] mutableCopy];
    if (!all) {
        return;
    }
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if ([key isEqualToString:prefix] || [key hasPrefix:childPrefix]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        [all removeObjectForKey:key];
    }
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
}

- (nullable NSString *)tweaksRootPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Tweaks"];
    if ([fm fileExistsAtPath:home]) {
        return home;
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *groupTweaks = [[group stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"Tweaks"];
        if ([fm fileExistsAtPath:groupTweaks]) {
            return groupTweaks;
        }
    }
    return home;
}

- (nullable LCUpdaterTweakItem *)itemForFileName:(NSString *)fileName
                                        fullPath:(NSString *)fullPath
                                    relativePath:(NSString *)relativePath {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:fullPath isDirectory:&isDirectory]) {
        return nil;
    }
    LCUpdaterTweakItem *item = [[LCUpdaterTweakItem alloc] init];
    item.fileName = fileName;
    item.fullPath = fullPath;
    item.relativePath = relativePath;
    item.isEnabled = ![fileName hasSuffix:@".disabled"];
    NSString *base = item.isEnabled ? fileName : [fileName substringToIndex:fileName.length - @".disabled".length];
    item.displayName = base;
    item.isFramework = isDirectory && [base.lowercaseString hasSuffix:@".framework"];
    item.isFolder = isDirectory && !item.isFramework;
    item.isTweakLoader = !isDirectory && [base isEqualToString:@"TweakLoader.dylib"];
    if (!isDirectory) {
        NSDictionary *attributes = [fm attributesOfItemAtPath:fullPath error:nil];
        item.size = LCSafeNumber(attributes[NSFileSize]);
        item.modificationDate = LCSafeDate(attributes[NSFileModificationDate]);
    }
    return item;
}

- (NSArray<LCUpdaterTweakItem *> *)scanItemsInDirectory:(NSString *)directory
                                          relativePrefix:(NSString *)prefix {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:&error];
    if (!names) {
        return @[];
    }
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    for (NSString *fileName in names) {
        if ([fileName hasPrefix:@"."]) {
            continue;
        }
        NSString *fullPath = [directory stringByAppendingPathComponent:fileName];
        NSString *relativePath = prefix.length
            ? [prefix stringByAppendingFormat:@"/%@", fileName]
            : fileName;
        LCUpdaterTweakItem *item = [self itemForFileName:fileName fullPath:fullPath relativePath:relativePath];
        if (item) {
            [items addObject:item];
        }
    }
    [items sortUsingComparator:^NSComparisonResult(LCUpdaterTweakItem *a, LCUpdaterTweakItem *b) {
        return [a.displayName caseInsensitiveCompare:b.displayName];
    }];
    return items;
}

- (NSArray<LCUpdaterTweakItem *> *)scanRootItems {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return @[];
    }
    return [self scanItemsInDirectory:root relativePrefix:@""];
}

- (NSArray<LCUpdaterTweakItem *> *)scanFolderItems:(NSString *)relativeFolderPath {
    NSString *root = [self tweaksRootPath];
    if (!root.length || !relativeFolderPath.length) {
        return @[];
    }
    NSString *directory = [root stringByAppendingPathComponent:relativeFolderPath];
    return [self scanItemsInDirectory:directory relativePrefix:relativeFolderPath];
}

// ---------------------------------------------------------------------------
// Registry
// ---------------------------------------------------------------------------

- (NSDictionary *)loadRegistry {
    NSDictionary *registry = [[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterTweakSourcesDefaultsKey];
    return registry ?: @{};
}

- (void)saveRegistry:(NSDictionary *)registry {
    [[NSUserDefaults standardUserDefaults] setObject:registry forKey:LCUpdaterTweakSourcesDefaultsKey];
}

- (nullable LCUpdaterTweakSource *)sourceForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    return [LCUpdaterTweakSource fromDictionary:[self loadRegistry][relativePath]];
}

- (void)saveSource:(LCUpdaterTweakSource *)source forRelativePath:(NSString *)relativePath {
    [self saveSource:source forRelativePath:relativePath fillMissingSHA:YES];
}

- (void)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA {
    if (!source || !relativePath.length) {
        return;
    }
    // Fill in the installed hash from the file on disk when unknown, so a
    // later direct/.deb check has something to compare against.
    // Prefer the recorded ORIGINAL payload hash: the on-disk file was
    // rpath-patched and re-signed at import, so its hash differs from the
    // downloaded payload and would report a phantom update immediately.
    if (fillMissingSHA && !source.installedSHA256.length) {
        NSString *stashed = [self originalPayloadHashForRelativePath:relativePath];
        if (stashed.length) {
            source.installedSHA256 = stashed;
        } else {
            NSString *root = [self tweaksRootPath];
            NSString *path = root.length ? [root stringByAppendingPathComponent:relativePath] : nil;
            NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
            if (data.length) {
                source.installedSHA256 = LCSHA256HexOfData(data);
            }
        }
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    registry[relativePath] = [source dictionaryValue];
    [self saveRegistry:registry];
}

- (void)removeSourceForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    [registry removeObjectForKey:relativePath];
    [self saveRegistry:registry];
}

- (void)migrateRegistryFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSString *childPrefix = [oldPrefix stringByAppendingString:@"/"];
    for (NSString *key in registry) {
        if ([key isEqualToString:oldPrefix] || [key hasPrefix:childPrefix]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        NSString *rest = [key isEqualToString:oldPrefix] ? @"" : [key substringFromIndex:childPrefix.length];
        NSString *newKey = rest.length ? [newPrefix stringByAppendingFormat:@"/%@", rest] : newPrefix;
        registry[newKey] = registry[key];
        [registry removeObjectForKey:key];
    }
    [self saveRegistry:registry];
}

- (void)removeRegistryKeysWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    for (NSString *key in registry) {
        if ([key isEqualToString:prefix] || [key hasPrefix:childPrefix]) {
            [keys addObject:key];
        }
    }
    for (NSString *key in keys) {
        [registry removeObjectForKey:key];
    }
    if (keys.count > 0) {
        [self saveRegistry:registry];
    }
}

// ---------------------------------------------------------------------------
// File operations
// ---------------------------------------------------------------------------

- (BOOL)setItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be disabled."));
        }
        return NO;
    }
    if (item.isEnabled == enabled) {
        return YES;
    }
    NSString *newFileName = enabled
        ? item.displayName
        : [item.displayName stringByAppendingString:@".disabled"];
    NSString *newPath = [[item.fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    NSError *moveError = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:item.fullPath toPath:newPath error:&moveError]) {
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    // Same as rename: the original-payload hash stash must follow the
    // enable/disable rename, or a later saved source falls back to the
    // patched on-disk hash and reports a phantom update.
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
    }
    return YES;
}

- (BOOL)deleteItem:(LCUpdaterTweakItem *)item error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be deleted."));
        }
        return NO;
    }
    NSError *removeError = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:item.fullPath error:&removeError]) {
        if (error) {
            *error = removeError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    [self removeRegistryKeysWithPrefix:item.relativePath];
    [self removeOriginalHashesWithPrefix:item.relativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterRemoveTweakBackups([self tweakBackupsRootPath], item.relativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup cleanup failed for %@", item.relativePath);
    }
    return YES;
}

/// 1.5.1: create a top-level per-app folder (LiveContainer's own
/// Tweaks page has this; the plugin's tab did not).
- (nullable LCUpdaterTweakItem *)createFolderWithName:(NSString *)name
                                               error:(NSError **)error {
    NSString *trimmed = [LCSafeString(name) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || [trimmed containsString:@"/"] ||
        [trimmed hasPrefix:@"."] || [trimmed isEqualToString:@".."]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid folder name (cannot be empty, cannot contain /, cannot start with .)."));
        }
        return nil;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Tweaks folder not found."));
        }
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *listError = nil;
    NSArray<NSString *> *existing = [fm contentsOfDirectoryAtPath:root error:&listError];
    for (NSString *item in existing ?: @[]) {
        if ([item caseInsensitiveCompare:trimmed] == NSOrderedSame) {
            if (error) {
                *error = LCTweakError(LCLocalizedFormat(@"A file or folder with that name already exists: %@.", trimmed));
            }
            return nil;
        }
    }
    NSString *path = [root stringByAppendingPathComponent:trimmed];
    NSError *createError = nil;
    if (![fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&createError]) {
        if (error) {
            *error = createError ?: LCTweakError(LCLocalized(@"Failed to create the folder."));
        }
        return nil;
    }
    LCUpdaterTweakItem *item = [[LCUpdaterTweakItem alloc] init];
    item.relativePath = trimmed;
    item.fileName = trimmed;
    item.displayName = trimmed;
    item.fullPath = path;
    item.isEnabled = YES;
    item.isFolder = YES;
    return item;
}

- (nullable LCUpdaterTweakItem *)renameItem:(LCUpdaterTweakItem *)item
                                     toName:(NSString *)name
                                      error:(NSError **)error {
    NSString *clean = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!item || clean.length == 0 || [clean rangeOfString:@"/"].location != NSNotFound) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid new name (no / allowed)."));
        }
        return nil;
    }
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be renamed."));
        }
        return nil;
    }
    if (!item.isFolder) {
        NSString *requiredSuffix = item.isFramework ? @".framework" : @".dylib";
        if (![clean.lowercaseString hasSuffix:requiredSuffix]) {
            if (error) {
                *error = LCTweakError(LCLocalizedFormat(@"The new name must end with %@.", requiredSuffix));
            }
            return nil;
        }
    }
    NSString *newFileName = item.isEnabled ? clean : [clean stringByAppendingString:@".disabled"];
    if ([newFileName isEqualToString:item.fileName]) {
        return item;
    }
    NSString *newPath = [[item.fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    if ([[NSFileManager defaultManager] fileExistsAtPath:newPath]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"A file with the same name already exists."));
        }
        return nil;
    }
    NSError *moveError = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:item.fullPath toPath:newPath error:&moveError]) {
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return nil;
    }
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
    }
    return [self itemForFileName:newFileName fullPath:newPath relativePath:newRelativePath];
}

// ---------------------------------------------------------------------------
// Signing (same LCUtils selectors as self-update)
// ---------------------------------------------------------------------------

- (void)signFileURLs:(NSArray<NSURL *> *)urls
          completion:(void (^)(BOOL success, NSString * _Nullable message))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    Class utils = NSClassFromString(@"LCUtils");
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL signSel = NULL;
    LCUpdaterSigningReadiness readiness = LCUpdaterSigningReadinessForUtils(utils, shared, &signSel);
    if (readiness == LCUpdaterSigningNoAPI) {
        done(NO, LCLocalized(@"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again."));
        return;
    }
    if (readiness != LCUpdaterSigningReady) {
        done(NO, LCLocalized(@"LiveContainer has no signing certificate available. Configure a certificate in LiveContainer first."));
        return;
    }
    @try {
        ((LCTweakSignFilesImp)objc_msgSend)(utils, signSel, urls, ^(BOOL success, NSError *signError) {
            if (success) {
                done(YES, nil);
            } else {
                done(NO, LCUpdaterLocalizedErrorMessage(signError) ?: LCLocalized(@"Signing failed."));
            }
        });
    } @catch (NSException *exception) {
        done(NO, LCLocalized(@"LiveContainer's signing API raised an exception."));
    }
}

- (void)signAllInFolder:(NSString *)relativeFolderPath
             completion:(void (^)(BOOL, NSString *))completion {
    NSArray<LCUpdaterTweakItem *> *items = relativeFolderPath.length
        ? [self scanFolderItems:relativeFolderPath]
        : [self scanRootItems];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || !item.isEnabled) {
            continue;
        }
        if (![item.displayName.lowercaseString hasSuffix:@".dylib"]) {
            continue;
        }
        [urls addObject:[NSURL fileURLWithPath:item.fullPath]];
    }
    if (urls.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(YES, LCLocalized(@"There are no tweaks in this folder that need signing."));
            }
        });
        return;
    }
    [self signFileURLs:urls completion:^(BOOL success, NSString *message) {
        if (completion) {
            completion(success, success
                ? LCLocalizedFormat(@"Tweaks signed: %lu", (unsigned long)urls.count)
                : message);
        }
    }];
}

// ---------------------------------------------------------------------------
// Update checks
// ---------------------------------------------------------------------------

/// Pulls a displayable version out of a download file name, e.g.
/// "Foo_1.5.0.dylib" -> "1.5.0" or "Bar-2.3.1.deb" -> "2.3.1". Direct
/// sources have no Release metadata, so the file name is the only version
/// signal (1.5.16, Livebox idea). Returns nil when the name carries no
/// dotted version.
static NSString *LCUpdaterVersionFromFileName(NSString *fileName) {
    if (!fileName.length) {
        return nil;
    }
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"(\\d+(?:\\.\\d+){1,2})" options:0 error:nil];
    });
    NSTextCheckingResult *match = [regex firstMatchInString:fileName options:0 range:NSMakeRange(0, fileName.length)];
    if (!match || match.numberOfRanges < 2) {
        return nil;
    }
    return [fileName substringWithRange:[match rangeAtIndex:1]];
}

/// Header lookup that does not depend on the server's casing of the field
/// name (allHeaderFields preserves whatever the server sent).
- (nullable NSString *)headerValue:(NSString *)name fromResponse:(NSHTTPURLResponse *)response {
    for (NSString *key in response.allHeaderFields) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) {
            id value = response.allHeaderFields[key];
            return [value isKindOfClass:[NSString class]] ? value : nil;
        }
    }
    return nil;
}

/// YES only when the source has a stored baseline AND every header the
/// server actually sent matches it. A response with none of ETag /
/// Last-Modified / Content-Length, or a source with no baseline, can never
/// prove the file is unchanged — the caller must download.
- (BOOL)headBaselineMatchesSource:(LCUpdaterTweakSource *)source response:(NSHTTPURLResponse *)response {
    BOOL sawAny = NO;
    NSString *etag = [self headerValue:@"ETag" fromResponse:response];
    if (etag.length) {
        sawAny = YES;
        if (!source.headETag.length || ![etag isEqualToString:source.headETag]) {
            return NO;
        }
    }
    NSString *modified = [self headerValue:@"Last-Modified" fromResponse:response];
    if (modified.length) {
        sawAny = YES;
        if (!source.headLastModified.length || ![modified isEqualToString:source.headLastModified]) {
            return NO;
        }
    }
    NSString *length = [self headerValue:@"Content-Length" fromResponse:response];
    if (length.length) {
        sawAny = YES;
        if (!source.headContentLength || source.headContentLength.longLongValue != length.longLongValue) {
            return NO;
        }
    }
    return sawAny;
}

/// Records whatever the server sent (missing fields keep their old value)
/// and persists the source, so the next HEAD has something to compare
/// against. Called after a successful check that produced a result.
- (void)updateHeadBaselineForSource:(LCUpdaterTweakSource *)source
                       fromResponse:(nullable NSHTTPURLResponse *)response
                       relativePath:(NSString *)relativePath {
    if (!source || !response || !relativePath.length) {
        return;
    }
    NSString *etag = [self headerValue:@"ETag" fromResponse:response];
    if (etag.length) {
        source.headETag = etag;
    }
    NSString *modified = [self headerValue:@"Last-Modified" fromResponse:response];
    if (modified.length) {
        source.headLastModified = modified;
    }
    NSString *length = [self headerValue:@"Content-Length" fromResponse:response];
    if (length.length) {
        source.headContentLength = @(length.longLongValue);
    }
    [self saveSource:source forRelativePath:relativePath];
}

/// 1.5.16 (Livebox idea): ask the server for headers first. When the
/// ETag / Last-Modified / Content-Length all match the baseline stored
/// from the last check, the file has not changed: report "no update"
/// without downloading it. Any HEAD failure, missing metadata, or mismatch
/// runs `download` instead — a HEAD problem must never be reported as
/// "no update".
- (void)checkDirectOrDebByHead:(LCUpdaterTweakItem *)item
                        source:(LCUpdaterTweakSource *)source
                           url:(NSURL *)url
                      download:(void (^)(NSHTTPURLResponse * _Nullable headResponse))download
                          done:(void (^)(LCUpdaterTweakUpdateInfo * _Nullable, NSError * _Nullable))done {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] headRequestForURL:url completion:^(NSHTTPURLResponse *response, NSError *error) {
        LCUpdaterTweakManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!error && response.statusCode < 400 &&
            // The installed SHA must be known: with an unknown installed
            // file the remote being unchanged does not prove the installed
            // file matches it, so fall through to the download (which
            // reports "available" for an unknown install, as before).
            source.installedSHA256.length > 0 &&
            [strongSelf headBaselineMatchesSource:source response:response]) {
            // Unchanged since the last check: no download, no update.
            LCUpdaterLog(@"HEAD unchanged, skipped download: %@", LCUpdaterDiagnosticSourceOrigin(url));
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.available = NO;
            result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
            result.sha256 = source.installedSHA256;
            result.size = source.headContentLength;
            result.downloadURL = url;
            done(result, nil);
            return;
        }
        if (download) {
            download(response);
        }
    }];
}

- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion {
    [self checkUpdateForItem:item preserveCachedResultOnFailure:NO completion:completion];
}

/// preserveCachedResultOnFailure (background badge checks, 1.5.21): a
/// failed recheck (offline, rate limit, 5xx) must not erase a previously
/// confirmed update from the badge. Manual checks keep the old
/// clear-on-failure behaviour.
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
    preserveCachedResultOnFailure:(BOOL)preserve
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion {
    // Stamp every result with the source it was checked against, so an
    // install can refuse a result that predates a source change.
    __block LCUpdaterTweakSource *source = nil;
    void (^done)(LCUpdaterTweakUpdateInfo *, NSError *) = ^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info) {
            info.sourceFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((!info || error) && !preserve) {
                [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            }
            if (completion) {
                completion(info, error);
            }
        });
    };
    if (!item || item.isFolder) {
        done(nil, LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    if (item.isTweakLoader) {
        done(nil, LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and is not checked for updates.")));
        return;
    }
    if (item.isFramework) {
        done(nil, LCTweakError(LCLocalized(@"Frameworks do not support update checks yet.")));
        return;
    }
    source = [self sourceForRelativePath:item.relativePath];
    if (!source) {
        done(nil, LCTweakError(LCLocalized(@"No update source is set for this tweak.")));
        return;
    }
    if ([source.kind isEqualToString:@"github"]) {
        NSString *installed = source.installedVersion ?: @"";
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:source.repo
                                                             assetName:source.assetName
                                                    preferredAssetName:item.displayName
                                                      installedVersion:installed
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            if (error || !info) {
                done(nil, error ?: LCTweakError(LCLocalized(@"Unable to fetch GitHub Releases.")));
                return;
            }
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.available = info.isNewer;
            // 1.5.11: one repo can hold several tweaks under one tag. If
            // the tag is newer but this asset's bytes are unchanged
            // (GitHub's digest matches the recorded payload SHA), there is
            // nothing to install for this tweak.
            if (result.available && info.assetSHA256.length && source.installedSHA256.length &&
                [info.assetSHA256 isEqualToString:source.installedSHA256]) {
                result.available = NO;
            }
            result.unknownInstalled = installed.length == 0;
            result.version = info.version;
            result.size = info.size;
            result.downloadURL = info.apiAssetURL ?: info.browserDownloadURL;
            result.notes = info.notes;
            result.releaseInfo = info;
            done(result, nil);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"direct"] || [source.kind isEqualToString:@"deb"]) {
        NSURL *url = LCSafeURL(source.urlString, nil);
        if (!url) {
            done(nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
            return;
        }
        // 1.5.16: HEAD first — when the server's ETag / Last-Modified /
        // Content-Length still match the stored baseline, the file has not
        // changed and the full download below is skipped. The download
        // only runs when the HEAD says the file may have changed, or when
        // the server gives no usable HEAD metadata at all.
        void (^download)(NSHTTPURLResponse *) = ^(NSHTTPURLResponse *headResponse) {
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
            if (error || status >= 400 || !data.length) {
                done(nil, error ?: LCTweakError(LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)));
                return;
            }
            if ([source.kind isEqualToString:@"direct"]) {
                if (!LCUpdaterDataIsMachODylib(data)) {
                    done(nil, LCTweakError(LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.")));
                    return;
                }
                NSString *sha = LCSHA256HexOfData(data);
                LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
                result.unknownInstalled = source.installedSHA256.length == 0;
                result.available = result.unknownInstalled || ![sha isEqualToString:source.installedSHA256];
                result.sha256 = sha;
                result.size = @(data.length);
                result.downloadURL = url;
                result.downloadedData = result.available ? data : nil;
                result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
                // 1.5.16 review: only record the HEAD baseline when there
                // is NO update pending. Recording it while an update is
                // available would make the next HEAD check report
                // "unchanged" and hide the pending update until the
                // remote changes again.
                if (!result.available) {
                    [self updateHeadBaselineForSource:source fromResponse:headResponse relativePath:item.relativePath];
                }
                done(result, nil);
                return;
            }
            // deb: extract and compare the dylib matching the installed file.
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                done(nil, debError ?: LCTweakError(LCLocalized(@"Could not extract the .deb file.")));
                return;
            }
            NSString *wanted = [item.displayName lowercaseString];
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([[path lastPathComponent].lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            if (!match) {
                NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(nil, LCTweakError(LCLocalized(@"This .deb contains no .dylib with the same name as the installed file.")));
                return;
            }
            NSData *dylibData = [NSData dataWithContentsOfFile:match];
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(nil, LCTweakError(LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
                return;
            }
            NSString *sha = LCSHA256HexOfData(dylibData);
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.unknownInstalled = source.installedSHA256.length == 0;
            result.available = result.unknownInstalled || ![sha isEqualToString:source.installedSHA256];
            result.sha256 = sha;
            result.size = @(dylibData.length);
            result.downloadURL = url;
            result.downloadedData = result.available ? data : nil;
            result.extractedDylibPaths = extracted;
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            if (result.available) {
                // Kept until the install runs (which removes it) or the
                // cached result is replaced/discarded by the UI.
                result.extractionTempDir = tempDir;
            } else {
                // Nothing to install from this extraction: delete it now
                // instead of leaking one temp dir per unchanged check.
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                result.extractedDylibPaths = nil;
            }
            result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
            // 1.5.16 review: same as the direct branch above — do not
            // record the baseline while an update is still pending, or
            // the next HEAD check would hide it.
            if (!result.available) {
                [self updateHeadBaselineForSource:source fromResponse:headResponse relativePath:item.relativePath];
            }
            done(result, nil);
            }];
        };
        [self checkDirectOrDebByHead:item source:source url:url download:download done:done];
        return;
    }
    done(nil, LCTweakError(LCLocalized(@"Unknown update source type.")));
}

- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion {
    [self checkAllUpdatesForItems:items
        preserveCachedResultsOnFailure:NO
                           completion:completion];
}

- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
    preserveCachedResultsOnFailure:(BOOL)preserve
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion {
    dispatch_group_t group = dispatch_group_create();
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSError *> *errors = [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || item.isTweakLoader) {
            continue;
        }
        if (![self sourceForRelativePath:item.relativePath]) {
            continue;
        }
        dispatch_group_enter(group);
        [self checkUpdateForItem:item preserveCachedResultOnFailure:preserve completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
            @synchronized (results) {
                if (info) {
                    results[item.relativePath] = info;
                } else if (error) {
                    errors[item.relativePath] = error;
                }
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (completion) {
            completion(results, errors);
        }
    });
}

/// LCAppUpdater's own path relative to the Tweaks root, or nil when the
/// loaded dylib is not under it. The badge excludes it: the self-update
/// check already counts the plugin itself (1.5.21, Issue #26).
- (nullable NSString *)ownRelativePath {
    NSString *root = [self tweaksRootPath];
    NSString *own = [LCUpdaterSelfUpdate sharedUpdater].installedDylibPath;
    if (!root.length || !own.length) {
        return nil;
    }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![own hasPrefix:prefix]) {
        return nil;
    }
    NSString *relative = [own substringFromIndex:prefix.length];
    return relative.length ? relative : nil;
}

/// Cached results reduced to badge-policy entries (counting and
/// stale-pruning decisions live in LCUpdaterBadgePolicy, tested).
- (NSArray<LCUpdaterBadgePolicyEntry *> *)badgePolicyEntries {
    return [self badgePolicyEntriesForResults:self.sharedUpdateResults];
}

- (NSArray<LCUpdaterBadgePolicyEntry *> *)badgePolicyEntriesForResults:
    (NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)results {
    NSMutableSet<NSString *> *enabled = nil;
    NSMutableSet<NSString *> *disabled = nil;
    [self scanEnabledPaths:&enabled disabledPaths:&disabled];
    NSMutableArray<LCUpdaterBadgePolicyEntry *> *entries = [NSMutableArray array];
    for (NSString *key in results) {
        LCUpdaterTweakUpdateInfo *info = results[key];
        LCUpdaterBadgePolicyEntry *entry = [[LCUpdaterBadgePolicyEntry alloc] init];
        entry.relativePath = key;
        entry.available = info.available;
        entry.disabled = [self pathIsDisabled:key
                                 enabledPaths:enabled
                                disabledPaths:disabled];
        entry.resultFingerprint = info.sourceFingerprint ?: @"";
        LCUpdaterTweakSource *current = [self sourceForRelativePath:key];
        entry.currentFingerprint = current
            ? [LCUpdaterTweakManager fingerprintForSource:current] : nil;
        [entries addObject:entry];
    }
    return entries;
}

- (void)pruneStaleUpdateResults {
    NSArray<NSString *> *staleKeys =
        LCUpdaterBadgeStaleKeys([self badgePolicyEntries]);
    for (NSString *key in staleKeys) {
        [self discardCachedUpdateResultsForRelativePath:key notify:NO];
    }
    if (LCUpdaterBadgeShouldNotifyAfterPrune(staleKeys)) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

- (NSUInteger)availableTweakUpdateCount {
    // One set for badge and notifications, disabled tweaks and
    // restored identifiers included consistently.
    return [self availableTweakUpdateIdentifiers].count;
}

- (NSArray<NSString *> *)availableTweakUpdateIdentifiers {
    [self restorePersistedTweakCheckResultIfNeeded];
    [self pruneStaleUpdateResults];
    NSString *own = [self ownRelativePath];
    NSMutableSet<NSString *> *enabled = nil;
    NSMutableSet<NSString *> *disabled = nil;
    [self scanEnabledPaths:&enabled disabledPaths:&disabled];
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (NSString *key in self.sharedUpdateResults) {
        LCUpdaterTweakUpdateInfo *info = self.sharedUpdateResults[key];
        // Same self-exclusion as the badge count (own path, its
        // .disabled form, or the unresolved top-level plugin name):
        // the plugin update is announced separately, never also as
        // a tweak update. Disabled tweaks are excluded too.
        if (!info.available || LCUpdaterBadgeKeyIsSelfPlugin(key, own) ||
            [self pathIsDisabled:key enabledPaths:enabled
                        disabledPaths:disabled]) {
            continue;
        }
        NSString *version = info.version ?:
            info.releaseInfo.version ?: @"";
        NSString *sha = info.sha256.length ? info.sha256
            : info.releaseInfo.assetSHA256;
        NSString *identifier =
            LCUpdaterTweakUpdateIdentifier(key, version, sha);
        if (![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    // Restored identifiers from the last successful check stand in
    // until a real check this launch replaces them; a tweak
    // disabled (or the plugin itself) since then drops out.
    for (NSString *identifier in _restoredTweakUpdateIdentifiers ?: @[]) {
        NSString *rest = [identifier substringFromIndex:@"tweak:".length];
        NSString *path = [rest componentsSeparatedByString:@"|"].firstObject ?: @"";
        if (LCUpdaterBadgeKeyIsSelfPlugin(path, own) ||
            [self pathIsDisabled:path enabledPaths:enabled
                        disabledPaths:disabled] ||
            ![enabled containsObject:path.lowercaseString] ||
            ![self sourceForRelativePath:path]) {
            // Disabled, deleted, or source removed since the
            // persisted check: not a live update anymore.
            continue;
        }
        if (![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    return identifiers;
}

- (BOOL)backgroundUpdateCheckRunning {
    return _backgroundTweakCheckRunning;
}

- (BOOL)backgroundUpdateCheckCompleted {
    [self restorePersistedTweakCheckResultIfNeeded];
    return _backgroundTweakCheckSucceeded;
}

- (void)checkAllTweakUpdatesInBackgroundIfNeeded {
    [self checkAllTweakUpdatesInBackgroundForced:NO];
}
- (void)checkAllTweakUpdatesInBackgroundForced {
    [self checkAllTweakUpdatesInBackgroundForced:YES];
}
- (void)checkAllTweakUpdatesInBackgroundForced:(BOOL)force {
    if (_backgroundTweakCheckRunning) {
        return;
    }
    // Automatic checks obey the Settings auto-check interval
    // (persisted across launches; manual = never). A skip is not a
    // successful check: the leg counts as completed only when a
    // persisted result was restored, otherwise an empty set would
    // false-clear the notification dedupe fingerprint.
    if (!force && !LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLegTweaks)) {
        [self restorePersistedTweakCheckResultIfNeeded];
        return;
    }
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [self scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[self scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    // Disabled tweaks are not checked in the background: their
    // updates neither count nor notify until re-enabled.
    NSMutableArray<LCUpdaterTweakItem *> *checkable = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in all) {
        if (item.isEnabled && !item.isFramework && !item.isTweakLoader &&
            [self sourceForRelativePath:item.relativePath]) {
            [checkable addObject:item];
        }
    }
    if (checkable.count == 0) {
        // Nothing checkable is an authoritative empty, not a
        // failure. Do not burn the throttle window either: a source
        // may be bound a minute later.
        _backgroundTweakCheckSucceeded = YES;
        _restoredTweakUpdateIdentifiers = nil;
        _restoredTweakCheckResultLoaded = YES;
        [self persistTweakCheckResultSucceeded:YES identifiers:@[]];
        return;
    }
    _backgroundTweakCheckRunning = YES;
    LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLegTweaks);
    __weak typeof(self) weakSelf = self;
    [self checkAllUpdatesForItems:checkable preserveCachedResultsOnFailure:YES completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results, NSDictionary<NSString *, NSError *> *errors) {
        LCUpdaterTweakManager *manager = weakSelf;
        if (!manager) {
            return;
        }
        manager->_backgroundTweakCheckRunning = NO;
        // Succeeded means every checkable tweak answered; any error
        // makes the resulting set partial, never authoritative.
        manager->_backgroundTweakCheckSucceeded = errors.count == 0;
        manager->_restoredTweakUpdateIdentifiers = nil;
        manager->_restoredTweakCheckResultLoaded = YES;
        if (errors.count && !results.count) {
            // Every checkable tweak failed (offline, rate limit):
            // backdate the attempt stamp so the next automatic
            // attempt is one retry delay later, not a full interval.
            LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLegTweaks);
        }
        // The tweak may have been deleted, renamed, or re-sourced
        // while the check ran; storing its result would leave a
        // ghost badge count with no row to act on. The store/drop
        // decision is policy (tested); this only applies it.
        NSArray<NSString *> *storeKeys = LCUpdaterBadgeMergeStoreKeys(
            [manager badgePolicyEntriesForResults:results]);
        for (NSString *key in storeKeys) {
            [manager storeUpdateResult:results[key] forRelativePath:key];
        }
        // Sources deleted/renamed/re-identified since their result was
        // cached must not keep contributing to the badge.
        [manager pruneStaleUpdateResults];
        [manager persistTweakCheckResultSucceeded:
                     manager->_backgroundTweakCheckSucceeded
            identifiers:[manager availableTweakUpdateIdentifiers]];
        LCUpdaterLog(@"Background tweak update check: %lu available",
                     (unsigned long)[manager availableTweakUpdateCount]);
        LCUpdaterEvaluateUpdateNotification();
    }];
}

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Update backups (1.5.16, Livebox idea)
// ---------------------------------------------------------------------------

- (nullable NSString *)tweakBackupsRootPath {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return nil;
    }
    return [[root stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"LCAppUpdaterTweakBackups"];
}

- (nullable NSDate *)dateFromBackupFileName:(NSString *)name {
    // "20261208-130500.dylib" (or "20261208-130500-2.dylib" on a
    // same-second collision): the first 15 characters are the timestamp.
    if (name.length < 15) {
        return nil;
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [formatter dateFromString:[name substringToIndex:15]];
}

- (nullable NSDate *)latestBackupDateForRelativePath:(NSString *)relativePath {
    NSString *path = LCUpdaterTweakLatestBackupPath([self tweakBackupsRootPath], relativePath);
    if (!path.length) {
        return nil;
    }
    return [self dateFromBackupFileName:path.lastPathComponent];
}

- (BOOL)backupDylibAtDestination:(NSString *)destination {
    if (!destination.length) {
        return NO;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return NO;
    }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![destination hasPrefix:prefix]) {
        return NO;
    }
    NSString *relativePath = [destination substringFromIndex:prefix.length];
    if (!relativePath.length) {
        return NO;
    }
    struct stat destinationStat;
    if (lstat(destination.fileSystemRepresentation, &destinationStat) != 0 ||
        !S_ISREG(destinationStat.st_mode)) {
        return NO;
    }
    // Dedupe: when the newest backup already holds exactly the current
    // bytes, creating another copy only burns one of the 3 slots (and
    // Back Up All would count the same tweak again). That is a success:
    // a backup of the current bytes exists.
    NSString *backupsRoot = [self tweakBackupsRootPath];
    NSData *latestBackup = LCUpdaterTweakReadLatestBackupData(backupsRoot,
                                                               relativePath, nil);
    if (latestBackup.length &&
        (int64_t)latestBackup.length == (int64_t)destinationStat.st_size) {
        NSData *current = [NSData dataWithContentsOfFile:destination];
        if (current.length && [current isEqualToData:latestBackup]) {
            return YES;
        }
    }
    NSString *createdName = nil;
    if (!LCUpdaterTweakCreateBackup(backupsRoot, relativePath,
                                    destination, [NSDate date], 3, &createdName)) {
        LCUpdaterLog(@"Backup failed for %@: unsafe backup path or copy failed", relativePath);
        return NO;
    }
    return YES;
}

- (void)rollbackItem:(LCUpdaterTweakItem *)item
          completion:(void (^)(BOOL, NSString *, BOOL))completion {
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (item) {
            LCUpdaterLog(@"Rollback %@: %@", item.displayName, ok ? @"succeeded" : (message ?: @"failed"));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader) {
        done(NO, LCLocalized(@"This tweak cannot be rolled back."), NO);
        return;
    }
    NSString *backupName = nil;
    NSData *data = LCUpdaterTweakReadLatestBackupData([self tweakBackupsRootPath],
                                                       item.relativePath, &backupName);
    if (!backupName.length) {
        done(NO, LCLocalized(@"No backup available to roll back to."), NO);
        return;
    }
    NSDate *backupDate = [self dateFromBackupFileName:backupName];
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        done(NO, LCLocalized(@"The backup file is damaged and cannot be restored."), NO);
        return;
    }
    BOOL needsRestart = item.isGlobal;
    // Same date+time format as the Manage page's backup row.
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = LCUpdaterUILocale();
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    NSString *label = [formatter stringFromDate:backupDate ?: [NSDate date]];
    [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                            toDestination:item.fullPath
                                             versionLabel:nil
                                             needsRestart:needsRestart
                                               completion:^(BOOL success, NSString *message, BOOL restart) {
        if (!success) {
            done(NO, message, NO);
            return;
        }
        // The backup's version is unknown: clear the recorded version and
        // SHA, the direct/.deb HEAD baseline, and the stashed payload hash
        // so the next check offers the update again instead of reporting
        // "up to date" for a version that is no longer installed. Do not
        // backfill a SHA from the newly re-signed file on disk.
        [self removeOriginalHashesWithPrefix:item.relativePath];
        LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
        if (source) {
            [source resetInstalledState];
            [self saveSource:source forRelativePath:item.relativePath fillMissingSHA:NO];
        }
        [self discardCachedUpdateResultsForRelativePath:item.relativePath];
        NSString *result = needsRestart
            ? LCLocalizedFormat(@"Rolled back to the backup from %@. Restart LiveContainer for it to take effect.", label)
            : LCLocalizedFormat(@"Rolled back to the backup from %@. It will take effect the next time the app starts.", label);
        done(YES, result, restart);
    }];
}

// Install
// ---------------------------------------------------------------------------

- (void)recordInstalledSource:(LCUpdaterTweakSource *)source
                relativePath:(NSString *)relativePath
                     version:(NSString *)version
                       sha256:(NSString *)sha256 {
    // The payload hash is recorded even when there is no source to update
    // (#3): a .deb import that replaces an existing dylib passes source:nil,
    // but a source saved for that tweak afterwards must still use the
    // payload hash, not the patched on-disk hash.
    if (sha256.length) {
        [self noteOriginalPayloadHash:sha256 forRelativePath:relativePath];
    }
    if (!source) {
        return;
    }
    if (version.length) {
        source.installedVersion = version;
    }
    if (sha256.length) {
        source.installedSHA256 = sha256;
    }
    [self saveSource:source forRelativePath:relativePath];
}

- (void)recordPluginSelfUpdateToVersion:(NSString *)version
                                 sha256:(NSString *)sha256
                            destination:(NSString *)destination {
    // The cached-result discard mutates sharedUpdateResults, which is
    // main-queue only; the registry writes are UserDefaults (thread-safe)
    // but ride along so the whole record is one main-queue step.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self recordPluginSelfUpdateToVersion:version sha256:sha256 destination:destination];
        });
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!destination.length || !root.length) { return; }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![destination hasPrefix:prefix]) { return; }
    NSString *relativePath = [destination substringFromIndex:prefix.length];
    // The plugin itself is a top-level (global) tweak. A nested path
    // would mean the install went somewhere the Tweaks tab does not list
    // as the plugin itself; record nothing rather than a wrong entry.
    if (!relativePath.length || [relativePath rangeOfString:@"/"].location != NSNotFound) { return; }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:relativePath];
    [self recordInstalledSource:source relativePath:relativePath version:version sha256:sha256];
    // Drop any cached "update available" result from a check that ran
    // before this self-update, so the Tweaks tab cannot keep showing the
    // stale badge until the next manual recheck.
    [self discardCachedUpdateResultsForRelativePath:relativePath];
}

- (void)autoMatchSHAForItem:(LCUpdaterTweakItem *)item
                 completion:(void (^)(BOOL, NSString *))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader) {
        done(NO, LCLocalized(@"Unknown Error"));
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    if (!source || (![source.kind isEqualToString:@"direct"] && ![source.kind isEqualToString:@"deb"])) {
        done(NO, LCLocalized(@"Not a direct or .deb update source."));
        return;
    }
    NSURL *url = LCSafeURL(source.urlString, nil);
    if (!url) {
        done(NO, LCLocalized(@"That is not a valid URL."));
        return;
    }
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(NO, LCUpdaterLocalizedErrorMessage(error) ?: LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status));
            return;
        }
        NSString *sha = nil;
        if ([source.kind isEqualToString:@"direct"]) {
            if (!LCUpdaterDataIsMachODylib(data)) {
                done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."));
                return;
            }
            sha = LCSHA256HexOfData(data);
        } else {
            // deb: mirror the update check — hash the extracted .dylib
            // matching the installed file name, not the .deb itself.
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                NSString *message = LCUpdaterLocalizedErrorMessage(debError);
                done(NO, message.length ? message : LCLocalized(@"Could not extract the .deb file."));
                return;
            }
            NSString *wanted = [item.displayName lowercaseString];
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([[path lastPathComponent].lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            if (!match) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            NSData *dylibData = [NSData dataWithContentsOfFile:match];
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                done(NO, LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak."));
                return;
            }
            sha = LCSHA256HexOfData(dylibData);
        }
        // Record on the main queue (sharedUpdateResults is main-only).
        // version:nil keeps the recorded version; only the SHA is matched.
        // The payload hash is also noted, so a source saved later for this
        // tweak uses it instead of the patched on-disk hash.
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweakSource *current = [self sourceForRelativePath:item.relativePath];
            if (!current || ![current hasSameIdentityAsSource:source]) {
                done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."));
                return;
            }
            NSString *installedPayload = [self originalPayloadHashForRelativePath:item.relativePath];
            if (!LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(installedPayload, sha)) {
                // The remote payload differs from the bytes that installed
                // the current file. Keep that factual baseline so the
                // immediate re-check offers the update instead of treating
                // the installed file as up to date.
                current.installedSHA256 = installedPayload;
                current.headETag = nil;
                current.headLastModified = nil;
                current.headContentLength = nil;
                [self saveSource:current forRelativePath:item.relativePath fillMissingSHA:NO];
            } else {
                [self recordInstalledSource:current relativePath:item.relativePath version:nil sha256:sha];
            }
            [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            done(YES, nil);
        });
    }];
}

- (void)prepareUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL, NSString *))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    if (!item || !info || !info.available) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."));
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    BOOL githubDebAsset = [source.kind isEqualToString:@"github"] &&
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    if (![source.kind isEqualToString:@"github"] ||
        (info.downloadedData.length &&
         (!githubDebAsset || info.extractedDylibPaths.count))) {
        done(YES, nil);
        return;
    }
    NSURL *assetURL = info.downloadURL;
    if (!assetURL) {
        done(NO, LCLocalized(@"Unable to fetch GitHub Releases."));
        return;
    }
    NSString *accept = info.releaseInfo.apiAssetURL ? @"application/octet-stream" : @"*/*";
    // A GitHub source naming a .deb asset (unified import,
    // Issue #30) downloads the .deb, not a bare .dylib: verify
    // it against the Release metadata, then extract and
    // validate the tweak inside, exactly like a .deb-kind
    // source check does.
    BOOL debAsset = [source.assetName.lowercaseString hasSuffix:@".deb"];
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(NO, LCUpdaterLocalizedErrorMessage(error) ?: LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status));
            return;
        }
        if (!debAsset && !LCUpdaterDataIsMachODylib(data)) {
            done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."));
            return;
        }
        if (info.releaseInfo.size && info.releaseInfo.size.longLongValue > 0 &&
            (int64_t)data.length != info.releaseInfo.size.longLongValue) {
            done(NO, LCLocalized(@"The download size does not match the GitHub Release metadata. Replacement was cancelled."));
            return;
        }
        NSString *sha = LCSHA256HexOfData(data);
        if (info.releaseInfo.assetSHA256.length &&
            [sha caseInsensitiveCompare:info.releaseInfo.assetSHA256] != NSOrderedSame) {
            done(NO, LCLocalized(@"The downloaded file does not match the SHA-256 declared by the GitHub Release. Replacement was cancelled."));
            return;
        }
        if (debAsset) {
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                done(NO, LCUpdaterLocalizedErrorMessage(debError) ?: LCLocalized(@"Could not extract the .deb file."));
                return;
            }
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            NSString *wanted = item.displayName.lowercaseString;
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([path.lastPathComponent.lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            NSData *dylibData = match ? [NSData dataWithContentsOfFile:match] : nil;
            if (!match) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak."));
                return;
            }
            // Kept until the install runs (which removes it) or
            // the cached result is replaced/discarded by the UI,
            // same as a .deb-kind check.
            info.extractedDylibPaths = extracted;
            info.extractionTempDir = tempDir;
        }
        // Keep the verified bytes on the (pinned) result: cancel at the
        // confirm sheet keeps them, the next attempt reuses them.
        info.downloadedData = data;
        done(YES, nil);
    }];
}

- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL, NSString *, BOOL))completion {
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (item) {
            LCUpdaterLog(@"Install %@: %@", item.displayName, ok ? @"succeeded" : (message ?: @"failed"));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!item || !info || !info.available) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
        return;
    }
    BOOL needsRestart = item.isGlobal;
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    // A GitHub source naming a .deb asset installs through the
    // extracted-dylib path below, like a .deb-kind source.
    BOOL githubDebAsset = [source.kind isEqualToString:@"github"] &&
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    if ([source.kind isEqualToString:@"github"] && !githubDebAsset) {
        if (!info.downloadedData.length) {
            // Back-compat path (no prepare step): download, then retry.
            [self prepareUpdateForItem:item updateInfo:info
                            completion:^(BOOL prepared, NSString *message) {
                if (!prepared) {
                    done(NO, message, NO);
                    return;
                }
                [self installUpdateForItem:item updateInfo:info completion:completion];
            }];
            return;
        }
        NSData *data = info.downloadedData;
        NSString *sha = LCSHA256HexOfData(data);
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:item.fullPath
                                                 versionLabel:info.version
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success) {
                [self recordInstalledSource:source relativePath:item.relativePath version:info.version sha256:sha];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"direct"]) {
        NSData *data = info.downloadedData;
        if (!data.length) {
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:item.fullPath
                                                 versionLabel:nil
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success) {
                [self recordInstalledSource:source relativePath:item.relativePath version:nil sha256:info.sha256];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"deb"] || githubDebAsset) {
        NSArray<NSString *> *extracted = info.extractedDylibPaths;
        if (extracted.count == 0) {
            if (githubDebAsset) {
                // Back-compat path (no prepare step): download,
                // extract, then retry.
                [self prepareUpdateForItem:item updateInfo:info
                                completion:^(BOOL prepared, NSString *message) {
                    if (!prepared) {
                        done(NO, message, NO);
                        return;
                    }
                    [self installUpdateForItem:item updateInfo:info completion:completion];
                }];
                return;
            }
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
        NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
        NSString *folder = [item.relativePath stringByDeletingLastPathComponent];
        NSString *root = [self tweaksRootPath];
        // Install every extracted dylib into the same folder, one by one.
        // The selected item's path is the install target for a single
        // dylib (#4); multi-dylib debs keep basename mapping.
        [self installExtractedDylibs:extracted
                              folder:folder
                                root:root
                              source:source
                  targetRelativePath:item.relativePath
                       needsRestart:needsRestart
                               index:0
                             success:0
                               error:nil
                          completion:^(NSUInteger installedCount, NSError *installError) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            if (installError) {
                done(NO, LCUpdaterLocalizedErrorMessage(installError), NO);
                return;
            }
            if (githubDebAsset) {
                // The extracted installer recorded each dylib's
                // own hash; the GitHub check compares the .deb
                // asset's digest and tag version, so record
                // those for the bound tweak or the next check
                // would offer this same Release again.
                NSString *debSHA = info.releaseInfo.assetSHA256.length
                    ? info.releaseInfo.assetSHA256
                    : LCSHA256HexOfData(info.downloadedData);
                [self recordInstalledSource:source
                             relativePath:item.relativePath
                                  version:info.version
                                   sha256:debSHA];
            }
            NSString *message = installedCount == 1
                ? LCLocalizedFormat(@"Updated to %@ and signed.",
                      githubDebAsset && info.version.length
                          ? info.version : LCLocalized(@"new version"))
                : LCLocalizedFormat(@"Tweaks updated and signed: %lu.", (unsigned long)installedCount);
            // Sentence separator: English needs the space, Chinese not.
            NSString *separator = LCUpdaterUsesEnglish() ? @" " : @"";
            if (!needsRestart) {
                message = [message stringByAppendingFormat:@"%@%@", separator,
                           LCLocalized(@"Takes effect the next time the app launches.")];
            } else {
                message = [message stringByAppendingFormat:@"%@%@", separator,
                           LCLocalized(@"Restart LiveContainer to take effect.")];
            }
            done(YES, message, needsRestart);
        }];
        return;
    }
    done(NO, LCTweakError(LCLocalized(@"Unknown update source type.")).localizedDescription, NO);
}

// Recursive installer for the dylibs extracted from one .deb.
// targetRelativePath (nil for imports): when updating one selected tweak
// from a single-dylib .deb, install to that item's actual path (#4).
- (void)installExtractedDylibs:(NSArray<NSString *> *)paths
                        folder:(NSString *)folder
                          root:(NSString *)root
                        source:(LCUpdaterTweakSource *)source
            targetRelativePath:(nullable NSString *)targetRelativePath
                 needsRestart:(BOOL)needsRestart
                         index:(NSUInteger)index
                       success:(NSUInteger)successCount
                         error:(NSError *)error
                    completion:(void (^)(NSUInteger installedCount, NSError * _Nullable error))completion {
    if (error || index >= paths.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(successCount, error);
            }
        });
        return;
    }
    NSString *path = paths[index];
    NSString *fileName = [path lastPathComponent];
    // A .deb must never replace LiveContainer's own loader, even though
    // the row/update-check protection never sees this path.
    if ([fileName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb.")) completion:completion];
        return;
    }
    NSString *relativePath = [folder isEqualToString:@""]
        ? fileName
        : [folder stringByAppendingFormat:@"/%@", fileName];
    NSString *destination = [root stringByAppendingPathComponent:relativePath];
    NSString *installDestination = destination;
    NSString *installRelativePath = relativePath;
    // #4: when updating one selected tweak from a single-dylib .deb,
    // install to the selected item's actual path. The basename rule below
    // gets it wrong when both Foo.dylib and Foo.dylib.disabled exist (it
    // always picks the disabled copy) and when the item was renamed (it
    // installs the archive's original name beside the renamed file).
    BOOL targetUsed = NO;
    if (index == 0 && paths.count == 1 && targetRelativePath.length > 0) {
        NSString *targetBase = [targetRelativePath lastPathComponent].lowercaseString;
        NSString *targetStem = [targetBase hasSuffix:@".disabled"]
            ? [targetBase substringToIndex:targetBase.length - 9] : targetBase;
        BOOL targetIsDylib = [targetStem hasSuffix:@".dylib"];
        BOOL targetIsLoader = [targetStem isEqualToString:@"tweakloader.dylib"];
        NSString *targetDestination = (targetIsDylib && !targetIsLoader)
            ? [root stringByAppendingPathComponent:targetRelativePath] : nil;
        if (targetDestination.length &&
            [[NSFileManager defaultManager] fileExistsAtPath:targetDestination]) {
            installDestination = targetDestination;
            installRelativePath = targetRelativePath;
            targetUsed = YES;
        }
    }
    if (!targetUsed) {
        // Preserve the enabled state: if the installed file is disabled
        // (Foo.dylib.disabled), replace that file instead of installing an
        // enabled Foo.dylib beside it.
        NSString *disabledDestination = [destination stringByAppendingString:@".disabled"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:disabledDestination]) {
            installDestination = disabledDestination;
            installRelativePath = [relativePath stringByAppendingString:@".disabled"];
        }
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")) completion:completion];
        return;
    }
    NSString *sha = LCSHA256HexOfData(data);
    if ([[NSFileManager defaultManager] fileExistsAtPath:installDestination]) {
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:installDestination
                                                 versionLabel:nil
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL ok, NSString *message, BOOL restart) {
            if (!ok) {
                [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(message) completion:completion];
                return;
            }
            [self recordInstalledSource:source relativePath:installRelativePath version:nil sha256:sha];
            [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount + 1 error:nil completion:completion];
        }];
    } else {
        [self importDylibData:data fileName:fileName intoFolder:folder.length ? folder : nil completion:^(LCUpdaterTweakItem *newItem, NSError *importError) {
            if (!newItem) {
                [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:importError completion:completion];
                return;
            }
            [self recordInstalledSource:source relativePath:relativePath version:nil sha256:sha];
            // The file is imported even when signing failed: count it,
            // but carry the error so the caller reports the unsigned file
            // instead of claiming a clean success.
            [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount + 1 error:importError completion:completion];
        }];
    }
}

// ---------------------------------------------------------------------------
// Import
// ---------------------------------------------------------------------------

- (void)importDylibData:(NSData *)data
               fileName:(NSString *)fileName
             intoFolder:(NSString *)relativeFolderPath
             completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(nil, LCTweakError(LCLocalized(@"Please import the tweak from the LiveContainer main screen.")));
        return;
    }
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        done(nil, LCTweakError(LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.")));
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        done(nil, dirError ?: LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:fileName];
    // A disabled copy counts as existing: importing an enabled
    // twin beside it would silently create a conflict pair.
    // Callers offer enable/replace before reaching here.
    if ([[NSFileManager defaultManager] fileExistsAtPath:destination] ||
        [[NSFileManager defaultManager]
            fileExistsAtPath:[destination stringByAppendingString:@".disabled"]]) {
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    NSError *writeError = nil;
    if (![data writeToFile:destination options:NSDataWritingAtomic error:&writeError]) {
        done(nil, writeError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    chmod(destination.fileSystemRepresentation, 0755);
    LCTweakTryPatchRPath(destination);
    NSString *relativePath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", fileName]
        : fileName;
    // Record the ORIGINAL payload hash now: the file on disk has just been
    // rpath-patched and is about to be re-signed, so hashing it later
    // would not match the downloaded payload (see saveSource:).
    [self noteOriginalPayloadHash:LCSHA256HexOfData(data) forRelativePath:relativePath];
    LCUpdaterTweakItem *item = [self itemForFileName:fileName fullPath:destination relativePath:relativePath];
    [self signFileURLs:@[[NSURL fileURLWithPath:destination]] completion:^(BOOL success, NSString *message) {
        if (success) {
            done(item, nil);
        } else {
            // The file is imported; only signing failed, like a manual
            // import through LC's Tweaks page (LC signs before launch).
            done(item, LCTweakError(LCLocalizedFormat(@"Imported, but signing failed: %@", message ?: LCLocalized(@"Signing failed."))));
        }
    }];
}

- (void)replaceDylibData:(NSData *)data
                fileName:(NSString *)fileName
              intoFolder:(NSString *)relativeFolderPath
              completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    NSString *folder = relativeFolderPath ?: @"";
    NSString *relativePath = folder.length
        ? [folder stringByAppendingFormat:@"/%@", fileName] : fileName;
    NSString *destination = [root stringByAppendingPathComponent:relativePath];
    NSString *disabledDestination =
        [destination stringByAppendingString:@".disabled"];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL enabledExists = [fm fileExistsAtPath:destination];
    BOOL disabledExists = [fm fileExistsAtPath:disabledDestination];
    if (!enabledExists && !disabledExists) {
        [self importDylibData:data
                     fileName:fileName
                   intoFolder:relativeFolderPath
                   completion:completion];
        return;
    }
    // Replace the enabled copy when both exist (the conflict
    // pair is named in the UI; replacing must not grow it), and
    // preserve the disabled state when only that copy exists.
    NSString *target = enabledExists ? destination : disabledDestination;
    NSString *targetRelative = enabledExists
        ? relativePath : [relativePath stringByAppendingString:@".disabled"];
    NSString *targetFileName = enabledExists
        ? fileName : [fileName stringByAppendingString:@".disabled"];
    [[LCUpdaterSelfUpdate sharedUpdater]
        installDylibData:data
           toDestination:target
            versionLabel:nil
            needsRestart:folder.length == 0
              completion:^(BOOL ok, NSString *message, BOOL restart) {
        (void)restart;
        if (!ok) {
            done(nil, LCTweakError(message));
            return;
        }
        // Only after the replace lands: noting it before would
        // leave the new payload's hash recorded against the old
        // file when signing fails and the backup is restored.
        [self noteOriginalPayloadHash:LCSHA256HexOfData(data)
                      forRelativePath:targetRelative];
        done([self itemForFileName:targetFileName
                          fullPath:target
                      relativePath:targetRelative], nil);
    }];
}

/// Extracts and installs every .dylib in .deb data. Shared by
/// the URL import, the local-file import, and the unified
/// GitHub import's .deb asset path, so all three install,
/// sign, and report identically. Completion on the main queue;
/// a signing failure still returns the installed items with
/// the error alongside.
- (void)importDebData:(NSData *)data
           intoFolder:(NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, error);
            }
        });
    };
    NSError *debError = nil;
    NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
    if (!extracted) {
        done(nil, debError ?: LCTweakError(LCLocalized(@"Could not extract the .deb file.")));
        return;
    }
    NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
    NSString *root = [self tweaksRootPath];
    NSString *folder = relativeFolderPath ?: @"";
    [self installExtractedDylibs:extracted
                          folder:folder
                            root:root
                          source:nil
              targetRelativePath:nil
                   needsRestart:NO
                           index:0
                         success:0
                           error:nil
                      completion:^(NSUInteger installedCount, NSError *installError) {
        [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
        if (installError && installedCount == 0) {
            done(nil, installError);
            return;
        }
        // Re-scan the folder for the items that were actually installed.
        NSArray<LCUpdaterTweakItem *> *items = folder.length
            ? [self scanFolderItems:folder]
            : [self scanRootItems];
        NSMutableArray<LCUpdaterTweakItem *> *installed = [NSMutableArray array];
        for (NSString *path in extracted) {
            NSString *name = [path lastPathComponent];
            for (LCUpdaterTweakItem *item in items) {
                if ([item.displayName isEqualToString:name]) {
                    [installed addObject:item];
                }
            }
        }
        done(installed, installError);
    }];
}

- (void)importFromURL:(NSURL *)url
           intoFolder:(NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    [self importFromURL:url
             intoFolder:relativeFolderPath
        replaceExisting:NO
             completion:completion];
}

- (void)importFromURL:(NSURL *)url
           intoFolder:(NSString *)relativeFolderPath
      replaceExisting:(BOOL)replaceExisting
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
    if (!url) {
        done(nil, nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
        return;
    }
    NSString *suffix = [url.path.lowercaseString copy];
    NSString *kind = nil;
    if ([suffix hasSuffix:@".deb"]) {
        kind = @"deb";
    } else if ([suffix hasSuffix:@".dylib"]) {
        kind = @"direct";
    } else {
        done(nil, nil, LCTweakError(LCLocalized(@"Only .dylib and .deb links are supported.")));
        return;
    }
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(nil, kind, error ?: LCTweakError(LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)));
            return;
        }
        if ([kind isEqualToString:@"direct"]) {
            NSString *fileName = [url.lastPathComponent copy];
            void (^install)(NSData *, NSString *, NSString *,
                            void (^)(LCUpdaterTweakItem *, NSError *)) =
                ^(NSData *bytes, NSString *name, NSString *folder,
                  void (^handler)(LCUpdaterTweakItem *, NSError *)) {
                    if (replaceExisting) {
                        [self replaceDylibData:bytes fileName:name
                                    intoFolder:folder completion:handler];
                    } else {
                        [self importDylibData:bytes fileName:name
                                   intoFolder:folder completion:handler];
                    }
                };
            install(data, fileName, relativeFolderPath, ^(LCUpdaterTweakItem *item, NSError *importError) {
                if (!item) {
                    done(nil, kind, importError);
                    return;
                }
                // An import that also failed to sign still counts as
                // imported; surface the signing problem alongside it.
                done(@[item], kind, importError);
            });
            return;
        }
        [self importDebData:data intoFolder:relativeFolderPath completion:^(NSArray<LCUpdaterTweakItem *> *items, NSError *importError) {
            done(items, kind, importError);
        }];
    }];
}

/// Imports a .framework bundle directory: copies the whole bundle,
/// validates its executable is a real arm64 Mach-O, then attempts the
/// same rpath patch + ZSign flow as a .dylib import. A signing failure
/// still returns the item together with an error, so the UI never
/// claims a clean success for an unsigned framework.
- (void)importFrameworkAtURL:(NSURL *)fileURL
                  intoFolder:(NSString *)relativeFolderPath
                  completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(nil, LCTweakError(LCLocalized(@"Please import the tweak from the LiveContainer main screen.")));
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:fileURL.path isDirectory:&isDirectory] || !isDirectory) {
        done(nil, LCTweakError(LCLocalized(@"Not a valid .framework folder.")));
        return;
    }
    NSString *bundleName = fileURL.lastPathComponent;
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:directory
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&dirError]) {
        done(nil, dirError ?: LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:bundleName];
    if ([fm fileExistsAtPath:destination]) {
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    // The executable is CFBundleExecutable from Info.plist, or the file
    // named like the bundle when the plist is missing.
    NSString *executableName = nil;
    NSDictionary *infoPlist = [NSDictionary dictionaryWithContentsOfFile:[fileURL.path stringByAppendingPathComponent:@"Info.plist"]];
    if ([infoPlist isKindOfClass:[NSDictionary class]]) {
        executableName = LCSafeString(infoPlist[@"CFBundleExecutable"]);
    }
    if (!executableName.length) {
        executableName = [bundleName stringByDeletingPathExtension];
    }
    // #5: CFBundleExecutable comes from the package itself, so it must be
    // a plain file name. A ".." or "sub/dir" value would make the reads
    // below — and the chmod/patch/sign after the copy — touch files
    // outside the framework.
    if ([executableName containsString:@"/"] ||
        [executableName isEqualToString:@"."] ||
        [executableName isEqualToString:@".."]) {
        done(nil, LCTweakError(LCLocalized(@"Invalid executable name in this .framework.")));
        return;
    }
    NSString *executablePath = [fileURL.path stringByAppendingPathComponent:executableName];
    // The executable may itself be a symlink: resolve it and require the
    // target to stay inside the source framework before reading it.
    NSString *canonicalSource = [executablePath stringByResolvingSymlinksInPath];
    NSString *canonicalFramework = [fileURL.path stringByResolvingSymlinksInPath];
    if (![canonicalSource hasPrefix:[canonicalFramework stringByAppendingString:@"/"]]) {
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    NSData *executableData = [NSData dataWithContentsOfFile:canonicalSource];
    if (!executableData.length || !LCUpdaterDataIsMachODylib(executableData)) {
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    NSError *copyError = nil;
    if (![fm copyItemAtPath:fileURL.path toPath:destination error:&copyError]) {
        done(nil, copyError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    NSString *destinationExecutable = [destination stringByAppendingPathComponent:executableName];
    // Same check on the copied bundle: a symlinked executable must resolve
    // inside it before anything modifies it. Never chmod/patch/sign a
    // file outside the copied bundle.
    NSString *canonicalDestination = [destinationExecutable stringByResolvingSymlinksInPath];
    NSString *canonicalBundle = [destination stringByResolvingSymlinksInPath];
    if (![canonicalDestination hasPrefix:[canonicalBundle stringByAppendingString:@"/"]]) {
        [[NSFileManager defaultManager] removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    chmod(destinationExecutable.fileSystemRepresentation, 0755);
    LCTweakTryPatchRPath(destinationExecutable);
    NSString *relativePath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", bundleName]
        : bundleName;
    LCUpdaterTweakItem *item = [self itemForFileName:bundleName fullPath:destination relativePath:relativePath];
    [self signFileURLs:@[[NSURL fileURLWithPath:destinationExecutable]] completion:^(BOOL success, NSString *message) {
        if (success) {
            done(item, nil);
        } else {
            done(item, LCTweakError(LCLocalizedFormat(@"Imported, but signing failed: %@", message ?: LCLocalized(@"Signing failed."))));
        }
    }];
}

- (void)importLocalFileAtURL:(NSURL *)fileURL
                  intoFolder:(NSString *)relativeFolderPath
                  completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
    if (!fileURL.isFileURL) {
        done(nil, nil, LCTweakError(LCLocalized(@"Not a valid local file.")));
        return;
    }
    NSString *suffix = [fileURL.path.lowercaseString copy];
    NSString *kind = nil;
    if ([suffix hasSuffix:@".deb"]) {
        kind = @"deb";
    } else if ([suffix hasSuffix:@".dylib"]) {
        kind = @"direct";
    } else if ([suffix hasSuffix:@".framework"]) {
        kind = @"framework";
    } else {
        done(nil, nil, LCTweakError(LCLocalized(@"Only .dylib, .deb and .framework files are supported.")));
        return;
    }
    if ([kind isEqualToString:@"framework"]) {
        [self importFrameworkAtURL:fileURL intoFolder:relativeFolderPath completion:^(LCUpdaterTweakItem *item, NSError *importError) {
            if (!item) {
                done(nil, kind, importError);
                return;
            }
            done(@[item], kind, importError);
        }];
        return;
    }
    NSData *data = [NSData dataWithContentsOfURL:fileURL];
    if (!data.length) {
        done(nil, kind, LCTweakError(LCLocalized(@"Could not read this file.")));
        return;
    }
    if ([kind isEqualToString:@"direct"]) {
        [self importDylibData:data fileName:fileURL.lastPathComponent intoFolder:relativeFolderPath completion:^(LCUpdaterTweakItem *item, NSError *importError) {
            if (!item) {
                done(nil, kind, importError);
                return;
            }
            done(@[item], kind, importError);
        }];
        return;
    }
    [self importDebData:data intoFolder:relativeFolderPath completion:^(NSArray<LCUpdaterTweakItem *> *items, NSError *importError) {
        done(items, kind, importError);
    }];
}

@end
