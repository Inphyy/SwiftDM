#include "DownloadTask.hpp"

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
    bool expect(bool condition, const char* description) const;
};

bool DownloadTaskTests::run() const {
    return knownLengthAndRate() & zeroLengthAndUnknownLength() & oldGenerationAndCancellation() & largeCounters();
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
