// LCAppUpdater — lightweight diagnostics log (1.5.16, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLog.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"
#import "LCUpdaterLogPolicy.h"

static const NSUInteger LCUpdaterLogMaxBytes = 256 * 1024;

NSURL *LCUpdaterLogFileURL(void) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject;
    if (!dir.length) {
        return nil;
    }
    return [[NSURL fileURLWithPath:dir] URLByAppendingPathComponent:@"LCAppUpdater.log"];
}

static NSString *LCUpdaterLogRedacted(NSString *line) {
    return LCUpdaterLogRedactedLine(
        line,
        [[LCUpdaterService sharedService] gitHubToken],
        LCUpdaterHomePath());
}

void LCUpdaterLog(NSString *format, ...) {
    if (!format.length) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    // Serialized: two threads appending at once must not interleave lines,
    // and the timestamp formatting happens here too — NSDateFormatter is
    // not thread-safe, so it must not be shared across callers.
    static dispatch_queue_t queue;
    static dispatch_once_t queueOnce;
    dispatch_once(&queueOnce, ^{
        queue = dispatch_queue_create("com.lcappupdater.log", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(queue, ^{
        static NSDateFormatter *formatter;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            formatter = [[NSDateFormatter alloc] init];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        });
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [formatter stringFromDate:[NSDate date]], LCUpdaterLogRedacted(message)];
        NSURL *url = LCUpdaterLogFileURL();
        if (!url) {
            return;
        }
        NSData *existing = LCUpdaterLogDataAfterTrimming(
            [NSData dataWithContentsOfURL:url],
            [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
            LCUpdaterLogMaxBytes);
        NSMutableData *combined = [NSMutableData dataWithData:existing ?: [NSData data]];
        [combined appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [combined writeToURL:url atomically:YES];
    });
}

NSString *LCUpdaterLogContents(void) {
    NSURL *url = LCUpdaterLogFileURL();
    if (!url) {
        return @"";
    }
    NSData *data = [NSData dataWithContentsOfURL:url];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

void LCUpdaterLogClear(void) {
    NSURL *url = LCUpdaterLogFileURL();
    if (url) {
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
    }
}
