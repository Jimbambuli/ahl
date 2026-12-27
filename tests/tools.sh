#!/bin/bash
# tools.sh: small pieces of the tools and of the command line alone, without a tree, a world or the network
R=$(cd "$(dirname "$0")/.." && pwd -P); W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT; FAILED=0
chk() { if eval "$2" > $W/out 2>&1; then echo "ok   $1"; else echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W/out; fi; }

# security.py: a bulletin's page read, one without a CVE, one of another form
page() { python3 -I -B - $R/tools "$1" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import security
row = lambda c, cells=5: '<tr>' + ''.join('<td>%s</td>' % x for x in (c, 'A-1', 'EoP', 'High', '16, 16-qpr2')[:cells]) + '</tr>'
title, lvl = '<h1>Android Security Bulletin—May 2026</h1>', '<h2 id="a">2026-05-0%d security patch level vulnerability details</h2><table>%s</table>'
pages = {'good': title + lvl % (1, row('CVE-2026-1')) + lvl % (5, row('CVE-2026-2')), 'empty': title + '<p>There are no security vulnerabilities in this bulletin.</p>',
         'cells': title + lvl % (1, row('CVE-2026-1', 4)), 'list': title + '<ul><li>CVE-2026-1</li></ul>', 'other': '<html>Sign in</html>'}
security.get = lambda url, tries=6: pages[sys.argv[2]].encode()
print(len(security.bulletin('2026-05')))
PY
}
chk "a bulletin is read" '[ "$(page good)" = 1 ]'
chk "a month without a CVE" '[ "$(page empty)" = 0 ]'
for p in cells list other; do chk "a page of another form ends it ($p)" '! page '$p' 2> $W/e && grep -q "is not read" $W/e'; done

# ahl: paths with a space are refused before anything is made; no session bus, no Flatpak
ahl() { env -i PATH=$W/bin:$PATH HOME=$W/home DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent AHL_TREE=$R "$@"; }
mkdir -p $W/bin $W/home "$W/a b"; ln -s $R "$W/a b/tree"
chk "a data directory with a space" '! ahl XDG_DATA_HOME="$W/a b/data" bash $R/broker/ahl list 2> $W/e && grep -q "path with a space" $W/e && [ ! -e "$W/a b/data" ] && [ ! -e $W/a ]'
chk "a tree with a space (an AppImage of such a name)" '! ahl AHL_TREE="$W/a b/tree" AHL_CLI="/x/My AHL.AppImage" bash $R/broker/ahl list 2> $W/e && grep -q "without one: My AHL.AppImage" $W/e'
# setup_auth: root gets a file it may read
printf '#!/bin/bash\n[ "$1 $2 $3" = "install -m 644" ] || exit 9\n[[ $4 != '"$R"'/* ]] || exit 8\ncp "$4" %s/installed\n' $W > $W/bin/sudo; chmod 755 $W/bin/sudo
sed -n '/^setup_auth() {/,/^}/p' $R/broker/ahl > $W/auth.sh
chk "--setup-auth: sudo is given a copy, not the file in the AppImage" '(PATH=$W/bin:$PATH T=$R; failed() { exit 1; }; cmp() { return 1; }; . $W/auth.sh; setup_auth) && command cmp $W/installed $R/data/io.github.Jimbambuli.AHL.policy'

# the data directory's layout
settle() { ( . $R/broker/layout.sh; ahl_settle $W/data ); }
mkdir $W/data; : > $W/data/app
chk "a new directory gets the layout" '[ -z "$(settle)" ] && [ -s $W/data/layout ]'
: > $W/data/layout; chk "an empty layout file: the data stay" '[ -z "$(settle)" ] && [ -e $W/data/app ] && [ -s $W/data/layout ]'
echo other > $W/data/layout; chk "another layout is moved aside whole" '[ "$(settle)" = $W/data.earlier-1 ] && [ -e $W/data.earlier-1/app ] && [ ! -e $W/data/app ]'
exit $FAILED
