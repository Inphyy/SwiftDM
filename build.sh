#!/bin/sh
set -eu

usage() {
    cat <<'EOF'
Usage: ./build.sh [debug|release|package|configure]

  debug      Build the Debug target for the current platform (default).
  release    Build the Release target for the current platform.
  package    Build the macOS Release DMG.
  configure  Configure the Debug build and refresh the compile database.

macOS builds SwiftDM. Linux and Windows build SwiftDMCoreTests.
On Windows, run this script from Git Bash or MSYS2.
EOF
}

if [ "$#" -gt 1 ]; then
    usage >&2
    exit 2
fi

mode=${1:-debug}
case "$mode" in
    debug|configure)
        configuration=Debug
        configuration_dir=debug
        ;;
    release|package)
        configuration=Release
        configuration_dir=release
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    *)
        printf 'Unknown build mode: %s\n' "$mode" >&2
        usage >&2
        exit 2
        ;;
esac

system=$(uname -s)
case "$system" in
    Darwin)
        platform=mac
        target=SwiftDM
        artifact=SwiftDM.app
        ;;
    Linux)
        platform=linux
        target=SwiftDMCoreTests
        artifact=SwiftDMCoreTests
        ;;
    MINGW*|MSYS*|CYGWIN*)
        platform=windows
        target=SwiftDMCoreTests
        artifact=SwiftDMCoreTests.exe
        ;;
    *)
        printf 'Unsupported build platform: %s\n' "$system" >&2
        exit 2
        ;;
esac

if [ "$mode" = package ] && [ "$platform" != mac ]; then
    printf 'DMG packaging is available on macOS. Use debug or release to build on %s.\n' "$system" >&2
    exit 2
fi

project_root=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
cd "$project_root"
build_dir="build/$platform-$configuration_dir"

set -- -S . -B "$build_dir" "-DCMAKE_BUILD_TYPE=$configuration"
if [ "$target" = SwiftDMCoreTests ]; then
    set -- "$@" -DBUILD_TESTING=ON
fi
cmake "$@"

compile_database="$build_dir/compile_commands.json"
if [ -f "$compile_database" ] && ! cmp -s "$compile_database" build/compile_commands.json; then
    temporary_database=$(mktemp build/.compile_commands.XXXXXX)
    trap 'rm -f "$temporary_database"' EXIT
    cp "$compile_database" "$temporary_database"
    mv -f "$temporary_database" build/compile_commands.json
    trap - EXIT
fi

if [ "$mode" = configure ]; then
    exit 0
fi

if [ "$mode" = package ]; then
    cmake --build "$build_dir" --config "$configuration" --target package --parallel 2
else
    cmake --build "$build_dir" --config "$configuration" --target "$target" --parallel 2
    printf 'Built %s\n' "$project_root/$build_dir/bin/$configuration/$artifact"
fi
