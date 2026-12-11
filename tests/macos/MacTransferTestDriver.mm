#import <Foundation/Foundation.h>

#import "DownloadTransfer.h"
#import "DownloadQueue.h"

#include <cstdio>
#include <cstdlib>
#include <string_view>

@interface SDMTestDownloadSettings : SDMDownloadSettings
@end

@implementation SDMTestDownloadSettings
- (NSString*)proxyPassword {
    return @"test-only-password";
}
@end

int main(int argc, const char* argv[]) {
    @autoreleasepool {
        if (argc < 3 || argc > 6) {
            return 64;
        }
        const std::string_view mode = argc >= 4 ? argv[3] : "";
        const bool cancel = mode == "cancel";
        const bool direct = mode == "queue-direct";
        const bool queueMode = mode == "queue-pause" || mode == "queue-resume" || mode == "queue-batch" ||
                               mode == "queue-crash" || mode == "queue-run" || mode == "queue-parallel" ||
                               mode == "queue-pause-segments" || mode == "queue-replace" || direct;
        NSURL* url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSURL* destination = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[2]]];
        using swiftdm::DownloadState;
        if (queueMode && argc == 6) {
            NSURL* history = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[4]] isDirectory:YES];
            NSString* hash = [NSString stringWithUTF8String:argv[5]];
            NSUserDefaults* preferences = [[NSUserDefaults alloc] initWithSuiteName:NSUUID.UUID.UUIDString];
            [preferences removeVolatileDomainForName:NSArgumentDomain];
            NSDictionary* environment = NSProcessInfo.processInfo.environment;
            const NSInteger parallel = mode == "queue-parallel" ? 2 : 1;
            NSDictionary* settings = @{
                @"mode": @([environment[@"SDM_TEST_MODE"] integerValue]),
                @"connections": @(environment[@"SDM_TEST_CONNECTIONS"] ? [environment[@"SDM_TEST_CONNECTIONS"] integerValue] : 4),
                @"taskLimit": @([environment[@"SDM_TEST_TASK_KBPS"] integerValue]),
                @"globalLimit": @([environment[@"SDM_TEST_GLOBAL_KBPS"] integerValue]),
                @"userAgent": environment[@"SDM_TEST_USER_AGENT"] ?: @"",
                @"proxyMode": @([environment[@"SDM_TEST_PROXY_MODE"] integerValue]),
                @"proxyHost": environment[@"SDM_TEST_PROXY_HOST"] ?: @"",
                @"proxyPort": @([environment[@"SDM_TEST_PROXY_PORT"] integerValue]),
                @"categories": @([environment[@"SDM_TEST_CATEGORIES"] boolValue]),
            };
            [preferences setVolatileDomain:@{@"ParallelDownloads": @(parallel), @"AutomaticRetries": @1,
                                             @"DownloadSettings": settings,
                                             @"DownloadDirectory": direct ? destination.path : @""}
                                   forName:NSArgumentDomain];
            __attribute__((objc_precise_lifetime)) SDMDownloadQueue* queue =
                [[SDMDownloadQueue alloc] initWithDirectory:history preferences:preferences];
            __weak SDMDownloadQueue* weakQueue = queue;
            __block BOOL pauseRequested = NO;
            __block BOOL retried = NO;
            queue.observer = ^(SDMDownloadItem* item, BOOL reload) {
              SDMDownloadQueue* queue = weakQueue;
              if (queue.activeCount > static_cast<NSUInteger>(parallel)) std::exit(3);
              if (!item) return;
              const auto progress = item.progress;
              if ((mode == "queue-pause" || mode == "queue-pause-segments") && !pauseRequested &&
                  progress.received > (mode == "queue-pause-segments" ? 2 * 1024 * 1024 : 0) &&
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
                  if (mode == "queue-resume" || mode == "queue-run" || mode == "queue-replace") std::exit(0);
                  if ((mode == "queue-parallel" || direct) && queue.items.count == 2 &&
                      queue.items.firstObject.progress.state == DownloadState::Completed &&
                      queue.items.lastObject.progress.state == DownloadState::Completed) std::exit(0);
                  if (mode == "queue-batch" && queue.items.count == 2 &&
                      queue.items.firstObject.progress.state == DownloadState::Completed &&
                      queue.items.lastObject.progress.state == DownloadState::Completed) {
                      [queue removeItem:queue.items.firstObject];
                      std::exit(retried && queue.items.count == 1 ? 0 : 3);
                  }
              }
            };
            if (direct) {
                SDMDownloadItem* first = [queue addSource:url expectedSHA256:hash];
                SDMDownloadItem* second = first ? [queue addSource:url expectedSHA256:hash] : nil;
                if (!second || second.progress.state != DownloadState::Queued) {
                    std::fprintf(stderr, "%s\n", queue.lastError.UTF8String ?: "unexpected queue state");
                    return 3;
                }
            } else if (mode == "queue-resume" || mode == "queue-replace") {
                SDMDownloadItem* item = queue.items.firstObject;
                if (queue.items.count != 1 || item.progress.state != DownloadState::Paused ||
                    ![item.destination isEqual:destination]) return 3;
                if (mode == "queue-replace") {
                    if (![queue replaceSource:url forItem:item]) return 3;
                } else {
                    [queue resumeItem:item];
                }
            } else {
                if (![queue addSource:url destination:destination expectedSHA256:hash]) return 3;
                if (mode == "queue-batch" || mode == "queue-parallel") {
                    NSURL* second = [destination URLByAppendingPathExtension:@"second"];
                    SDMDownloadItem* item = [queue addSource:url destination:second expectedSHA256:hash];
                    if (!item || (mode == "queue-batch" && item.progress.state != DownloadState::Queued)) return 3;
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
        if (mode == "proxy") {
            NSDictionary* environment = NSProcessInfo.processInfo.environment;
            SDMDownloadSettings* settings =
                [[SDMTestDownloadSettings alloc] initWithPreferences:NSUserDefaults.standardUserDefaults];
            settings.proxyMode = static_cast<SDMProxyMode>([environment[@"SDM_TEST_PROXY_MODE"] integerValue]);
            settings.proxyHost = @"127.0.0.1";
            settings.proxyPort = [environment[@"SDM_TEST_PROXY_PORT"] integerValue];
            settings.proxyUser = @"test-only-user";
            [transfer configureWithSettings:settings sharedBandwidth:nullptr];
        }
        [transfer start];
        dispatch_main();
    }
}
