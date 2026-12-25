#import "Catch.h"
NSString *ARCatch(void (NS_NOESCAPE ^work)(void)) {
    @try { work(); return nil; }
    @catch (NSException *e) { return [NSString stringWithFormat:@"%@: %@", e.name, e.reason ?: @"-"]; }
}
