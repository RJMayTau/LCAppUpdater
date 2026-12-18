// LCAppUpdater — download speed / ETA smoothing (Foundation only).
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// EMA update: previous<=0 seeds with sample; invalid sample keeps previous.
double LCUpdaterSmoothedSpeed(double previous, double sampleBytesPerSecond);
/// Seconds remaining, -1 unknown (no speed/total), 0 done.
double LCUpdaterDownloadETASeconds(int64_t received, int64_t expected, double speedBytesPerSecond);
NS_ASSUME_NONNULL_END
