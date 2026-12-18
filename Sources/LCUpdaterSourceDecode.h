#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, LCUpdaterSourceDecodeResult) {
    LCUpdaterSourceDecodePlaintext = 0,
    LCUpdaterSourceDecodeDecrypted,
    LCUpdaterSourceDecodeYSignRefetch,
    LCUpdaterSourceDecodeError,
};
/// Built-in 128 KB keystream; the only keystream used for decoding.
NSData *LCUpdaterBundledKeystream(void);
/// Decode a source response with the given keystream (callers pass the
/// built-in keystream). On YSignRefetch, outRefetchURL has signature
/// params stripped. Errors are localized user-facing messages.
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url,
    NSData * _Nullable keystream, NSData * _Nullable * _Nullable outData,
    NSURL * _Nullable * _Nullable outRefetchURL, NSString * _Nullable * _Nullable outError);
NS_ASSUME_NONNULL_END
