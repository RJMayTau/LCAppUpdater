#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, LCUpdaterSourceDecodeResult) {
    LCUpdaterSourceDecodePlaintext = 0,
    LCUpdaterSourceDecodeDecrypted,
    LCUpdaterSourceDecodeYSignRefetch,
    LCUpdaterSourceDecodeError,
};
/// Keystream file imported by the user; takes precedence over the
/// built-in fallback below.
NSURL *LCUpdaterKeystreamFileURL(void);
NSData * _Nullable LCUpdaterImportedKeystream(void);
/// Built-in 128 KB fallback keystream.
NSData *LCUpdaterBundledKeystream(void);
/// Imported keystream if present, otherwise the built-in fallback.
NSData *LCUpdaterEffectiveKeystream(void);
/// Decode a source response. On YSignRefetch, outRefetchURL has signature
/// params stripped. Errors are localized user-facing messages.
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url,
    NSData * _Nullable keystream, NSData * _Nullable * _Nullable outData,
    NSURL * _Nullable * _Nullable outRefetchURL, NSString * _Nullable * _Nullable outError);
NS_ASSUME_NONNULL_END
