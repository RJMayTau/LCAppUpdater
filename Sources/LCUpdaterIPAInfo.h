// LCAppUpdater — read Payload/*.app/Info.plist from an IPA (zip).
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface LCUpdaterIPAInfo : NSObject
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, copy, nullable) NSString *displayName;
@property (nonatomic, copy, nullable) NSString *minimumOSVersion;
@property (nonatomic, assign) int64_t fileSize;
@end
/// Synchronous, bounded (central directory + one entry, <=4MB plist).
/// Call off main thread. Nil when not a readable IPA.
LCUpdaterIPAInfo * _Nullable LCUpdaterReadIPAInfo(NSString *path);
NS_ASSUME_NONNULL_END
