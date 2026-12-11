#pragma once

#include <chrono>
#include <cstdint>
#include <optional>

namespace swiftdm {

enum class DownloadState {
    Ready, Connecting, Downloading, Completed, Failed, Cancelled, Queued, Paused, RetryWaiting, Verifying
};

struct DownloadProgress {
    DownloadState state;
    std::uint64_t received;
    std::optional<std::uint64_t> total;
    double bytesPerSecond;
    std::optional<double> secondsRemaining;
};

class DownloadTask {
public:
    using Clock = std::chrono::steady_clock;
    using Generation = std::uint64_t;

    Generation start(std::uint64_t received = 0);
    bool isActive(Generation generation) const;
    bool acceptResponse(Generation generation, std::optional<std::uint64_t> total, Clock::time_point now);
    bool canWrite(Generation generation, std::uint64_t bytes) const;
    bool recordWrite(Generation generation, std::uint64_t bytes, Clock::time_point now);
    bool canComplete(Generation generation) const;
    bool beginVerification(Generation generation);
    bool complete(Generation generation);
    bool fail(Generation generation);
    bool cancel(Generation generation);
    bool pause(Generation generation);
    DownloadProgress progress(Clock::time_point now) const;

private:
    DownloadState state_ = DownloadState::Ready;
    Generation generation_ = 0;
    std::uint64_t received_ = 0;
    std::optional<std::uint64_t> total_;
    Clock::time_point sampleTime_{};
    Clock::time_point lastWrite_{};
    std::uint64_t sampleBytes_ = 0;
    double bytesPerSecond_ = 0;
};

}  // namespace swiftdm
