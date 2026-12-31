// Description: a document that KDE printed is no failure
//  The portal takes lpr's exit status 0 for a failure and answers 2 for every
//  document it has printed, else that status. What becomes of a job the
//  desktop shows itself.
// Author: Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>
// Bug: https://bugs.kde.org/show_bug.cgi?id=530628
// Applied-Upstream: xdg-desktop-portal-kde master (commit:ea012d327d67), in no release up to 6.8.4
// Affects: KDE, xdg-desktop-portal-kde up to 6.8.4
// Test: tests/smoke/parts/print.part

package ahl;

/** The Print portal's answer to a document, as it is meant. */
final class KdePrintResult implements java.util.function.LongUnaryOperator {
    @Override public long applyAsLong(long code) { return code == 1 ? 1 : 0; }
}
