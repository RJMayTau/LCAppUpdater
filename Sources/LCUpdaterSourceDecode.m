#import "LCUpdaterSourceDecode.h"
#import "LCUpdaterLocalization.h"

/// XOR-decrypt and return the plaintext only when it is a JSON
/// object; nil for a too-short keystream or non-JSON plaintext.
static NSData *LCUpdaterXORDecryptedJSON(NSData *cipher, NSData *keystream) {
    if (!cipher.length || cipher.length > keystream.length) return nil;
    NSMutableData *plain = [NSMutableData dataWithLength:cipher.length];
    const uint8_t *c = cipher.bytes, *k = keystream.bytes;
    uint8_t *p = plain.mutableBytes;
    for (NSUInteger i = 0; i < cipher.length; i++) p[i] = c[i] ^ k[i];
    id decrypted = [NSJSONSerialization JSONObjectWithData:plain options:0 error:nil];
    return [decrypted isKindOfClass:[NSDictionary class]] ? plain : nil;
}
BOOL LCUpdaterSourceDataIsAppstoreV2Rejection(NSData *data) {
    if (!data.length) return NO;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    return [dict[@"appstore_v2"] isKindOfClass:[NSString class]];
}
static LCUpdaterSourceDecodeResult Fail(NSString **e, NSString *m) { if (e) *e = m; return LCUpdaterSourceDecodeError; }
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url, NSData *keystream,
    NSData **outData, NSURL **outRefetchURL, NSString **outError) {
    if (outData) *outData = nil;
    if (outRefetchURL) *outRefetchURL = nil;
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    if (!dict) { if (outData) *outData = data; return LCUpdaterSourceDecodePlaintext; }
    // appstore_v2 is a rejection token only when it is a string; a
    // non-string value is some other field and must not reject the source.
    if (LCUpdaterSourceDataIsAppstoreV2Rejection(data)) {
        return Fail(outError, LCLocalized(@"This encrypted source rejected the request. It may require a different client or a signed link."));
    }
    id enc = dict[@"appstore"];
    if (enc) {
        if (![enc isKindOfClass:[NSString class]] || ![enc length]) {
            return Fail(outError, LCLocalized(@"Encrypted source data is missing or is not valid base64."));
        }
        NSData *cipher = [[NSData alloc] initWithBase64EncodedString:enc options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!cipher.length) return Fail(outError, LCLocalized(@"Encrypted source data is missing or is not valid base64."));
        NSData *plain = nil;
        NSString *failure = nil;
        if (!keystream.length) {
            failure = LCLocalized(@"Encrypted source could not be decoded with the built-in keystream.");
        } else if (cipher.length > keystream.length) {
            failure = LCLocalized(@"This encrypted source is too large for the built-in keystream.");
        } else {
            plain = LCUpdaterXORDecryptedJSON(cipher, keystream);
            if (!plain) {
                failure = LCLocalized(@"Decryption failed. The built-in keystream may not match this source.");
            }
        }
        if (!plain) return Fail(outError, failure);
        if (outData) *outData = plain;
        return LCUpdaterSourceDecodeDecrypted;
    }
    // A plaintext AltStore source wins over the y/d/s wrapper markers:
    // a real source may carry unrelated y/d/s fields, and re-fetching it
    // without its signature would break a working source.
    if (([dict[@"name"] isKindOfClass:[NSString class]] &&
         [dict[@"name"] length] > 0) ||
        [dict[@"apps"] isKindOfClass:[NSArray class]]) {
        if (outData) *outData = data;
        return LCUpdaterSourceDecodePlaintext;
    }
    if (dict[@"y"] || dict[@"d"] || dict[@"s"]) {
        NSURLComponents *comp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        NSMutableArray *items = [NSMutableArray array];
        for (NSURLQueryItem *item in comp.queryItems ?: @[]) {
            NSString *n = item.name.lowercaseString;
            if (![n isEqualToString:@"signature"] && ![n isEqualToString:@"sign"] && ![n isEqualToString:@"sig"]) [items addObject:item];
        }
        comp.queryItems = items.count ? items : nil;
        NSURL *refetch = comp.URL;
        if (!refetch || [refetch.absoluteString isEqualToString:url.absoluteString]) {
            return Fail(outError, LCLocalized(@"This wrapped source could not be re-fetched without its signature."));
        }
        if (outRefetchURL) *outRefetchURL = refetch;
        return LCUpdaterSourceDecodeYSignRefetch;
    }
    if (outData) *outData = data;
    return LCUpdaterSourceDecodePlaintext;
}
