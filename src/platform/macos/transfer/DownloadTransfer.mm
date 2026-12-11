#import "DownloadTransfer.h"
#import "DownloadSettings.h"

#import <Security/SecProtocolTypes.h>

#include <charconv>
#include <algorithm>
#include <limits>
#include <string_view>

#include "DownloadFile.hpp"

using swiftdm::DownloadTask;
using swiftdm::ByteRange;
using swiftdm::SegmentScheduler;

@interface SDMRangeRequest : NSObject
@property(nonatomic) std::uint64_t lease;
@property(nonatomic) ByteRange original;
@property(nonatomic, strong) NSURLSessionDataTask* task;
@property(nonatomic) BOOL accepted;
@end
@implementation SDMRangeRequest
@end

@interface SDMTransferEvent : NSObject
@property(nonatomic, strong) NSURLSessionTask* task;
@property(nonatomic, strong) NSData* data;
@property(nonatomic, strong) NSError* error;
@property(nonatomic) NSUInteger consumed;
@end
@implementation SDMTransferEvent
@end

@interface SDMDownloadTransfer () <NSURLSessionDataDelegate>

+ (std::optional<std::vector<ByteRange>>)rangesInCheckpoint:(NSDictionary*)checkpoint;
- (void)startOnWorker;
- (std::error_code)openDownloadAtOffset:(std::uint64_t)offset
                              identity:(std::optional<swiftdm::DownloadFileIdentity>)identity;
- (void)startRequestAtOffset:(std::uint64_t)offset;
- (NSMutableURLRequest*)requestWithRange:(NSString*)range;
- (void)startReading:(NSURLSessionDataTask*)task;
- (void)balanceSegments;
- (void)restartSequentialDownload;
- (BOOL)resetPartialFile;
- (void)reportProgress;
- (void)scheduleProgress;
- (void)notifyObserverWithDetail:(NSString*)detail;
- (void)finishWithFailure:(NSString*)detail retryable:(BOOL)retryable after:(NSTimeInterval)delay;
- (BOOL)saveCheckpointForPublication:(BOOL)publishing;
- (BOOL)clearCheckpoint;
- (NSString*)strongETag:(NSString*)value;
- (std::optional<std::uint64_t>)numberFromHeader:(NSString*)value;
- (std::optional<std::uint64_t>)validatePartialResponse:(NSHTTPURLResponse*)response
                                                offset:(std::uint64_t)offset
                                                   end:(std::optional<std::uint64_t>)end;
- (NSTimeInterval)retryDelayForResponse:(NSHTTPURLResponse*)response;
- (BOOL)isTransientNetworkError:(NSError*)error;
- (NSString*)fileError:(std::error_code)error action:(NSString*)action;
- (void)endSessionCancelling:(BOOL)cancel;
- (BOOL)knowsRequest:(NSURLSessionTask*)task;
- (void)drainEvents;
- (void)holdReads;
- (void)resumeReads;
- (void)writeEvent:(SDMTransferEvent*)event count:(NSUInteger)count;
- (void)finishRequest:(NSURLSessionTask*)task error:(NSError*)error;
- (void)publishDownload;

@end

@implementation SDMDownloadTransfer {
    NSURL* _url;
    NSURL* _destination;
    NSString* _temporaryName;
    NSURL* _checkpointURL;
    NSString* _expectedSHA256;
    SDMDownloadObserver _observer;
    dispatch_queue_t _worker;
    NSURLSession* _session;
    NSURLSessionDataTask* _request;
    NSURLSessionDataTask* _probe;
    NSMutableDictionary<NSNumber*, SDMRangeRequest*>* _rangeRequests;
    NSMutableArray<SDMTransferEvent*>* _events;
    NSMutableSet<NSURLSessionTask*>* _heldReads;
    NSUInteger _pendingBytes;
    BOOL _drainScheduled;
    BOOL _readsHeld;
    SDMDownloadSettings* _settings;
    swiftdm::DownloadBandwidth _bandwidth;
    std::shared_ptr<swiftdm::DownloadBandwidth> _sharedBandwidth;
    std::optional<SegmentScheduler> _segments;
    swiftdm::ConnectionController _connections;
    BOOL _sequentialOnly;
    BOOL _rangeVerified;
    BOOL _sourceWasUpdated;
    BOOL _verifyReplacement;
    DownloadTask::Clock::time_point _congestedUntil;
    DownloadTask::Clock::time_point _diskPauseUntil;
    DownloadTask _task;
    DownloadTask::Generation _generation;
    swiftdm::DownloadFile _file;
    NSString* _etag;
    NSString* _resource;
    DownloadTask::Clock::time_point _lastCheckpoint;
    std::uint64_t _checkpointBytes;
    std::uint64_t _requestOffset;
    std::optional<std::uint64_t> _priorTotal;
    BOOL _started;
    BOOL _fileOpen;
    BOOL _retrySuggested;
    NSTimeInterval _retryDelay;
}

+ (BOOL)isDownloadURL:(NSURL*)url {
    NSString* scheme = url.scheme.lowercaseString;
    return url.host.length > 0 && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
}

+ (NSDictionary*)checkpointAtURL:(NSURL*)url {
    if (!url) {
        return nil;
    }
    NSDictionary* checkpoint = [NSDictionary dictionaryWithContentsOfURL:url error:nil];
    if ((![checkpoint[@"version"] isEqual:@1] && ![checkpoint[@"version"] isEqual:@2]) ||
        ![checkpoint[@"bytes"] isKindOfClass:NSNumber.class] ||
        [checkpoint[@"bytes"] longLongValue] < 0) {
        return nil;
    }
    for (NSString* key in @[ @"total", @"device", @"inode", @"publishing" ]) {
        if (checkpoint[key] && ![checkpoint[key] isKindOfClass:NSNumber.class]) {
            return nil;
        }
    }
    if (checkpoint[@"total"] && ([checkpoint[@"total"] longLongValue] < 0 ||
                                 [checkpoint[@"total"] unsignedLongLongValue] < [checkpoint[@"bytes"] unsignedLongLongValue])) {
        return nil;
    }
    for (NSString* key in @[ @"etag", @"resource" ]) {
        if (checkpoint[key] && ![checkpoint[key] isKindOfClass:NSString.class]) {
            return nil;
        }
    }
    return [self rangesInCheckpoint:checkpoint] ? checkpoint : nil;
}

+ (std::optional<std::vector<ByteRange>>)rangesInCheckpoint:(NSDictionary*)checkpoint {
    std::vector<ByteRange> ranges;
    if (![checkpoint[@"version"] isEqual:@2]) {
        const auto count = [checkpoint[@"bytes"] unsignedLongLongValue];
        if (count) ranges.push_back({0, count});
        return ranges;
    }
    NSArray* saved = checkpoint[@"ranges"];
    if (![saved isKindOfClass:NSArray.class] || !checkpoint[@"total"]) return std::nullopt;
    const auto total = [checkpoint[@"total"] unsignedLongLongValue];
    std::uint64_t previous = 0;
    std::uint64_t count = 0;
    for (NSArray* pair in saved) {
        if (![pair isKindOfClass:NSArray.class] || pair.count != 2 ||
            ![pair[0] isKindOfClass:NSNumber.class] || ![pair[1] isKindOfClass:NSNumber.class]) return std::nullopt;
        const auto begin = [pair[0] unsignedLongLongValue];
        const auto end = [pair[1] unsignedLongLongValue];
        if (begin < previous || begin >= end || end > total) return std::nullopt;
        ranges.push_back({begin, end});
        previous = end;
        count += end - begin;
    }
    return count == [checkpoint[@"bytes"] unsignedLongLongValue] ? std::optional{ranges} : std::nullopt;
}
+ (BOOL)hasPublishedFileForCheckpoint:(NSDictionary*)checkpoint destination:(NSURL*)destination {
    if (![checkpoint[@"publishing"] boolValue] || !checkpoint[@"device"] || !checkpoint[@"inode"]) {
        return NO;
    }
    const swiftdm::DownloadFileIdentity identity{[checkpoint[@"device"] unsignedLongLongValue],
                                                  [checkpoint[@"inode"] unsignedLongLongValue]};
    return swiftdm::DownloadFile::matches(destination.fileSystemRepresentation, identity,
                                          [checkpoint[@"bytes"] unsignedLongLongValue]);
}

- (instancetype)initWithURL:(NSURL*)url destination:(NSURL*)destination observer:(SDMDownloadObserver)observer {
    NSString* name = [NSString stringWithFormat:@".SwiftDM-%@.part", NSUUID.UUID.UUIDString];
    return [self initWithURL:url destination:destination temporaryName:name checkpoint:nil expectedSHA256:nil
                    observer:observer];
}

- (instancetype)initWithURL:(NSURL*)url
                destination:(NSURL*)destination
              temporaryName:(NSString*)temporaryName
                 checkpoint:(NSURL*)checkpoint
             expectedSHA256:(NSString*)expectedSHA256
                   observer:(SDMDownloadObserver)observer {
    self = [super init];
    if (self) {
        _url = [url copy];
        _destination = [destination copy];
        _temporaryName = [temporaryName copy];
        _checkpointURL = [checkpoint copy];
        _expectedSHA256 = [expectedSHA256.lowercaseString copy];
        _observer = [observer copy];
        _worker = dispatch_queue_create("com.github.inphyy.swiftdm.transfer", DISPATCH_QUEUE_SERIAL);
        _rangeRequests = [NSMutableDictionary dictionary];
        _events = [NSMutableArray array];
        _heldReads = [NSMutableSet set];
    }
    return self;
}

- (void)configureWithSettings:(SDMDownloadSettings*)settings
              sharedBandwidth:(std::shared_ptr<swiftdm::DownloadBandwidth>)sharedBandwidth {
    _settings = settings;
    _sharedBandwidth = std::move(sharedBandwidth);
    [self setRateLimitBytesPerSecond:settings.perDownloadKBps * 1000];
}

- (void)setRateLimitBytesPerSecond:(std::uint64_t)bytesPerSecond {
    _bandwidth.setRate(bytesPerSecond);
}

- (void)setSourceWasUpdated:(BOOL)updated {
    _sourceWasUpdated = updated;
}

- (void)start {
    dispatch_async(_worker, ^{
      [self startOnWorker];
    });
}

- (void)pause {
    dispatch_async(_worker, ^{
      if (!self->_task.pause(self->_generation)) {
          return;
      }
      const BOOL saved = [self saveCheckpointForPublication:NO];
      const auto closeError = self->_file.preserve();
      self->_fileOpen = NO;
      [self endSessionCancelling:YES];
      NSString* detail = self->_task.progress(DownloadTask::Clock::now()).received && !self->_etag.length
                             ? @"服务器未提供可验证的文件版本。继续时将从头下载。"
                             : nil;
      if (!saved) {
          detail = @"无法保存本次下载进度，将从上次保存的位置继续。";
      } else if (closeError) {
          detail = [self fileError:closeError action:@"关闭临时文件"];
      }
      [self notifyObserverWithDetail:detail];
    });
}

- (void)cancel {
    dispatch_async(_worker, ^{
      if (!self->_task.cancel(self->_generation)) {
          return;
      }
      const auto error = self->_file.discard();
      self->_fileOpen = NO;
      const BOOL cleared = [self clearCheckpoint];
      [self endSessionCancelling:YES];
      [self notifyObserverWithDetail:error ? [self fileError:error action:@"清理临时文件"]
                                           : (cleared ? nil : @"无法删除此任务的进度记录。")];
    });
}

- (void)startOnWorker {
    if (_started) {
        return;
    }
    _started = YES;
    _generation = _task.start();
    if (![SDMDownloadTransfer isDownloadURL:_url] || !_destination.isFileURL) {
        [self finishWithFailure:@"请检查下载链接和默认下载目录。" retryable:NO after:0];
        return;
    }

    NSDictionary* checkpoint = [SDMDownloadTransfer checkpointAtURL:_checkpointURL];
    const BOOL sourceChanged = _sourceWasUpdated && ![checkpoint[@"source"] isEqual:_url.absoluteString];
    NSString* previousSource = checkpoint[@"source"] ?: checkpoint[@"resource"];
    NSURL* previous = previousSource.length ? [NSURL URLWithString:previousSource] : nil;
    const BOOL sameOrigin = [_url.scheme.lowercaseString isEqualToString:previous.scheme.lowercaseString] &&
        [_url.host.lowercaseString isEqualToString:previous.host.lowercaseString] &&
        (_url.port == previous.port || [_url.port isEqual:previous.port]);
    _verifyReplacement = sourceChanged && _expectedSHA256.length && sameOrigin;
    _etag = [self strongETag:checkpoint[@"etag"]];
    _resource = checkpoint[@"resource"];
    std::optional<swiftdm::DownloadFileIdentity> expectedIdentity;
    if (checkpoint[@"device"] && checkpoint[@"inode"]) {
        expectedIdentity = swiftdm::DownloadFileIdentity{[checkpoint[@"device"] unsignedLongLongValue],
                                                         [checkpoint[@"inode"] unsignedLongLongValue]};
    }
    const auto savedRanges = [SDMDownloadTransfer rangesInCheckpoint:checkpoint].value_or(std::vector<ByteRange>{});
    std::uint64_t offset = _etag.length && _resource.length && expectedIdentity && !savedRanges.empty() &&
                               (!sourceChanged || _verifyReplacement)
                               ? savedRanges.back().end : 0;
    if (checkpoint[@"total"]) {
        _priorTotal = [checkpoint[@"total"] unsignedLongLongValue];
    }
    if (!offset && ![self clearCheckpoint]) {
        [self finishWithFailure:@"无法更新下载进度记录。请检查应用数据目录。" retryable:NO after:0];
        return;
    }
    auto error = [self openDownloadAtOffset:offset identity:expectedIdentity];
    if (offset && (error == std::errc::no_such_file_or_directory || error == std::errc::result_out_of_range ||
                   error == std::errc::state_not_recoverable)) {
        _file.preserve();
        if (![self clearCheckpoint]) {
            [self finishWithFailure:@"无法清除旧的进度记录。" retryable:NO after:0];
            return;
        }
        offset = 0;
        error = [self openDownloadAtOffset:offset identity:std::nullopt];
    }
    if (error) {
        [self finishWithFailure:[self fileError:error action:@"打开临时文件"] retryable:NO after:0];
        return;
    }
    if (!offset) {
        _etag = nil;
        _resource = nil;
        _priorTotal.reset();
    }
    _fileOpen = YES;
    _checkpointBytes = offset ? [checkpoint[@"bytes"] unsignedLongLongValue] : 0;
    _lastCheckpoint = DownloadTask::Clock::now();

    NSURLSessionConfiguration* configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.timeoutIntervalForRequest = 60;
    configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60;
    configuration.HTTPMaximumConnectionsPerHost = std::max<NSUInteger>(1, _settings.maximumConnections);
    if (_settings && ![_settings configureSession:configuration]) {
        [self finishWithFailure:@"代理配置无效。请检查代理地址和端口。" retryable:NO after:0];
        return;
    }
    if (@available(macOS 10.15, *)) {
        configuration.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv12;
    }
    NSOperationQueue* callbacks = [[NSOperationQueue alloc] init];
    callbacks.maxConcurrentOperationCount = 1;
    callbacks.underlyingQueue = _worker;
    _session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:callbacks];
    if (offset && _priorTotal && [checkpoint[@"version"] isEqual:@2]) {
        _segments.emplace();
        _segments->restore(*_priorTotal, savedRanges);
        _generation = _task.start(_checkpointBytes);
        _connections.configure(_settings.segmentation, _settings.maximumConnections, _lastCheckpoint, _checkpointBytes);
        if (_checkpointBytes == *_priorTotal) {
            _task.acceptResponse(_generation, _priorTotal, _lastCheckpoint);
            [self publishDownload];
            return;
        }
        [self balanceSegments];
    } else {
        [self startRequestAtOffset:offset];
    }
    [self reportProgress];
}

- (std::error_code)openDownloadAtOffset:(std::uint64_t)offset
                              identity:(std::optional<swiftdm::DownloadFileIdentity>)identity {
    const char* directory = _destination.URLByDeletingLastPathComponent.fileSystemRepresentation;
    const char* filename = _destination.lastPathComponent.fileSystemRepresentation;
    const char* temporary = _temporaryName.fileSystemRepresentation;
    if (offset) {
        return _file.open(directory, filename, temporary, offset, identity);
    }
    auto error = _file.open(directory, filename, temporary);
    if (error == std::errc::file_exists && _checkpointURL) {
        _file.preserve();
        error = _file.open(directory, filename, temporary, 0);
    }
    return error;
}

- (void)startRequestAtOffset:(std::uint64_t)offset {
    _generation = _task.start(offset);
    _requestOffset = offset;
    NSString* range = offset ? [NSString stringWithFormat:@"bytes=%llu-", (unsigned long long)offset] : nil;
    _request = [_session dataTaskWithRequest:[self requestWithRange:range]];
    [self startReading:_request];
}

- (NSMutableURLRequest*)requestWithRange:(NSString*)range {
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:_url];
    [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    if (range) {
        [request setValue:range forHTTPHeaderField:@"Range"];
        [request setValue:_etag forHTTPHeaderField:@"If-Range"];
    }
    return request;
}

- (void)startReading:(NSURLSessionDataTask*)task {
    if (_readsHeld) {
        [_heldReads addObject:task];
    } else {
        [task resume];
    }
}

- (void)balanceSegments {
    const auto now = DownloadTask::Clock::now();
    const auto progress = _task.progress(now);
    if (!_segments) {
        constexpr std::uint64_t minimumTotal = 2 * 1024 * 1024;
        if (_sequentialOnly || !_request || !_etag.length || !_resource.length ||
            !progress.total || *progress.total < minimumTotal || !progress.received ||
            progress.received == *progress.total || _settings.segmentation == swiftdm::SegmentationMode::Single ||
            _settings.maximumConnections <= 1) {
            return;
        }
        _priorTotal = progress.total;
        if (!_rangeVerified) {
            if (!_probe) {
                _probe = [_session dataTaskWithRequest:[self requestWithRange:@"bytes=0-0"]];
                [self startReading:_probe];
            }
            return;
        }
        _segments.emplace();
        _segments->restore(*progress.total, {{0, progress.received}});
        const auto current = _segments->acquire(now, false);
        SDMRangeRequest* initial = [[SDMRangeRequest alloc] init];
        initial.lease = current->id;
        initial.original = {_requestOffset, *progress.total};
        initial.task = _request;
        initial.accepted = YES;
        _rangeRequests[@(_request.taskIdentifier)] = initial;
        _request = nil;
        _connections.configure(_settings.segmentation, _settings.maximumConnections, now, progress.received);
    }

    const BOOL congested = now < _congestedUntil || _events.count > 1;
    const auto target = _connections.sample(now, progress.received, congested);
    while (_segments->activeCount() > target) {
        SDMRangeRequest* newest = nil;
        for (SDMRangeRequest* request in _rangeRequests.objectEnumerator) {
            if (!newest || request.lease > newest.lease) newest = request;
        }
        _segments->release(newest.lease);
        [_rangeRequests removeObjectForKey:@(newest.task.taskIdentifier)];
        [_heldReads removeObject:newest.task];
        [newest.task cancel];
    }
    while (_segments->activeCount() < target) {
        const auto assignment = _segments->acquire(now, target > 1);
        if (!assignment) break;
        const auto range = assignment->range;
        NSString* header = [NSString stringWithFormat:@"bytes=%llu-%llu", (unsigned long long)range.begin,
                                                       (unsigned long long)(range.end - 1)];
        SDMRangeRequest* request = [[SDMRangeRequest alloc] init];
        request.lease = assignment->id;
        request.original = range;
        request.task = [_session dataTaskWithRequest:[self requestWithRange:header]];
        _rangeRequests[@(request.task.taskIdentifier)] = request;
        [self startReading:request.task];
    }
}

- (void)restartSequentialDownload {
    [_request cancel];
    [_probe cancel];
    _probe = nil;
    for (SDMRangeRequest* request in _rangeRequests.objectEnumerator) [request.task cancel];
    [_rangeRequests removeAllObjects];
    [_heldReads removeAllObjects];
    [_events removeAllObjects];
    _pendingBytes = 0;
    _readsHeld = NO;
    _segments.reset();
    _sequentialOnly = YES;
    if ([self resetPartialFile]) {
        [self startRequestAtOffset:0];
    } else {
        [self finishWithFailure:@"无法重建临时文件。请检查保存位置。" retryable:NO after:0];
    }
}

- (BOOL)resetPartialFile {
    if (![self clearCheckpoint] || _file.truncate(0)) {
        return NO;
    }
    _etag = nil;
    _resource = nil;
    _priorTotal.reset();
    _checkpointBytes = 0;
    _requestOffset = 0;
    _generation = _task.start();
    return YES;
}

- (void)reportProgress {
    [self balanceSegments];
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
    const BOOL retryable = _retrySuggested;
    const auto delay = _retryDelay;
    SDMDownloadObserver observer = _observer;
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_canRetry = retryable;
      self->_retryAfter = delay;
      observer(progress, detail);
    });
}

- (void)finishWithFailure:(NSString*)detail retryable:(BOOL)retryable after:(NSTimeInterval)delay {
    if (!_task.fail(_generation)) {
        return;
    }
    _retrySuggested = retryable;
    _retryDelay = delay;
    if (_checkpointURL) {
        if (_fileOpen && !_resource) {
            _file.preserve();
        } else if (_fileOpen) {
            if (![self saveCheckpointForPublication:NO]) {
                detail = [detail stringByAppendingString:@" 无法保存本次进度。"];
            }
            _file.preserve();
        }
    } else if (const auto cleanupError = _file.discard()) {
        detail = [NSString stringWithFormat:@"%@ %@", detail, [self fileError:cleanupError action:@"清理临时文件"]];
    }
    _fileOpen = NO;
    [self endSessionCancelling:YES];
    [self notifyObserverWithDetail:detail];
}

- (BOOL)saveCheckpointForPublication:(BOOL)publishing {
    if (!_checkpointURL || !_fileOpen) {
        return YES;
    }
    if (_file.flush()) {
        return NO;
    }
    const auto now = DownloadTask::Clock::now();
    const auto progress = _task.progress(now);
    NSMutableDictionary* checkpoint = [@{@"version": _segments ? @2 : @1, @"bytes": @(progress.received)} mutableCopy];
    if (_segments) {
        NSMutableArray* ranges = [NSMutableArray array];
        for (const auto& range : _segments->completed()) {
            [ranges addObject:@[@(range.begin), @(range.end)]];
        }
        checkpoint[@"ranges"] = ranges;
    }
    if (const auto total = progress.total ? progress.total : _priorTotal) {
        checkpoint[@"total"] = @(*total);
    }
    if (_etag.length) {
        checkpoint[@"etag"] = _etag;
    }
    if (_resource.length) {
        checkpoint[@"resource"] = _resource;
    }
    checkpoint[@"source"] = _url.absoluteString;
    const auto identity = _file.identity();
    if (!identity) {
        return NO;
    }
    checkpoint[@"device"] = @(identity->device);
    checkpoint[@"inode"] = @(identity->inode);
    checkpoint[@"publishing"] = @(publishing);
    NSData* data = [NSPropertyListSerialization dataWithPropertyList:checkpoint
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:nil];
    if (![data writeToURL:_checkpointURL options:NSDataWritingAtomic error:nil]) {
        return NO;
    }
    _checkpointBytes = progress.received;
    _lastCheckpoint = now;
    return YES;
}

- (BOOL)clearCheckpoint {
    if (!_checkpointURL) {
        return YES;
    }
    NSError* error;
    return [NSFileManager.defaultManager removeItemAtURL:_checkpointURL error:&error] ||
           ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileNoSuchFileError);
}

- (NSString*)strongETag:(NSString*)value {
    if (![value isKindOfClass:NSString.class] || value.length < 2 || ![value hasPrefix:@"\""] ||
        ![value hasSuffix:@"\""]) {
        return nil;
    }
    NSRange inside = NSMakeRange(1, value.length - 2);
    NSString* opaque = [value substringWithRange:inside];
    if ([opaque containsString:@"\""] ||
        [opaque rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
        [opaque rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        return nil;
    }
    return value;
}

- (std::optional<std::uint64_t>)numberFromHeader:(NSString*)value {
    const char* text = value.UTF8String;
    if (!text || !*text) {
        return std::nullopt;
    }
    const std::string_view digits(text);
    std::uint64_t number;
    const auto parsed = std::from_chars(digits.data(), digits.data() + digits.size(), number);
    return parsed.ec == std::errc{} && parsed.ptr == digits.data() + digits.size() ? std::optional{number}
                                                                                  : std::nullopt;
}

- (std::optional<std::uint64_t>)validatePartialResponse:(NSHTTPURLResponse*)response
                                                offset:(std::uint64_t)offset
                                                   end:(std::optional<std::uint64_t>)requestedEnd {
    if (![[self strongETag:[response valueForHTTPHeaderField:@"ETag"]] isEqualToString:_etag] ||
        (!_verifyReplacement && ![response.URL.absoluteString isEqualToString:_resource])) {
        return std::nullopt;
    }
    NSString* encoding = [response valueForHTTPHeaderField:@"Content-Encoding"].lowercaseString;
    if (encoding.length && ![encoding isEqualToString:@"identity"]) {
        return std::nullopt;
    }
    NSString* header = [response valueForHTTPHeaderField:@"Content-Range"];
    if (![header hasPrefix:@"bytes "]) {
        return std::nullopt;
    }
    NSArray<NSString*>* parts = [[header substringFromIndex:6] componentsSeparatedByString:@"/"];
    if (parts.count != 2) {
        return std::nullopt;
    }
    NSArray<NSString*>* bounds = [parts[0] componentsSeparatedByString:@"-"];
    if (bounds.count != 2) {
        return std::nullopt;
    }
    const auto start = [self numberFromHeader:bounds[0]];
    const auto end = [self numberFromHeader:bounds[1]];
    const auto total = [self numberFromHeader:parts[1]];
    if (!start || !end || !total || *start != offset || *start > *end || *end >= *total ||
        *end + 1 != requestedEnd.value_or(*total) ||
        *total > static_cast<std::uint64_t>(std::numeric_limits<std::int64_t>::max()) ||
        (_priorTotal && *_priorTotal != *total) ||
        (response.expectedContentLength >= 0 &&
         static_cast<std::uint64_t>(response.expectedContentLength) != *end - *start + 1)) {
        return std::nullopt;
    }
    return total;
}

- (NSTimeInterval)retryDelayForResponse:(NSHTTPURLResponse*)response {
    NSString* header = [response valueForHTTPHeaderField:@"Retry-After"];
    if (const auto seconds = [self numberFromHeader:header]) {
        return static_cast<double>(*seconds);
    }
    if (!header.length) {
        return 0;
    }
    NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"EEE',' dd MMM yyyy HH:mm:ss 'GMT'";
    NSDate* date = [formatter dateFromString:header];
    return date.timeIntervalSinceNow > 0 ? date.timeIntervalSinceNow : 0;
}

- (BOOL)isTransientNetworkError:(NSError*)error {
    if (![error.domain isEqualToString:NSURLErrorDomain]) {
        return NO;
    }
    switch (error.code) {
        case NSURLErrorTimedOut:
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorCannotFindHost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorNetworkConnectionLost:
        case NSURLErrorNotConnectedToInternet:
            return YES;
        default:
            return NO;
    }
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
    [_probe cancel];
    _probe = nil;
    _request = nil;
    _session = nil;
    [_rangeRequests removeAllObjects];
    [_heldReads removeAllObjects];
    [_events removeAllObjects];
    _pendingBytes = 0;
    if (cancel) {
        [session invalidateAndCancel];
    } else {
        [session finishTasksAndInvalidate];
    }
}

- (BOOL)knowsRequest:(NSURLSessionTask*)task {
    return task == _request || task == _probe || _rangeRequests[@(task.taskIdentifier)].task == task;
}

- (void)drainEvents {
    if (_drainScheduled) return;
    while (_events.count && _task.isActive(_generation)) {
        SDMTransferEvent* event = _events.firstObject;
        const NSUInteger remaining = event.data.length - event.consumed;
        const BOOL known = [self knowsRequest:event.task];
        if (!known || !event.data) {
            [_events removeObjectAtIndex:0];
            _pendingBytes -= remaining;
            if (known) [self finishRequest:event.task error:event.error];
            continue;
        }
        const auto now = DownloadTask::Clock::now();
        constexpr NSUInteger writeBlock = 64 * 1024;
        const auto granted = now >= _diskPauseUntil
            ? _bandwidth.take(std::min(remaining, writeBlock), now, _sharedBandwidth.get()) : 0;
        if (!granted) break;
        event.consumed += granted;
        _pendingBytes -= granted;
        if (event.consumed == event.data.length) [_events removeObjectAtIndex:0];
        [self writeEvent:event count:granted];
    }
    if (!_task.isActive(_generation)) return;
    if (!_events.count && DownloadTask::Clock::now() >= _diskPauseUntil) {
        [self resumeReads];
        return;
    }
    [self holdReads];
    _drainScheduled = YES;
    constexpr auto interval = 25 * NSEC_PER_MSEC;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, interval), _worker, ^{
      self->_drainScheduled = NO;
      [self drainEvents];
    });
}

- (void)holdReads {
    if (_readsHeld) return;
    _readsHeld = YES;
    if (_request) {
        [_request suspend];
        [_heldReads addObject:_request];
    }
    if (_probe) {
        [_probe suspend];
        [_heldReads addObject:_probe];
    }
    for (SDMRangeRequest* request in _rangeRequests.objectEnumerator) {
        [request.task suspend];
        [_heldReads addObject:request.task];
    }
}

- (void)resumeReads {
    if (!_readsHeld) return;
    _readsHeld = NO;
    for (NSURLSessionTask* task in _heldReads) [task resume];
    [_heldReads removeAllObjects];
}

- (void)writeEvent:(SDMTransferEvent*)event count:(NSUInteger)count {
    const auto start = DownloadTask::Clock::now();
    SDMRangeRequest* request = _rangeRequests[@(event.task.taskIdentifier)];
    const auto range = request ? _segments->remaining(request.lease) : std::nullopt;
    const auto offset = range ? range->begin : _task.progress(start).received;
    auto bytes = count;
    if (range && bytes > range->end - offset && range->end < request.original.end) {
        bytes = static_cast<NSUInteger>(range->end - offset);
    }
    if ((request && (!request.accepted || !range || bytes > range->end - offset)) ||
        !_task.canWrite(_generation, bytes)) {
        [self finishWithFailure:@"服务器返回的数据超出请求范围。" retryable:NO after:0];
        return;
    }
    const auto* input = static_cast<const std::byte*>(event.data.bytes) + event.consumed - count;
    if (const auto error = _file.write(input, bytes, offset)) {
        [self finishWithFailure:[self fileError:error action:@"写入下载文件"] retryable:NO after:0];
        return;
    }
    const auto now = DownloadTask::Clock::now();
    if (now - start >= std::chrono::milliseconds(50)) {
        _congestedUntil = now + std::chrono::seconds(2);
        _diskPauseUntil = now + std::chrono::milliseconds(25);
    }
    _task.recordWrite(_generation, bytes, now);
    if (request && bytes) _segments->record(request.lease, bytes, now);
    constexpr auto checkpointPeriod = std::chrono::seconds(2);
    constexpr std::uint64_t checkpointChunk = 8 * 1024 * 1024;
    if (_checkpointURL && (now - _lastCheckpoint >= checkpointPeriod ||
                           _task.progress(now).received - _checkpointBytes >= checkpointChunk)) {
        if (![self saveCheckpointForPublication:NO]) {
            [self finishWithFailure:@"无法保存下载进度。请检查可用磁盘空间及权限。" retryable:NO after:0];
            return;
        }
        const auto flushed = DownloadTask::Clock::now();
        if (flushed - now >= std::chrono::milliseconds(50)) {
            _congestedUntil = flushed + std::chrono::seconds(2);
            _diskPauseUntil = flushed + std::chrono::milliseconds(25);
        }
    }
    if (range && offset + bytes == range->end && range->end < request.original.end) {
        [request.task cancel];
        [self finishRequest:request.task error:nil];
    }
}

- (void)finishRequest:(NSURLSessionTask*)task error:(NSError*)error {
    if (error) {
        NSString* detail = [NSString stringWithFormat:@"连接失败（%@）。请检查网络和链接后重试。", error.localizedDescription];
        [self finishWithFailure:detail retryable:[self isTransientNetworkError:error] after:0];
        return;
    }
    SDMRangeRequest* request = _rangeRequests[@(task.taskIdentifier)];
    if (request) {
        const auto range = _segments->remaining(request.lease);
        if (!request.accepted || !range || range->begin != range->end) {
            [self finishWithFailure:@"收到的分段长度与服务器声明不一致。" retryable:YES after:0];
            return;
        }
        _segments->release(request.lease);
        [_rangeRequests removeObjectForKey:@(task.taskIdentifier)];
        [_heldReads removeObject:task];
        if (!_task.canComplete(_generation) || _rangeRequests.count) {
            [self balanceSegments];
            return;
        }
    }
    [self publishDownload];
}

- (void)publishDownload {
    if (!_task.canComplete(_generation)) {
        [self finishWithFailure:@"收到的文件长度与服务器声明不一致。请重新下载。" retryable:YES after:0];
        return;
    }
    if (_expectedSHA256.length) {
        _task.beginVerification(_generation);
        [self notifyObserverWithDetail:nil];
        const auto length = _task.progress(DownloadTask::Clock::now()).received;
        if (const auto hashError = _file.verifySHA256(_expectedSHA256.UTF8String, length)) {
            if (hashError == std::errc::illegal_byte_sequence) {
                [self clearCheckpoint];
                _file.discard();
                _fileOpen = NO;
                _generation = _task.start();
                [self finishWithFailure:@"SHA-256 不匹配。请核对来源和校验值后重新下载。" retryable:NO after:0];
            } else {
                [self finishWithFailure:[self fileError:hashError action:@"校验下载文件"] retryable:NO after:0];
            }
            return;
        }
    }
    if (![self saveCheckpointForPublication:YES]) {
        [self finishWithFailure:@"无法保存下载完成记录。" retryable:NO after:0];
        return;
    }
    if (const auto publishError = _file.publish()) {
        [self finishWithFailure:[self fileError:publishError action:@"保存下载文件"] retryable:NO after:0];
        return;
    }
    _task.complete(_generation);
    _file.discard();
    _fileOpen = NO;
    [self endSessionCancelling:NO];
    [self notifyObserverWithDetail:nil];
}

- (void)URLSession:(NSURLSession*)session
                     task:(NSURLSessionTask*)task
      didReceiveChallenge:(NSURLAuthenticationChallenge*)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential*))completionHandler {
    NSURLProtectionSpace* space = challenge.protectionSpace;
    if (_settings.proxyMode >= SDMProxyHTTP && space.isProxy && _settings.proxyUser.length &&
        [space.host caseInsensitiveCompare:_settings.proxyHost] == NSOrderedSame &&
        space.port == static_cast<NSInteger>(_settings.proxyPort) && !challenge.previousFailureCount) {
        NSURLCredential* credential = [NSURLCredential credentialWithUser:_settings.proxyUser
                                                                  password:_settings.proxyPassword
                                                               persistence:NSURLCredentialPersistenceNone];
        completionHandler(NSURLSessionAuthChallengeUseCredential, credential);
    } else {
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    }
}

- (void)URLSession:(NSURLSession*)session
                     task:(NSURLSessionTask*)task
    willPerformHTTPRedirection:(NSHTTPURLResponse*)response
               newRequest:(NSURLRequest*)request
        completionHandler:(void (^)(NSURLRequest*))completionHandler {
    if (![self knowsRequest:task] || !_task.isActive(_generation)) {
        completionHandler(nil);
        return;
    }
    const BOOL downgradesHTTPS = [response.URL.scheme.lowercaseString isEqualToString:@"https"] &&
                                 [request.URL.scheme.lowercaseString isEqualToString:@"http"];
    if (![SDMDownloadTransfer isDownloadURL:request.URL] || downgradesHTTPS) {
        completionHandler(nil);
        [self finishWithFailure:@"下载链接重定向到了不安全的地址。请检查链接后重试。" retryable:NO after:0];
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession*)session
               dataTask:(NSURLSessionDataTask*)dataTask
     didReceiveResponse:(NSURLResponse*)response
      completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (![self knowsRequest:dataTask] || !_task.isActive(_generation)) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    NSHTTPURLResponse* http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse*)response : nil;
    const NSInteger status = http.statusCode;
    if (dataTask == _probe) {
        _rangeVerified = status == 206 && [self validatePartialResponse:http offset:0 end:1].has_value();
        _sequentialOnly = !_rangeVerified;
        [_heldReads removeObject:_probe];
        _probe = nil;
        completionHandler(NSURLSessionResponseCancel);
        [self balanceSegments];
        return;
    }
    SDMRangeRequest* range = _rangeRequests[@(dataTask.taskIdentifier)];
    if (range) {
        const auto total = status == 206
            ? [self validatePartialResponse:http offset:range.original.begin end:range.original.end] : std::nullopt;
        if (!total) {
            completionHandler(NSURLSessionResponseCancel);
            if (status == 429 || status == 503) {
                [self finishWithFailure:@"服务器暂时限制下载请求。" retryable:YES after:[self retryDelayForResponse:http]];
            } else {
                [self restartSequentialDownload];
            }
            return;
        }
        range.accepted = YES;
        if (_task.progress(DownloadTask::Clock::now()).state == swiftdm::DownloadState::Connecting) {
            _task.acceptResponse(_generation, total, DownloadTask::Clock::now());
        }
        completionHandler(NSURLSessionResponseAllow);
        return;
    }
    std::optional<std::uint64_t> total;
    if (_requestOffset && status == 206) {
        total = [self validatePartialResponse:http offset:_requestOffset end:std::nullopt];
    }
    if (_requestOffset && (status == 416 || (status == 206 && !total))) {
        completionHandler(NSURLSessionResponseCancel);
        if ([self resetPartialFile]) {
            [self startRequestAtOffset:0];
        } else {
            [self finishWithFailure:@"无法重建临时文件。请检查保存位置。" retryable:NO after:0];
        }
        return;
    }
    if (status == 200) {
        if (_requestOffset && ![self resetPartialFile]) {
            completionHandler(NSURLSessionResponseCancel);
            [self finishWithFailure:@"无法重建临时文件。请检查保存位置。" retryable:NO after:0];
            return;
        }
        NSString* encoding = [http valueForHTTPHeaderField:@"Content-Encoding"].lowercaseString;
        const BOOL identity = !encoding.length || [encoding isEqualToString:@"identity"];
        if (identity && http.expectedContentLength >= 0) {
            total = static_cast<std::uint64_t>(http.expectedContentLength);
        }
        _etag = identity ? [self strongETag:[http valueForHTTPHeaderField:@"ETag"]] : nil;
        _resource = http.URL.absoluteString;
    } else if (status != 206 || !total) {
        completionHandler(NSURLSessionResponseCancel);
        const BOOL retryable = status == 408 || status == 429 || status == 500 || status == 502 || status == 503 ||
                               status == 504;
        NSString* detail = [NSString stringWithFormat:@"下载服务器返回 HTTP %ld。请检查链接后重试。", (long)status];
        [self finishWithFailure:detail retryable:retryable after:[self retryDelayForResponse:http]];
        return;
    }
    if (!_task.acceptResponse(_generation, total, DownloadTask::Clock::now())) {
        completionHandler(NSURLSessionResponseCancel);
        [self finishWithFailure:@"无法处理服务器响应。请重新开始下载。" retryable:NO after:0];
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data {
    if (![self knowsRequest:dataTask] || !_task.isActive(_generation) || !data.length) {
        return;
    }
    constexpr NSUInteger bufferLimit = 4 * 1024 * 1024;
    if (data.length > bufferLimit - _pendingBytes) {
        [self finishWithFailure:@"接收缓冲区已满。请降低下载并发数后重试。" retryable:YES after:0];
        return;
    }
    SDMTransferEvent* event = [[SDMTransferEvent alloc] init];
    event.task = dataTask;
    event.data = data;
    _pendingBytes += data.length;
    [_events addObject:event];
    [self drainEvents];
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error {
    if (![self knowsRequest:task] || !_task.isActive(_generation)) {
        return;
    }
    if (task == _probe) {
        [_heldReads removeObject:_probe];
        _probe = nil;
        _sequentialOnly = YES;
        return;
    }
    SDMTransferEvent* event = [[SDMTransferEvent alloc] init];
    event.task = task;
    event.error = error;
    [_events addObject:event];
    [self drainEvents];
}

@end
