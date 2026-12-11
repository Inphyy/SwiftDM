#include "DownloadFile.hpp"

#include <CommonCrypto/CommonDigest.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstring>
#include <limits>
#include <utility>

namespace swiftdm {

DownloadFile::~DownloadFile() {
    discard();
}

std::error_code DownloadFile::open(const char* directory, const char* filename, const char* temporaryName,
                                   std::optional<std::uint64_t> offset,
                                   std::optional<DownloadFileIdentity> expectedIdentity) {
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
    const int mode = offset ? 0 : O_CREAT | O_EXCL;
    file_ = ::openat(directory_, temporaryName, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | mode, 0600);
    if (file_ < 0) {
        return {errno, std::generic_category()};
    }
    if (offset) {
        struct stat status {};
        if (::fstat(file_, &status) < 0) {
            return {errno, std::generic_category()};
        }
        if (!S_ISREG(status.st_mode) || status.st_nlink != 1) {
            return std::make_error_code(std::errc::invalid_argument);
        }
        if (expectedIdentity && (static_cast<std::uint64_t>(status.st_dev) != expectedIdentity->device ||
                                 static_cast<std::uint64_t>(status.st_ino) != expectedIdentity->inode)) {
            return std::make_error_code(std::errc::state_not_recoverable);
        }
        if (static_cast<std::uint64_t>(status.st_size) < *offset) {
            return std::make_error_code(std::errc::result_out_of_range);
        }
    }
    filename_ = filename;
    temporaryName_ = temporaryName;
    return offset ? truncate(*offset) : std::error_code{};
}

std::error_code DownloadFile::write(const void* data, std::size_t size, std::uint64_t offset) const {
    constexpr auto maxOffset = static_cast<std::uint64_t>(std::numeric_limits<off_t>::max());
    if (offset > maxOffset || size > maxOffset - offset) {
        return std::make_error_code(std::errc::file_too_large);
    }
    const auto* bytes = static_cast<const std::byte*>(data);
    while (size > 0) {
        const auto chunk = std::min(size, static_cast<std::size_t>(std::numeric_limits<ssize_t>::max()));
        const auto written = ::pwrite(file_, bytes, chunk, static_cast<off_t>(offset));
        if (written < 0 && errno == EINTR) {
            continue;
        }
        if (written <= 0) {
            return {written == 0 ? EIO : errno, std::generic_category()};
        }
        bytes += written;
        size -= static_cast<std::size_t>(written);
        offset += static_cast<std::uint64_t>(written);
    }
    return {};
}

std::error_code DownloadFile::truncate(std::uint64_t length) const {
    if (length > static_cast<std::uint64_t>(std::numeric_limits<off_t>::max())) {
        return std::make_error_code(std::errc::file_too_large);
    }
    while (::ftruncate(file_, static_cast<off_t>(length)) < 0) {
        if (errno != EINTR) {
            return {errno, std::generic_category()};
        }
    }
    return {};
}

std::error_code DownloadFile::flush() const {
    int result;
    do {
        result = ::fsync(file_);
    } while (result < 0 && errno == EINTR);
    return result < 0 ? std::error_code{errno, std::generic_category()} : std::error_code{};
}

std::error_code DownloadFile::verifySHA256(const std::string& expected, std::uint64_t length) const {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    std::array<unsigned char, 64 * 1024> buffer;
    std::uint64_t offset = 0;
    while (offset < length) {
        const auto chunk = static_cast<std::size_t>(std::min<std::uint64_t>(buffer.size(), length - offset));
        const auto count = ::pread(file_, buffer.data(), chunk, static_cast<off_t>(offset));
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            return {count == 0 ? EIO : errno, std::generic_category()};
        }
        CC_SHA256_Update(&context, buffer.data(), static_cast<CC_LONG>(count));
        offset += static_cast<std::uint64_t>(count);
    }
    std::array<unsigned char, CC_SHA256_DIGEST_LENGTH> digest;
    CC_SHA256_Final(digest.data(), &context);
    constexpr char digits[] = "0123456789abcdef";
    std::string actual;
    actual.reserve(digest.size() * 2);
    for (const auto byte : digest) {
        actual += digits[byte >> 4];
        actual += digits[byte & 0x0f];
    }
    return actual == expected ? std::error_code{} : std::make_error_code(std::errc::illegal_byte_sequence);
}

std::optional<DownloadFileIdentity> DownloadFile::identity() const {
    struct stat status {};
    if (::fstat(file_, &status) < 0) {
        return std::nullopt;
    }
    return DownloadFileIdentity{static_cast<std::uint64_t>(status.st_dev), static_cast<std::uint64_t>(status.st_ino)};
}

bool DownloadFile::matches(const char* path, DownloadFileIdentity identity, std::uint64_t size) {
    struct stat status {};
    return path && ::lstat(path, &status) == 0 && S_ISREG(status.st_mode) &&
           static_cast<std::uint64_t>(status.st_dev) == identity.device &&
           static_cast<std::uint64_t>(status.st_ino) == identity.inode &&
           static_cast<std::uint64_t>(status.st_size) == size;
}

std::error_code DownloadFile::publish() {
    if (const auto error = flush()) {
        return error;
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
    const auto directoryError = closeDirectory();
    return error ? error : directoryError;
}

std::error_code DownloadFile::preserve() {
    temporaryName_.clear();
    const auto error = closeFile();
    const auto directoryError = closeDirectory();
    return error ? error : directoryError;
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

std::error_code DownloadFile::closeDirectory() {
    if (directory_ >= 0 && ::close(std::exchange(directory_, -1)) < 0) {
        return {errno, std::generic_category()};
    }
    return {};
}

}  // namespace swiftdm
