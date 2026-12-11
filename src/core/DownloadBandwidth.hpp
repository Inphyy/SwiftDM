#pragma once

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <mutex>

namespace swiftdm {

class DownloadBandwidth {
public:
    using Clock = std::chrono::steady_clock;

    void setRate(std::uint64_t bytesPerSecond);
    std::size_t take(std::size_t requested, Clock::time_point now, DownloadBandwidth* shared = nullptr);

private:
    std::size_t available(std::size_t requested, Clock::time_point now);

    std::mutex mutex_;
    std::uint64_t rate_ = 0;
    double credits_ = 0;
    Clock::time_point refilledAt_{};
};

}  // namespace swiftdm
