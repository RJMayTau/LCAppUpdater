// LCAppUpdater — IPA download management for installed apps
// (1.5.17, Livebox idea).
//
// What it does, and what it deliberately does not do:
// - Downloads an app IPA to a file (never into memory — IPAs are big),
//   with progress, pause/resume (resume data in Caches, like Livebox),
//   and cancel. The download session is ephemeral with a 60s request
//   timeout (the plugin's 30s default is too short for IPAs).
// - Archives finished IPAs at Documents/LCAppUpdaterDownloads/
//   <App>_<version>.ipa, per-app keep count (Settings, default 2) plus
//   a 2 GB global cap, oldest pruned first. Archive work never blocks
//   the main thread.
// - Hands the ARCHIVE file itself to the existing install handoff:
//   LiveContainer's installFromUrl has an explicit isFileURL branch
//   (LCAppListView.swift:835), and LC only deletes source IPAs inside
//   Documents/Inbox/ — the archive is NOT deleted, so no staging copy
//   is needed (unlike Livebox's LCBoxInstall staging, which exists
//   because Livebox hands the file over from a guest app).
// - The GitHub token only ever goes to https://api.github.com (same
//   rule as the self-update session, initial request and redirects).
// - No app snapshots, no .app-folder swapping: rollback is reinstalling
//   an archived IPA through LiveContainer's own replace flow.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterService.h"
#import <CommonCrypto/CommonDigest.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <sys/param.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterAppDownloadsDidChangeNotification = @"LCUpdaterAppDownloadsDidChange";
NSString * const LCUpdaterAppArchiveKeepCountDefaultsKey = @"LCAppUpdaterAppArchiveKeepCount";
NSString * const LCUpdaterAppDownloadResumeMapDefaultsKey = @"LCAppUpdaterDownloadResumeMap";
NSString * const LCUpdaterAppDownloadedIPAsDefaultsKey = @"LCAppUpdaterDownloadedIPAs";
NSString * const LCUpdaterAppDownloadsDeleteErrorDomain = @"LCAppUpdater.AppDownloads.Delete";
const int64_t LCUpdaterAppArchiveMaxBytes = 2LL * 1024 * 1024 * 1024;
static NSString * const kInstallHandoffsDefaultsKey = @"LCAppUpdaterInstallHandoffs";

NSUInteger LCUpdaterAppArchiveKeepCount(void) {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    return LCUpdaterNormalizeAppArchiveKeepCount(stored);
}

static NSString * const kResumeDataDirectoryName = @"LCAppUpdaterResumeData";
/// Upper bound on how long an unconfirmed install handoff protects a file.
/// Successful installs release it earlier once LiveContainer records them.
static const NSTimeInterval LCUpdaterPruneProtectionInterval = 30 * 60;
static const NSTimeInterval LCUpdaterReconcileTimerInterval = 1.0;
static const NSTimeInterval LCUpdaterRetryDeleteBackoff = 1.5;
static const NSTimeInterval LCUpdaterMarkerScanFastWindow = 30.0;
static const NSTimeInterval LCUpdaterMarkerScanMediumWindow = 300.0;
static const NSTimeInterval LCUpdaterMarkerScanMediumInterval = 5.0;
static const NSTimeInterval LCUpdaterMarkerScanSlowInterval = 15.0;

#pragma mark - Helpers

/// File-name safe: keep letters, digits, '-', '.', '_'; everything else
/// becomes '_', runs collapse, leading dots/underscores are trimmed so
/// the name can never escape the archive directory or hide as a dotfile.
static NSString *LCUpdaterSanitizeFileComponent(NSString *value) {
    NSString *text = value.length ? value : @"App";
    NSCharacterSet *keep = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._"];
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    BOOL lastWasUnderscore = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
            lastWasUnderscore = NO;
        } else if (!lastWasUnderscore) {
            [out appendString:@"_"];
            lastWasUnderscore = YES;
        }
    }
    while (out.length && ([out characterAtIndex:0] == '.' || [out characterAtIndex:0] == '_')) {
        [out deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    while (out.length && [out characterAtIndex:out.length - 1] == '_') {
        [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
    }
    if (out.length == 0) {
        return @"App";
    }
    // Cap the component so the full name stays well under NAME_MAX.
    if (out.length > 120) {
        return [out substringToIndex:120];
    }
    return out;
}

/// First 8 hex chars (lowercase) of the SHA-256 of a string. Archive
/// file names carry this short hash of the bundle ID (B1): the
/// sanitizer folds every non-ASCII character to '_', so two different
/// apps with pure-Chinese display names would otherwise collide on
/// the same "<name>_<version>.ipa".
static NSString *LCUpdaterShortHashOfString(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) {
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:8];
    for (NSUInteger i = 0; i < 4; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static BOOL LCUpdaterIsHexDigit(unichar c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

/// Streaming SHA-256 of a file (64 KB chunks — a whole IPA must never
/// be loaded into memory just to hash it).
static NSString *LCUpdaterSHA256OfFileAtPath(NSString *path) {
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    if (!stream) {
        return nil;
    }
    [stream open];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buffer[64 * 1024];
    while ([stream hasBytesAvailable]) {
        NSInteger read = [stream read:buffer maxLength:sizeof(buffer)];
        if (read < 0) {
            [stream close];
            return nil;
        }
        if (read == 0) {
            break;
        }
        CC_SHA256_Update(&ctx, buffer, (CC_LONG)read);
    }
    [stream close];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSError *LCUpdaterDownloadError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.AppDownloads" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"下载失败")}];
}

static NSString *LCUpdaterFormatRetryDate(NSDate *date) {
    if (!date) {
        return @"";
    }
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        formatter.dateStyle = NSDateFormatterShortStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    });
    return [formatter stringFromDate:date];
}

static NSError *LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorCode code,
                                            NSString *message,
                                            NSError *underlying) {
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    userInfo[NSLocalizedDescriptionKey] = message.length
        ? message
        : LCLocalizedFormat(@"删除 IPA 失败：%@。请稍后重试。", LCLocalized(@"未知错误"));
    if (underlying) {
        userInfo[NSUnderlyingErrorKey] = underlying;
    }
    return [NSError errorWithDomain:LCUpdaterAppDownloadsDeleteErrorDomain code:code userInfo:userInfo];
}

static NSError *LCUpdaterProtectedArchiveError(NSDate *expiry) {
    NSString *message = LCLocalizedFormat(
        @"该 IPA 仍处于安装保护期，LiveContainer 可能还在使用它。请等安装完成后重试；保护最晚于 %@ 自动解除。",
        LCUpdaterFormatRetryDate(expiry));
    return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorProtected, message, nil);
}

static NSError *LCUpdaterArchiveRemovalError(NSError *rawError) {
    switch (LCUpdaterClassifyArchiveDeleteError(rawError)) {
        case LCUpdaterArchiveDeleteFailureNotFound:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorNotFound,
                                               LCLocalized(@"该 IPA 文件已不存在，列表已刷新。"),
                                               rawError);
        case LCUpdaterArchiveDeleteFailureBusy:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorBusy,
                                               LCLocalized(@"该 IPA 文件正在被占用。请等待占用它的操作结束后重试。"),
                                               rawError);
        case LCUpdaterArchiveDeleteFailurePermissionDenied:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorPermissionDenied,
                                               LCLocalized(@"没有权限删除该 IPA 文件。请检查文件权限后重试。"),
                                               rawError);
        case LCUpdaterArchiveDeleteFailureOther:
        case LCUpdaterArchiveDeleteFailureNone:
        default: {
            NSString *detail = rawError.localizedDescription ?: LCLocalized(@"未知错误");
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorFailed,
                                               LCLocalizedFormat(@"删除 IPA 失败：%@。请稍后重试。", detail),
                                               rawError);
        }
    }
}

static NSString *LCUpdaterArchivePathKey(NSString *path) {
    return path.length ? path.stringByStandardizingPath : @"";
}

static NSDictionary *LCUpdaterReadPlistAtDirectoryFD(int directoryFd,
                                                     NSString *fileName,
                                                     struct stat *outStat) {
    int fd = openat(directoryFd, fileName.fileSystemRepresentation,
                    O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        return nil;
    }
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_size <= 0 || info.st_size > 8 * 1024 * 1024) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
    unsigned char *bytes = data.mutableBytes;
    size_t total = 0;
    while (total < (size_t)info.st_size) {
        ssize_t count = read(fd, bytes + total, (size_t)info.st_size - total);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            break;
        }
        total += (size_t)count;
    }
    close(fd);
    if (total != (size_t)info.st_size) {
        return nil;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:0
                                                          format:NULL
                                                           error:nil];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if (outStat) {
        *outStat = info;
    }
    return (NSDictionary *)plist;
}

static BOOL LCUpdaterResolvedPathIsStrictDescendant(const char *candidate,
                                                    const char *directory) {
    if (!candidate || !directory || !candidate[0] || !directory[0]) {
        return NO;
    }
    size_t directoryLength = strlen(directory);
    if (strcmp(candidate, directory) == 0 ||
        strncmp(candidate, directory, directoryLength) != 0) {
        return NO;
    }
    return directory[directoryLength - 1] == '/' || candidate[directoryLength] == '/';
}

static void LCUpdaterCollectInstalledMarkersAtRoot(
    NSString *root,
    NSSet<NSString *> *wantedBundleIDs,
    NSDate *modifiedAfter,
    NSMutableArray<LCUpdaterInstalledAppMarker *> *markers) {
    const char *rootPath = root.fileSystemRepresentation;
    char canonicalRoot[PATH_MAX];
    if (!rootPath || !rootPath[0] || !realpath(rootPath, canonicalRoot)) {
        return;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        return;
    }
    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0) {
        return;
    }
    if (![NSString stringWithUTF8String:canonicalRoot].length) {
        close(rootFd);
        return;
    }
    int scanFd = dup(rootFd);
    DIR *directory = scanFd >= 0 ? fdopendir(scanFd) : NULL;
    if (!directory) {
        if (scanFd >= 0) {
            close(scanFd);
        }
        close(rootFd);
        return;
    }
    struct dirent *entry = NULL;
    while ((entry = readdir(directory)) != NULL) {
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!name.length || ![name hasSuffix:@".app"] || [name hasPrefix:@"."] ||
            [name rangeOfString:@"/"].location != NSNotFound) {
            continue;
        }
        int bundleFd = openat(rootFd, entry->d_name,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (bundleFd < 0) {
            continue;
        }
        char resolvedBundle[MAXPATHLEN];
        BOOL bundleContained = fcntl(bundleFd, F_GETPATH, resolvedBundle) == 0 &&
            LCUpdaterResolvedPathIsStrictDescendant(resolvedBundle, canonicalRoot);
        if (!bundleContained) {
            close(bundleFd);
            continue;
        }
        struct stat lcFileStat;
        memset(&lcFileStat, 0, sizeof(lcFileStat));
        NSDictionary *lcInfo = LCUpdaterReadPlistAtDirectoryFD(bundleFd, @"LCAppInfo.plist", &lcFileStat);
        NSDictionary *info = LCUpdaterReadPlistAtDirectoryFD(bundleFd, @"Info.plist", NULL);
        if (!lcInfo || !info) {
            close(bundleFd);
            continue;
        }
        if (modifiedAfter) {
            NSTimeInterval modifiedSeconds = (NSTimeInterval)lcFileStat.st_mtimespec.tv_sec +
                (NSTimeInterval)lcFileStat.st_mtimespec.tv_nsec / 1000000000.0;
            NSDate *modified = [NSDate dateWithTimeIntervalSince1970:modifiedSeconds];
            if (modified && [modified compare:modifiedAfter] == NSOrderedAscending) {
                close(bundleFd);
                continue;
            }
        }
        NSDate *installed = LCSafeDate(lcInfo[@"installationDate"]);
        if (!installed) {
            close(bundleFd);
            continue;
        }
        NSString *bundle = LCUpdaterObservedInstalledBundleIdentifier(info[@"CFBundleIdentifier"], lcInfo);
        if (!bundle.length) {
            close(bundleFd);
            continue;
        }
        if (wantedBundleIDs.count > 0 &&
            ![wantedBundleIDs containsObject:bundle.lowercaseString]) {
            close(bundleFd);
            continue;
        }
        id rawExecutable = info[@"CFBundleExecutable"];
        NSString *executableName = [rawExecutable isKindOfClass:[NSString class]]
            ? (NSString *)rawExecutable
            : nil;
        BOOL installationSucceeded = executableName.length > 0 &&
            LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(bundleFd, executableName);
        close(bundleFd);
        NSString *bundlePath = [[NSString stringWithUTF8String:resolvedBundle] copy];
        [markers addObject:[LCUpdaterInstalledAppMarker markerWithBundleIdentifier:bundle
                                                                  installationDate:installed
                                                                        bundlePath:bundlePath
                                                             installationSucceeded:installationSucceeded]];
    }
    closedir(directory);
    close(rootFd);
}

/// Read installation timestamps from LiveContainer's installed app metadata.
/// LiveContainer writes installationDate to LCAppInfo.plist after it has
/// moved the bundle and finished its install/sign pass. Invalid archives,
/// extraction failures and cancelling the replace prompt return before that
/// write. LiveContainer also writes installationDate after a signing error,
/// so success is verified only from the bundle's actual main executable:
/// symlink-free bundle and executable traversal, the installed bundle's
/// Info.plist identity, and a regular signed arm64 MH_EXECUTE accepted by the
/// same kernel check LiveContainer uses. App-bundle dontSign/is32bit metadata
/// and LCAppInfo bundle-ID overrides are untrusted and never grant success.
/// This helper does no UIKit work and is safe on the serial queue.
static NSArray<LCUpdaterInstalledAppMarker *> *LCUpdaterInstalledAppMarkers(
    NSSet<NSString *> *wantedBundleIDs,
    NSDate * _Nullable modifiedAfter) {
    NSMutableArray<LCUpdaterInstalledAppMarker *> *markers = [NSMutableArray array];
    NSString *home = LCUpdaterHomePath();
    if (home.length) {
        NSString *root = [home stringByAppendingPathComponent:@"Documents/Applications"];
        LCUpdaterCollectInstalledMarkersAtRoot(root, wantedBundleIDs, modifiedAfter, markers);
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *root = [[group stringByAppendingPathComponent:@"LiveContainer"]
            stringByAppendingPathComponent:@"Applications"];
        LCUpdaterCollectInstalledMarkersAtRoot(root, wantedBundleIDs, modifiedAfter, markers);
    }
    return markers;
}

@interface LCUpdaterInstallHandoff : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, strong) NSDate *handoffDate;
@property (nonatomic, assign) BOOL completed;
/// In-memory retry gate for automatic deletion; not persisted.
@property (nonatomic, strong, nullable) NSDate *lastDeleteAttempt;
- (NSDate *)protectionExpiry;
- (NSDictionary *)dictionaryValue;
@end

@implementation LCUpdaterInstallHandoff
- (NSDate *)protectionExpiry {
    return [self.handoffDate dateByAddingTimeInterval:LCUpdaterPruneProtectionInterval];
}
- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (self.path.length) { dict[@"path"] = self.path; }
    if (self.bundleIdentifier.length) { dict[@"bundleIdentifier"] = self.bundleIdentifier; }
    dict[@"handoffDate"] = @([self.handoffDate timeIntervalSince1970]);
    dict[@"completed"] = @(self.completed);
    return dict;
}
@end

static NSError *LCUpdaterDownloadCancelledError(void); // defined with the delegate, used by cancelDownload:

@interface LCUpdaterAppDownload ()
/// Live task, or nil when paused/finished/failed.
@property (nonatomic, strong, nullable) NSURLSessionDownloadTask *task;
/// Resume-data file name in Caches/LCAppUpdaterResumeData, or nil.
@property (nonatomic, copy, nullable) NSString *resumeFileName;
/// Last progress notification, for throttling.
@property (nonatomic, strong, nullable) NSDate *lastProgressNote;
/// Temp location handed over by didFinishDownloadingToURL, verified and
/// moved to the archive there; nil until the download finishes.
@property (nonatomic, copy, nullable) NSString *verifiedArchivePath;
/// Staging copy of the finished download (archive dir, ".part"
/// suffix), awaiting the async SHA/prune pass (S7); nil otherwise.
@property (nonatomic, copy, nullable) NSString *stagedPath;
/// YES while the async verification pass (S7) owns the download's
/// completion: didCompleteWithError: and pause/cancel defer to it.
@property (nonatomic, assign) BOOL verifying;
@property (nonatomic, copy, nullable) NSString *finishErrorMessage;
/// YES while cancelByProducingResumeData: is in flight: the session
/// also calls didCompleteWithError: for that cancel, which must not
/// finalize the download — the resume-data block owns the transition.
@property (nonatomic, assign) BOOL pausing;
@end

@implementation LCUpdaterArchivedIPA
@end

@implementation LCUpdaterAppDownload
- (double)progress {
    if (self.expectedBytes > 0 && self.receivedBytes >= 0) {
        // receivedBytes/expectedBytes are written on _queue but read on
        // main: clamp, so a torn read can never show more than 100% (N6).
        double value = (double)self.receivedBytes / (double)self.expectedBytes;
        if (value < 0) {
            return 0;
        }
        if (value > 1) {
            return 1;
        }
        return value;
    }
    return -1;
}
- (BOOL)canResume {
    if (self.state != LCUpdaterAppDownloadStatePaused) {
        return NO;
    }
    return self.resumeFileName.length > 0;
}
@end

@implementation LCUpdaterAppDownloadRequest
+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256 {
    LCUpdaterAppDownloadRequest *request = [[LCUpdaterAppDownloadRequest alloc] init];
    request.appName = appName;
    request.bundleIdentifier = bundleIdentifier;
    request.version = version;
    request.remoteURL = remoteURL;
    request.expectedSize = expectedSize;
    request.expectedSHA256 = expectedSHA256;
    return request;
}
@end

#pragma mark - Manager

@interface LCUpdaterAppDownloadManager () <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) dispatch_queue_t queue;
/// Tracked downloads, newest first.
@property (nonatomic, strong) NSMutableArray<LCUpdaterAppDownload *> *downloads;
/// Remote URL string -> download in flight.
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCUpdaterAppDownload *> *byURL;
/// Live task -> download.
@property (nonatomic, strong) NSMutableDictionary<NSURLSessionDownloadTask *, LCUpdaterAppDownload *> *byTask;
/// Remote URL string -> waiters attached while in flight.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<void (^)(LCUpdaterAppDownload *, NSURL * _Nullable, NSError * _Nullable)> *> *waitersByURL;
/// standardized path -> install handoff state (queue-only).
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCUpdaterInstallHandoff *> *handoffs;
/// Timestamp of the last installed-app metadata scan (queue-only).
@property (nonatomic, strong, nullable) NSDate *lastMarkerScanDate;
/// Main-thread timer while any handoff is pending or awaiting retry.
@property (nonatomic, strong, nullable) NSTimer *reconcileTimer;
/// Serial batch state: pending requests (each @{request, batch}), the
/// current download, and per-batch accumulated results + completions.
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *batchQueue;
@property (nonatomic, strong, nullable) LCUpdaterAppDownload *batchCurrent;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *batchResults;
@property (nonatomic, strong) NSMutableDictionary<NSString *, void (^)(NSArray<NSDictionary *> *, NSArray<NSDictionary *> *, NSArray<NSDictionary *> *)> *batchCompletions;
@property (nonatomic, assign) NSUInteger batchSerial;
- (BOOL)reconcileInstallHandoffsOnQueueForce:(BOOL)force;
- (NSTimeInterval)markerScanIntervalOnQueue:(NSDate *)now;
- (void)persistHandoffsOnQueue;
- (void)restoreInstallHandoffsOnQueue;
- (void)syncReconcileTimerForPending:(BOOL)pending;
@end

@implementation LCUpdaterAppDownloadManager

+ (instancetype)sharedManager {
    static LCUpdaterAppDownloadManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterAppDownloadManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.lcappupdater.appdownloads", DISPATCH_QUEUE_SERIAL);
        _downloads = [NSMutableArray array];
        _byURL = [NSMutableDictionary dictionary];
        _byTask = [NSMutableDictionary dictionary];
        _waitersByURL = [NSMutableDictionary dictionary];
        _handoffs = [NSMutableDictionary dictionary];
        _batchQueue = [NSMutableArray array];
        _batchResults = [NSMutableDictionary dictionary];
        _batchCompletions = [NSMutableDictionary dictionary];
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        // 1.5.17: 60s — the plugin's 30s default is too short for IPAs,
        // which routinely take minutes on a slow link.
        config.timeoutIntervalForRequest = 60;
        config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
        _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:nil];
        [self restorePausedDownloads];
        [self reconnectInFlightTasks];
        dispatch_async(_queue, ^{
            [self restoreInstallHandoffsOnQueue];
            [self removeStaleStagingFiles];
            BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
            [self syncReconcileTimerForPending:pending];
        });
    }
    return self;
}

/// A crash during async verification (S7) can leave a ".part" staging
/// file behind; it is never listed or counted, but clean it up so it
/// cannot accumulate. Must be called on _queue.
- (void)removeStaleStagingFiles {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self archiveDirectory];
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
        if ([name hasSuffix:@".part"]) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            LCUpdaterRemoveContainedRegularFile(path, dir, nil);
        }
    }
}

/// Re-attach to tasks still alive in this session (only possible when
/// the manager is recreated in the same process — the singleton normally
/// lives as long as LiveContainer does). A task whose URL matches a
/// restored paused download is re-linked to it; anything else is
/// cancelled, so a stray task can never download to nowhere.
- (void)reconnectInFlightTasks {
    __weak typeof(self) weakSelf = self;
    [_session getTasksWithCompletionHandler:^(NSArray<NSURLSessionDataTask *> *dataTasks,
                                             NSArray<NSURLSessionUploadTask *> *uploadTasks,
                                             NSArray<NSURLSessionDownloadTask *> *downloadTasks) {
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        dispatch_async(strongSelf->_queue, ^{
            for (NSURLSessionDownloadTask *task in downloadTasks) {
                NSString *key = task.originalRequest.URL.absoluteString;
                LCUpdaterAppDownload *download = key.length ? strongSelf->_byURL[key] : nil;
                if (download && download.state == LCUpdaterAppDownloadStatePaused) {
                    download.task = task;
                    download.state = LCUpdaterAppDownloadStateDownloading;
                    strongSelf->_byTask[task] = download;
                    LCUpdaterLog(@"Download reconnected: %@ %@", download.appName, download.version);
                } else {
                    [task cancel];
                }
            }
            (void)dataTasks;
            (void)uploadTasks;
        });
    }];
}

#pragma mark - Requests (token rule)

/// Same token rule as the self-update session: the saved GitHub token
/// only ever goes to https://api.github.com. Direct IPA links go to
/// arbitrary hosts and must never carry it (the redirect delegate
/// strips it again if a redirect leaves api.github.com).
- (NSMutableURLRequest *)requestForURL:(NSURL *)url {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:@"*/*" forHTTPHeaderField:@"Accept"];
    NSString *token = [[LCUpdaterService sharedService] gitHubToken];
    BOOL isGitHubAPI = [url.scheme.lowercaseString isEqualToString:@"https"] &&
                       [url.host.lowercaseString isEqualToString:@"api.github.com"];
    if (isGitHubAPI && token.length) {
        [request setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    }
    return request;
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    NSMutableURLRequest *next = [request mutableCopy];
    BOOL api = [next.URL.scheme.lowercaseString isEqualToString:@"https"] &&
               [next.URL.host.lowercaseString isEqualToString:@"api.github.com"];
    if (!api) {
        [next setValue:nil forHTTPHeaderField:@"Authorization"];
    }
    completionHandler(next);
}

#pragma mark - Archive paths

- (NSString *)archiveDirectory {
    return [[LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:@"LCAppUpdaterDownloads"];
}

- (NSString *)resumeDataDirectory {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject ?: NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:kResumeDataDirectoryName];
}

+ (NSString *)archiveFileNameForAppName:(NSString *)appName version:(NSString *)version bundleIdentifier:(nullable NSString *)bundleIdentifier {
    NSString *app = LCUpdaterSanitizeFileComponent(appName);
    NSString *ver = LCUpdaterSanitizeFileComponent(version);
    NSString *hash = LCUpdaterShortHashOfString(bundleIdentifier);
    if (!hash) {
        // No bundle ID (e.g. an unbound source app): the name still
        // needs an identity slot, or every such app would collide.
        LCUpdaterLog(@"Archive file name without bundle ID for %@: using 'unknown'", app);
        hash = @"unknown";
    }
    return [NSString stringWithFormat:@"%@_%@_%@.ipa", app, hash, ver];
}

- (nullable NSURL *)archivedFileURLForAppName:(NSString *)appName version:(NSString *)version bundleIdentifier:(nullable NSString *)bundleIdentifier {
    NSString *dir = [self archiveDirectory];
    NSString *newPath = [dir stringByAppendingPathComponent:[LCUpdaterAppDownloadManager archiveFileNameForAppName:appName version:version bundleIdentifier:bundleIdentifier]];
    if (LCUpdaterPathIsContainedInDirectory(newPath, dir, YES)) {
        return [NSURL fileURLWithPath:newPath];
    }
    // Legacy 1.5.17 file without the bundle-ID hash: accept it, but
    // never return another app's file — the index must not pin this
    // name to a different bundle ID.
    NSString *oldName = [NSString stringWithFormat:@"%@_%@.ipa", LCUpdaterSanitizeFileComponent(appName), LCUpdaterSanitizeFileComponent(version)];
    NSString *oldPath = [dir stringByAppendingPathComponent:oldName];
    if (LCUpdaterPathIsContainedInDirectory(oldPath, dir, YES)) {
        NSString *indexedBid = [self archiveBundleIDIndex][oldName];
        if (!indexedBid.length || !bundleIdentifier.length || [indexedBid isEqualToString:bundleIdentifier]) {
            return [NSURL fileURLWithPath:oldPath];
        }
        LCUpdaterLog(@"Archive lookup skipped legacy file pinned to another app: %@", oldName);
    }
    return nil;
}

/// Range of "_<8 hex>_" (or "_unknown_") inside a base file name,
/// including both underscores. The hash is the only fixed-shape
/// anchor in "<name>_<hash>_<version>": the name and the version may
/// both contain underscores, so neither end can be split blindly.
static NSRange LCUpdaterRangeOfArchiveHashInBaseName(NSString *base) {
    NSUInteger len = base.length;
    for (NSUInteger i = 0; i + 10 <= len; i++) {
        if ([base characterAtIndex:i] != '_' || [base characterAtIndex:i + 9] != '_') {
            continue;
        }
        BOOL hex = YES;
        for (NSUInteger j = 1; j <= 8; j++) {
            if (!LCUpdaterIsHexDigit([base characterAtIndex:i + j])) {
                hex = NO;
                break;
            }
        }
        if (hex) {
            return NSMakeRange(i, 10);
        }
    }
    NSRange unknown = [base rangeOfString:@"_unknown_"];
    if (unknown.location != NSNotFound) {
        return unknown;
    }
    return NSMakeRange(NSNotFound, 0);
}

/// Split an archive file name. New form "<name>_<hash8>_<version>.ipa":
/// the name is before the hash anchor, the version after it — the
/// version itself may contain underscores (e.g. "8.0.60_123" from a
/// build number), so splitting on the last underscore mis-parses it
/// (N9). Legacy "<name>_<version>.ipa" files fall back to the old
/// last-underscore split. Both parts are lossy display strings; the
/// bundle ID always comes from the index, never the file name.
+ (void)parseArchiveFileName:(NSString *)fileName appName:(NSString **)appName version:(NSString **)version {
    NSString *base = [fileName stringByDeletingPathExtension];
    NSRange hashRange = LCUpdaterRangeOfArchiveHashInBaseName(base);
    if (hashRange.location != NSNotFound) {
        if (appName) { *appName = [base substringToIndex:hashRange.location]; }
        if (version) { *version = [base substringFromIndex:NSMaxRange(hashRange)]; }
        return;
    }
    NSRange underscore = [base rangeOfString:@"_" options:NSBackwardsSearch];
    if (underscore.location == NSNotFound) {
        if (appName) { *appName = base; }
        if (version) { *version = @""; }
        return;
    }
    if (appName) { *appName = [base substringToIndex:underscore.location]; }
    if (version) { *version = [base substringFromIndex:underscore.location + 1]; }
}

/// fileName -> bundleIdentifier, from the index (UserDefaults). The
/// directory scan is authoritative for what exists; the index only
/// adds metadata the file name cannot carry.
- (NSDictionary<NSString *, NSString *> *)archiveBundleIDIndex {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (id item in [[NSUserDefaults standardUserDefaults] arrayForKey:LCUpdaterAppDownloadedIPAsDefaultsKey] ?: @[]) {
        NSDictionary *d = LCSafeDictionary(item);
        NSString *file = LCSafeString(d[@"file"]);
        NSString *bid = LCSafeString(d[@"bundleIdentifier"]);
        if (file.length && bid.length) {
            map[file] = bid;
        }
    }
    return map;
}

/// fileName -> full index entry, from UserDefaults. The directory
/// scan is authoritative for what exists; the index only adds
/// metadata the file name cannot carry.
- (NSDictionary<NSString *, NSDictionary *> *)archiveIndexByFileName {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (id item in [[NSUserDefaults standardUserDefaults] arrayForKey:LCUpdaterAppDownloadedIPAsDefaultsKey] ?: @[]) {
        NSDictionary *d = LCSafeDictionary(item);
        NSString *file = LCSafeString(d[@"file"]);
        if (file.length) {
            map[file] = d;
        }
    }
    return map;
}

/// Index entry for an archived file name, or nil.
- (nullable NSDictionary *)archiveIndexEntryForFileName:(NSString *)fileName {
    if (!fileName.length) {
        return nil;
    }
    return [self archiveIndexByFileName][fileName];
}

- (void)recordArchiveIndexForFileName:(NSString *)fileName
                     bundleIdentifier:(nullable NSString *)bundleIdentifier
                              appName:(nullable NSString *)appName
                              version:(nullable NSString *)version
                         expectedSize:(nullable NSNumber *)expectedSize
                       expectedSHA256:(nullable NSString *)expectedSHA256 {
    if (!fileName.length) {
        return;
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{@"file": fileName}];
    if (bundleIdentifier.length) { entry[@"bundleIdentifier"] = bundleIdentifier; }
    if (appName.length) { entry[@"appName"] = appName; }
    if (version.length) { entry[@"version"] = version; }
    if (expectedSize) { entry[@"size"] = expectedSize; }
    if (expectedSHA256.length) { entry[@"sha256"] = expectedSHA256; }
    NSMutableArray *index = [[[NSUserDefaults standardUserDefaults] arrayForKey:LCUpdaterAppDownloadedIPAsDefaultsKey] ?: @[] mutableCopy];
    NSIndexSet *old = [index indexesOfObjectsPassingTest:^BOOL(id obj, __unused NSUInteger idx, __unused BOOL *stop) {
        return [LCSafeString(LCSafeDictionary(obj)[@"file"]) isEqualToString:fileName];
    }];
    if (old.count) {
        [index removeObjectsAtIndexes:old];
    }
    [index addObject:entry];
    [[NSUserDefaults standardUserDefaults] setObject:index forKey:LCUpdaterAppDownloadedIPAsDefaultsKey];
}

- (void)removeArchiveIndexForFileName:(NSString *)fileName {
    NSMutableArray *index = [[[NSUserDefaults standardUserDefaults] arrayForKey:LCUpdaterAppDownloadedIPAsDefaultsKey] ?: @[] mutableCopy];
    NSIndexSet *gone = [index indexesOfObjectsPassingTest:^BOOL(id obj, __unused NSUInteger idx, __unused BOOL *stop) {
        return [LCSafeString(LCSafeDictionary(obj)[@"file"]) isEqualToString:fileName];
    }];
    if (gone.count) {
        [index removeObjectsAtIndexes:gone];
        [[NSUserDefaults standardUserDefaults] setObject:index forKey:LCUpdaterAppDownloadedIPAsDefaultsKey];
    }
}

/// Directory scan. Must be called on _queue (file I/O, never main).
- (NSArray<LCUpdaterArchivedIPA *> *)scanArchivedIPAs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self archiveDirectory];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
    NSDictionary<NSString *, NSDictionary *> *index = [self archiveIndexByFileName];
    NSMutableArray<LCUpdaterArchivedIPA *> *out = [NSMutableArray array];
    for (NSString *name in names ?: @[]) {
        NSString *lower = name.lowercaseString;
        if (![lower hasSuffix:@".ipa"] && ![lower hasSuffix:@".tipa"]) {
            continue;
        }
        NSString *path = [dir stringByAppendingPathComponent:name];
        struct stat fileStat;
        memset(&fileStat, 0, sizeof(fileStat));
        if (lstat(path.fileSystemRepresentation, &fileStat) != 0 ||
            !S_ISREG(fileStat.st_mode)) {
            continue;
        }
        LCUpdaterArchivedIPA *archived = [[LCUpdaterArchivedIPA alloc] init];
        NSDictionary *entry = index[name];
        NSString *appName = LCSafeString(entry[@"appName"]);
        NSString *version = LCSafeString(entry[@"version"]);
        if (!appName.length || !version.length) {
            // Unindexed file (e.g. a legacy 1.5.17 archive): fall back
            // to parsing the file name.
            [LCUpdaterAppDownloadManager parseArchiveFileName:name appName:&appName version:&version];
        }
        archived.appName = appName ?: name;
        archived.version = version ?: @"";
        archived.filePath = path;
        archived.fileName = name;
        archived.size = (int64_t)fileStat.st_size;
        archived.modifiedDate = [NSDate dateWithTimeIntervalSince1970:
            (NSTimeInterval)fileStat.st_mtimespec.tv_sec +
            (NSTimeInterval)fileStat.st_mtimespec.tv_nsec / 1000000000.0];
        archived.bundleIdentifier = LCSafeString(entry[@"bundleIdentifier"]);
        [out addObject:archived];
    }
    // Newest first.
    return [out sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterArchivedIPA *a, LCUpdaterArchivedIPA *b) {
        NSDate *da = a.modifiedDate ?: [NSDate distantPast];
        NSDate *db = b.modifiedDate ?: [NSDate distantPast];
        return [db compare:da];
    }];
}

- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAs {
    __block NSArray<LCUpdaterArchivedIPA *> *result = nil;
    dispatch_sync(_queue, ^{
        result = [self scanArchivedIPAs];
    });
    return result ?: @[];
}

- (int64_t)totalArchivedBytes {
    int64_t total = 0;
    for (LCUpdaterArchivedIPA *item in [self archivedIPAs]) {
        total += item.size;
    }
    return total;
}

- (NSArray<LCUpdaterAppDownload *> *)allDownloads {
    __block NSArray<LCUpdaterAppDownload *> *result = nil;
    dispatch_sync(_queue, ^{
        result = [_downloads copy];
    });
    return result ?: @[];
}

- (void)persistHandoffsOnQueue {
    NSArray<LCUpdaterInstallHandoff *> *sorted = [[_handoffs allValues] sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterInstallHandoff *a, LCUpdaterInstallHandoff *b) {
        return [a.path compare:b.path];
    }];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:sorted.count];
    for (LCUpdaterInstallHandoff *handoff in sorted) {
        [items addObject:[handoff dictionaryValue]];
    }
    [[NSUserDefaults standardUserDefaults] setObject:items forKey:kInstallHandoffsDefaultsKey];
}

- (void)restoreInstallHandoffsOnQueue {
    NSString *archiveDir = [self archiveDirectory];
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kInstallHandoffsDefaultsKey] ?: @[];
    for (id item in stored) {
        NSString *key = nil;
        NSString *bundleIdentifier = nil;
        NSDate *handoffDate = nil;
        if (!LCUpdaterParseInstallHandoffRecord(item, archiveDir, &key,
                                                &bundleIdentifier, &handoffDate)) {
            continue;
        }
        LCUpdaterInstallHandoff *handoff = [[LCUpdaterInstallHandoff alloc] init];
        handoff.path = key;
        handoff.bundleIdentifier = bundleIdentifier;
        handoff.handoffDate = handoffDate;
        // Never trust a persisted completed flag: require fresh marker
        // reconciliation before automatic deletion after a relaunch.
        handoff.completed = NO;
        _handoffs[key] = handoff;
    }
    if (stored.count > 0) {
        [self persistHandoffsOnQueue];
    }
}

- (NSTimeInterval)markerScanIntervalOnQueue:(NSDate *)now {
    NSTimeInterval youngestAge = -1;
    for (LCUpdaterInstallHandoff *handoff in [_handoffs allValues]) {
        if (handoff.completed || !handoff.bundleIdentifier.length) {
            continue;
        }
        NSTimeInterval age = MAX(0, [now timeIntervalSinceDate:handoff.handoffDate]);
        if (youngestAge < 0 || age < youngestAge) {
            youngestAge = age;
        }
    }
    // Poll quickly while an install normally finishes, then back off for the
    // remainder of the 30-minute protection ceiling. Manual deletion and
    // foreground activation always force an immediate scan.
    if (youngestAge < 0 || youngestAge < LCUpdaterMarkerScanFastWindow) {
        return LCUpdaterReconcileTimerInterval;
    }
    if (youngestAge < LCUpdaterMarkerScanMediumWindow) {
        return LCUpdaterMarkerScanMediumInterval;
    }
    return LCUpdaterMarkerScanSlowInterval;
}

- (void)syncReconcileTimerForPending:(BOOL)pending {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf syncReconcileTimerForPending:pending];
        });
        return;
    }
    if (pending) {
        if (_reconcileTimer) {
            return;
        }
        __weak typeof(self) weakSelf = self;
        NSTimer *timer = [NSTimer timerWithTimeInterval:LCUpdaterReconcileTimerInterval repeats:YES block:^(__unused NSTimer *timer) {
            LCUpdaterAppDownloadManager *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            dispatch_async(strongSelf->_queue, ^{
                BOOL stillPending = [strongSelf reconcileInstallHandoffsOnQueueForce:NO];
                [strongSelf syncReconcileTimerForPending:stillPending];
            });
        }];
        timer.tolerance = 0.2;
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        _reconcileTimer = timer;
    } else {
        [_reconcileTimer invalidate];
        _reconcileTimer = nil;
    }
}

- (void)beginInstallHandoffForPath:(NSString *)path bundleIdentifier:(nullable NSString *)bundleIdentifier {
    if (!path.length) {
        return;
    }
    NSString *key = LCUpdaterArchivePathKey(path);
    LCUpdaterInstallHandoff *handoff = [[LCUpdaterInstallHandoff alloc] init];
    handoff.path = key;
    handoff.bundleIdentifier = bundleIdentifier.length ? bundleIdentifier : nil;
    // Capture the timestamp on the caller's thread so a busy serial queue can
    // never make the handoff appear newer than an immediately finished install.
    handoff.handoffDate = [NSDate date];
    handoff.completed = NO;
    dispatch_async(_queue, ^{
        self->_handoffs[key] = handoff;
        self->_lastMarkerScanDate = nil;
        [self persistHandoffsOnQueue];
        LCUpdaterLog(@"Install handoff recorded: %@ (bundle %@)", key.lastPathComponent, handoff.bundleIdentifier ?: @"unknown");
        [self syncReconcileTimerForPending:YES];
    });
}

- (void)protectPathFromPruning:(NSString *)path {
    [self beginInstallHandoffForPath:path bundleIdentifier:nil];
}

- (void)reconcileInstallHandoffs {
    dispatch_async(_queue, ^{
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self syncReconcileTimerForPending:pending];
    });
}

/// Inspect LiveContainer's installed-app metadata and advance every handoff.
/// Must be called on _queue. Returns YES while another reconcile is needed.
- (BOOL)reconcileInstallHandoffsOnQueueForce:(BOOL)force {
    if (_handoffs.count == 0) {
        return NO;
    }
    NSDate *now = [NSDate date];
    NSString *archiveDir = [self archiveDirectory];

    NSMutableArray<LCUpdaterPendingHandoffSummary *> *pending = [NSMutableArray array];
    NSDate *earliestHandoffDate = nil;
    BOOL hasIdentifiedPending = NO;
    for (NSString *path in _handoffs) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        if (handoff.completed || [handoff.protectionExpiry timeIntervalSinceDate:now] <= 0) {
            continue;
        }
        [pending addObject:[LCUpdaterPendingHandoffSummary summaryWithPath:path
                                                          bundleIdentifier:handoff.bundleIdentifier
                                                               handoffDate:handoff.handoffDate]];
        if (handoff.bundleIdentifier.length) {
            hasIdentifiedPending = YES;
            if (!earliestHandoffDate ||
                [handoff.handoffDate compare:earliestHandoffDate] == NSOrderedAscending) {
                earliestHandoffDate = handoff.handoffDate;
            }
        }
    }

    NSArray<LCUpdaterInstalledAppMarker *> *markers = nil;
    if (hasIdentifiedPending) {
        NSTimeInterval interval = [self markerScanIntervalOnQueue:now];
        NSDate *lastScan = _lastMarkerScanDate;
        if (force || !lastScan || [now timeIntervalSinceDate:lastScan] >= interval) {
            NSMutableSet<NSString *> *wantedBundles = [NSMutableSet set];
            for (LCUpdaterPendingHandoffSummary *summary in pending) {
                if (summary.bundleIdentifier.length) {
                    [wantedBundles addObject:summary.bundleIdentifier.lowercaseString];
                }
            }
            NSDate *modifiedAfter = earliestHandoffDate
                ? [earliestHandoffDate dateByAddingTimeInterval:-2.0]
                : nil;
            markers = LCUpdaterInstalledAppMarkers(wantedBundles, modifiedAfter);
            _lastMarkerScanDate = now;
        }
    }

    BOOL changed = NO;
    NSUInteger keep = LCUpdaterAppArchiveKeepCount();
    NSSet<NSString *> *finishedPaths = markers
        ? LCUpdaterFinishedHandoffPaths(pending, markers)
        : [NSSet set];
    NSSet<NSString *> *autoDeletePaths = (markers && keep == 0)
        ? LCUpdaterAutoDeleteHandoffPaths(pending, markers)
        : [NSSet set];
    for (NSString *path in [_handoffs.allKeys copy]) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        NSDate *expiry = handoff.protectionExpiry;
        BOOL expired = [expiry timeIntervalSinceDate:now] <= 0;
        if (!LCUpdaterPathIsContainedInDirectory(path, archiveDir, YES)) {
            [_handoffs removeObjectForKey:path];
            [self removeArchiveIndexForFileName:path.lastPathComponent];
            changed = YES;
            LCUpdaterLog(@"Install handoff dropped (archive missing or unsafe): %@", path.lastPathComponent);
            continue;
        }
        if (!handoff.completed) {
            if (expired) {
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install handoff protection expired: %@", path.lastPathComponent);
                continue;
            }
            if (![finishedPaths containsObject:path]) {
                continue;
            }
            if (keep == 0 && [autoDeletePaths containsObject:path]) {
                handoff.completed = YES;
                changed = YES;
                LCUpdaterLog(@"Install handoff confirmed: %@", path.lastPathComponent);
            } else {
                // LiveContainer wrote installationDate, so it is no longer
                // reading the IPA. Release manual protection, but retain the
                // archive when signing failed, the keep count is non-zero, or
                // overlapping handoffs make attribution ambiguous.
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install finished; releasing protection and retaining archive: %@",
                             path.lastPathComponent);
                continue;
            }
        }
        if (!handoff.completed) {
            continue;
        }
        if (expired) {
            [_handoffs removeObjectForKey:path];
            changed = YES;
            LCUpdaterLog(@"Completed install handoff expired before auto-delete: %@", path.lastPathComponent);
            continue;
        }
        BOOL recentlyAttempted = handoff.lastDeleteAttempt &&
            [now timeIntervalSinceDate:handoff.lastDeleteAttempt] < LCUpdaterRetryDeleteBackoff;
        if (!LCUpdaterShouldAutoDeleteAfterInstall(keep, handoff.completed, recentlyAttempted)) {
            if (keep > 0) {
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install handoff released (retaining %lu): %@", (unsigned long)keep, path.lastPathComponent);
            }
            continue;
        }
        handoff.lastDeleteAttempt = now;
        NSError *rawError = nil;
        if (LCUpdaterRemoveContainedRegularFile(path, archiveDir, &rawError)) {
            [self removeArchiveIndexForFileName:path.lastPathComponent];
            [_handoffs removeObjectForKey:path];
            changed = YES;
            LCUpdaterLog(@"Archive auto-deleted after confirmed install (keep 0): %@", path.lastPathComponent);
        } else {
            LCUpdaterArchiveDeleteFailure failure = LCUpdaterClassifyArchiveDeleteError(rawError);
            if (failure == LCUpdaterArchiveDeleteFailureBusy) {
                LCUpdaterLog(@"Auto-delete deferred (busy): %@", path.lastPathComponent);
            } else {
                if (failure == LCUpdaterArchiveDeleteFailureNotFound) {
                    [self removeArchiveIndexForFileName:path.lastPathComponent];
                }
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Auto-delete failed; retained file and released handoff: %@ (%@)",
                             path.lastPathComponent, rawError.localizedDescription ?: @"unknown error");
            }
        }
    }
    if (changed) {
        [self persistHandoffsOnQueue];
        [self postChangeNotification];
    }
    return _handoffs.count > 0;
}

#pragma mark - Downloads

- (void)postChangeNotification {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterAppDownloadsDidChangeNotification object:nil];
    });
}

/// Throttled progress notification (at most ~4/second per download).
- (void)postProgressNotificationForDownload:(LCUpdaterAppDownload *)download {
    NSDate *now = [NSDate date];
    if (download.lastProgressNote && [now timeIntervalSinceDate:download.lastProgressNote] < 0.25) {
        return;
    }
    download.lastProgressNote = now;
    [self postChangeNotification];
}

- (void)completeDownload:(LCUpdaterAppDownload *)download archivedFileURL:(nullable NSURL *)fileURL error:(nullable NSError *)error {
    // Called on _queue. Deliver every waiter on the main queue, then
    // drop the finished/failed download from the in-flight tables.
    // Failed downloads stay in _downloads (the Downloads page offers
    // Retry); finished and cancelled ones leave — they are archives now,
    // or gone.
    NSString *key = download.remoteURL.absoluteString;
    NSMutableArray *waiters = _waitersByURL[key];
    [_waitersByURL removeObjectForKey:key];
    [_byURL removeObjectForKey:key];
    if (download.task) {
        [_byTask removeObjectForKey:download.task];
        download.task = nil;
    }
    if (error) {
        download.state = ([error.domain isEqualToString:@"LCAppUpdater.AppDownloads"] && error.code == -999)
            ? LCUpdaterAppDownloadStateCancelled : LCUpdaterAppDownloadStateFailed;
        download.errorMessage = error.localizedDescription;
        if (download.state == LCUpdaterAppDownloadStateCancelled) {
            [_downloads removeObject:download];
            LCUpdaterLog(@"Download cancelled: %@ %@", download.appName, download.version);
        } else {
            LCUpdaterLog(@"Download failed: %@ %@ (%@)", download.appName, download.version, error.localizedDescription);
        }
    } else {
        download.state = LCUpdaterAppDownloadStateFinished;
        download.archivedFileURL = fileURL;
        [_downloads removeObject:download];
        LCUpdaterLog(@"Download finished: %@ %@ -> %@", download.appName, download.version, fileURL.path ?: @"");
    }
    [self postChangeNotification];
    NSArray *blocks = [waiters copy] ?: @[];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(LCUpdaterAppDownload *, NSURL * _Nullable, NSError * _Nullable) in blocks) {
            block(download, fileURL, error);
        }
    });
}

- (LCUpdaterAppDownload *)downloadApp:(LCUpdaterAppDownloadRequest *)request
                           completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion {
    __block LCUpdaterAppDownload *result = nil;
    dispatch_sync(_queue, ^{
        result = [self downloadAppOnQueue:request completion:completion];
    });
    return result;
}

/// Queue-private core of downloadApp:. Must be called on _queue (the
/// batch runner is already there; the public method wraps it in
/// dispatch_sync).
- (LCUpdaterAppDownload *)downloadAppOnQueue:(LCUpdaterAppDownloadRequest *)request
                                  completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion {
    NSString *key = request.remoteURL.absoluteString;
    LCUpdaterAppDownload *existing = _byURL[key];
    if (existing) {
        if (existing.state == LCUpdaterAppDownloadStateDownloading) {
            // Already in flight: attach instead of downloading twice.
            if (completion) {
                NSMutableArray *waiters = _waitersByURL[key];
                if (!waiters) {
                    waiters = [NSMutableArray array];
                    _waitersByURL[key] = waiters;
                }
                [waiters addObject:[completion copy]];
            }
            return existing;
        }
        if (existing.state == LCUpdaterAppDownloadStatePaused || existing.state == LCUpdaterAppDownloadStateFailed) {
            // Paused or failed: attach, then resume/restart it.
            if (completion) {
                NSMutableArray *waiters = _waitersByURL[key];
                if (!waiters) {
                    waiters = [NSMutableArray array];
                    _waitersByURL[key] = waiters;
                }
                [waiters addObject:[completion copy]];
            }
            [self resumeDownload:existing];
            return existing;
        }
    }
    // A stale failed entry for the same URL must not sit next to the
    // fresh download in the list.
    for (LCUpdaterAppDownload *old in [_downloads copy]) {
        if (old.state == LCUpdaterAppDownloadStateFailed && [old.remoteURL.absoluteString isEqualToString:key]) {
            [_downloads removeObject:old];
        }
    }
    // Exact version already archived: no network at all.
    NSURL *archived = [self archivedFileURLForAppName:request.appName version:request.version bundleIdentifier:request.bundleIdentifier];
    if (archived) {
        LCUpdaterLog(@"Download skipped (already archived): %@ %@", request.appName, request.version);
        // A stale paused/failed entry for the same URL must not sit
        // next to the archived IPA on the Downloads page (N3) — the
        // download is done; drop the entry and its resume data.
        LCUpdaterAppDownload *stale = _byURL[key];
        if (stale && (stale.state == LCUpdaterAppDownloadStatePaused || stale.state == LCUpdaterAppDownloadStateFailed)) {
            [self clearResumeDataForDownload:stale];
            stale.resumeFileName = nil;
            [_downloads removeObject:stale];
            [_byURL removeObjectForKey:key];
        }
        for (LCUpdaterAppDownload *old in [_downloads copy]) {
            if ((old.state == LCUpdaterAppDownloadStatePaused || old.state == LCUpdaterAppDownloadStateFailed) &&
                [old.remoteURL.absoluteString isEqualToString:key]) {
                [_downloads removeObject:old];
            }
        }
        LCUpdaterAppDownload *done = [[LCUpdaterAppDownload alloc] init];
        done.appName = request.appName;
        done.bundleIdentifier = request.bundleIdentifier;
        done.version = request.version;
        done.remoteURL = request.remoteURL;
        done.expectedSize = request.expectedSize;
        done.expectedSHA256 = request.expectedSHA256;
        done.state = LCUpdaterAppDownloadStateFinished;
        done.archivedFileURL = archived;
        done.receivedBytes = done.expectedBytes = request.expectedSize.longLongValue;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(done, archived, nil);
            });
        }
        return done;
    }
    LCUpdaterAppDownload *download = [[LCUpdaterAppDownload alloc] init];
    download.appName = request.appName;
    download.bundleIdentifier = request.bundleIdentifier;
    download.version = request.version;
    download.remoteURL = request.remoteURL;
    download.expectedSize = request.expectedSize;
    download.expectedSHA256 = request.expectedSHA256;
    download.state = LCUpdaterAppDownloadStateDownloading;
    download.expectedBytes = request.expectedSize.longLongValue;
    [_downloads insertObject:download atIndex:0];
    _byURL[key] = download;
    if (completion) {
        NSMutableArray *waiters = [NSMutableArray arrayWithObject:[completion copy]];
        _waitersByURL[key] = waiters;
    }
    LCUpdaterLog(@"Download started: %@ %@ (%@)", request.appName, request.version, request.remoteURL.absoluteString);
    [self startTaskForDownload:download resumeData:nil];
    [self postChangeNotification];
    return download;
}

/// Start the URLSession task for a download. Must be called on _queue.
- (void)startTaskForDownload:(LCUpdaterAppDownload *)download resumeData:(nullable NSData *)resumeData {
    NSURLSessionDownloadTask *task = nil;
    if (resumeData.length) {
        @try {
            task = [_session downloadTaskWithResumeData:resumeData];
        } @catch (NSException *exception) {
            // Corrupt resume data throws NSInvalidArgumentException and
            // would kill the whole LiveContainer process on this serial
            // queue — drop it and start fresh instead (B2).
            LCUpdaterLog(@"Download resume data corrupt, starting fresh: %@ %@ (%@)", download.appName, download.version, exception.reason ?: @"");
            [self clearResumeDataForDownload:download];
            download.resumeFileName = nil;
            task = [_session downloadTaskWithRequest:[self requestForURL:download.remoteURL]];
        }
    } else {
        task = [_session downloadTaskWithRequest:[self requestForURL:download.remoteURL]];
    }
    download.task = task;
    _byTask[task] = download;
    [task resume];
}

- (void)pauseDownload:(LCUpdaterAppDownload *)download {
    if (!download) {
        return;
    }
    dispatch_async(_queue, ^{
        if (download.verifying) {
            // The file is already down and being verified (S7) — a pause
            // now would only race the success completion a second away.
            LCUpdaterLog(@"Download pause ignored during verification: %@ %@", download.appName, download.version);
            return;
        }
        if (download.state != LCUpdaterAppDownloadStateDownloading || !download.task) {
            return;
        }
        NSURLSessionDownloadTask *task = download.task;
        download.pausing = YES;
        LCUpdaterLog(@"Download paused: %@ %@", download.appName, download.version);
        [task cancelByProducingResumeData:^(NSData *resumeData) {
            dispatch_async(self->_queue, ^{
                [self->_byTask removeObjectForKey:task];
                download.task = nil;
                download.pausing = NO;
                if (download.state == LCUpdaterAppDownloadStateFinished) {
                    // Already completed (the finish window): nothing to pause.
                    [self postChangeNotification];
                    return;
                }
                if (download.verifiedArchivePath.length) {
                    // The download finished in the window between
                    // didFinishDownloadingToURL: and this callback —
                    // complete it as a success instead of leaving it
                    // Paused forever with the batch never advancing (S2).
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
                    return;
                }
                if (download.state != LCUpdaterAppDownloadStateDownloading) {
                    // Already failed/cancelled by another path; do not overwrite.
                    [self postChangeNotification];
                    return;
                }
                download.state = LCUpdaterAppDownloadStatePaused;
                if (resumeData.length) {
                    [self storeResumeData:resumeData forDownload:download];
                } else {
                    // The server does not support resuming: pause keeps
                    // the entry, but resuming restarts from scratch.
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    LCUpdaterLog(@"Download pause has no resume data (server does not support ranges): %@ %@", download.appName, download.version);
                }
                [self postChangeNotification];
            });
        }];
    });
}

- (void)resumeDownload:(LCUpdaterAppDownload *)download {
    if (!download) {
        return;
    }
    dispatch_async(_queue, ^{
        if (download.state != LCUpdaterAppDownloadStatePaused && download.state != LCUpdaterAppDownloadStateFailed) {
            return;
        }
        // A failed download restarts from scratch (retry); a paused one
        // resumes when resume data survived, else also restarts.
        BOOL restart = download.state == LCUpdaterAppDownloadStateFailed;
        NSData *resumeData = nil;
        if (!restart) {
            resumeData = [self resumeDataForDownload:download];
        }
        download.state = LCUpdaterAppDownloadStateDownloading;
        download.errorMessage = nil;
        // Re-register: failed downloads left _byURL in completeDownload:,
        // and a resumed download must be findable again (a second
        // downloadApp: for the same URL attaches instead of duplicating).
        self->_byURL[download.remoteURL.absoluteString] = download;
        if (!self->_waitersByURL[download.remoteURL.absoluteString]) {
            self->_waitersByURL[download.remoteURL.absoluteString] = [NSMutableArray array];
        }
        if (restart) {
            download.receivedBytes = 0;
            download.expectedBytes = download.expectedSize.longLongValue;
            [self clearResumeDataForDownload:download];
            download.resumeFileName = nil;
        }
        if (!resumeData.length) {
            download.receivedBytes = 0;
        }
        LCUpdaterLog(@"Download %@ : %@ %@", restart ? @"restarted" : @"resumed", download.appName, download.version);
        [self startTaskForDownload:download resumeData:resumeData];
        [self postChangeNotification];
    });
}

- (void)cancelDownload:(LCUpdaterAppDownload *)download {
    if (!download) {
        return;
    }
    dispatch_async(_queue, ^{
        if (download.verifying) {
            // Same as pause (S7): the file is seconds from being
            // archived; cancelling now would race the success
            // completion. The finished archive can be deleted from
            // the Downloads page.
            LCUpdaterLog(@"Download cancel ignored during verification: %@ %@", download.appName, download.version);
            return;
        }
        if (download.state == LCUpdaterAppDownloadStateFinished || download.state == LCUpdaterAppDownloadStateCancelled) {
            return;
        }
        LCUpdaterLog(@"Download cancelled: %@ %@", download.appName, download.version);
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        NSURLSessionDownloadTask *task = download.task;
        if (task) {
            [task cancel];
            // didCompleteWithError: will fire with a cancellation error
            // and complete the download as cancelled.
        } else {
            // Paused download with no live task: complete it directly.
            [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadCancelledError()];
        }
    });
}

- (void)retryDownload:(LCUpdaterAppDownload *)download {
    [self resumeDownload:download];
}

#pragma mark - Resume data (Caches, UUID files)

- (NSString *)resumeFilePathForFileName:(NSString *)fileName {
    return [[self resumeDataDirectory] stringByAppendingPathComponent:fileName];
}

- (void)storeResumeData:(NSData *)data forDownload:(LCUpdaterAppDownload *)download {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self resumeDataDirectory];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fileName = download.resumeFileName;
    if (!fileName.length) {
        fileName = [[NSUUID UUID].UUIDString stringByAppendingString:@".resume"];
        download.resumeFileName = fileName;
    }
    if (![data writeToFile:[self resumeFilePathForFileName:fileName] atomically:YES]) {
        LCUpdaterLog(@"Download pause failed to save resume data: %@ %@", download.appName, download.version);
        return;
    }
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    map[download.remoteURL.absoluteString] = @{
        @"file": fileName,
        @"appName": download.appName ?: @"",
        @"version": download.version ?: @"",
        @"bundleIdentifier": download.bundleIdentifier ?: @"",
        @"size": download.expectedSize ?: [NSNull null],
        @"sha256": download.expectedSHA256 ?: @"",
        @"received": @(download.receivedBytes)
    };
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
}

- (nullable NSData *)resumeDataForDownload:(LCUpdaterAppDownload *)download {
    if (!download.resumeFileName.length) {
        return nil;
    }
    return [NSData dataWithContentsOfFile:[self resumeFilePathForFileName:download.resumeFileName]];
}

- (void)clearResumeDataForDownload:(LCUpdaterAppDownload *)download {
    if (download.resumeFileName.length) {
        [[NSFileManager defaultManager] removeItemAtPath:[self resumeFilePathForFileName:download.resumeFileName] error:nil];
    }
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    [map removeObjectForKey:download.remoteURL.absoluteString];
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
}

/// Rebuild paused entries from the resume map, so a paused download
/// survives a LiveContainer relaunch and can be resumed from the
/// Downloads page.
- (void)restorePausedDownloads {
    NSDictionary *map = [[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    if (!map.count) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *staleKeys = [NSMutableArray array];
    for (NSString *urlString in map) {
        NSDictionary *d = LCSafeDictionary(map[urlString]);
        NSURL *url = [NSURL URLWithString:urlString];
        NSString *fileName = LCSafeString(d[@"file"]);
        if (!url || !fileName.length) {
            [staleKeys addObject:urlString];
            continue;
        }
        if (![fm fileExistsAtPath:[self resumeFilePathForFileName:fileName]]) {
            // Resume file gone (user cleared Caches, or a failed save):
            // drop the map entry too, or stale entries accumulate (N2).
            [staleKeys addObject:urlString];
            continue;
        }
        LCUpdaterAppDownload *download = [[LCUpdaterAppDownload alloc] init];
        download.appName = LCSafeString(d[@"appName"]) ?: @"";
        download.bundleIdentifier = LCSafeString(d[@"bundleIdentifier"]);
        download.version = LCSafeString(d[@"version"]) ?: @"";
        download.remoteURL = url;
        download.expectedSize = LCSafeNumber(d[@"size"]);
        download.expectedSHA256 = LCSafeString(d[@"sha256"]);
        download.state = LCUpdaterAppDownloadStatePaused;
        download.resumeFileName = fileName;
        download.expectedBytes = download.expectedSize.longLongValue;
        download.receivedBytes = [LCSafeNumber(d[@"received"]) longLongValue];
        [_downloads addObject:download];
        _byURL[urlString] = download;
    }
    if (staleKeys.count) {
        NSMutableDictionary *cleaned = [map mutableCopy];
        [cleaned removeObjectsForKeys:staleKeys];
        [[NSUserDefaults standardUserDefaults] setObject:cleaned forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    }
}

#pragma mark - Session delegate

static NSError *LCUpdaterDownloadCancelledError(void) {
    return [NSError errorWithDomain:@"LCAppUpdater.AppDownloads" code:-999 userInfo:@{NSLocalizedDescriptionKey: LCLocalized(@"已取消")}];
}

- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(__unused int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    dispatch_async(_queue, ^{
        LCUpdaterAppDownload *download = self->_byTask[downloadTask];
        if (!download || download.state != LCUpdaterAppDownloadStateDownloading) {
            return;
        }
        download.receivedBytes = totalBytesWritten;
        if (totalBytesExpectedToWrite > 0) {
            download.expectedBytes = totalBytesExpectedToWrite;
        }
        [self postProgressNotificationForDownload:download];
    });
}

/// The temp file is deleted after this returns, so it is first
/// renamed (same volume, instant) to a ".part" staging file next to
/// the archive. The expensive work — SHA-256 and pruning — then runs
/// asynchronously on _queue (S7): doing it here, synchronously on the
/// session delegate queue, froze other parallel downloads' progress
/// for 1-2s on a 1 GB IPA. didCompleteWithError: defers to that pass.
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    dispatch_sync(_queue, ^{
        LCUpdaterAppDownload *download = self->_byTask[downloadTask];
        if (!download) {
            return;
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        // An HTTP error body (e.g. a JSON error page) still arrives
        // here — never archive it as an IPA.
        NSHTTPURLResponse *http = [downloadTask.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)downloadTask.response : nil;
        if (http && http.statusCode >= 400) {
            download.finishErrorMessage = LCLocalizedFormat(@"下载失败（HTTP %ld）。", (long)http.statusCode);
            return;
        }
        NSDictionary *attrs = [fm attributesOfItemAtPath:location.path error:nil];
        int64_t size = [(NSNumber *)attrs[NSFileSize] longLongValue];
        if (size <= 0) {
            download.finishErrorMessage = LCLocalized(@"下载完成但没有收到文件。");
            return;
        }
        // ZIP magic: an IPA is a ZIP. This catches HTML error pages
        // that slipped past the status check (e.g. a 200 login page).
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:location.path];
        NSData *magic = [handle readDataOfLength:4];
        [handle closeFile];
        if (magic.length < 2 || ((const char *)magic.bytes)[0] != 'P' || ((const char *)magic.bytes)[1] != 'K') {
            download.finishErrorMessage = LCLocalized(@"下载内容不是有效的 IPA 文件（可能是登录页或错误页），已取消保存。");
            return;
        }
        if (download.expectedSize.longLongValue > 0 && size != download.expectedSize.longLongValue) {
            download.finishErrorMessage = LCLocalized(@"下载大小与软件源声明的不一致，已取消保存。");
            return;
        }
        NSString *dir = [self archiveDirectory];
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) {
            download.finishErrorMessage = LCLocalized(@"无法创建下载目录。");
            return;
        }
        NSString *fileName = [LCUpdaterAppDownloadManager archiveFileNameForAppName:download.appName version:download.version bundleIdentifier:download.bundleIdentifier];
        NSString *staged = [[dir stringByAppendingPathComponent:fileName] stringByAppendingString:@".part"];
        // Same version re-downloaded (e.g. re-tagged): the old staging
        // file, if any, is replaced.
        if (LCUpdaterPathIsContainedInDirectory(staged, dir, YES)) {
            LCUpdaterRemoveContainedRegularFile(staged, dir, nil);
        }
        if (![fm moveItemAtPath:location.path toPath:staged error:nil]) {
            download.finishErrorMessage = LCLocalized(@"无法保存下载的 IPA 文件。");
            return;
        }
        download.stagedPath = staged;
        download.receivedBytes = size;
        download.expectedBytes = size;
        // The verification pass below is enqueued before
        // didCompleteWithError:'s block (the session calls it after
        // this returns), so it always runs first on the serial queue —
        // and it owns the completion. The ".part" file is invisible to
        // the archive scan and is cleaned up at launch if a crash
        // leaves it behind.
        download.verifying = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(self->_queue, ^{
            LCUpdaterAppDownloadManager *strongSelf = weakSelf;
            if (strongSelf) {
                [strongSelf verifyStagedDownload:download];
            }
        });
    });
}

/// SHA-256 check, move to the archive, index, prune, complete. Must be
/// called on _queue (dispatched from didFinishDownloadingToURL:).
- (void)verifyStagedDownload:(LCUpdaterAppDownload *)download {
    NSString *staged = download.stagedPath;
    if (!staged.length) {
        return; // already handled (pause/cancel path owns the state)
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *archiveDir = [self archiveDirectory];
    if (download.state != LCUpdaterAppDownloadStateDownloading) {
        // Paused/cancelled while verification was queued: drop the
        // staging file; the pause/cancel path owns the state now.
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.stagedPath = nil;
        download.verifying = NO;
        LCUpdaterLog(@"Staged download dropped (no longer downloading): %@ %@", download.appName, download.version);
        return;
    }
    NSString *fileName = [LCUpdaterAppDownloadManager archiveFileNameForAppName:download.appName version:download.version bundleIdentifier:download.bundleIdentifier];
    NSString *dest = [[self archiveDirectory] stringByAppendingPathComponent:fileName];
    NSString *failure = nil;
    if (download.expectedSHA256.length) {
        NSString *sha = LCUpdaterSHA256OfFileAtPath(staged);
        if (!sha || [sha caseInsensitiveCompare:download.expectedSHA256] != NSOrderedSame) {
            failure = LCLocalized(@"下载内容与软件源声明的 SHA-256 不一致，已取消保存。");
        }
    }
    if (!failure) {
        // Same version re-downloaded (e.g. re-tagged): replace the old file.
        if (LCUpdaterPathIsContainedInDirectory(dest, archiveDir, YES)) {
            LCUpdaterRemoveContainedRegularFile(dest, archiveDir, nil);
        }
        if (![fm moveItemAtPath:staged toPath:dest error:nil]) {
            failure = LCLocalized(@"无法保存下载的 IPA 文件。");
        }
    }
    download.stagedPath = nil;
    download.verifying = NO;
    if (failure) {
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.finishErrorMessage = failure;
        [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadError(failure)];
        return;
    }
    [self recordArchiveIndexForFileName:fileName bundleIdentifier:download.bundleIdentifier appName:download.appName version:download.version expectedSize:download.expectedSize expectedSHA256:download.expectedSHA256];
    download.verifiedArchivePath = dest;
    [self pruneArchivesExceptPath:dest];
    [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:dest] error:nil];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(nullable NSError *)error {
    dispatch_async(_queue, ^{
        LCUpdaterAppDownload *download = self->_byTask[(NSURLSessionDownloadTask *)task];
        if (!download) {
            return; // already handled (the pause path owns its transition)
        }
        if (download.verifying) {
            // The async verification pass (S7) was enqueued before this
            // block and owns the completion; it always completes.
            return;
        }
        if (download.pausing) {
            // Pause landed after the file was already archived (the
            // finish/completion window): complete as a success, not
            // as a pause (S2).
            if (download.verifiedArchivePath.length) {
                download.pausing = NO;
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
                [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
            }
            return; // otherwise the resume-data block owns the transition
        }
        if (error) {
            if (error.code == NSURLErrorCancelled && [error.domain isEqualToString:NSURLErrorDomain]) {
                [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadCancelledError()];
            } else {
                NSHTTPURLResponse *http = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)task.response : nil;
                NSString *message = error.localizedDescription;
                if (http && http.statusCode >= 400) {
                    message = LCLocalizedFormat(@"下载失败（HTTP %ld）。", (long)http.statusCode);
                }
                [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadError(message)];
            }
            return;
        }
        if (download.finishErrorMessage.length) {
            [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadError(download.finishErrorMessage)];
            return;
        }
        if (download.verifiedArchivePath.length) {
            [self clearResumeDataForDownload:download];
            download.resumeFileName = nil;
            [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
        } else {
            [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadError(LCLocalized(@"下载完成但没有收到文件。"))];
        }
    });
}

#pragma mark - Prune

/// Per-app keep count, then the 2 GB global cap (oldest first). Never
/// deletes the just-archived file or a path protected by an install
/// handoff. Groups by bundle ID (B1) — two apps that sanitize to the
/// same display name are different apps; unindexed files fall back to
/// the parsed display name. Must be called on _queue.
- (void)pruneArchivesExceptPath:(nullable NSString *)exceptPath {
    NSUInteger keep = LCUpdaterAppArchiveKeepCount();
    NSArray<LCUpdaterArchivedIPA *> *all = [self scanArchivedIPAs]; // newest first
    NSMutableArray<LCUpdaterArchivePlanEntry *> *entries = [NSMutableArray arrayWithCapacity:all.count];
    for (LCUpdaterArchivedIPA *item in all) {
        NSString *key = item.bundleIdentifier.length ? item.bundleIdentifier : item.appName;
        NSString *entryPath = LCUpdaterArchivePathKey(item.filePath);
        [entries addObject:[LCUpdaterArchivePlanEntry entryWithPath:entryPath
                                                          groupKey:key
                                                              size:item.size]];
    }
    NSMutableSet<NSString *> *protectedPaths = [NSMutableSet set];
    NSDate *now = [NSDate date];
    for (NSString *path in _handoffs) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        if (handoff.completed || [handoff.protectionExpiry timeIntervalSinceDate:now] > 0) {
            [protectedPaths addObject:path];
        }
    }
    NSString *exceptKey = LCUpdaterArchivePathKey(exceptPath);
    NSArray<LCUpdaterArchivePlanEntry *> *plan = LCUpdaterPlanArchivePruning(
        entries,
        keep,
        LCUpdaterAppArchiveMaxBytes,
        protectedPaths,
        exceptKey.length ? exceptKey : nil);
    NSString *archiveDir = [self archiveDirectory];
    for (LCUpdaterArchivePlanEntry *entry in plan) {
        NSError *rawError = nil;
        if (LCUpdaterRemoveContainedRegularFile(entry.path, archiveDir, &rawError)) {
            [self removeArchiveIndexForFileName:entry.path.lastPathComponent];
            LCUpdaterLog(@"Archive pruned: %@", entry.path.lastPathComponent);
        } else if (LCUpdaterClassifyArchiveDeleteError(rawError) == LCUpdaterArchiveDeleteFailureNotFound) {
            [self removeArchiveIndexForFileName:entry.path.lastPathComponent];
        } else {
            LCUpdaterLog(@"Archive prune failed: %@ (%@)", entry.path.lastPathComponent, rawError.localizedDescription ?: @"unknown error");
        }
    }
}

#pragma mark - Delete / clear

- (void)pruneArchivesNow {
    dispatch_async(_queue, ^{
        [self reconcileInstallHandoffsOnQueueForce:YES];
        [self pruneArchivesExceptPath:nil];
        [self postChangeNotification];
    });
}

- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived completion:(nullable void (^)(NSError * _Nullable error))completion {
    [self deleteArchivedFileAtPath:archived.filePath completion:completion];
}

- (void)deleteArchivedFileAtPath:(NSString *)path completion:(nullable void (^)(NSError * _Nullable error))completion {
    if (!path.length) {
        if (completion) {
            NSError *error = LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorNotFound,
                                                         LCLocalized(@"该 IPA 文件已不存在，列表已刷新。"), nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(error);
            });
        }
        return;
    }
    NSString *key = LCUpdaterArchivePathKey(path);
    dispatch_async(_queue, ^{
        NSString *archiveDir = [self archiveDirectory];
        BOOL existedBefore = LCUpdaterPathIsContainedInDirectory(key, archiveDir, YES);
        [self reconcileInstallHandoffsOnQueueForce:YES];
        NSError *result = nil;
        BOOL changed = NO;
        LCUpdaterInstallHandoff *handoff = _handoffs[key];
        if (handoff && !handoff.completed && [handoff.protectionExpiry timeIntervalSinceNow] > 0) {
            result = LCUpdaterProtectedArchiveError(handoff.protectionExpiry);
        } else if (LCUpdaterPathIsContainedInDirectory(key, archiveDir, YES)) {
            NSError *rawError = nil;
            if (LCUpdaterRemoveContainedRegularFile(key, archiveDir, &rawError)) {
                [self removeArchiveIndexForFileName:key.lastPathComponent];
                [_handoffs removeObjectForKey:key];
                [self persistHandoffsOnQueue];
                changed = YES;
                LCUpdaterLog(@"Archive deleted: %@", key.lastPathComponent);
            } else {
                result = LCUpdaterArchiveRemovalError(rawError);
                LCUpdaterArchiveDeleteFailure failure = LCUpdaterClassifyArchiveDeleteError(rawError);
                if (failure == LCUpdaterArchiveDeleteFailureNotFound) {
                    [self removeArchiveIndexForFileName:key.lastPathComponent];
                    [_handoffs removeObjectForKey:key];
                    [self persistHandoffsOnQueue];
                    changed = YES;
                } else {
                    LCUpdaterLog(@"Archive delete failed: %@ (%@)", key.lastPathComponent, rawError.localizedDescription ?: @"unknown error");
                    if (handoff.completed && failure != LCUpdaterArchiveDeleteFailureBusy) {
                        [_handoffs removeObjectForKey:key];
                        [self persistHandoffsOnQueue];
                        changed = YES;
                    }
                }
            }
        } else {
            if (existedBefore) {
                // Reconcile just auto-deleted the file (keep count 0); the
                // requested end state is already satisfied.
                result = nil;
            } else {
                result = LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorNotFound,
                                                     LCLocalized(@"该 IPA 文件已不存在，列表已刷新。"), nil);
            }
            [self removeArchiveIndexForFileName:key.lastPathComponent];
            if (handoff) {
                [_handoffs removeObjectForKey:key];
                [self persistHandoffsOnQueue];
            }
            changed = YES;
        }
        if (changed) {
            [self postChangeNotification];
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(result);
            });
        }
    });
}

/// Verify an archived file before installing it (S1): size against the
/// expected size when the source declared one, SHA-256 when it did.
/// Archives recorded before 1.5.17 carry no expected values, so they
/// only get the basic sanity check (exists, non-empty). Runs on
/// _queue; completion runs on the main queue.
- (void)verifyArchivedFileAtPath:(NSString *)path
                    expectedSize:(nullable NSNumber *)expectedSize
                  expectedSHA256:(nullable NSString *)expectedSHA256
                      completion:(void (^)(BOOL valid))completion {
    if (!path.length) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO);
            });
        }
        return;
    }
    dispatch_async(_queue, ^{
        BOOL valid = YES;
        NSString *archiveDir = [self archiveDirectory];
        if (!LCUpdaterPathIsContainedInDirectory(path, archiveDir, YES)) {
            valid = NO;
        } else {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            int64_t size = [(NSNumber *)attrs[NSFileSize] longLongValue];
            if (!attrs || size <= 0) {
                valid = NO;
            } else if (expectedSize && size != expectedSize.longLongValue) {
                valid = NO;
                LCUpdaterLog(@"Archive verification failed (size %@ != %@): %@", @(size), expectedSize, path.lastPathComponent);
            } else if (expectedSHA256.length) {
                NSString *sha = LCUpdaterSHA256OfFileAtPath(path);
                if (!sha || [sha caseInsensitiveCompare:expectedSHA256] != NSOrderedSame) {
                    valid = NO;
                    LCUpdaterLog(@"Archive verification failed (SHA mismatch): %@", path.lastPathComponent);
                }
            }
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(valid);
            });
        }
    });
}

/// YES while the exact URL is queued in, or being downloaded by, a
/// serial batch (S4). Runs on _queue.
- (BOOL)isURLInBatch:(NSString *)urlString {
    if (!urlString.length) {
        return NO;
    }
    __block BOOL found = NO;
    dispatch_sync(_queue, ^{
        if ([self->_batchCurrent.remoteURL.absoluteString isEqualToString:urlString]) {
            found = YES;
            return;
        }
        for (NSDictionary *item in self->_batchQueue) {
            LCUpdaterAppDownloadRequest *request = item[@"request"];
            if ([request.remoteURL.absoluteString isEqualToString:urlString]) {
                found = YES;
                return;
            }
        }
    });
    return found;
}

- (void)clearAllArchivesWithCompletion:(nullable void (^)(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages))completion {
    dispatch_async(_queue, ^{
        [self reconcileInstallHandoffsOnQueueForce:YES];
        NSString *archiveDir = [self archiveDirectory];
        NSDate *now = [NSDate date];
        NSUInteger deleted = 0;
        NSMutableArray<NSString *> *skipped = [NSMutableArray array];
        BOOL handoffsChanged = NO;
        for (LCUpdaterArchivedIPA *item in [self scanArchivedIPAs]) {
            NSString *key = LCUpdaterArchivePathKey(item.filePath);
            LCUpdaterInstallHandoff *handoff = _handoffs[key];
            if (handoff && !handoff.completed && [handoff.protectionExpiry timeIntervalSinceDate:now] > 0) {
                NSString *message = LCLocalizedFormat(
                    @"%@ 仍处于安装保护期，LiveContainer 可能还在使用它。请在安装完成后重试；保护最晚于 %@ 自动解除。",
                    item.fileName,
                    LCUpdaterFormatRetryDate(handoff.protectionExpiry));
                [skipped addObject:message];
                continue;
            }
            NSError *rawError = nil;
            if (LCUpdaterRemoveContainedRegularFile(key, archiveDir, &rawError) ||
                LCUpdaterClassifyArchiveDeleteError(rawError) == LCUpdaterArchiveDeleteFailureNotFound) {
                deleted++;
                [self removeArchiveIndexForFileName:item.fileName];
                if (handoff) {
                    [_handoffs removeObjectForKey:key];
                    handoffsChanged = YES;
                }
            } else {
                NSError *localized = LCUpdaterArchiveRemovalError(rawError);
                [skipped addObject:LCLocalizedFormat(@"%@：%@", item.fileName, localized.localizedDescription)];
            }
        }
        if (handoffsChanged) {
            [self persistHandoffsOnQueue];
        }
        LCUpdaterLog(@"Archive cleared: %lu deleted, %lu skipped", (unsigned long)deleted, (unsigned long)skipped.count);
        [self postChangeNotification];
        if (completion) {
            NSArray<NSString *> *messages = [skipped copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(deleted, messages);
            });
        }
    });
}

#pragma mark - Batch

- (void)downloadBatch:(NSArray<LCUpdaterAppDownloadRequest *> *)requests
           completion:(void (^)(NSArray<NSDictionary *> *finished, NSArray<NSDictionary *> *failures, NSArray<NSDictionary *> *cancelled))completion {
    if (requests.count == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@[], @[], @[]);
            });
        }
        return;
    }
    dispatch_async(_queue, ^{
        self->_batchSerial++;
        NSString *token = [NSString stringWithFormat:@"batch-%lu", (unsigned long)self->_batchSerial];
        self->_batchResults[token] = [@{@"finished": [NSMutableArray array], @"failures": [NSMutableArray array], @"cancelled": [NSMutableArray array]} mutableCopy];
        if (completion) {
            self->_batchCompletions[token] = [completion copy];
        }
        for (LCUpdaterAppDownloadRequest *request in requests) {
            [self->_batchQueue addObject:@{@"request": request, @"batch": token}];
        }
        [self advanceBatch];
        [self postChangeNotification];
    });
}

- (BOOL)isBatchDownloading {
    __block BOOL running = NO;
    dispatch_sync(_queue, ^{
        running = self->_batchCurrent != nil || self->_batchQueue.count > 0;
    });
    return running;
}

/// Start the next queued batch item, or finish drained batches. Must be
/// called on _queue.
- (void)advanceBatch {
    if (_batchCurrent) {
        return;
    }
    if (_batchQueue.count == 0) {
        for (NSString *token in [_batchCompletions allKeys]) {
            NSDictionary *result = _batchResults[token];
            void (^completion)(NSArray *, NSArray *, NSArray *) = _batchCompletions[token];
            [_batchResults removeObjectForKey:token];
            [_batchCompletions removeObjectForKey:token];
            if (completion) {
                NSArray *finished = [result[@"finished"] copy] ?: @[];
                NSArray *failures = [result[@"failures"] copy] ?: @[];
                NSArray *cancelled = [result[@"cancelled"] copy] ?: @[];
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(finished, failures, cancelled);
                });
            }
        }
        return;
    }
    NSDictionary *item = _batchQueue.firstObject;
    [_batchQueue removeObjectAtIndex:0];
    LCUpdaterAppDownloadRequest *request = item[@"request"];
    NSString *token = item[@"batch"];
    __weak typeof(self) weakSelf = self;
    LCUpdaterAppDownload *download = [self downloadAppOnQueue:request completion:^(LCUpdaterAppDownload *d, __unused NSURL *fileURL, NSError *error) {
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        dispatch_async(strongSelf->_queue, ^{
            strongSelf->_batchCurrent = nil;
            NSMutableDictionary *result = strongSelf->_batchResults[token];
            if (error) {
                if ([error.domain isEqualToString:@"LCAppUpdater.AppDownloads"] && error.code == -999) {
                    // Cancelled, not failed (S3): stop queueing the
                    // rest of this batch and settle what it has. Only
                    // this batch's queued items are dropped — another
                    // batch sharing the queue is untouched.
                    NSMutableArray *cancelled = result[@"cancelled"];
                    [cancelled addObject:@{@"request": request}];
                    NSIndexSet *sameBatch = [strongSelf->_batchQueue indexesOfObjectsPassingTest:^BOOL(NSDictionary *obj, __unused NSUInteger idx, __unused BOOL *stop) {
                        return [obj[@"batch"] isEqualToString:token];
                    }];
                    [strongSelf->_batchQueue removeObjectsAtIndexes:sameBatch];
                    LCUpdaterLog(@"Batch download cancelled, stopping queue: %@ %@", request.appName, request.version);
                } else {
                    // A single failure is skipped and collected — it never
                    // stalls the queue.
                    NSMutableArray *failures = result[@"failures"];
                    [failures addObject:@{@"request": request, @"error": error}];
                    LCUpdaterLog(@"Batch download failed, skipping: %@ %@ (%@)", request.appName, request.version, error.localizedDescription);
                }
            } else {
                NSMutableArray *finished = result[@"finished"];
                [finished addObject:@{@"download": d, @"request": request}];
            }
            [strongSelf advanceBatch];
        });
    }];
    _batchCurrent = download;
}

@end
