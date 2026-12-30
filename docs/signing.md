# Signing keys

Every part of the Android world that carries a signature is signed by whoever builds AHL: the system's APKs, the APEX
modules (container and payload) and the APKs inside them. Without further settings that is done with AOSP's test keys.
They are public, so anybody can sign an app with the platform's key: right for development and CI, never for a release.

| Build | Signed with | `ro.build.tags` |
|---|---|---|
| default | AOSP's public test keys | `test-keys` |
| `AHL_SIGN_KEYS=DIR` | the keys in `DIR` | `release-keys` |
| `AHL_RELEASE=1` | needs `AHL_SIGN_KEYS`, else the build stops at once | `release-keys` |

## Making the keys

Once, after `make-ahl setup` (AOSP's avbtool is needed), into a directory outside the repository:

```
AHL_AOSP=~/ahl-build/work/aosp17 tools/signing-keys.sh create ~/ahl-signing-keys
```

The script takes a few seconds. It makes only what is missing and never writes over a key, so it can be run again when
a later version needs one more. `tools/signing-keys.sh check DIR` tells whether the set is complete, whether each
certificate belongs to its private key and whether one of them is a public test key.

| Name | Signs | Algorithm |
|---|---|---|
| `releasekey` | apps without a key of their own (AOSP: `testkey`), the WebView | RSA 4096, SHA-256 |
| `platform` | the framework and the apps that share its rights (`android.uid.system`, `phone`, `shell`, `bluetooth`) | as above |
| `shared`, `media`, `networkstack`, `nfc`, `sdk_sandbox`, `bluetooth` | the packages AOSP gives these keys (`bluetooth`: none at present) | as above |
| `module` | the APKs of modules for which AOSP has one test key each | as above |
| `apex` (`.pk8`, `.x509.pem`) | the containers of all APEX modules | RSA 4096, SHA-256 |
| `apex.pem`, `apex.avbpubkey` | the payloads of all APEX modules | RSA 4096 (`SHA256_RSA4096`) |

The validity (10000 days) is that of AOSP's `make_key`. Its 2048 bits are 4096 here, for keys that are kept that long. One key for all APEX modules
is enough here: they are never updated one by one, only with the whole world.

The private keys have no password: the directory's protection is its permissions (`0700`) and the storage you put it on.
Keep at least one copy offline. Private keys never belong in the repository, a log or a build tree. The build reads them only
to sign, and the check below looks for private keys in the tree.

## Building with them

```
AHL_RELEASE=1 AHL_SIGN_KEYS=~/ahl-signing-keys ./make-ahl build
AHL_RELEASE=1 AHL_SIGN_KEYS=~/ahl-signing-keys AHL_UPDATE_KEY=FILE ./make-ahl package   # "The key of the updates"
AHL_UPDATE_URL=ADDRESS ./make-ahl pages   # the update site for GitHub Pages
./make-ahl sources   # the source archives beside the release; all steps in order: packaging.md, "A release"
```

The component `sign` (`components/sign.sh`) takes the finished device world, packs its signed parts as a
target-files archive and lets AOSP's `sign_target_files_apks` sign it, as a device maker does. It then unpacks the APEX
modules again. The AOSP tree and the test-key components are not changed, so both kinds of build can use the same tree and
store. It takes about three minutes and 2.5 GB in the store.

### APEX modules without their image

A device mounts the image (`apex_payload.img`) of an APEX file, so its content is on the device once. AHL cannot mount (no root,
no loop devices), so the content is delivered unpacked, in `/apex`. The image in the package would be a second copy that nothing
reads, and the packages are delivered without it: `tools/apex.sh`, called by `components/device.sh` and again by
`components/sign.sh` after the signing. What is left is what PackageManager and the module's licence page need: the manifests, the
public key `apex_pubkey` and the notice. The container is signed again with its own key (APK signature scheme v3, as Soong signs
it), so module names, versions and signers are those of the full package. Such a package cannot be installed on a device.

This is a deviation from Android, and it decides who checks what:

- **Payload signature:** checked once, in the build, before the image is taken out. In what is delivered there is none any more.
- **Content of `/apex`:** Android checks it with dm-verity against the payload signature. AHL never could: also with the image in
  the package nothing compared the unpacked files with it. They are protected as every other file of AHL is, by the
  signature of the AppImage. Nothing checks them while AHL runs.

AHL Settings is signed by Gradle with its own key ("AHL Settings and its key" below).

## The key of the updates

The AppImage is signed with an OpenPGP key of its own: in itself (`appimage/sign.sh`, the sections `.sha256_sig` and `.sig_key`), which every update is checked by, and in
a file beside it for people. An installation takes no update signed with another key, or with none. The key must not expire. Make it once, without a password (keep the file as the other keys):

```
export GNUPGHOME=$(mktemp -d)
gpg --batch --passphrase '' --quick-generate-key "AHL updates" rsa4096 sign never
(umask 077; gpg --armor --export-secret-keys > ~/ahl-signing-keys/ahl-update-private.asc)
```

`AHL_UPDATE_KEY=FILE` (needed with `AHL_RELEASE=1`) signs with it; `AHL_UPDATE_URL` is the address of the update site, which the AppImage names:

```
AHL_RELEASE=1 AHL_SIGN_KEYS=~/ahl-signing-keys AHL_UPDATE_KEY=~/ahl-signing-keys/ahl-update-private.asc \
  AHL_UPDATE_URL=https://jimbambuli.github.io/ahl ./make-ahl package
```

The key is imported into a GnuPG home in `$TMPDIR` that ends with the command, also when it is interrupted (not with
`SIGKILL`: then remove `tmp.*` there by hand). The results in `out/`: `ahl-ARCH.AppImage`, its signature `.asc` and its `.zsync`.

`make-ahl pages` makes the site for GitHub Pages, `pages/` and as one file `ahl-VERSION-pages.tar`: the project's page (`tools/pages/`) and the `.zsync` of
both architectures, which name the files of the release. It hangs at the release; the workflow `tools/github-pages.yml` unpacks and publishes it.

## The keys of the package sources

`make-ahl repositories` ([packaging.md](packaging.md), "The package sources") signs the directories for apt, dnf, zypper and pacman, the RPMs and pacman's packages with the key of the updates.
Alpine's apk knows no OpenPGP and needs an RSA key of its own, `AHL_APK_KEY=FILE`. Make it once and keep it as the others; its public half goes onto the update site:

```
(umask 077; openssl genrsa -out ~/ahl-signing-keys/ahl-apk.pem 4096)
```

A release takes only the key that `data/release-keys.txt` names (`apk`); the first time the command prints the line to enter.

## Checking a tree

```
AHL_AOSP=~/ahl-build/work/aosp17 python3 tools/signatures.py --certs ~/ahl-signing-keys ~/ahl-build/work/tree-x86_64 ~/ahl-build/out/ahl-settings.apk
```

It lists each APK, each APEX container and the public key the APEX names, build tags, shared user ids (all packages of one must have the same
signer), `mac_permissions.xml`, OTA certificates and AVB keys if there are any, and the one signer whose packages may be
reported with another certificate (microG). An APEX must have no image and be the module unpacked in `/apex` (the same
`apex_manifest.pb`). A line is `RED` if the signature does not verify, if it is a public test key, or if it is not
one of the keys in the directory. A build with `AHL_SIGN_KEYS` runs the check and fails on a red line, `make-ahl package`
runs it again with AHL Settings if `AHL_RELEASE=1`, and then each key has to be named in `data/release-keys.txt` too (`--known`): an installation takes no update with another one. The public test keys are listed in `data/aosp-test-keys.txt`. The test
apps in `broker/` stay signed with test keys; the package does not contain them.

## Changing the keys of a world that exists

Android accepts another signature of a system package only as part of a system update. A world set up with a test-key build
and then started with a release-key build (or the other way round) goes through that:

- PackageManager writes "System package NAME signature changed; retaining data." for every system package to
  `/data/system/uiderrors.txt` and the log.
- Installed apps, their uids and permissions, and the settings stay. Updates of these apps work as before: their own
  signature did not change.
- An app that somebody signed with AOSP's public platform key loses the rights that key gave it. A build with your own keys
  does not regard it as part of the system any more.
- If the packages of one shared user id had different signers, the system server would not start. The check above looks for that.

A lost key therefore does not make worlds unusable, but every change of keys is a full change of the system's identity.
Decide on the keys before the first release and keep them.

## AHL Settings and its key

AHL Settings is the world's privileged app in `/product`, built as a release (`assembleRelease`: not debuggable, without R8); it
is signed with a key of whoever builds it. `make-ahl setup`
makes one, once: `keys/ahl-settings.p12` (PKCS12, alias `ahl-settings`, the password in `keys/ahl-settings.pass`, both only
readable for you). Keep it for later builds. To use a key of your own instead:

```
keytool -genkeypair -keystore my-key.p12 -storetype PKCS12 -alias ahl-settings -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=AHL Settings"
# keytool asks for a password: the same password into a file only you can read, e.g. my-key.pass (chmod 600)
export AHL_SETTINGS_KEYSTORE=$PWD/my-key.p12 AHL_SETTINGS_KEY_ALIAS=ahl-settings AHL_SETTINGS_KEY_PASSWORD_FILE=$PWD/my-key.pass
```

What another key means:

- The privileged permissions of AHL Settings come from its privapp-permissions file (`broker/etc/permissions`), which names
  the package, not a certificate: a build signed with any key gets them. It is not signed with the platform's key and needs
  none of its permissions.
- The key is the app's certificate in the world. A world that was set up with AHL Settings of another key (e.g. the release
  of the project, then your own build on the same data, or the other way round) takes the new one as a system update: the
  PackageManager logs "System package io.github.jimbambuli.ahl.settings signature changed; retaining data", the app's data
  and settings stay.
- An update of AHL Settings installed into a world as an APK (not with the AppImage) has to be signed with the key of the
  AHL Settings that world has, as every update on Android (another key: INSTALL_FAILED_UPDATE_INCOMPATIBLE).
- No other app or part of AHL checks AHL Settings' certificate.
- Your AppImage uses the same data as the project's (`~/.local/share/ahl`). It is signed only with a key of yours
  (`AHL_UPDATE_KEY`, "The key of the updates" above).
