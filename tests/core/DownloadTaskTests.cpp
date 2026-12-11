#include "DownloadTask.hpp"
#include "SegmentScheduler.hpp"

#include <chrono>
#include <cstdlib>
#include <iostream>
#include <limits>

namespace swiftdm::tests {

class DownloadTaskTests {
public:
    bool run() const;

private:
    bool knownLengthAndRate() const;
    bool zeroLengthAndUnknownLength() const;
    bool oldGenerationAndCancellation() const;
    bool largeCounters() const;
    bool splitAndRestore() const;
    bool adaptiveBackoff() const;
    bool expect(bool condition, const char* description) const;
};

bool DownloadTaskTests::run() const {
    return knownLengthAndRate() & zeroLengthAndUnknownLength() & oldGenerationAndCancellation() & largeCounters() &
           splitAndRestore() & adaptiveBackoff();
}

bool DownloadTaskTests::knownLengthAndRate() const {
    using namespace std::chrono_literals;
    const auto now = DownloadTask::Clock::now();
    DownloadTask task;
    const auto generation = task.start();
    return expect(!task.canComplete(generation), "a response is required") &&
           expect(task.acceptResponse(generation, 1000, now), "known length response") &&
           expect(task.recordWrite(generation, 250, now + 500ms), "first partial write") &&
           expect(task.progress(now + 500ms).bytesPerSecond == 500, "speed is measured from writes") &&
           expect(task.progress(now + 500ms).secondsRemaining == 1.5, "remaining time uses the known length") &&
           expect(task.progress(now + 3s).bytesPerSecond == 0, "stalled speed falls to zero") &&
           expect(!task.complete(generation), "truncated response cannot complete") &&
           expect(!task.canWrite(generation, 751), "response cannot exceed declared length") &&
           expect(task.recordWrite(generation, 750, now + 3s), "write final bytes") &&
           expect(task.complete(generation), "exact length can complete") &&
           expect(!task.cancel(generation), "completed file is no longer cancellable");
}

bool DownloadTaskTests::zeroLengthAndUnknownLength() const {
    const auto now = DownloadTask::Clock::now();
    DownloadTask task;
    auto generation = task.start();
    if (!expect(task.acceptResponse(generation, 0, now) && task.complete(generation), "empty file completes")) {
        return false;
    }
    generation = task.start();
    return expect(task.acceptResponse(generation, std::nullopt, now), "unknown length response") &&
           expect(task.recordWrite(generation, 1024, now), "record unknown length data") &&
           expect(!task.progress(now).total, "length remains unknown until completion") &&
           expect(task.complete(generation) && task.progress(now).total == 1024, "finished file has a known size");
}

bool DownloadTaskTests::oldGenerationAndCancellation() const {
    const auto now = DownloadTask::Clock::now();
    DownloadTask task;
    const auto first = task.start();
    const auto second = task.start();
    return expect(first != second, "transfer generation advances") &&
           expect(!task.acceptResponse(first, 10, now), "stale response is ignored") &&
           expect(task.acceptResponse(second, 10, now), "current response is accepted") &&
           expect(!task.recordWrite(first, 5, now), "stale data is ignored") &&
           expect(!task.fail(first), "stale completion cannot fail a new transfer") &&
           expect(task.cancel(second) && !task.isActive(second), "cancel ends the active transfer") &&
           expect(!task.recordWrite(second, 5, now) && !task.complete(second), "cancelled callbacks are ignored");
}

bool DownloadTaskTests::largeCounters() const {
    const auto now = DownloadTask::Clock::now();
    constexpr std::uint64_t bytes = (std::uint64_t{4} << 30) + 1;
    DownloadTask task;
    auto generation = task.start();
    if (!expect(task.acceptResponse(generation, bytes, now) && task.recordWrite(generation, bytes, now) &&
                    task.progress(now).received == bytes && task.complete(generation),
                "byte counts exceed four GiB")) {
        return false;
    }
    generation = task.start();
    return expect(task.acceptResponse(generation, std::nullopt, now), "unbounded response accepted") &&
           expect(task.recordWrite(generation, std::numeric_limits<std::uint64_t>::max(), now), "largest 64-bit count") &&
           expect(!task.canWrite(generation, 1), "unknown length cannot overflow byte counts");
}

bool DownloadTaskTests::splitAndRestore() const {
    using namespace std::chrono_literals;
    constexpr std::uint64_t unit = 1024 * 1024;
    const auto now = SegmentScheduler::Clock::now();
    SegmentScheduler scheduler;
    if (!expect(scheduler.restore(8 * unit, {{0, unit}, {6 * unit, 7 * unit}}), "restore sparse ranges")) return false;
    const auto slow = scheduler.acquire(now, false);
    const auto fast = scheduler.acquire(now, false);
    if (!expect(slow && slow->range.begin == unit && slow->range.end == 6 * unit && fast, "claim actual gaps")) return false;
    scheduler.record(slow->id, unit, now + 1s);
    scheduler.record(fast->id, unit, now + 1s);
    scheduler.release(fast->id);
    const auto stolen = scheduler.acquire(now + 1s, true);
    const auto retained = scheduler.remaining(slow->id);
    if (!expect(stolen && retained && retained->end == stolen->range.begin && stolen->range.end == 6 * unit,
                "shrink the old range before stealing its tail")) return false;
    return expect(!scheduler.record(slow->id, retained->end - retained->begin + 1, now + 2s),
                  "late bytes cannot cross the new range boundary") &&
           expect(scheduler.record(stolen->id, stolen->range.end - stolen->range.begin, now + 2s),
                  "write the stolen tail") &&
           expect(scheduler.record(slow->id, retained->end - retained->begin, now + 2s),
                  "write the retained prefix") &&
           expect(scheduler.completed().size() == 1 && scheduler.completed().front().end == 8 * unit,
                  "all completed ranges merge without gaps");
}

bool DownloadTaskTests::adaptiveBackoff() const {
    using namespace std::chrono_literals;
    const auto now = ConnectionController::Clock::now();
    ConnectionController controller;
    controller.configure(SegmentationMode::Adaptive, 8, now, 0);
    return expect(controller.target() == 1, "adaptive starts with one request") &&
           expect(controller.sample(now + 1s, 1000, false) == 2, "probe one extra request") &&
           expect(controller.sample(now + 2s, 2500, false) == 4, "expand on an increase in throughput") &&
           expect(controller.sample(now + 3s, 4000, false) == 4, "wait for a stable sample") &&
           expect(controller.sample(now + 4s, 5500, false) == 2, "back off when throughput is unchanged") &&
           expect(controller.sample(now + 5s, 7000, true) == 1, "reduce concurrency under disk pressure") &&
           expect(controller.sample(now + 6s, 9000, false) == 1, "honor cooldown after backpressure");
}

bool DownloadTaskTests::expect(bool condition, const char* description) const {
    if (!condition) {
        std::cerr << "Failed: " << description << '\n';
    }
    return condition;
}

}  // namespace swiftdm::tests

int main() {
    return swiftdm::tests::DownloadTaskTests{}.run() ? EXIT_SUCCESS : EXIT_FAILURE;
}
