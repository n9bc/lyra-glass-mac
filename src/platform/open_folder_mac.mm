// Lyra — show a folder in Finder (NSWorkspace).  See open_folder.h.

#include "platform/open_folder.h"

#import <AppKit/AppKit.h>

namespace lyra::platform {

void openFolder(const std::string &path)
{
    @autoreleasepool {
        NSString *p = [NSString stringWithUTF8String:path.c_str()];
        if (p == nil)
            return;   // not valid UTF-8
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:p isDirectory:YES]];
    }
}

}  // namespace lyra::platform
