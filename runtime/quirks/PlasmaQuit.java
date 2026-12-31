// Description: Plasma's «Quit» of a background app ends AHL in order
//  Plasma calls a method "quit" of org.freedesktop.Application, which that
//  interface does not have (it is ActivateAction with the action "quit"), and
//  kills every instance of the app when the call fails.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: none known
// Applied-Upstream: not fixed (Plasma 6.8.4 and master, December 2026)
// Affects: KDE Plasma, plasma-workspace (systemtraymodel.cpp)
// Test: tests/smoke/parts/quit.part

package ahl;

/** The method for DesktopApp's interface. */
final class PlasmaQuit implements java.util.function.Supplier<String> {
    @Override public String get() { return "<method name='quit'><arg type='av' direction='in'/><arg type='a{sv}' direction='in'/></method>"; }
}
