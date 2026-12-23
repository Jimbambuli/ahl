#!/usr/bin/env python3
"""signatures.py [--certs DIR] [--release] TREE [APK...]: whose keys the tree's parts are signed with (docs/signing.md).

One line for each APK, APEX (container and payload) and other part that names a key: state, SHA-256 of the certificate (of
the AVB public key for a payload), key, kind, path. RED: signed with a public test key while a release is asked for, not
with a key of DIR, or broken. --certs DIR: the release's certificates (*.x509.pem, apex.avbpubkey; private keys are not
read); implies --release. APK: further packages with a key of their own, e.g. AHL Settings. Exit 1 if a line is RED.
env: AHL_AOSP (the AOSP tree, for avbtool and apksigner), AHL_JDK"""
import argparse, base64, glob, hashlib, os, re, subprocess, sys, tempfile, zipfile
from concurrent.futures import ThreadPoolExecutor

R = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
A = os.environ.get('AHL_AOSP') or os.path.expanduser('~/ahl-build/work/aosp64')
JAVA = os.path.join(os.environ.get('AHL_JDK') or A + '/prebuilts/jdk/jdk21/linux-x86', 'bin/java')
TOOLS = A + '/prebuilts/sdk/tools/linux'
AVB = [sys.executable, A + '/external/avb/avbtool.py']
p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument('--certs'); p.add_argument('--release', action='store_true')
p.add_argument('tree'); p.add_argument('apk', nargs='*')
a = p.parse_args()
release = a.release or bool(a.certs)


def sha(b): return hashlib.sha256(b).hexdigest()
def read(f):
    with open(f, 'rb') as h: return h.read()
def run(*c): return subprocess.run(c, capture_output=True, text=True)
def pem(b): return [base64.b64decode(m) for m in re.findall(rb'-----BEGIN CERTIFICATE-----(.*?)-----END', b, re.S)]


TEST = dict(l.split(None, 1) for l in open(R + '/data/aosp-test-keys.txt').read().splitlines() if l and l[0] != '#')
OURS = {}
if a.certs:
    for f in glob.glob(a.certs + '/*.x509.pem'):
        OURS[sha(pem(read(f))[0])] = os.path.basename(f)[:-9]
    OURS[sha(read(a.certs + '/apex.avbpubkey'))] = 'apex payload'
    if len(OURS) < 2: sys.exit('signatures: no certificates in ' + a.certs)
rows = []


def row(red, digest, key, kind, path): rows.append(('RED' if red else 'ok', digest or '-', key, kind, path))


def judge(digest, dn, kind, path, own=False):
    """own: a package with a key of its own, which DIR does not have"""
    test = TEST.get(digest) or ('Android debug key' if 'CN=Android Debug' in dn else None)
    if test: row(release, digest, 'TEST ' + test, kind, path)
    elif digest in OURS: row(False, digest, OURS[digest], kind, path)
    else: row(bool(a.certs) and not own, digest, 'other: ' + dn, kind, path)


def signer(f):
    o = run(JAVA, '-jar', TOOLS + '/lib/apksigner.jar', 'verify', '--print-certs', '--min-sdk-version', '35', f)
    d = re.findall(r'^Signer.* certificate SHA-256 digest: (\w+)', o.stdout, re.M)
    n = re.findall(r'^Signer.* certificate DN: (.*)', o.stdout, re.M)
    return (d[0], n[0]) if o.returncode == 0 and len(d) == 1 else (None, 'does not verify, or more than one signer')


def package(f, rel, own=False):
    d, dn = signer(f)
    kind = 'apk' if f.endswith('.apk') else 'apex container'
    if not d: row(True, None, dn, kind, rel)
    else: judge(d, dn, kind, rel, own)
    if kind == 'apk':
        m = re.search(r'sharedUserId\(0x0101000b\)="([^"]+)"', run(TOOLS + '/bin/aapt2', 'dump', 'xmltree', '--file', 'AndroidManifest.xml', f).stdout)
        return (m[1], d, rel) if m else None
    if f.endswith('.capex'):   # its payload is that of the decompressed package beside it
        n = os.path.basename(f)[:-6]
        with zipfile.ZipFile(f) as z: inner = z.read('original_apex')
        c = glob.glob(glob.escape(os.path.dirname(f)) + '/decompressed/' + n + '@*.apex')
        if len(c) != 1 or read(c[0]) != inner: row(True, None, 'the decompressed package is another', 'apex', rel)
        return None
    with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR', '/var/tmp')) as t, zipfile.ZipFile(f) as z:
        try: img, pub = z.extract('apex_payload.img', t), z.read('apex_pubkey')
        except zipfile.BadZipFile as e: row(True, None, str(e), 'apex payload', rel); return None
        v, i = run(*AVB, 'verify_image', '--image', img), run(*AVB, 'info_image', '--image', img).stdout
        m = re.search(r'Public key \(sha1\):\s*(\w+)', i)
        if v.returncode or not m or m[1] != hashlib.sha1(pub).hexdigest(): row(True, sha(pub), 'does not verify', 'apex payload', rel)
        else: judge(sha(pub), 'AVB key', 'apex payload', rel)


T = os.path.realpath(a.tree)
files = []
for top in ('device', 'webview', 'starter', 'own', 'broker', 'data', 'venus'):   # parts of a tree may be links into the store
    for d, ds, fs in os.walk(os.path.join(T, top) + '/'):
        rel = os.path.relpath(d, T)
        if rel == 'device': ds[:] = [x for x in ds if x not in ('test', 'webview')]   # no Flatpak has test/; webview is TREE/webview
        files += [(os.path.join(d, f), os.path.join(rel, f)) for f in fs if not os.path.islink(os.path.join(d, f))]
if not any(r.startswith('device/system/') for _, r in files): sys.exit('signatures: no device world in ' + T)
work, tests = [], 0
for f, rel in sorted(files, key=lambda x: x[1]):
    if re.fullmatch(r'broker/[^/]+\.apk', rel): tests += 1; continue   # the test apps, which the Flatpak leaves out
    if re.search(r'\.(apk|apex|capex)$', rel): work.append((f, rel, rel.startswith('starter/')))
    elif rel.endswith('mac_permissions.xml'):
        for s in re.findall(rb'signature="([0-9a-fA-F]+)"', read(f)): judge(sha(bytes.fromhex(s.decode())), 'certificate', 'mac_permissions', rel)
    elif rel.endswith('otacerts.zip'):
        with zipfile.ZipFile(f) as z:
            for n in z.namelist(): judge(sha(pem(z.read(n))[0]), 'certificate', 'otacerts', rel)
    elif rel.endswith('.avbpubkey'): judge(sha(read(f)), 'AVB key', 'avb key', rel)
    elif rel.endswith('build.prop'):
        for k, v in re.findall(r'^(ro\.\S*build\.tags)=(.*)$', read(f).decode(), re.M):
            row(release and v != 'release-keys', None, v, 'build tags', rel + ' ' + k)
        if release and b'test-keys' in read(f): row(True, None, 'test-keys', 'build tags', rel)
    elif re.search(r'\.(pk8|p12|jks|keystore)$', rel) or os.path.getsize(f) < 65536 and re.search(rb'-----BEGIN [A-Z ]*PRIVATE KEY-----\s+[A-Za-z0-9+/]{40}', read(f)):
        row(True, None, 'a private key', 'file', rel)
work += [(f, f, True) for f in a.apk]
with ThreadPoolExecutor(min(8, os.cpu_count())) as ex: uids = [u for u in ex.map(lambda w: package(*w), work) if u]
# packages of a shared user have one signer (PackageManager does not take one with another)
for uid in sorted({u for u, _, _ in uids}):
    s = {d for u, d, _ in uids if u == uid}
    row(len(s) != 1, s.pop() if len(s) == 1 else None, uid, 'shared user', '%d packages' % sum(u == uid for u, _, _ in uids))
# whose packages may be reported with another certificate (microG's, frameworks-base-0028)
o = run(TOOLS + '/bin/aapt2', 'dump', 'resources', T + '/device/system/framework/framework-res.apk').stdout
m = re.search(r'array/config_fakePackageSignatureKnownSigners\b.*?\n.*?\n?\s*\[([^\]]*)\]', o)
if not m: row(True, None, 'not found', 'spoofing signer', 'framework-res.apk')
for s in re.findall(r'[0-9A-Fa-f]{64}', m[1] if m else ''): row(s.lower() in TEST, s.lower(), 'microG' if s.startswith('9BD06727') else 'unknown', 'spoofing signer', 'framework-res.apk')

rows.sort(key=lambda r: (r[3], r[4]))
for r in rows: print('%-3s %s  %-34s %-15s %s' % r)
red, test = sum(r[0] == 'RED' for r in rows), sum(r[2].startswith('TEST') for r in rows)
print('%d signed parts, %d with a public test key, %d red; %d test apps of the tree not looked at' % (len(rows), test, red, tests))
sys.exit(red > 0)
