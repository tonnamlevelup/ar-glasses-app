#import <Foundation/Foundation.h>
/// ทำงานแล้วคืนสาเหตุถ้าระบบโยน exception ออกมา (nil = เรียบร้อย) Swift จับแบบนี้เองไม่ได้ แอปจะล้มทันที
FOUNDATION_EXPORT NSString * _Nullable ARCatch(void (NS_NOESCAPE ^ _Nonnull work)(void));
