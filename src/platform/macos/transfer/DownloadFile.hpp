#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <system_error>

namespace swiftdm {

struct DownloadFileIdentity {
    std::uint64_t device;
    std::uint64_t inode;
};

class DownloadFile {
public:
    DownloadFile() = default;
    ~DownloadFile();
    DownloadFile(const DownloadFile&) = delete;
    DownloadFile& operator=(const DownloadFile&) = delete;

    std::error_code open(const char* directory, const char* filename, const char* temporaryName,
                         std::optional<std::uint64_t> offset = std::nullopt,
                         std::optional<DownloadFileIdentity> expectedIdentity = std::nullopt);
    std::error_code write(const void* data, std::size_t size, std::uint64_t offset) const;
    std::error_code truncate(std::uint64_t length) const;
    std::error_code flush() const;
    std::error_code verifySHA256(const std::string& expected, std::uint64_t length) const;
    std::optional<DownloadFileIdentity> identity() const;
    static bool matches(const char* path, DownloadFileIdentity identity, std::uint64_t size);
    std::error_code publish();
    std::error_code discard();
    std::error_code preserve();

private:
    bool isFilename(const char* filename) const;
    std::error_code closeFile();
    std::error_code closeDirectory();

    int directory_ = -1;
    int file_ = -1;
    std::string filename_;
    std::string temporaryName_;
};

}  // namespace swiftdm
