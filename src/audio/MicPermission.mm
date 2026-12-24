// Lyra — macOS microphone permission.  See MicPermission.h.

#include "audio/MicPermission.h"

#import <AVFoundation/AVFoundation.h>

namespace lyra::audio {

MicAccess micAccess() {
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
    case AVAuthorizationStatusAuthorized:    return MicAccess::Granted;
    case AVAuthorizationStatusNotDetermined: return MicAccess::Undetermined;
    default:                                 return MicAccess::Denied;   // denied or restricted
    }
}

void requestMicAccess(std::function<void(bool granted)> done) {
    auto cb = std::make_shared<std::function<void(bool)>>(std::move(done));
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                             completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (*cb) (*cb)(granted);
        });
    }];
}

} // namespace lyra::audio
