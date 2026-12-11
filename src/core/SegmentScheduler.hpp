#pragma once

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <vector>

namespace swiftdm {

enum class SegmentationMode { Single, Fixed, Adaptive };

struct ByteRange {
    std::uint64_t begin;
    std::uint64_t end;
};

class SegmentScheduler {
public:
    using Clock = std::chrono::steady_clock;

    struct Assignment {
        std::uint64_t id;
        ByteRange range;
    };

    bool restore(std::uint64_t total, const std::vector<ByteRange>& completed);
    std::optional<Assignment> acquire(Clock::time_point now, bool split);
    std::optional<ByteRange> remaining(std::uint64_t id) const;
    bool record(std::uint64_t id, std::uint64_t bytes, Clock::time_point now);
    bool release(std::uint64_t id);
    const std::vector<ByteRange>& completed() const;
    std::size_t activeCount() const;

private:
    struct Lease {
        std::uint64_t id;
        ByteRange remaining;
        Clock::time_point sample;
        Clock::time_point lastWrite;
        std::uint64_t sampledBytes;
        double rate;
    };

    void remember(ByteRange range);
    double remainingSeconds(const Lease& lease, Clock::time_point now) const;

    inline static constexpr std::uint64_t minimumPiece = 256 * 1024;
    std::vector<ByteRange> pending_;
    std::vector<ByteRange> completed_;
    std::vector<Lease> active_;
    std::uint64_t nextId_ = 0;
};

class ConnectionController {
public:
    using Clock = SegmentScheduler::Clock;

    void configure(SegmentationMode mode, std::size_t maximum, Clock::time_point now, std::uint64_t bytes);
    std::size_t sample(Clock::time_point now, std::uint64_t bytes, bool congested);
    std::size_t target() const;

private:
    SegmentationMode mode_ = SegmentationMode::Single;
    std::size_t maximum_ = 1;
    std::size_t target_ = 1;
    std::size_t previousTarget_ = 1;
    double previousRate_ = 0;
    unsigned misses_ = 0;
    Clock::time_point sampledAt_{};
    Clock::time_point nextProbe_{};
    std::uint64_t sampledBytes_ = 0;
};

}  // namespace swiftdm
