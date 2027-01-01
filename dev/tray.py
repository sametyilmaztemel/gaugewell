"""Plays the desktop's tray in tests, and its notifications, which go to <file>.notices. tray.py watch <file> | tray.py labels <file> | tray.py click <file> <label>"""
import sys
import dbus, dbus.mainloop.glib, dbus.service
from gi.repository import GLib

NAME = "org.kde.StatusNotifierWatcher"


class Watcher(dbus.service.Object):
    def __init__(self, bus, file):
        super().__init__(dbus.service.BusName(NAME, bus), "/StatusNotifierWatcher")
        self.file = file

    @dbus.service.method(NAME, in_signature="s", sender_keyword="sender")
    def RegisterStatusNotifierItem(self, item, sender=None):
        name, path = (sender, item) if item.startswith("/") else (item, "/StatusNotifierItem")
        open(self.file, "w").write(f"{name} {path}")

    @dbus.service.method(NAME, in_signature="s")
    def RegisterStatusNotifierHost(self, host): pass

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="ss", out_signature="v")
    def Get(self, interface, name): return self.GetAll(interface)[name]

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface): return {"IsStatusNotifierHostRegistered": True, "ProtocolVersion": dbus.Int32(0), "RegisteredStatusNotifierItems": dbus.Array([], signature="s")}


class Notices(dbus.service.Object):
    NAME = "org.freedesktop.Notifications"

    def __init__(self, bus, file):
        super().__init__(dbus.service.BusName(self.NAME, bus), "/org/freedesktop/Notifications")
        self.file, self.count = file + ".notices", 0

    @dbus.service.method(NAME, in_signature="susssasa{sv}i", out_signature="u")
    def Notify(self, app, replaces, icon, title, text, actions, hints, timeout):
        with open(self.file, "a") as out: out.write(f"{title} | {text}\n")
        self.count += 1
        return dbus.UInt32(self.count)

    @dbus.service.method(NAME, out_signature="as")
    def GetCapabilities(self): return dbus.Array(["body", "actions"], signature="s")

    @dbus.service.method(NAME, out_signature="ssss")
    def GetServerInformation(self): return "test", "gaugewell", "1", "1.2"

    @dbus.service.method(NAME, in_signature="u")
    def CloseNotification(self, notice): pass


def menu(bus, file):
    name, path = open(file).read().split()
    where = dbus.Interface(bus.get_object(name, path), dbus.PROPERTIES_IFACE).Get("org.kde.StatusNotifierItem", "Menu")
    found = dbus.Interface(bus.get_object(name, where), "com.canonical.dbusmenu")
    _, (_, _, items) = found.GetLayout(0, -1, dbus.Array([], signature="s"))
    return found, {str(i[1].get("label", "")).replace("_", ""): i[0] for i in items}


dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus, (action, file, *rest) = dbus.SessionBus(), sys.argv[1:]
if action == "watch":
    keep = Watcher(bus, file), Notices(bus, file)
    GLib.MainLoop().run()
found, labels = menu(bus, file)
if action == "labels": print("\n".join(l for l in labels if l))
else: found.Event(labels[rest[0]], "clicked", dbus.String("", variant_level=1), dbus.UInt32(0))
