# SwiftDM

SwiftDM (Swift Download Manager) is a lightweight, open-source download manager
designed for fast downloads and low resource use, even on older computers.

**Status:** Early macOS development. The app queues parallel HTTP and HTTPS
downloads, keeps download history across launches, and shows live progress and
speed. It can pause, resume, cancel, and retry tasks, verify an optional SHA-256
checksum, and reveal completed files in Finder.

## Design goals

- Keep the installer small and idle CPU and memory usage low.
- Adapt parallel downloads to the bandwidth available.
- Resume interrupted downloads safely.
- Keep the app free of ads, tracking, and account requirements.

## Roadmap

- [x] macOS app with HTTP and HTTPS downloads, progress, cancellation, and DMG packaging
- [x] Download queue, pause and resume, and recovery after a restart
- [x] Adaptive segmentation and bandwidth limits
- [ ] Windows and Linux versions built on the same download engine
- [ ] Optional browser extensions and media downloads

## Technology

SwiftDM uses a portable C++17 core and CMake. The macOS app uses AppKit and
NSURLSession through an Objective-C++ layer.

## Build on macOS

Use CMake 3.21 or later and the Apple Clang toolchain from Xcode or the Command
Line Tools. The macOS integration tests also require Python 3 and OpenSSL.

```sh
cmake -S . -B build/mac-debug -DCMAKE_BUILD_TYPE=Debug
cmake --build build/mac-debug --config Debug --parallel 2
ctest --test-dir build/mac-debug -C Debug --output-on-failure
open build/mac-debug/bin/Debug/SwiftDM.app
```

Click the Swift Download Manager icon on the right side of the macOS menu bar
to bring the main window to the front. Use its toolbar to add downloads, open
Settings, or quit. Closing the main window keeps downloads running.

Press ⌘N in the main window, enter a link, and start the download. The app uses
the default download directory in Settings and adds a number to the filename
when the destination is already in use. Settings also offers single, fixed, and
adaptive download modes, a per-file connection limit, global and default
per-task bandwidth limits, and HTTP CONNECT or SOCKS5 proxy settings.
Right-click a task to override its limit or replace a paused or failed task's
URL. A new URL can reuse old bytes on the same origin when the response
validator matches and an expected SHA-256 can verify the final file.

The adaptive scheduler uses a range probe, then assigns non-overlapping file
ranges. When a request finishes, it can take the tail of a slower request.
Checkpoints retain the byte ranges that were flushed to disk. An unverified
file version falls back to a fresh sequential download.

For source-level debugging, quit the running app and use the executable inside
the Debug bundle.

```sh
lldb build/mac-debug/bin/Debug/SwiftDM.app/Contents/MacOS/SwiftDM
```

In LLDB, use `breakpoint set --name main` followed by `run`. With full Xcode,
you can also generate and open the project:

```sh
cmake -S . -B build/mac-xcode -G Xcode
open build/mac-xcode/SwiftDM.xcodeproj
```

After adding or removing a source file, rerun the Xcode generation command
before building so Xcode starts with the updated file list.

## Package for macOS

The following commands build, test, and package a Release build for Apple silicon:

```sh
cmake -S . -B build/mac-release -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64
cmake --build build/mac-release --config Release --parallel 2
ctest --test-dir build/mac-release -C Release --output-on-failure
cmake --build build/mac-release --config Release --target package
```

The locally signed DMG is written to
`build/mac-release/SwiftDM-<version>-macOS-arm64.dmg`. The app and its separate
`.dSYM` bundle are under `build/mac-release/bin/Release/`.

Use a separate build directory with `-DCMAKE_OSX_ARCHITECTURES=x86_64` for Intel
or `'-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64'` for Universal. For a package-only
build targeting a different architecture, pass `-DBUILD_TESTING=OFF` and run
the tests in a build configured for the target machine.

Set `-DCMAKE_OSX_DEPLOYMENT_TARGET=<version>` when configuring a build for an
earlier macOS release. Verify the resulting app on that release.

## macOS transfer benchmark

Run `ctest --test-dir build/mac-release -V` to reproduce the benchmark. The
loopback HTTP/1.1 server delivers the same 6 MiB file in each mode. It throttles
the first request and serves subsequent ranges faster. The test checks the
SHA-256 result for each run and separately checks that an idle request takes
part of the slow request's remaining range.

| Mode | Elapsed on Apple silicon | HTTP requests | TCP connections |
| --- | ---: | ---: | ---: |
| Single | 5.65 s | 1 | 1 |
| Fixed, four requests | 0.76 s | 8 | 8 |
| Adaptive, up to eight requests | 2.09 s | 5 | 5 |

The numbers are from one run on macOS 27.2.1. The request and TCP counts are
totals across the run, including the range probe. With one shared server cap of
1 MiB/s, adaptive downloaded the same file in 6.16 s.

The integration tests also exercise global and per-task bandwidth caps,
proxy authentication, interrupted transfers, and a sparse transfer resumed
beyond 4 GiB. The scheduler test verifies that disk congestion lowers the
parallelism target. The app uses size-optimized Release code and a compact
multi-resolution application icon.

## License

[MIT License](LICENSE)
