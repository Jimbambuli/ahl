#!/usr/bin/python3 -I
"""The user at the desktop's camera dialog (devcase.sh's case camdialog): an assistive technology (libatspi) on the test
session's AT-SPI bus that answers the access dialogs of the portal's backend in turn as its arguments say (allow, deny),
each by the dialog's own button. Prints "dialog N of APP: buttons [...] texts [...]: presses NAME" for each; a dialog beyond
the arguments is told and left alone.
usage: camdialog.py ANSWER..."""
import sys, time

import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib

WORDS = {"allow": ("allow", "grant", "yes", "ok"), "deny": ("deny", "refuse", "cancel", "no")}   # KDE names its two buttons OK and Cancel
BUTTONS = ("push button", "button")


def walk(a, depth=0):
    if a is None or depth > 20:
        return
    yield a
    for i in range(a.get_child_count()):
        yield from walk(a.get_child_at_index(i), depth + 1)


def says(node, answer):   # the button's label begins with a word of the answer ("Allow", "_Grant Access")
    word = node.get_name().replace("_", "").replace("&", "").lower().split()
    return bool(word) and word[0] in WORDS[answer]


seen = None


def dialog(desk):   # an app with a button for either answer: (app, nodes, buttons), or None; what is on the desktop is told as it changes
    global seen
    found, now = None, []
    for i in range(desk.get_child_count()):
        try:
            app = desk.get_child_at_index(i)
            nodes = [n for n in walk(app)]
            buttons = [n for n in nodes if n.get_role_name() in BUTTONS and n.get_name()]
            now.append("%s (%d nodes, buttons %s)" % (app.get_name(), len(nodes), [b.get_name() for b in buttons]))
            if found is None and any(says(b, "allow") for b in buttons) and any(says(b, "deny") for b in buttons):
                found = app, nodes, buttons
        except GLib.Error:   # an app that goes while it is read
            pass
    if now != seen:
        seen = now
        print("desktop: " + "; ".join(now), flush=True)
    return found


def main():
    Atspi.init()
    listener = Atspi.EventListener.new(lambda e: None)
    listener.register("object:state-changed:focused")   # a listener turns the toolkits' accessibility on
    desk = Atspi.get_desktop(0)
    print("listening", flush=True)
    n = 0
    while True:
        found = dialog(desk)
        if found is None:
            time.sleep(0.2)
            continue
        app, nodes, buttons = found
        n += 1
        answer = sys.argv[n] if n < len(sys.argv) else None
        texts = [t.get_name() for t in nodes if t.get_role_name() in ("label", "static", "heading", "text") and t.get_name()]
        line = "dialog %d of %s: buttons %s texts %s" % (n, app.get_name(), [b.get_name() for b in buttons], texts)
        if answer is None:
            print(line + ": not answered", flush=True)
        else:
            time.sleep(1)   # the user reads the question first
            button = next(b for b in buttons if says(b, answer))
            act = button.get_action_iface()
            print(line + ": presses %s" % button.get_name(), flush=True)
            if act is None or not act.do_action(0):
                print("dialog %d: the button has no action" % n, flush=True)
        for _ in range(600):   # until it is gone
            if dialog(desk) is None:
                break
            time.sleep(0.2)
            if answer is None:
                time.sleep(5)


main()
