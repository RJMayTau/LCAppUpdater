// LCAppUpdater — defensive parsing of untrusted JSON values
// (Foundation only, host-testable). Implementations were moved
// verbatim out of LCUpdaterModel.m so the tolerance rules can
// be unit-tested without UIKit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

NSString * _Nullable LCSafeString(id _Nullable value);
NSArray * _Nullable LCSafeArray(id _Nullable value);
NSDictionary * _Nullable LCSafeDictionary(id _Nullable value);
NSNumber * _Nullable LCSafeNumber(id _Nullable value);
/// A04 type whitelist: only NSNumber/NSString carry a boolean.
/// Any other class (NSArray/NSDictionary/NSNull/custom objects that
/// happen to respond to boolValue) yields `fallback` — malformed
/// draft/prerelease/succeeded flags must never read as a plain NO
/// when the caller needs the safe-side value.
BOOL LCSafeBool(id _Nullable value, BOOL fallback);
NSDate * _Nullable LCSafeDate(id _Nullable value);
NSURL * _Nullable LCSafeURL(id _Nullable value, NSURL * _Nullable baseURL);

/// Bundle ID with surrounding whitespace removed (nil stays nil,
/// whitespace-only becomes @""). Sources and stored records pad
/// bundle IDs in the wild; every grouping/matching path compares
/// the trimmed form so a padded ID neither merges distinct apps
/// under a whitespace key nor fails to match its installed app.
/// Model bundleIdentifier setters apply this on assignment.
NSString * _Nullable LCTrimmedBundleIdentifier(NSString * _Nullable bundleIdentifier);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
