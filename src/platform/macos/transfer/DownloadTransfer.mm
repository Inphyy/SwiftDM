#import "DownloadTransfer.h"

#import <Security/SecProtocolTypes.h>

#include "DownloadFile.hpp"

using swiftdm::DownloadTask;

@interface SDMDownloadTransfer () <NSURLSessionDataDelegate>

- (void)startOnWorker;
- (void)reportProgress;
- (void)scheduleProgress;
- (void)notifyObserverWithDetail:(NSString*)detail;
- (void)finishWithFailure:(NSString*)detail;
- (NSString*)fileError:(std::error_code)error action:(NSString*)action;
- (void)endSessionCancelling:(BOOL)cancel;

@end

@implementation SDMDownloadTransfer {
    NSURL* _url;
    NSURL* _destination;
    SDMDownloadObserver _observer;
    dispatch_queue_t _worker;
    NSURLSession* _session;
    NSURLSessionDataTask* _request;
    DownloadTask _task;
    DownloadTask::Generation _generation;
    swiftdm::DownloadFile _file;
    BOOL _started;
}

+ (BOOL)isDownloadURL:(NSURL*)url {
    NSString* scheme = url.scheme.lowercaseString;
    return url.host.length > 0 && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
}

- (instancetype)initWithURL:(NSURL*)url destination:(NSURL*)destination observer:(SDMDownloadObserver)observer {
    self = [super init];
    if (self) {
        _url = [url copy];
        _destination = [destination copy];
        _observer = [observer copy];
        _worker = dispatch_queue_create("com.github.inphyy.swiftdm.transfer", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)start {
    dispatch_async(_worker, ^{
      [self startOnWorker];
    });
}

- (void)cancel {
    dispatch_async(_worker, ^{
      if (!self->_task.cancel(self->_generation)) {
          return;
      }
      const auto error = self->_file.discard();
      [self endSessionCancelling:YES];
      [self notifyObserverWithDetail:error ? [self fileError:error action:@"清理临时文件"] : nil];
    });
}

- (void)startOnWorker {
    if (_started) {
        return;
    }
    _started = YES;
    _generation = _task.start();
    if (![SDMDownloadTransfer isDownloadURL:_url] || !_destination.isFileURL) {
        [self finishWithFailure:@"请输入有效的 HTTP 或 HTTPS 链接并选择保存位置。"];
        return;
    }

    NSString* temporaryName = [NSString stringWithFormat:@".SwiftDM-%@.part", NSUUID.UUID.UUIDString];
    const auto error = _file.open(_destination.URLByDeletingLastPathComponent.fileSystemRepresentation,
                                  _destination.lastPathComponent.fileSystemRepresentation,
                                  temporaryName.fileSystemRepresentation);
    if (error) {
        [self finishWithFailure:[self fileError:error action:@"创建临时文件"]];
        return;
    }

    NSURLSessionConfiguration* configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.timeoutIntervalForRequest = 60;
    configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60;
    if (@available(macOS 10.15, *)) {
        configuration.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv12;
    }
    NSOperationQueue* callbacks = [[NSOperationQueue alloc] init];
    callbacks.maxConcurrentOperationCount = 1;
    callbacks.underlyingQueue = _worker;
    _session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:callbacks];

    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:_url];
    [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    _request = [_session dataTaskWithRequest:request];
    [_request resume];
    [self reportProgress];
}

- (void)reportProgress {
    [self notifyObserverWithDetail:nil];
    [self scheduleProgress];
}

- (void)scheduleProgress {
    constexpr auto updateInterval = 250 * NSEC_PER_MSEC;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, updateInterval), _worker, ^{
      if (self->_task.isActive(self->_generation)) {
          [self reportProgress];
      }
    });
}

- (void)notifyObserverWithDetail:(NSString*)detail {
    const auto progress = _task.progress(DownloadTask::Clock::now());
    SDMDownloadObserver observer = _observer;
    dispatch_async(dispatch_get_main_queue(), ^{
      observer(progress, detail);
    });
}

- (void)finishWithFailure:(NSString*)detail {
    if (!_task.fail(_generation)) {
        return;
    }
    if (const auto cleanupError = _file.discard()) {
        detail = [NSString stringWithFormat:@"%@ %@", detail, [self fileError:cleanupError action:@"清理临时文件"]];
    }
    [self endSessionCancelling:YES];
    [self notifyObserverWithDetail:detail];
}

- (NSString*)fileError:(std::error_code)error action:(NSString*)action {
    if (error == std::errc::file_exists) {
        return @"保存位置已有同名文件。请使用其他文件名。";
    }
    if (error == std::errc::no_space_on_device) {
        return @"保存磁盘空间不足。请释放空间或选择其他位置。";
    }
    if (error == std::errc::permission_denied || error == std::errc::operation_not_permitted ||
        error == std::errc::read_only_file_system) {
        return @"无法写入保存位置。请选择允许写入的文件夹。";
    }
    NSString* reason = [NSError errorWithDomain:NSPOSIXErrorDomain code:error.value() userInfo:nil].localizedDescription;
    return [NSString stringWithFormat:@"%@失败（%@）。请检查保存位置。", action, reason];
}

- (void)endSessionCancelling:(BOOL)cancel {
    NSURLSession* session = _session;
    _request = nil;
    _session = nil;
    if (cancel) {
        [session invalidateAndCancel];
    } else {
        [session finishTasksAndInvalidate];
    }
}

- (void)URLSession:(NSURLSession*)session
                     task:(NSURLSessionTask*)task
    willPerformHTTPRedirection:(NSHTTPURLResponse*)response
               newRequest:(NSURLRequest*)request
        completionHandler:(void (^)(NSURLRequest*))completionHandler {
    if (task != _request || !_task.isActive(_generation)) {
        completionHandler(nil);
        return;
    }
    const BOOL downgradesHTTPS = [response.URL.scheme.lowercaseString isEqualToString:@"https"] &&
                                 [request.URL.scheme.lowercaseString isEqualToString:@"http"];
    if (![SDMDownloadTransfer isDownloadURL:request.URL] || downgradesHTTPS) {
        completionHandler(nil);
        [self finishWithFailure:@"下载链接重定向到了不安全的地址。请检查链接后重试。"];
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession*)session
               dataTask:(NSURLSessionDataTask*)dataTask
     didReceiveResponse:(NSURLResponse*)response
      completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (dataTask != _request || !_task.isActive(_generation)) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    NSHTTPURLResponse* http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse*)response : nil;
    if (http.statusCode != 200) {
        completionHandler(NSURLSessionResponseCancel);
        NSString* detail = [NSString stringWithFormat:@"下载服务器返回 HTTP %ld。请检查链接后重试。", (long)http.statusCode];
        [self finishWithFailure:detail];
        return;
    }
    std::optional<std::uint64_t> total;
    NSString* encoding = [[http valueForHTTPHeaderField:@"Content-Encoding"] lowercaseString];
    if (http.expectedContentLength >= 0 && (encoding.length == 0 || [encoding isEqualToString:@"identity"])) {
        total = static_cast<std::uint64_t>(http.expectedContentLength);
    }
    if (!_task.acceptResponse(_generation, total, DownloadTask::Clock::now())) {
        completionHandler(NSURLSessionResponseCancel);
        [self finishWithFailure:@"无法处理服务器响应。请重新开始下载。"];
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data {
    if (dataTask != _request || !_task.isActive(_generation)) {
        return;
    }
    if (!_task.canWrite(_generation, data.length)) {
        [self finishWithFailure:@"服务器返回的数据超过声明的文件大小。请检查链接后重试。"];
        return;
    }
    if (const auto error = _file.write(data.bytes, data.length)) {
        [self finishWithFailure:[self fileError:error action:@"写入下载文件"]];
        return;
    }
    _task.recordWrite(_generation, data.length, DownloadTask::Clock::now());
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error {
    if (task != _request || !_task.isActive(_generation)) {
        return;
    }
    if (error) {
        NSString* detail = [NSString stringWithFormat:@"连接失败（%@）。请检查网络和链接后重试。", error.localizedDescription];
        [self finishWithFailure:detail];
        return;
    }
    if (!_task.canComplete(_generation)) {
        [self finishWithFailure:@"收到的文件长度与服务器声明不一致。请重新下载。"];
        return;
    }
    if (const auto publishError = _file.publish()) {
        [self finishWithFailure:[self fileError:publishError action:@"保存下载文件"]];
        return;
    }
    _task.complete(_generation);
    _file.discard();
    [self endSessionCancelling:NO];
    [self notifyObserverWithDetail:nil];
}

@end
