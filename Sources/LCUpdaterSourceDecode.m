#import "LCUpdaterSourceDecode.h"

/// XOR-decrypt and return the plaintext only when it is a JSON
/// object; nil for a too-short keystream or non-JSON plaintext.
static NSData *LCUpdaterXORDecryptedJSON(NSData *cipher, NSData *keystream) {
    if (!cipher.length || cipher.length > keystream.length) return nil;
    NSMutableData *plain = [NSMutableData dataWithLength:cipher.length];
    const uint8_t *c = cipher.bytes, *k = keystream.bytes;
    uint8_t *p = plain.mutableBytes;
    for (NSUInteger i = 0; i < cipher.length; i++) p[i] = c[i] ^ k[i];
    NSError *decryptParseError = nil;
    id decrypted = [NSJSONSerialization JSONObjectWithData:plain
        options:0 error:&decryptParseError];
    (void)decryptParseError; // non-JSON plaintext == wrong keystream
    return [decrypted isKindOfClass:[NSDictionary class]] ? plain : nil;
}
BOOL LCUpdaterSourceDataIsAppstoreV2Rejection(NSData *data) {
    if (!data.length) return NO;
    NSError *parseError = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data
        options:0 error:&parseError];
    (void)parseError; // unparseable == not a v2 rejection token
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    return [dict[@"appstore_v2"] isKindOfClass:[NSString class]];
}
static LCUpdaterSourceDecodeResult Fail(NSString **e, NSString *m) { if (e) *e = m; return LCUpdaterSourceDecodeError; }
static LCUpdaterSourceDecodeResult FailArgs(NSString **e, NSArray **args, NSString *m, NSArray *a) {
    if (e) *e = m;
    if (args) *args = a;
    return LCUpdaterSourceDecodeError;
}
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url, NSData *keystream,
    NSData **outData, NSURL **outRefetchURL, NSString **outError,
    NSArray **outErrorArguments) {
    if (outData) *outData = nil;
    if (outRefetchURL) *outRefetchURL = nil;
    if (outError) *outError = nil;
    if (outErrorArguments) *outErrorArguments = nil;
    NSError *parseError = nil;
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError] : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    if (!dict) {
        // An HTML error page / truncated body is an error, never a
        // plaintext source handed to the parser as an empty success.
        // Surface the parser's reason (position/message) so a broken
        // source is diagnosable from the error alone.
        NSString *reason = parseError.localizedDescription;
        return reason.length
            ? FailArgs(outError, outErrorArguments,
                       @"Source response is not valid JSON (%@).", @[reason])
            : Fail(outError, @"Source response is not valid JSON.");
    }
    // appstore_v2 is a rejection token only when it is a string; a
    // non-string value is some other field and must not reject the
    // source. Checked on the already-parsed dict (no second parse).
    if ([dict[@"appstore_v2"] isKindOfClass:[NSString class]]) {
        return Fail(outError, @"This encrypted source rejected the request. It may require a different client or a signed link.");
    }
    id enc = dict[@"appstore"];
    if (enc) {
        if (![enc isKindOfClass:[NSString class]] || ![enc length]) {
            return Fail(outError, @"Encrypted source data is missing or is not valid base64.");
        }
        NSData *cipher = [[NSData alloc] initWithBase64EncodedString:enc options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!cipher.length) return Fail(outError, @"Encrypted source data is missing or is not valid base64.");
        NSData *plain = nil;
        NSString *failure = nil;
        if (!keystream.length) {
            failure = @"Encrypted source could not be decoded with the built-in keystream.";
        } else if (cipher.length > keystream.length) {
            failure = @"This encrypted source is too large for the built-in keystream.";
        } else {
            plain = LCUpdaterXORDecryptedJSON(cipher, keystream);
            if (!plain) {
                failure = @"Decryption failed. The built-in keystream may not match this source.";
            }
        }
        if (!plain) return Fail(outError, failure);
        if (outData) *outData = plain;
        return LCUpdaterSourceDecodeDecrypted;
    }
    // A plaintext AltStore source wins over the y/d/s wrapper markers:
    // a real source may carry unrelated y/d/s fields, and re-fetching it
    // without its signature would break a working source.
    NSString *sourceName = [dict[@"name"] isKindOfClass:[NSString class]]
        ? [dict[@"name"] stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (sourceName.length > 0 ||
        [dict[@"apps"] isKindOfClass:[NSArray class]]) {
        if (outData) *outData = data;
        return LCUpdaterSourceDecodePlaintext;
    }
    // ysign wrapper: all three markers, non-empty strings. A lone
    // y/d/s field on some other JSON must not trigger a refetch
    // that strips signature parameters.
    if ([dict[@"y"] isKindOfClass:[NSString class]] && [dict[@"y"] length] &&
        [dict[@"d"] isKindOfClass:[NSString class]] && [dict[@"d"] length] &&
        [dict[@"s"] isKindOfClass:[NSString class]] && [dict[@"s"] length]) {
        NSURLComponents *comp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        NSMutableArray *items = [NSMutableArray array];
        for (NSURLQueryItem *item in comp.queryItems ?: @[]) {
            NSString *n = item.name.lowercaseString;
            if (![n isEqualToString:@"signature"] && ![n isEqualToString:@"sign"] && ![n isEqualToString:@"sig"]) [items addObject:item];
        }
        comp.queryItems = items.count ? items : nil;
        NSURL *refetch = comp.URL;
        if (!refetch || [refetch.absoluteString isEqualToString:url.absoluteString]) {
            return Fail(outError, @"This wrapped source could not be re-fetched without its signature.");
        }
        if (outRefetchURL) *outRefetchURL = refetch;
        return LCUpdaterSourceDecodeYSignRefetch;
    }
    // A JSON object with no source markers (no name/apps, no
    // appstore wrapper, no y/d/s) is not a source: handing it to
    // the parser as plaintext produced an empty "success" that
    // masked broken/moved source URLs. Fail loudly instead.
    return Fail(outError,
        @"Source response is JSON but not a recognized source format.");
}
