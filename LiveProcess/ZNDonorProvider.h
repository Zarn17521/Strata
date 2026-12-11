#import <Foundation/Foundation.h>

/// Starts the built-in SideStore RAM Donor Provider when LiveProcess is hosting
/// SideStore. The provider is bound to the Library host PID learned during
/// rendezvous and lives only as long as this LiveProcess extension.
void ZNStartDonorProviderFromAppInfo(NSDictionary *appInfo);
