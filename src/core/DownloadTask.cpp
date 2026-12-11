#include "DownloadTask.hpp"

#include <limits>

namespace swiftdm {

DownloadTask::Generation DownloadTask::start(std::uint64_t received) {
    ++generation_;
    state_ = DownloadState::Connecting;
    received_ = received;
    total_.reset();
    sampleTime_ = {};
    lastWrite_ = {};
    sampleBytes_ = received;
    bytesPerSecond_ = 0;
    return generation_;
}

bool DownloadTask::isActive(Generation generation) const {
    return generation == generation_ && (state_ == DownloadState::Connecting || state_ == DownloadState::Downloading ||
                                          state_ == DownloadState::Verifying);
}

bool DownloadTask::acceptResponse(Generation generation, std::optional<std::uint64_t> total, Clock::time_point now) {
    if (generation != generation_ || state_ != DownloadState::Connecting || (total && *total < received_)) {
        return false;
    }
    total_ = total;
    sampleTime_ = now;
    lastWrite_ = now;
    state_ = DownloadState::Downloading;
    return true;
}

bool DownloadTask::canWrite(Generation generation, std::uint64_t bytes) const {
    return generation == generation_ && state_ == DownloadState::Downloading &&
           bytes <= total_.value_or(std::numeric_limits<std::uint64_t>::max()) - received_;
}

bool DownloadTask::recordWrite(Generation generation, std::uint64_t bytes, Clock::time_point now) {
    if (!canWrite(generation, bytes)) {
        return false;
    }
    received_ += bytes;
    if (bytes == 0) {
        return true;
    }
    lastWrite_ = now;
    constexpr auto sampleInterval = std::chrono::milliseconds(250);
    const auto elapsed = now - sampleTime_;
    if (elapsed >= sampleInterval) {
        const auto seconds = std::chrono::duration<double>(elapsed).count();
        bytesPerSecond_ = static_cast<double>(received_ - sampleBytes_) / seconds;
        sampleBytes_ = received_;
        sampleTime_ = now;
    }
    return true;
}

bool DownloadTask::canComplete(Generation generation) const {
    return generation == generation_ && (state_ == DownloadState::Downloading || state_ == DownloadState::Verifying) &&
           (!total_ || received_ == *total_);
}

bool DownloadTask::beginVerification(Generation generation) {
    if (state_ != DownloadState::Downloading || !canComplete(generation)) {
        return false;
    }
    state_ = DownloadState::Verifying;
    return true;
}

bool DownloadTask::complete(Generation generation) {
    if (!canComplete(generation)) {
        return false;
    }
    total_ = received_;
    state_ = DownloadState::Completed;
    return true;
}

bool DownloadTask::fail(Generation generation) {
    if (!isActive(generation)) {
        return false;
    }
    state_ = DownloadState::Failed;
    return true;
}

bool DownloadTask::cancel(Generation generation) {
    if (!isActive(generation)) {
        return false;
    }
    state_ = DownloadState::Cancelled;
    return true;
}

bool DownloadTask::pause(Generation generation) {
    if (!isActive(generation) || state_ == DownloadState::Verifying) {
        return false;
    }
    state_ = DownloadState::Paused;
    return true;
}

DownloadProgress DownloadTask::progress(Clock::time_point now) const {
    DownloadProgress result{state_, received_, total_, 0, std::nullopt};
    constexpr auto idleInterval = std::chrono::seconds(2);
    if (state_ == DownloadState::Downloading && now - lastWrite_ < idleInterval) {
        result.bytesPerSecond = bytesPerSecond_;
        if (total_ && bytesPerSecond_ > 0) {
            result.secondsRemaining = static_cast<double>(*total_ - received_) / bytesPerSecond_;
        }
    }
    return result;
}

}  // namespace swiftdm
