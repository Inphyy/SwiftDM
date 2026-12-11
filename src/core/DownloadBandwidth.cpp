#include "DownloadBandwidth.hpp"

#include <algorithm>

namespace swiftdm {

void DownloadBandwidth::setRate(std::uint64_t bytesPerSecond) {
    const std::lock_guard lock(mutex_);
    rate_ = bytesPerSecond;
    credits_ = 0;
    refilledAt_ = Clock::now();
}

std::size_t DownloadBandwidth::take(std::size_t requested, Clock::time_point now, DownloadBandwidth* shared) {
    if (shared && shared != this) {
        const std::scoped_lock lock(mutex_, shared->mutex_);
        const auto granted = shared->available(available(requested, now), now);
        if (rate_) credits_ -= granted;
        if (shared->rate_) shared->credits_ -= granted;
        return granted;
    }
    const std::lock_guard lock(mutex_);
    const auto granted = available(requested, now);
    if (rate_) credits_ -= granted;
    return granted;
}

std::size_t DownloadBandwidth::available(std::size_t requested, Clock::time_point now) {
    if (!rate_) {
        return requested;
    }
    constexpr double burstWindow = 0.125;
    if (now > refilledAt_) {
        const double elapsed = std::chrono::duration<double>(now - refilledAt_).count();
        credits_ = std::min(std::max(1.0, rate_ * burstWindow), credits_ + elapsed * rate_);
        refilledAt_ = now;
    }
    return static_cast<std::size_t>(std::min(static_cast<double>(requested), credits_));
}

}  // namespace swiftdm
