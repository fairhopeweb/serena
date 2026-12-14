"""Private worker for atspi.sh. All control actions use the real AT-SPI bus."""

import os
import subprocess
import sys
import time

import dbus
from Xlib import X, Xatom, display, error
from Xlib.protocol.event import ClientMessage


INBOX, DRAFT = "Serena Mail", "Compose Message"
COMPOSE, TOGGLE, SIDEBAR = "Compose message", "Toggle sidebar", "Hide labels"
MAILBOXES, MAIL_INBOX, ARCHIVE = "Mailboxes", "Inbox", "Archive"
THREADS = {MAIL_INBOX: "Inbox, 8 threads", ARCHIVE: "Archive, 1 threads"}


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def activation(status, enabled):
    # AccessKit monitors IsEnabled. Only signal the ephemeral bus launcher's in-memory
    # status, never set screen-reader preferences or write to a desktop settings store.
    key = ("org.a11y.Status", "IsEnabled")
    if bool(status.Get(*key)) != enabled:
        status.Set(*key, dbus.Boolean(enabled))
    require(bool(status.Get(*key)) == enabled, f"cannot set private IsEnabled={enabled}")
    print(f"AT-SPI IsEnabled={enabled}")


def windows(x, pid):
    result = {}
    for window in x.screen().root.query_tree().children:
        owner = window.get_full_property(x.intern_atom("_NET_WM_PID"), Xatom.CARDINAL)
        if not owner or list(owner.value) != [pid]:
            continue
        if window.get_attributes().map_state != X.IsViewable:
            continue
        name = window.get_full_property(x.intern_atom("_NET_WM_NAME"), X.AnyPropertyType)
        title = bytes(name.value).decode() if name else window.get_wm_name()
        require(title not in result, f"duplicate X11 window: {title}")
        result[title] = window
    return result


def close_composer(x, pid, expected):
    # Mail exposes no accessibility close action on this window. Ask only its own XID
    # to close through ICCCM, not a key event, window-manager shortcut or force-close.
    window = windows(x, pid)[DRAFT]
    delete = x.intern_atom("WM_DELETE_WINDOW")
    require(window.id == expected and delete in window.get_wm_protocols(), "cannot close composer")
    print(f"X11 WM_DELETE_WINDOW {DRAFT} xid={window.id}")
    window.send_event(ClientMessage(window=window, client_type=x.intern_atom("WM_PROTOCOLS"),
                                    data=(32, [delete, X.CurrentTime, 0, 0, 0])))
    x.sync()


def wait(mail, stage, observe, transient):
    print(f"waiting: {stage}")
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        require(mail.poll() is None, f"serena-mail exited: {mail.returncode}")
        try:
            result, detail = observe()
            if result:
                print(f"observed: {detail}")
                return result
        except transient as exc:  # Trees and XIDs can disappear mid-read. Never replay actions.
            detail = str(exc)
        time.sleep(0.15)
    raise TimeoutError(f"{stage}: {detail}")


def children(node):
    count = node.get_child_count()
    require(0 <= count <= 1024, f"unexpected child count: {count}")
    for i in range(count):
        child = node.get_child_at_index(i)
        if child is None:
            raise IndexError(f"missing child {i} of {count}")
        yield child


def find(root, roles):
    pending, found = [root], {}
    for _ in range(1024):
        if not pending:
            return found
        node = pending.pop()
        name = node.name
        if name in roles and node.getRole() == roles[name]:
            require(name not in found, f"duplicate {node.getRoleName()}: {name}")
            found[name] = node
        pending.extend(children(node))
    raise RuntimeError("unbounded Mail accessibility tree")


def click(node, role):
    require(node.getRole() == role, f"unexpected role for {node.name}: {node.getRoleName()}")
    action = node.queryAction()
    require(action.nActions and action.getName(0) == "click", f"no click: {node.name}")
    print(f"AT-SPI {node.getRoleName()} {node.name}: click")
    require(action.doAction(0), "AT-SPI rejected default action")


def frames_of(mail, x, desktop, composer, spi, GLib):
    context = GLib.MainContext.default()
    for _ in range(32):
        if not context.iteration(False):
            break
    native = windows(x, mail.pid)
    apps = [app for app in children(desktop) if app.get_process_id() == mail.pid]
    detail = f"X11={list(native)}; AT-SPI apps for pid {mail.pid}={len(apps)}"
    if not apps:
        return None, detail
    require(len(apps) == 1, detail)
    frames = list(children(apps[0]))
    titles = [frame.name for frame in frames]
    detail += f" frames={titles}"
    expected = [INBOX, DRAFT] if composer else [INBOX]
    if sorted(titles) != sorted(expected) or sorted(native) != sorted(expected):
        return None, detail
    require(all(f.getRole() == spi.ROLE_FRAME for f in frames), f"not frames: {titles}")
    return (native, {frame.name: frame for frame in frames}), detail


def exercise_mailboxes(mail, x, desktop, initial, spi, GLib, transient):
    list_roles = {n: spi.ROLE_LIST for n in (MAILBOXES, *THREADS.values())}
    item_roles = {n: spi.ROLE_LIST_ITEM for n in (MAIL_INBOX, ARCHIVE)}

    def observe(selected):
        found, detail = frames_of(mail, x, desktop, False, spi, GLib)
        if not found:
            return None, detail
        native, frames = found
        lists = find(frames[INBOX], list_roles)
        detail += f" lists={list(lists)}"
        if MAILBOXES not in lists:
            return None, detail
        items = find(lists[MAILBOXES], item_roles)
        states = {n: (s.contains(spi.STATE_SELECTABLE), s.contains(spi.STATE_SELECTED))
                  for n, item in items.items() for s in (item.getState(),)}
        detail += f" mailboxes={states}"
        want = {n: (True, n == selected) for n in (MAIL_INBOX, ARCHIVE)}
        if lists.keys() != {MAILBOXES, THREADS[selected]} or states != want:
            return None, detail
        return (native, items), detail

    items = None
    for target in (MAIL_INBOX, ARCHIVE, MAIL_INBOX):
        if items is not None:
            click(items[target], spi.ROLE_LIST_ITEM)
        current, items = wait(mail, f"mailbox={target} threads={THREADS[target]!r}",
                              lambda: observe(target), transient)
        require(current == initial, "window changed during mailbox selection")


def exercise(mail, x, desktop):
    import pyatspi as spi
    from gi.repository import GLib

    transient = (GLib.Error, error.BadWindow, IndexError)
    # Ignore static field labels, like-named root groups, and same-name buttons/images.
    control_roles = {
        COMPOSE: spi.ROLE_PUSH_BUTTON, TOGGLE: spi.ROLE_PUSH_BUTTON, SIDEBAR: spi.ROLE_PUSH_BUTTON,
        "Subject": spi.ROLE_ENTRY, "Message body": spi.ROLE_ENTRY,
    }

    def snapshot(composer, sidebar):
        found, detail = frames_of(mail, x, desktop, composer, spi, GLib)
        if not found:
            return None, detail
        native, frames = found
        trees = {name: find(frame, control_roles) for name, frame in frames.items()}
        inbox, draft = trees[INBOX], trees.get(DRAFT, {})
        detail += f" inbox={list(inbox)} draft={list(draft)}"
        if not {COMPOSE, TOGGLE} <= inbox.keys() or (SIDEBAR in inbox) != sidebar:
            return None, detail
        if composer and not {"Subject", "Message body"} <= draft.keys():
            return None, detail
        require("Message body" not in inbox and TOGGLE not in draft, "crossed window trees")
        return (native, inbox), detail

    def check(composer, sidebar=True):
        return wait(mail, f"composer={composer} sidebar={sidebar}",
                    lambda: snapshot(composer, sidebar), transient)

    initial, inbox = check(False)
    exercise_mailboxes(mail, x, desktop, initial, spi, GLib, transient)
    current, inbox = check(False)
    require(current == initial, "window changed after mailbox selection")
    for cycle in range(2):
        click(inbox[COMPOSE], spi.ROLE_PUSH_BUTTON)
        opened, inbox = check(True)
        require(opened[INBOX] == initial[INBOX], "inbox replaced")
        for visible in (False, True):
            click(inbox[TOGGLE], spi.ROLE_PUSH_BUTTON)
            current, inbox = check(True, visible)
            require(current == opened, "window changed during sidebar action")
        if cycle == 0:
            close_composer(x, mail.pid, opened[DRAFT].id)
            remaining, inbox = check(False)
            require(remaining == initial, "original inbox missing after close")


def attach(status):
    activation(status, True)
    import pyatspi
    return pyatspi.Registry.getDesktop(0)


def main(binary, mode):
    env = os.environ
    require(env.get("SERENA_ATSPI_LAB", "").startswith("/tmp/serena-atspi.")
            and env["SERENA_ATSPI_LAB"] == env["HOME"] == env["XDG_RUNTIME_DIR"]
            and env["GSETTINGS_BACKEND"] == "memory" and env["DISPLAY"].startswith(":")
            and env["DBUS_SESSION_BUS_ADDRESS"], "run only through atspi.sh")
    x = display.Display()
    launcher = dbus.SessionBus().get_object("org.a11y.Bus", "/org/a11y/bus")
    status = dbus.Interface(launcher, dbus.PROPERTIES_IFACE)
    if mode == "startup":
        desktop = attach(status)
    else:
        require(mode == "delayed", "unknown activation mode")
        activation(status, False)

    mail = subprocess.Popen([binary, "--window"])
    print(f"{mode}: serena-mail pid={mail.pid}")
    try:
        if mode == "delayed":
            def painted():
                window = windows(x, mail.pid).get(INBOX)
                if not window:
                    return False, "no visible inbox"
                pixels = window.get_image(0, 0, 480, 128, X.ZPixmap, 0xFFFFFFFF).data
                shades = len(set(pixels[::4]))
                return shades > 4, f"inbox first-channel values before activation: {shades}"

            wait(mail, "first inbox paint", painted, (error.BadWindow, error.BadMatch))
            require(not status.Get("org.a11y.Status", "IsEnabled"), "activated before paint")
            desktop = attach(status)
        exercise(mail, x, desktop)
        require(mail.poll() is None, f"serena-mail exited: {mail.returncode}")
    finally:
        mail.terminate()
        try:
            mail.wait(timeout=4)
        except subprocess.TimeoutExpired:
            mail.kill()
            mail.wait()
            raise
    print(f"PASS: {mode} AT-SPI Mail roundtrip")


if __name__ == "__main__":
    main(*sys.argv[1:])
