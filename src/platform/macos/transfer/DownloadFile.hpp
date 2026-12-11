#pragma once

#include <cstddef>
#include <string>
#include <system_error>

namespace swiftdm {

class DownloadFile {
public:
    DownloadFile() = default;
    ~DownloadFile();
    DownloadFile(const DownloadFile&) = delete;
    DownloadFile& operator=(const DownloadFile&) = delete;

    std::error_code open(const char* directory, const char* filename, const char* temporaryName);
    std::error_code write(const void* data, std::size_t size) const;
    std::error_code publish();
    std::error_code discard();

private:
    bool isFilename(const char* filename) const;
    std::error_code closeFile();

    int directory_ = -1;
    int file_ = -1;
    std::string filename_;
    std::string temporaryName_;
};

}  // namespace swiftdm
