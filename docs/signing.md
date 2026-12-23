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
AHL_AOSP=~/ahl-build/work/aosp64 tools/signing-keys.sh create ~/ahl-signing-keys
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
AHL_RELEASE=1 AHL_SIGN_KEYS=~/ahl-signing-keys ./make-ahl package
```

The component `sign` (`components/sign.sh`) takes the finished device world and the WebView, packs their signed parts as a
target-files archive and lets AOSP's `sign_target_files_apks` sign it, as a device maker does. It then unpacks the APEX
modules again. The AOSP tree and the test-key components are not changed, so both kinds of build can use the same tree and
store. It takes about three minutes and 2.5 GB in the store.

AHL Settings is signed by Gradle with its own key (README, "AHL Settings and its key").

## Checking a tree

```
AHL_AOSP=~/ahl-build/work/aosp64 python3 tools/signatures.py --certs ~/ahl-signing-keys ~/ahl-build/work/tree-x86_64 ~/ahl-build/out/ahl-settings.apk
```

It lists each APK, each APEX container and payload, build tags, shared user ids (all packages of one must have the same
signer), `mac_permissions.xml`, OTA certificates and AVB keys if there are any, and the one signer whose packages may be
reported with another certificate (microG). A line is `RED` if the signature does not verify, if it is a public test key, or if it is not
one of the keys in the directory. A build with `AHL_SIGN_KEYS` runs the check and fails on a red line, `make-ahl package`
runs it again with AHL Settings if `AHL_RELEASE=1`. The public test keys are listed in `data/aosp-test-keys.txt`. The test
apps in `broker/` stay signed with test keys; the Flatpak does not contain them.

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
