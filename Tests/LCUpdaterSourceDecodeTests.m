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
    NSLog(fails?@"%d FAIL":@"ALL PASS",fails); return fails?1:0;
}}
