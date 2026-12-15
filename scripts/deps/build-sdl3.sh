#!/usr/bin/env bash
# Use an empty working directory containing the verified SDL3-*.tar.gz in inputs/.
set -euo pipefail

target="$1"
mkdir sdl-src
tar -xzf inputs/SDL3-*.tar.gz -C sdl-src --strip-components=1

case "$target" in
  macos-arm64|macos-x86_64)
    args=(-G Ninja "-DCMAKE_OSX_ARCHITECTURES=${target#macos-}" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0)
    ;;
  linux-x86_64|linux-aarch64)
    args=(-G Ninja -DCMAKE_POSITION_INDEPENDENT_CODE=ON
          -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF
          -DSDL_WAYLAND_SHARED=ON -DSDL_X11_SHARED=ON
          -DSDL_X11_XKBCOMMON_SHARED=ON -DSDL_LIBDECOR_SHARED=ON)
    ;;
  windows-x86_64)
    args=(-G "Visual Studio 17 2022" -A x64 -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL)
    ;;
  *)
    echo "Unknown SDL3 target $target" >&2
    exit 1
    ;;
esac

cmake -S sdl-src -B sdl-build "${args[@]}" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR=lib \
  -DSDL_STATIC=ON -DSDL_SHARED=OFF -DSDL_TEST_LIBRARY=OFF \
  -DSDL_VIDEO=ON -DSDL_RENDER=OFF -DSDL_GPU=OFF \
  -DSDL_AUDIO=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF \
  -DSDL_HIDAPI=OFF -DSDL_POWER=OFF -DSDL_SENSOR=OFF \
  -DSDL_CAMERA=OFF -DSDL_DIALOG=OFF -DSDL_TRAY=OFF \
  -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF
cmake --build sdl-build --config Release --parallel
cmake --install sdl-build --config Release --prefix dist
