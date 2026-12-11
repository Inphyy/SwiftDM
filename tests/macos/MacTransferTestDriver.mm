#import <Foundation/Foundation.h>

#import "DownloadTransfer.h"
#import "DownloadQueue.h"

#include <cstdio>
#include <cstdlib>
#include <string_view>

int main(int argc, const char* argv[]) {
    @autoreleasepool {
        if (argc < 3 || argc > 6) {
            return 64;
        }
        const std::string_view mode = argc >= 4 ? argv[3] : "";
        const bool cancel = mode == "cancel";
        const bool queueMode = mode == "queue-pause" || mode == "queue-resume" || mode == "queue-batch" ||
                               mode == "queue-crash";
        NSURL* url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSURL* destination = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]];
        using swiftdm::DownloadState;
        if (queueMode && argc == 6) {
            NSURL* history = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[4]] isDirectory:YES];
            NSString* hash = [NSString stringWithUTF8String:argv[5]];
            NSUserDefaults* preferences = [[NSUserDefaults alloc] initWithSuiteName:NSUUID.UUID.UUIDString];
            [preferences removeVolatileDomainForName:NSArgumentDomain];
            [preferences setVolatileDomain:@{@"ParallelDownloads": @1, @"AutomaticRetries": @1}
                                   forName:NSArgumentDomain];
            __attribute__((objc_precise_lifetime)) SDMDownloadQueue* queue =
                [[SDMDownloadQueue alloc] initWithDirectory:history preferences:preferences];
            __weak SDMDownloadQueue* weakQueue = queue;
            __block BOOL pauseRequested = NO;
            __block BOOL retried = NO;
            queue.observer = ^(SDMDownloadItem* item, BOOL reload) {
              SDMDownloadQueue* queue = weakQueue;
              if (queue.activeCount > 1) std::exit(3);
              if (!item) return;
              const auto progress = item.progress;
              if (mode == "queue-pause" && !pauseRequested && progress.received > 0 &&
                  progress.state == DownloadState::Downloading) {
                  pauseRequested = YES;
                  [queue prepareToQuit:^{
                    std::exit(item.progress.state == DownloadState::Paused ? 4 : 3);
                  }];
              }
              if (progress.state == DownloadState::RetryWaiting) retried = YES;
              if (progress.state == DownloadState::Failed) {
                  std::fprintf(stderr, "%s\n", item.detail.UTF8String ?: "unknown failure");
                  std::exit(1);
              }
              if (progress.state == DownloadState::Completed) {
                  if (mode == "queue-resume") std::exit(0);
                  if (mode == "queue-batch" && queue.items.count == 2 &&
                      queue.items.firstObject.progress.state == DownloadState::Completed &&
                      queue.items.lastObject.progress.state == DownloadState::Completed) {
                      [queue removeItem:queue.items.firstObject];
                      std::exit(retried && queue.items.count == 1 ? 0 : 3);
                  }
              }
            };
            if (mode == "queue-resume") {
                SDMDownloadItem* item = queue.items.firstObject;
                if (queue.items.count != 1 || item.progress.state != DownloadState::Paused ||
                    ![item.destination isEqual:destination]) return 3;
                [queue resumeItem:item];
            } else {
                if (![queue addSource:url destination:destination expectedSHA256:hash]) return 3;
                if (mode == "queue-batch") {
                    NSURL* second = [destination URLByAppendingPathExtension:@"second"];
                    SDMDownloadItem* item = [queue addSource:url destination:second expectedSHA256:hash];
                    if (!item || item.progress.state != DownloadState::Queued) return 3;
                }
            }
            dispatch_main();
        }
        if (argc > 4) return 64;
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
