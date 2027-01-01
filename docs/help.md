# Help

[Tips for your desktop](#tips-for-your-desktop) · [Questions](#questions) · [Report a bug](#report-a-bug) · [Known limits](limits.md)

Something does not work? AHL Settings, **Troubleshooting**, looks at your computer and says what is missing; in a terminal `ahl check` does.

## Tips for your desktop

### Hyprland: apps go on behind the lock screen

AHL lets apps sleep while the screen is locked. It learns that from logind (`LockedHint`), and some lock screens for Hyprland, such as hyprlock, do not
say it there. Then apps keep running behind the lock, which costs battery. Say it yourself around your lock command, for example in a script
that you use in its place:

```
hint() {
  busctl call org.freedesktop.login1 /org/freedesktop/login1/session/auto \
    org.freedesktop.login1.Session SetLockedHint b "$1"
}
hint true
hyprlock
hint false
```

I have not tried these lines with hyprlock myself yet. KDE Plasma, GNOME and Phosh need nothing of this.

### Phosh: the keyboard stays closed

After you close the on-screen keyboard by hand, Phosh's keyboard (stevia) does not come back at a tap into the same field, in no program. A long press on
the bar at the bottom opens it.

### GNOME: picture-in-picture

The picture-in-picture window stays on top only if you choose so in its window menu.

### Fedora: video on the graphics card

Fedora's own drivers leave out H.264 and H.265; RPM Fusion has complete ones. Without them the processor plays such videos.

## Questions

### Can I use apps I paid for?

Sign in to Aurora Store with the Google account that bought them to download them. An app that checks
its licence asks microG, where answering such requests is a switch. Whether an app accepts the answer is up to the app.

### Do banking apps work?

Those with a strict Play Integrity check mostly do not, and AHL does not try to get around it. Others may, some with
microG; try them.

### Does it run on the Steam Deck?

It is meant to run in Desktop Mode. This has not been tested on a real Steam
Deck yet. Game Mode is not supported.

### Where is my data?

In `~/.local/share/ahl`.

## Report a bug

In AHL Settings, open **Troubleshooting** and save a report. AHL removes your user name, passwords, addresses and the like as far as it
recognises them, but an app's log can still hold personal data, so look through it first. Then open an
[issue](https://github.com/Jimbambuli/ahl/issues/new/choose) with the report, your desktop, your graphics card, the app and what you did.
