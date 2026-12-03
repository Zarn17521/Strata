#import "StrataGuestMemory.h"
#import "../LiveContainer/StrataProcessMemory.h"
void StrataStartGuestMemoryDiagnostics(NSString *group, NSString *guestName, NSNumber *hostPID) {
    StrataStartProcessMemoryDiagnostics(group, guestName, @"guestExtension", hostPID, @(getpid()), YES);
}
