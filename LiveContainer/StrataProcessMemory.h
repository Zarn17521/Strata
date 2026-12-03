#import <Foundation/Foundation.h>
void StrataStartProcessMemoryDiagnostics(NSString *group, NSString *guestName, NSString *executionMode, NSNumber *hostPID, BOOL guestSharesHelperProcess);
void StrataStartMemoryOverlaySampler(NSString *group, NSString *role, NSString *name);
