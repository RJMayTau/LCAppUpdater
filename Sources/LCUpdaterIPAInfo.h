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

typedef NS_ENUM(NSInteger, LCUpdaterIPAIdentityVerdict) {
    /// Bundle and version/build agree with the listing.
    LCUpdaterIPAIdentityOK = 0,
    /// Show a warning; install may proceed (version mismatch on a
    /// non-rollback install, or identity could not be verified).
    LCUpdaterIPAIdentityWarning,
    /// Do not hand off: bundle ID mismatch always blocks, and a
    /// version/build mismatch blocks rollback/backup installs
    /// (strictVersion), where installing the wrong build defeats
    /// the rollback itself.
    LCUpdaterIPAIdentityBlocked
};

/// Compare an IPA's actual identity against the listing that
/// offered it. Clean version and build compare separately: a
/// declared "1.2.3 (45)" matches version 1.2.3 + build 45, and a
/// declared clean version matches any build. `declaredBuild`
/// (when set) wins over a build suffix in `declaredVersion`.
/// A nil info (unreadable IPA) warns, or blocks when strict.
LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheck(
    LCUpdaterIPAInfo * _Nullable info,
    NSString * _Nullable expectedBundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    BOOL strictVersion);
NS_ASSUME_NONNULL_END
