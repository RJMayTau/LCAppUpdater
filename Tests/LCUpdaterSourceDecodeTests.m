#import <Foundation/Foundation.h>
#import "LCUpdaterSourceDecode.h"
static int fails=0;
#define CHECK(c) do{ if(!(c)){ NSLog(@"FAIL %d",__LINE__); fails++; } }while(0)
int main(void){ @autoreleasepool{
    NSData *out=nil; NSURL *re=nil; NSString *err=nil;
    NSData *plain=[@"{\"name\":\"x\",\"apps\":[]}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(plain,[NSURL URLWithString:@"https://a/b"],nil,&out,&re,&err)==LCUpdaterSourceDecodePlaintext);
    uint8_t ks[]={1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25};
    NSData *key=[NSData dataWithBytes:ks length:sizeof(ks)];
    NSMutableData *cipher=[NSMutableData dataWithLength:plain.length];
    const uint8_t *p=plain.bytes; uint8_t *c=cipher.mutableBytes;
    for(NSUInteger i=0;i<plain.length;i++) c[i]=p[i]^ks[i];
    NSDictionary *wrap=@{@"appstore":[cipher base64EncodedStringWithOptions:0]};
    NSData *wd=[NSJSONSerialization dataWithJSONObject:wrap options:0 error:nil];
    CHECK(LCUpdaterDecodeSourceData(wd,[NSURL URLWithString:@"https://a/b"],key,&out,&re,&err)==LCUpdaterSourceDecodeDecrypted);
    CHECK([out isEqualToData:plain]);
    CHECK(LCUpdaterDecodeSourceData(wd,[NSURL URLWithString:@"https://a/b"],nil,&out,&re,&err)==LCUpdaterSourceDecodeError);
    CHECK(LCUpdaterDecodeSourceData(wd,[NSURL URLWithString:@"https://a/b"],[NSData dataWithBytes:ks length:3],&out,&re,&err)==LCUpdaterSourceDecodeError);
    NSData *v2=[@"{\"appstore_v2\":\"AAAA\"}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(v2,[NSURL URLWithString:@"https://a/b"],key,&out,&re,&err)==LCUpdaterSourceDecodeError);
    NSData *ys=[@"{\"y\":\"1\",\"d\":\"2\",\"s\":\"3\"}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(ys,[NSURL URLWithString:@"https://a/b?signature=x&keep=1"],nil,&out,&re,&err)==LCUpdaterSourceDecodeYSignRefetch);
    CHECK([re.absoluteString isEqualToString:@"https://a/b?keep=1"]);
    // Plaintext name/apps wins over y/d/s markers.
    NSData *plainYS=[@"{\"name\":\"x\",\"apps\":[],\"y\":\"1\",\"s\":\"3\"}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(plainYS,[NSURL URLWithString:@"https://a/b?signature=x"],nil,&out,&re,&err)==LCUpdaterSourceDecodePlaintext);
    // Non-string appstore_v2 is not a rejection token.
    NSData *v2num=[@"{\"appstore_v2\":123,\"name\":\"x\",\"apps\":[]}" dataUsingEncoding:NSUTF8StringEncoding];
    // Rejection detection drives the compatible-UA retry.
    CHECK(LCUpdaterSourceDataIsAppstoreV2Rejection(v2));
    CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(v2num));
    CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(plain));
    CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(nil));
    CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection([NSData data]));
    CHECK(LCUpdaterDecodeSourceData(v2num,[NSURL URLWithString:@"https://a/b"],nil,&out,&re,&err)==LCUpdaterSourceDecodePlaintext);
    // Non-string appstore is an error, not plaintext.
    NSData *encNum=[@"{\"appstore\":123}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(encNum,[NSURL URLWithString:@"https://a/b"],key,&out,&re,&err)==LCUpdaterSourceDecodeError);
    // Decrypted payload must be a JSON object, not any JSON value.
    NSData *arrPlain=[@"[1,2,3]" dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *arrCipher=[NSMutableData dataWithLength:arrPlain.length];
    const uint8_t *ap=arrPlain.bytes; uint8_t *ac=arrCipher.mutableBytes;
    for(NSUInteger i=0;i<arrPlain.length;i++) ac[i]=ap[i]^ks[i];
    NSData *arrWrap=[NSJSONSerialization dataWithJSONObject:@{@"appstore":[arrCipher base64EncodedStringWithOptions:0]} options:0 error:nil];
    CHECK(LCUpdaterDecodeSourceData(arrWrap,[NSURL URLWithString:@"https://a/b"],key,&out,&re,&err)==LCUpdaterSourceDecodeError);
    // The built-in keystream decodes a payload encrypted with it.
    NSData *bundled = LCUpdaterBundledKeystream();
    CHECK(bundled.length == 131072);
    NSMutableData *bundledCipher = [NSMutableData dataWithLength:plain.length];
    const uint8_t *bk = bundled.bytes; uint8_t *bc = bundledCipher.mutableBytes;
    for(NSUInteger i=0;i<plain.length;i++) bc[i]=p[i]^bk[i];
    NSData *bundledWrap = [NSJSONSerialization dataWithJSONObject:@{@"appstore":[bundledCipher base64EncodedStringWithOptions:0]} options:0 error:nil];
    CHECK(LCUpdaterDecodeSourceData(bundledWrap,[NSURL URLWithString:@"https://a/b"],bundled,&out,&re,&err)==LCUpdaterSourceDecodeDecrypted);
    CHECK([out isEqualToData:plain]);
    // Non-JSON (HTML error page) is an error, not plaintext.
    NSData *html=[@"<html>404</html>" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(html,[NSURL URLWithString:@"https://a/b"],nil,&out,&re,&err)==LCUpdaterSourceDecodeError);
    // Lone y marker does not trigger ysign refetch.
    NSData *loneY=[@"{\"y\":\"1\"}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(LCUpdaterDecodeSourceData(loneY,[NSURL URLWithString:@"https://a/b?signature=x"],nil,&out,&re,&err)==LCUpdaterSourceDecodePlaintext);
    NSLog(fails?@"%d FAIL":@"ALL PASS",fails); return fails?1:0;
}}
