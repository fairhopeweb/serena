#!/usr/bin/env python3
"""Drive LinuxWakeSpikeTests after building SerenaSpikeTests. Requires dbus-daemon and python3-dbus.

Run with e.g. python3 scripts/test-desktop-wake.py --scratch-path /tmp/serena.
All messages go to a fresh private bus with no connection to the desktop session.
"""

import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

import dbus
from dbus.lowlevel import SignalMessage


def send(bus, path, interface, signal, signature, *args):
    message = SignalMessage(path, interface, signal)
    message.append(*args, signature=signature)
    bus.send_message(message)


def drive(bus, process, directory):
    def resume():
        send(bus, "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
             "PrepareForSleep", "b", False)

    def listeners():
        return {name for name in bus.list_names()
                if name.startswith(":") and name != bus.get_unique_name()}

    deadline = time.monotonic() + 60
    while not (directory / "blocked").exists():
        if process.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError("The observer did not receive a system wake")
        if len(listeners()) >= 2:
            resume()
            bus.flush()
        time.sleep(0.01)
    clients = listeners()
    for i in range(256):
        resume()
        send(bus, "/org/gnome/Mutter/DisplayConfig", "org.freedesktop.DBus.Properties",
             "PropertiesChanged", "sa{sv}as", "org.gnome.Mutter.DisplayConfig",
             {"PowerSaveMode": dbus.Int32(i % 2)}, [])
    bus.flush()
    bus.list_names()  # Round trip after the queued traffic, before releasing the listener.
    (directory / "queued").touch()
    while process.poll() is None and time.monotonic() < deadline:
        if not clients.intersection(listeners()):
            (directory / "released").touch()
            return process.wait(timeout=10)
        time.sleep(0.01)
    raise RuntimeError("Power subscriptions retained a private D-Bus connection")


def main():
    with TemporaryDirectory() as directory, subprocess.Popen(
        ["dbus-daemon", "--session", "--nofork", "--print-address=1", "--nopidfile"],
        stdout=subprocess.PIPE, text=True,
    ) as daemon:
        try:
            address = daemon.stdout.readline().strip()
            if not address:
                raise RuntimeError("Failed to create a private session bus")
            bus = dbus.bus.BusConnection(address)
            bus.request_name("org.freedesktop.login1")
            bus.request_name("org.gnome.Mutter.DisplayConfig")
            env = dict(os.environ, GSETTINGS_BACKEND="memory", DBUS_SESSION_BUS_ADDRESS=address,
                       DBUS_SYSTEM_BUS_ADDRESS=address, SERENA_WAKE_SPIKE_DIR=directory)
            command = ["swift", "test", "--skip-build", *sys.argv[1:],
                       "--test-product", "SerenaSpikeTests", "--filter", "LinuxWakeSpikeTests"]
            with subprocess.Popen(command, env=env) as test:
                try:
                    return drive(bus, test, Path(directory))
                finally:
                    if test.poll() is None:
                        test.terminate()
        finally:
            daemon.terminate()


if __name__ == "__main__":
    sys.exit(main())
