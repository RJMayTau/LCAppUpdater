#import <Foundation/Foundation.h>
#import "LCUpdaterReleaseAliasPolicy.h"
static int failures=0;
static void Expect(BOOL c, NSString *m){ if(!c){ failures++; NSLog(@"FAIL %@",m);} }
int main(void){ @autoreleasepool{
  NSDictionary *aliases=@{@"com.example.app|1.2.7":@"1.1.5 (42)"};
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"Com.Example.App",@"v1.2.7",@"1.1.5",@"42"),@"alias matches");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"1.2.8",@"1.1.5",@"42"),@"newer tag not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"1.2.7",@"1.1.4",@"42"),@"different installed not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"1.2.7",@"1.1.5",@"43"),@"build mismatch");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(nil,@"com.example.app",@"1.2.7",@"1.1.5",nil),@"nil aliases");
  if(failures) return 1; NSLog(@"alias tests passed"); return 0;
}}
