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
- [ ] Adaptive segmentation and bandwidth limits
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

Press ⌘N to enter a link, then choose where to save it. Settings controls the
default save folder, the number of simultaneous downloads, and automatic retries.
If the server changes the file or lacks a strong ETag, continuing starts from
the beginning. For source-level debugging, quit the running app and use the
executable inside the Debug bundle:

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

## License

[MIT License](LICENSE)
