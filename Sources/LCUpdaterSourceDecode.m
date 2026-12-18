#import "LCUpdaterSourceDecode.h"
#import "LCUpdaterLocalization.h"
NSURL *LCUpdaterKeystreamFileURL(void) {
    NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [docs URLByAppendingPathComponent:@"LCAppUpdaterDownloads" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"keystream.bin"];
}
NSData *LCUpdaterImportedKeystream(void) {
    NSData *d = [NSData dataWithContentsOfURL:LCUpdaterKeystreamFileURL()];
    return d.length ? d : nil;
}
static LCUpdaterSourceDecodeResult Fail(NSString **e, NSString *m) { if (e) *e = m; return LCUpdaterSourceDecodeError; }
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url, NSData *keystream,
    NSData **outData, NSURL **outRefetchURL, NSString **outError) {
    if (outData) *outData = nil;
    if (outRefetchURL) *outRefetchURL = nil;
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    if (!dict) { if (outData) *outData = data; return LCUpdaterSourceDecodePlaintext; }
    if (dict[@"appstore_v2"]) {
        return Fail(outError, LCLocalized(@"This encrypted source rejected the request. It may require a different client or a signed link."));
    }
    id enc = dict[@"appstore"];
    if ([enc isKindOfClass:[NSString class]]) {
        if (!keystream.length) {
            return Fail(outError, LCLocalized(@"Encrypted source: import a keystream file in Settings first."));
        }
        NSData *cipher = [[NSData alloc] initWithBase64EncodedString:enc options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!cipher.length) return Fail(outError, LCLocalized(@"Encrypted source data is not valid base64."));
        if (cipher.length > keystream.length) {
            return Fail(outError, LCLocalized(@"Keystream file is too short for this encrypted source. Import a longer keystream in Settings."));
        }
        NSMutableData *plain = [NSMutableData dataWithLength:cipher.length];
        const uint8_t *c = cipher.bytes, *k = keystream.bytes; uint8_t *p = plain.mutableBytes;
        for (NSUInteger i = 0; i < cipher.length; i++) p[i] = c[i] ^ k[i];
        if (![NSJSONSerialization JSONObjectWithData:plain options:0 error:nil]) {
            return Fail(outError, LCLocalized(@"Decryption failed. The keystream file may not match this source."));
        }
        if (outData) *outData = plain;
        return LCUpdaterSourceDecodeDecrypted;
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
