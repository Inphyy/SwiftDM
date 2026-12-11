#import <Foundation/Foundation.h>

#import "DownloadTransfer.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>

int main(int argc, const char* argv[]) {
    @autoreleasepool {
        if (argc != 3 && argc != 4) {
            return 64;
        }
        const bool cancel = argc == 4 && std::strcmp(argv[3], "cancel") == 0;
        NSURL* url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSURL* destination = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]];
        __block SDMDownloadTransfer* transfer;
        __block BOOL cancellationSent = NO;
        transfer = [[SDMDownloadTransfer alloc]
            initWithURL:url
            destination:destination
            observer:^(swiftdm::DownloadProgress progress, NSString* detail) {
              if (cancel && !cancellationSent && progress.received > 0 &&
                  progress.state == swiftdm::DownloadState::Downloading) {
                  cancellationSent = YES;
                  [transfer cancel];
              }
              switch (progress.state) {
                  case swiftdm::DownloadState::Completed:
                      std::printf("completed %llu\n", static_cast<unsigned long long>(progress.received));
                      std::exit(0);
                  case swiftdm::DownloadState::Cancelled:
                      std::printf("cancelled %llu\n", static_cast<unsigned long long>(progress.received));
                      std::exit(detail ? 1 : 2);
                  case swiftdm::DownloadState::Failed:
                      std::fprintf(stderr, "%s\n", detail.UTF8String);
                      std::exit(1);
                  default:
                      break;
              }
            }];
        [transfer start];
        dispatch_main();
    }
}
