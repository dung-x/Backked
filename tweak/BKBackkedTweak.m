#import <Foundation/Foundation.h>
#import "BKHostInstaller.h"

/*
 This dylib is loaded by MobileSubstrate/ElleKit into Sileo and Zebra (see BackkedUI.plist).
 It adds a "Backked" tab when the host tab bar has room and falls back to a navigation-bar
 button otherwise.
*/
__attribute__((constructor))
static void BKBackkedTweakInitialize(void) {
    @autoreleasepool {
        BKInstallIntoHostApplication();
    }
}
