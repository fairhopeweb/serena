#!/usr/bin/env bash
# Run one trial on a dedicated Linux x86_64 CI runner. Never reuse a display or a bus.
set -euo pipefail

if [[ $# != 2 || ( $2 != startup && $2 != delayed ) ]]; then
  echo "usage: bash $0 path/to/serena-mail startup|delayed" >&2
  exit 2
fi
if [[ $(uname -sm) != 'Linux x86_64' || ! -x $1 || ${1##*/} != serena-mail ]]; then
  echo 'expected the Linux x86_64 serena-mail executable (default traits)' >&2
  exit 2
fi
binary=$1
if [[ $binary != /* ]]; then
  binary=$PWD/$binary
fi
if ! nm --defined-only -- "$binary" | grep -E ' [Tt] accesskit_unix_adapter_new$'; then
  echo 'missing bundled AccessKit Unix adapter in the unstripped executable' >&2
  exit 1
fi

home=$(mktemp -d /tmp/serena-atspi.XXXXXXXX)
trap 'rm -rf -- "$home"' EXIT
# In particular, the D-Bus activated AT-SPI launcher must inherit the private runtime and
# memory backend too. No host AT_SPI_BUS_ADDRESS, Wayland socket or library overrides.
env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$home" XDG_RUNTIME_DIR="$home" \
  GSETTINGS_BACKEND=memory SDL_VIDEO_DRIVER=x11 SERENA_ATSPI_LAB="$home" \
  timeout -k 5s 120s xvfb-run -a -e /dev/stderr -s '-screen 0 1600x1000x24 -nolisten tcp' \
  dbus-run-session -- /usr/bin/python3 -I -u "$(dirname "$0")/atspi.py" "$binary" "$2"
