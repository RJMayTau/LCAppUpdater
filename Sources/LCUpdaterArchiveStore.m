// LCAppUpdater — provenance-bound archive lookup, verification, and commit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterArchivePolicy.h"
#import <CommonCrypto/CommonDigest.h>
#import <errno.h>
#import <fcntl.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterArchiveStoreErrorDomain = @"LCAppUpdater.ArchiveStore";

@implementation LCUpdaterArchiveLookupResult
- (BOOL)provenanceMiss {
    return self.status != LCUpdaterArchiveStoreLookupReusable;
}
@end

static NSError *LCUpdaterArchiveStoreError(NSString *message) {
    return [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                               code:LCUpdaterArchiveStoreErrorGeneric
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"archive store error"}];
}
static NSError *LCUpdaterArchiveStoreSHAError(NSString *message) {
    return [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                               code:LCUpdaterArchiveStoreErrorSHAMismatch
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"archive SHA-256 mismatch"}];
}

static NSDictionary *LCUpdaterArchiveStoreSanitizedIndexEntry(NSDictionary *entry) {
    NSMutableDictionary *copy = [entry mutableCopy];
    for (NSString *key in @[@"canonicalSourceURL", @"canonicalDownloadURL",
                            @"sourceURL", @"downloadURL", @"url",
                            @"assetKey"]) {
        id value = copy[key];
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length]) {
            NSString *canonical =
                LCUpdaterCanonicalArchiveURLStringFromString((NSString *)value);
            if (canonical.length) {
                copy[key] = canonical;
            } else {
                [copy removeObjectForKey:key];
            }
        }
    }
    id sourceKey = copy[@"sourceKey"];
    if (sourceKey) {
        NSString *normalized =
            [sourceKey isKindOfClass:[NSString class]]
            ? LCUpdaterNormalizedSourceKey((NSString *)sourceKey)
            : nil;
        if (normalized.length) {
            copy[@"sourceKey"] = normalized;
        } else {
            [copy removeObjectForKey:@"sourceKey"];
        }
    }
    for (NSString *key in @[@"declaredVersion", @"declaredBuild",
                            @"actualBundleIdentifier",
                            @"actualVersion", @"actualBuild"]) {
        id value = copy[key];
        if (value &&
            (![value isKindOfClass:[NSString class]] ||
             [(NSString *)value length] == 0 ||
             [(NSString *)value length] > 512)) {
            [copy removeObjectForKey:key];
        }
    }
    NSNumber *declaredSize = LCUpdaterNormalizedDeclaredSize(copy[@"declaredSize"]);
    if (declaredSize) {
        copy[@"declaredSize"] = declaredSize;
        copy[@"size"] = declaredSize;
    } else {
        [copy removeObjectForKey:@"declaredSize"];
        // `size` is only a compatibility projection of declaredSize in
        // schema-2 records; legacy entries keep their own size field.
        if (copy[LCUpdaterArchiveIndexSchemaKey]) {
            [copy removeObjectForKey:@"size"];
        }
    }
    NSString *declaredSHA = LCUpdaterNormalizedDeclaredSHA256(copy[@"declaredSHA256"]);
    if (declaredSHA.length) {
        copy[@"declaredSHA256"] = declaredSHA;
        copy[@"sha256"] = declaredSHA;
    } else {
        [copy removeObjectForKey:@"declaredSHA256"];
        if (copy[LCUpdaterArchiveIndexSchemaKey]) {
            [copy removeObjectForKey:@"sha256"];
        }
    }
    return copy;
}

@implementation LCUpdaterArchiveStore
- (instancetype)initWithArchiveDirectory:(NSString *)archiveDirectory
                                 storage:(id<LCUpdaterPreferenceStorage>)storage
                         indexDefaultsKey:(NSString *)indexDefaultsKey {
    self = [super init];
    if (self) {
        _archiveDirectory = [archiveDirectory copy] ?: @"";
        _storage = storage;
        _indexDefaultsKey = [indexDefaultsKey copy] ?: @"";
    }
    return self;
}

- (NSArray<NSDictionary *> *)indexEntries {
    // A07 typed storage: wrong-class index reads as empty.
    NSArray *stored = LCUpdaterStorageArray(self.storage,
                                            self.indexDefaultsKey);
    if (!stored) {
        return @[];
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (id item in (NSArray *)stored) {
        if ([item isKindOfClass:[NSDictionary class]]) {
            [out addObject:LCUpdaterArchiveStoreSanitizedIndexEntry((NSDictionary *)item)];
        }
    }
    return out;
}

- (nullable NSDictionary *)indexEntryForFileName:(NSString *)fileName {
    if (fileName.length == 0) {
        return nil;
    }
    for (NSDictionary *entry in [self indexEntries]) {
        id file = entry[@"file"];
        if ([file isKindOfClass:[NSString class]] && [(NSString *)file isEqualToString:fileName]) {
            return entry;
        }
    }
    return nil;
}

- (void)setIndexEntries:(NSArray<NSDictionary *> *)entries {
    NSMutableArray<NSDictionary *> *sanitized = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries) {
        [sanitized addObject:LCUpdaterArchiveStoreSanitizedIndexEntry(entry)];
    }
    [self.storage setObject:sanitized forKey:self.indexDefaultsKey];
}

- (void)sanitizePersistedIndexEntries {
    NSArray *stored = LCUpdaterStorageArray(self.storage,
                                            self.indexDefaultsKey);
    if (!stored) {
        return;
    }
    NSArray<NSDictionary *> *sanitized = [self indexEntries];
    if (![sanitized isEqualToArray:(NSArray *)stored]) {
        [self.storage setObject:sanitized forKey:self.indexDefaultsKey];
    }
}

- (void)removeIndexEntryForFileName:(NSString *)fileName {
    if (fileName.length == 0) {
        return;
    }
    NSMutableArray *kept = [NSMutableArray array];
    BOOL changed = NO;
    for (NSDictionary *entry in [self indexEntries]) {
        id file = entry[@"file"];
        if ([file isKindOfClass:[NSString class]] && [(NSString *)file isEqualToString:fileName]) {
            changed = YES;
        } else {
            [kept addObject:entry];
        }
    }
    if (changed) {
        [self setIndexEntries:kept];
    }
}

- (BOOL)updateIndexEntryForFileName:(NSString *)fileName
                             fields:(NSDictionary *)fields
                       removingKeys:(NSArray<NSString *> *)removingKeys {
    if (fileName.length == 0) {
        return NO;
    }
    NSMutableArray<NSDictionary *> *next = [NSMutableArray array];
    BOOL found = NO;
    for (NSDictionary *old in [self indexEntries]) {
        id oldFile = old[@"file"];
        if (!found && [oldFile isKindOfClass:[NSString class]] &&
            [(NSString *)oldFile isEqualToString:fileName]) {
            NSMutableDictionary *merged = [old mutableCopy];
            for (NSString *key in removingKeys ?: @[]) {
                [merged removeObjectForKey:key];
            }
            for (NSString *key in fields ?: @{}) {
                merged[key] = fields[key];
            }
            // The file identity itself is not updatable through here.
            merged[@"file"] = fileName;
            [next addObject:merged];
            found = YES;
        } else {
            [next addObject:old];
        }
    }
    if (!found) {
        return NO;
    }
    [self setIndexEntries:next];
    return YES;
}

- (void)putIndexEntry:(NSDictionary *)entry {
    NSString *file = entry[@"file"];
    NSMutableArray *next = [NSMutableArray array];
    for (NSDictionary *old in [self indexEntries]) {
        id oldFile = old[@"file"];
        if (![oldFile isKindOfClass:[NSString class]] ||
            ![(NSString *)oldFile isEqualToString:file]) {
            [next addObject:old];
        }
    }
    [next addObject:entry];
    [self setIndexEntries:next];
}

- (nullable NSString *)SHA256OfContainedFileAtPath:(NSString *)path {
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        return nil;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return nil;
    }
    struct stat before;
    if (fstat(fd, &before) != 0 || !S_ISREG(before.st_mode)) {
        close(fd);
        return nil;
    }
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buffer[64 * 1024];
    ssize_t count = 0;
    while ((count = read(fd, buffer, sizeof(buffer))) > 0) {
        CC_SHA256_Update(&ctx, buffer, (CC_LONG)count);
    }
    struct stat after;
    BOOL stable = count == 0 && fstat(fd, &after) == 0 &&
        before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
        before.st_size == after.st_size &&
        before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
        before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec;
    close(fd);
    if (!stable) {
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

- (LCUpdaterArchiveLookupResult *)lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                                                      expectedSize:(NSNumber *)expectedSize
                                                    expectedSHA256:(NSString *)expectedSHA256 {
    LCUpdaterArchiveLookupResult *result = [[LCUpdaterArchiveLookupResult alloc] init];
    result.status = LCUpdaterArchiveStoreLookupMiss;
    result.provenanceMatch = LCUpdaterArchiveProvenanceMatchMalformed;
    if (!identity.isValid || self.archiveDirectory.length == 0) {
        return result;
    }
    NSString *slot = [identity slotFileName];
    if (slot.length == 0) {
        return result;
    }
    NSDictionary *rawRecord = [self indexEntryForFileName:slot];
    LCUpdaterArchiveProvenanceMatch match =
        LCUpdaterCompareArchiveRecord(rawRecord, identity, slot);
    result.provenanceMatch = match;
    if (match != LCUpdaterArchiveProvenanceMatchExact) {
        return result;
    }
    LCUpdaterArchiveRecord *record = LCUpdaterArchiveRecordFromDictionary(rawRecord);
    if (!record) {
        return result;
    }
    result.record = record;
    NSString *path = [self.archiveDirectory stringByAppendingPathComponent:slot];
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        result.status = LCUpdaterArchiveStoreLookupUnsafePath;
        return result;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) {
        result.status = LCUpdaterArchiveStoreLookupUnsafePath;
        return result;
    }
    if (info.st_size <= 0 || info.st_size != record.actualSize.longLongValue) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    // Declared size is advisory only (may be rounded/approximate):
    // a declared-vs-actual size difference never conflicts reuse;
    // the confirm sheet warns. Recorded actual size vs the file
    // above, and SHA-256 below, stay strict integrity checks.
    if (record.declaredSHA256.length &&
        [record.declaredSHA256 caseInsensitiveCompare:record.actualSHA256] != NSOrderedSame) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    // A changed trusted digest declaration conflicts with the
    // recorded facts; a changed declared size does not (advisory,
    // warned at confirm). Invalid declarations (0, float, bad
    // hex) are advisory noise and are dropped.
    (void)expectedSize;
    NSString *normalizedExpectedSHA = LCUpdaterNormalizedDeclaredSHA256(expectedSHA256);
    if (normalizedExpectedSHA.length &&
        [normalizedExpectedSHA caseInsensitiveCompare:record.actualSHA256] != NSOrderedSame) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    result.status = LCUpdaterArchiveStoreLookupReusable;
    result.fileURL = [NSURL fileURLWithPath:path];
    return result;
}

- (BOOL)verifyQueuedArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                          expectedSize:(NSNumber *)expectedSize
                        expectedSHA256:(NSString *)expectedSHA256
                              fileURL:(NSURL **)outFileURL
                                error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (outFileURL) {
        *outFileURL = nil;
    }
    LCUpdaterArchiveLookupResult *lookup =
        [self lookupReusableArchiveForIdentity:identity
                                  expectedSize:expectedSize
                                expectedSHA256:expectedSHA256];
    if (lookup.status != LCUpdaterArchiveStoreLookupReusable || !lookup.fileURL) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive provenance miss");
        }
        return NO;
    }
    NSString *sha = [self SHA256OfContainedFileAtPath:lookup.fileURL.path];
    if (!sha || [sha caseInsensitiveCompare:lookup.record.actualSHA256] != NSOrderedSame) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive content no longer matches its recorded digest");
        }
        return NO;
    }
    if (outFileURL) {
        *outFileURL = lookup.fileURL;
    }
    return YES;
}

- (BOOL)commitStagedFileAtPath:(NSString *)stagedPath
                      identity:(LCUpdaterArchiveIdentity *)identity
                  declaredSize:(NSNumber *)declaredSize
                declaredSHA256:(NSString *)declaredSHA256
                     finalURL:(NSURL **)outFinalURL
                        error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (outFinalURL) {
        *outFinalURL = nil;
    }
    if (!identity.isValid) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"invalid archive identity");
        }
        return NO;
    }
    NSString *slot = [identity slotFileName];
    if (slot.length == 0 ||
        !LCUpdaterPathIsContainedInDirectory(stagedPath, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staging file is outside the archive root or is not a regular file");
        }
        return NO;
    }
    struct stat info;
    if (lstat(stagedPath.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staged archive is empty or unsafe");
        }
        return NO;
    }
    int64_t actualSize = (int64_t)info.st_size;
    NSNumber *normalizedDeclaredSize = LCUpdaterNormalizedDeclaredSize(declaredSize);
    NSString *normalizedDeclaredSHA = LCUpdaterNormalizedDeclaredSHA256(declaredSHA256);
    // Declared size mismatch alone never rejects the archive; it
    // is recorded as declared and warned about at confirm.
    // Declared SHA-256 below stays a hard integrity check.
    NSString *actualSHA = [self SHA256OfContainedFileAtPath:stagedPath];
    if (actualSHA.length == 0) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"unable to hash the staged archive");
        }
        return NO;
    }
    if (normalizedDeclaredSHA.length &&
        [normalizedDeclaredSHA caseInsensitiveCompare:actualSHA] != NSOrderedSame) {
        if (error) {
            *error = LCUpdaterArchiveStoreSHAError(@"archive SHA-256 does not match the declared digest");
        }
        return NO;
    }
    NSString *destination = [self.archiveDirectory stringByAppendingPathComponent:slot];
    if (self.destinationProtectionChecker &&
        self.destinationProtectionChecker(destination)) {
        // An unexpired install handoff may still be reading this exact
        // file, and keep-0 reconciliation may auto-delete this path.
        // Refuse without touching the archive or its index record.
        if (error) {
            *error = [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                                         code:LCUpdaterArchiveStoreErrorDestinationProtected
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         @"archive destination is protected by a pending install"}];
        }
        return NO;
    }
    struct stat existing;
    if (lstat(destination.fileSystemRepresentation, &existing) == 0 &&
        !LCUpdaterPathIsContainedInDirectory(destination, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive destination is unsafe");
        }
        return NO;
    }
    if (rename(stagedPath.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        }
        return NO;
    }
    if (!LCUpdaterPathIsContainedInDirectory(destination, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"published archive failed containment checks");
        }
        return NO;
    }
    LCUpdaterArchiveRecord *record = [[LCUpdaterArchiveRecord alloc] init];
    record.schemaVersion = LCUpdaterArchiveProvenanceSchemaVersion;
    record.file = slot;
    record.appName = identity.appName;
    record.bundleIdentifier = identity.bundleIdentifier;
    record.version = identity.version;
    record.canonicalSourceURL = identity.canonicalSourceURL;
    record.canonicalDownloadURL = identity.canonicalDownloadURL;
    record.downloadScheme = identity.downloadScheme;
    record.declaredSize = normalizedDeclaredSize;
    record.declaredSHA256 = normalizedDeclaredSHA;
    record.actualSize = @(actualSize);
    record.actualSHA256 = actualSHA;
    // Alias-recording metadata rides into the index so a later
    // Downloads reinstall of this archive can record the
    // declared -> actual alias for its source/asset.
    record.sourceKey = identity.sourceKey;
    record.declaredVersion = identity.declaredVersion;
    record.declaredBuild = identity.declaredBuild;
    record.assetKey = identity.assetKey.length
        ? identity.assetKey : identity.canonicalDownloadURL;
    // Actual internal identity read from the staged package:
    // backup/rollback selection compares this against the
    // installed app, never the declared tag (#32).
    record.actualBundleIdentifier =
        identity.actualBundleIdentifier;
    record.actualVersion = identity.actualVersion;
    record.actualBuild = identity.actualBuild;
    [self putIndexEntry:[record dictionaryValue]];
    if (outFinalURL) {
        *outFinalURL = [NSURL fileURLWithPath:destination];
    }
    return YES;
}

- (BOOL)verifyExplicitArchiveAtPath:(NSString *)path
                       expectedSize:(NSNumber *)expectedSize
                     expectedSHA256:(NSString *)expectedSHA256
                              error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive is outside the archive root or unsafe");
        }
        return NO;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive is missing or unsafe");
        }
        return NO;
    }
    // Explicit-archive verification compares against the recorded
    // actual size/digest (Downloads install integrity), not a
    // source declaration, so both stay strict here.
    NSNumber *normalizedExpectedSize = LCUpdaterNormalizedDeclaredSize(expectedSize);
    NSString *normalizedExpectedSHA = LCUpdaterNormalizedDeclaredSHA256(expectedSHA256);
    if (normalizedExpectedSize &&
        normalizedExpectedSize.longLongValue != info.st_size) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive size does not match");
        }
        return NO;
    }
    if (normalizedExpectedSHA.length) {
        NSString *sha = [self SHA256OfContainedFileAtPath:path];
        if (!sha || [sha caseInsensitiveCompare:normalizedExpectedSHA] != NSOrderedSame) {
            if (error) {
                *error = LCUpdaterArchiveStoreSHAError(@"selected archive SHA-256 does not match");
            }
            return NO;
        }
    }
    return YES;
}
@end
