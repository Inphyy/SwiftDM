#include "DownloadFile.hpp"

#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <limits>
#include <utility>

namespace swiftdm {

DownloadFile::~DownloadFile() {
    discard();
}

std::error_code DownloadFile::open(const char* directory, const char* filename, const char* temporaryName) {
    if (directory_ >= 0) {
        return std::make_error_code(std::errc::device_or_resource_busy);
    }
    if (!directory || !isFilename(filename) || !isFilename(temporaryName) || std::strcmp(filename, temporaryName) == 0) {
        return std::make_error_code(std::errc::invalid_argument);
    }
    directory_ = ::open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directory_ < 0) {
        return {errno, std::generic_category()};
    }
    file_ = ::openat(directory_, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (file_ < 0) {
        return {errno, std::generic_category()};
    }
    filename_ = filename;
    temporaryName_ = temporaryName;
    return {};
}

std::error_code DownloadFile::write(const void* data, std::size_t size) const {
    const auto* bytes = static_cast<const std::byte*>(data);
    while (size > 0) {
        const auto chunk = std::min(size, static_cast<std::size_t>(std::numeric_limits<ssize_t>::max()));
        const auto written = ::write(file_, bytes, chunk);
        if (written < 0 && errno == EINTR) {
            continue;
        }
        if (written <= 0) {
            return {written == 0 ? EIO : errno, std::generic_category()};
        }
        bytes += written;
        size -= static_cast<std::size_t>(written);
    }
    return {};
}

std::error_code DownloadFile::publish() {
    int result;
    do {
        result = ::fsync(file_);
    } while (result < 0 && errno == EINTR);
    if (result < 0) {
        return {errno, std::generic_category()};
    }
    if (const auto error = closeFile()) {
        return error;
    }
    if (::renameatx_np(directory_, temporaryName_.c_str(), directory_, filename_.c_str(), RENAME_EXCL) < 0) {
        return {errno, std::generic_category()};
    }
    temporaryName_.clear();
    return {};
}

std::error_code DownloadFile::discard() {
    auto error = closeFile();
    if (!temporaryName_.empty()) {
        if (::unlinkat(directory_, temporaryName_.c_str(), 0) < 0 && errno != ENOENT) {
            error = {errno, std::generic_category()};
        }
        temporaryName_.clear();
    }
    if (directory_ >= 0 && ::close(std::exchange(directory_, -1)) < 0 && !error) {
        error = {errno, std::generic_category()};
    }
    return error;
}

bool DownloadFile::isFilename(const char* filename) const {
    return filename && *filename && std::strcmp(filename, ".") != 0 && std::strcmp(filename, "..") != 0 &&
           std::strchr(filename, '/') == nullptr;
}

std::error_code DownloadFile::closeFile() {
    if (file_ >= 0 && ::close(std::exchange(file_, -1)) < 0) {
        return {errno, std::generic_category()};
    }
    return {};
}

}  // namespace swiftdm
