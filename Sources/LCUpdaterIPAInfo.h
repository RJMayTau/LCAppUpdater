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
    /// Show a warning; install may proceed after the user confirms
    /// (bundle/version mismatch on an ordinary install — encrypted
    /// sources may declare a synthetic bundle ID — or identity
    /// could not be verified).
    LCUpdaterIPAIdentityWarning,
    /// Do not hand off: a bundle/version/build mismatch blocks
    /// rollback/backup-guarded installs (strictVersion), where
    /// installing a different app/build defeats the rollback
    /// itself. Self-update/tweak identity is checked separately
    /// and stays strict.
    LCUpdaterIPAIdentityBlocked
};

/// Compare an IPA's actual identity against the listing that
/// offered it. Clean version and build compare separately: a
/// declared "1.2.3 (45)" matches version 1.2.3 + build 45, and a
/// declared clean version matches any build. `declaredBuild`
/// (when set) wins over a build suffix in `declaredVersion`.
/// A nil info (unreadable IPA) warns, or blocks when strict.
/// YES only when a valid declared size (positive integral) differs
/// from the actual byte count. A size mismatch alone warns at the
/// confirm sheet; it never rejects a download/archive by itself
/// (encrypted sources may declare rounded sizes). SHA-256 stays
/// strict wherever declared.
BOOL LCUpdaterDeclaredSizeMismatch(NSNumber * _Nullable declaredSize,
                                   int64_t actualSize);
LCUpdaterIPAIdentityVerdict LCUpdaterIPAIdentityCheck(
    LCUpdaterIPAInfo * _Nullable info,
    NSString * _Nullable expectedBundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    BOOL strictVersion);
NS_ASSUME_NONNULL_END
