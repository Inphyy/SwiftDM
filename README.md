# SwiftDM

SwiftDM (Swift Download Manager) is a lightweight, open-source download manager
designed for fast downloads and low resource use, even on older computers.

**Status:** Early development. The first release will target macOS.

## Design goals

- Keep the installer small and idle CPU and memory usage low.
- Adapt parallel downloads to the bandwidth available.
- Resume interrupted downloads safely.
- Keep the app free of ads, tracking, and account requirements.

## Roadmap

- [ ] macOS app with HTTP and HTTPS downloads, progress, and cancellation
- [ ] Download queue, pause and resume, and recovery after a restart
- [ ] Adaptive segmentation, bandwidth limits, and macOS disk image packaging
- [ ] Windows and Linux versions built on the same download engine
- [ ] Optional browser extensions and media downloads

## Technology

SwiftDM will use a portable C++17 core and CMake. The macOS app will use
AppKit and NSURLSession through a thin Objective-C++ layer.

## License

[MIT License](LICENSE)
