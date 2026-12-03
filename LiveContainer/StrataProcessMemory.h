#import <Foundation/Foundation.h>
void StrataStartProcessMemoryDiagnostics(NSString *group, NSString *guestName, NSString *executionMode, NSNumber *hostPID, NSNumber *helperPID, BOOL guestSharesProcess);
void StrataStartMemoryOverlaySampler(NSString *group, NSString *role, NSString *name);
