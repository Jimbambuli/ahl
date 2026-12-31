#!/bin/bash
# build.sh VERSION...: (in the VM, its state clean) as a packager: what make-ahl packages check names is installed, then the packages of each version are built from ~/in without the network, into ~/out:
# of the first with all parts, of the next with AHL's own alone; last the package of a newer WebView (out/webview). OWN=1: AHL's own of the first too
cd ~; . in/distribution.sh; mkdir -p out log
echo "$(. /etc/os-release; echo $PRETTY_NAME), kernel $(uname -r)"
for V; do mkdir -p src/$V; tar -xf in/runtime.tar -C src/$V; echo $V > src/$V/VERSION; done
bash src/$1/make-ahl packages check > log/check 2>&1; p=$(sed -n 's/.*\(sudo\|doas\) [a-z]* \(install\|-S --needed\|add\) //p' log/check)
add $TOOLS $p > log/add 2>&1; r=$?; chk "the packages it names: $p" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 log/add
bash src/$1/make-ahl packages check > log/check 2>&1; r=$?; chk "nothing is missing" "[ $r = 0 ]"; [ $r = 0 ] || tail -3 log/check
if [ $KIND = apk ]; then $SU addgroup $(id -un) abuild > /dev/null 2>&1; abuild-keygen -a -n > log/key 2>&1; $SU cp ~/.abuild/*.rsa.pub /etc/apk/keys/; fi
part() { awk -v p=$1 '$1 == "name" && $2 == p {print $3}' src/$V1/data/parts.txt; }
V1=$1; archives() { local p; echo -n in/$(part core)-$1-x86_64.tar.zst; [ $1 != $V1 ] || [ -n "$OWN" ] || for p in system webview fonts; do echo -n " $(ls in/$(part $p)-[0-9]*.zst | sort -V | head -1)"; done; }
for V; do
  t=$(date +%s)
  $SU unshare -n su $USER -s /bin/bash -c "cd ~; ! ip route 2> /dev/null | grep -q . && AHL_RELEASE=1 AHL_LEVEL=${AHL_LEVEL:-3} AHL_BASE=~/base/$V AHL_LINUX_SOURCES=~/in bash src/$V/make-ahl packages $(archives $V)" > log/packages-$V 2>&1 < /dev/null; r=$?
  chk "make-ahl packages $V without the network: $(( $(date +%s) - t )) s" "[ $r = 0 ]"; [ $r = 0 ] || { tail -40 log/packages-$V | cut -c1-300; exit 1; }
  mkdir -p out/$V; find base/$V/out/packages -type f ! -name '*APKINDEX*' -exec cp {} out/$V/ \;
done
# a newer WebView alone
w=$(ls in/$(part webview)-[0-9]*.zst | sort -V | tail -1); V=${!#}
AHL_RELEASE=1 AHL_LEVEL=${AHL_LEVEL:-3} AHL_BASE=~/base/webview bash src/$V/make-ahl packages $w > log/packages-webview 2>&1 < /dev/null; r=$?; mkdir -p out/webview; cp base/webview/out/packages/* out/webview/
chk "make-ahl packages ${w##*/}: $(ls out/webview | tr '\n' ' ')" "[ $r = 0 ] && [ $(ls out/webview | wc -l) = 1 ]"
grep -hE '(W|warning|WARNING|ERROR)[:]' log/packages-$1 | sort -u | head -20 | cut -c1-250
ls -l out/*; exit $bad
