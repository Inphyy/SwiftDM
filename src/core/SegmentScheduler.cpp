#include "SegmentScheduler.hpp"

#include <algorithm>

namespace swiftdm {

bool SegmentScheduler::restore(std::uint64_t total, const std::vector<ByteRange>& completed) {
    std::uint64_t cursor = 0;
    for (const auto& range : completed) {
        if (range.begin < cursor || range.begin >= range.end || range.end > total) {
            return false;
        }
        cursor = range.end;
    }

    completed_ = completed;
    pending_.clear();
    active_.clear();
    cursor = 0;
    for (const auto& range : completed_) {
        if (range.begin > cursor) {
            pending_.push_back({cursor, range.begin});
        }
        cursor = range.end;
    }
    if (cursor < total) {
        pending_.push_back({cursor, total});
    }
    return true;
}

std::optional<SegmentScheduler::Assignment> SegmentScheduler::acquire(Clock::time_point now, bool split) {
    ByteRange range{};
    if (!pending_.empty()) {
        const auto largest = std::max_element(pending_.begin(), pending_.end(), [](const auto& first, const auto& second) {
            return first.end - first.begin < second.end - second.begin;
        });
        range = *largest;
        pending_.erase(largest);
    } else if (split) {
        auto longest = active_.end();
        double time = 0;
        for (auto lease = active_.begin(); lease != active_.end(); ++lease) {
            if (lease->remaining.end - lease->remaining.begin < minimumPiece * 2) {
                continue;
            }
            const auto estimate = remainingSeconds(*lease, now);
            if (estimate > std::max(0.25, time)) {
                longest = lease;
                time = estimate;
            }
        }
        if (longest == active_.end()) {
            return std::nullopt;
        }
        auto& remaining = longest->remaining;
        const auto middle = remaining.begin + (remaining.end - remaining.begin) / 2;
        range = {middle, remaining.end};
        remaining.end = middle;
    } else {
        return std::nullopt;
    }

    const auto id = ++nextId_;
    active_.push_back({id, range, now, now, 0, 0});
    return Assignment{id, range};
}

std::optional<ByteRange> SegmentScheduler::remaining(std::uint64_t id) const {
    const auto lease = std::find_if(active_.begin(), active_.end(), [id](const auto& entry) { return entry.id == id; });
    return lease == active_.end() ? std::nullopt : std::optional{lease->remaining};
}

bool SegmentScheduler::record(std::uint64_t id, std::uint64_t bytes, Clock::time_point now) {
    const auto lease = std::find_if(active_.begin(), active_.end(), [id](const auto& entry) { return entry.id == id; });
    if (lease == active_.end() || bytes == 0 || bytes > lease->remaining.end - lease->remaining.begin) {
        return false;
    }
    lease->sampledBytes += bytes;
    lease->lastWrite = now;
    constexpr auto sampleWindow = std::chrono::milliseconds(250);
    if (now - lease->sample >= sampleWindow) {
        const double elapsed = std::chrono::duration<double>(now - lease->sample).count();
        const double rate = static_cast<double>(lease->sampledBytes) / elapsed;
        lease->rate = lease->rate > 0 ? lease->rate * 0.8 + rate * 0.2 : rate;
        lease->sampledBytes = 0;
        lease->sample = now;
    }
    const auto begin = lease->remaining.begin;
    lease->remaining.begin += bytes;
    remember({begin, lease->remaining.begin});
    return true;
}

bool SegmentScheduler::release(std::uint64_t id) {
    const auto lease = std::find_if(active_.begin(), active_.end(), [id](const auto& entry) { return entry.id == id; });
    if (lease == active_.end()) {
        return false;
    }
    if (lease->remaining.begin < lease->remaining.end) {
        pending_.push_back(lease->remaining);
    }
    active_.erase(lease);
    return true;
}

const std::vector<ByteRange>& SegmentScheduler::completed() const {
    return completed_;
}

std::size_t SegmentScheduler::activeCount() const {
    return active_.size();
}

void SegmentScheduler::remember(ByteRange range) {
    auto first = std::find_if(completed_.begin(), completed_.end(), [&](const auto& entry) {
        return entry.end >= range.begin;
    });
    auto last = first;
    while (last != completed_.end() && last->begin <= range.end) {
        range.begin = std::min(range.begin, last->begin);
        range.end = std::max(range.end, last->end);
        ++last;
    }
    completed_.insert(completed_.erase(first, last), range);
}

double SegmentScheduler::remainingSeconds(const Lease& lease, Clock::time_point now) const {
    constexpr double initialRate = 1024 * 1024;
    const auto idle = std::chrono::duration<double>(now - lease.lastWrite).count();
    const double rate = (lease.rate > 0 ? lease.rate : initialRate) / std::max(1.0, idle);
    return static_cast<double>(lease.remaining.end - lease.remaining.begin) / rate;
}

void ConnectionController::configure(SegmentationMode mode, std::size_t maximum, Clock::time_point now,
                                     std::uint64_t bytes) {
    mode_ = mode;
    maximum_ = std::clamp<std::size_t>(maximum, 1, 32);
    target_ = mode_ == SegmentationMode::Fixed ? maximum_ : 1;
    previousTarget_ = target_;
    previousRate_ = 0;
    misses_ = 0;
    sampledAt_ = now;
    nextProbe_ = now;
    sampledBytes_ = bytes;
}

std::size_t ConnectionController::sample(Clock::time_point now, std::uint64_t bytes, bool congested) {
    using namespace std::chrono_literals;
    if (mode_ != SegmentationMode::Adaptive || now - sampledAt_ < 1s) {
        return target_;
    }

    const double rate = static_cast<double>(bytes - sampledBytes_) / std::chrono::duration<double>(now - sampledAt_).count();
    sampledBytes_ = bytes;
    sampledAt_ = now;
    if (congested) {
        target_ = std::max<std::size_t>(1, target_ / 2);
        previousTarget_ = target_;
        misses_ = 0;
        nextProbe_ = now + 4s;
        return target_;
    }
    if (now < nextProbe_ || rate <= 0) {
        return target_;
    }
    if (target_ > previousTarget_ && rate < previousRate_ * 1.15) {
        if (++misses_ >= 2) {
            target_ = previousTarget_;
            misses_ = 0;
            nextProbe_ = now + 5s;
        }
        return target_;
    }
    previousRate_ = rate;
    previousTarget_ = target_;
    misses_ = 0;
    target_ = std::min(maximum_, target_ * 2);
    return target_;
}

std::size_t ConnectionController::target() const {
    return target_;
}

}  // namespace swiftdm
