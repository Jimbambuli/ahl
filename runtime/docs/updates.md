# Updates

How an AppImage gets a newer version. A package of a distribution is updated by the package manager ([packaging.md](packaging.md)).

## What the user sees

AHL Settings, Updates: "Look now", or how often AHL looks by itself while it runs (daily, weekly or monthly; without a choice never). A newer version is loaded only
when the user says so, and it runs from AHL's next start on. The old file stays beside the new one as `ahl-ARCH-old.AppImage`: to go back, start it.

## How it works

`broker/update.sh` does it with AppImageUpdate's `appimageupdatetool`, which is part of the AppImage; GnuPG's `gpg` has to be installed. The tool asks the update site for
`ahl-ARCH.AppImage.zsync`, which names the file of the newest release, and loads only the parts that differ.

- It takes a file only with a signature of the key the running one is signed with.
- AHL refuses a file with an older AHL in it, signed or not.
- Only an AppImage built with `AHL_UPDATE_KEY` and `AHL_UPDATE_URL` has updates; without the address there is no `.zsync` either. The key: [signing.md](signing.md),
  "The key of the updates".
- `AppImageUpdate` on the file does the same.

`tests/updates.sh` tries all this on made-up AppImages.

## The update site

`make-ahl pages` makes it, one site for both architectures, as a file that hangs at the release. The workflow "Publish updates" puts it on GitHub Pages
(the order of the steps: [packaging.md](packaging.md), "A release").

Once, before the first release: `tools/github-pages.yml` as `.github/workflows/pages.yml` in the repository on GitHub, and there Settings, Pages,
Source: GitHub Actions. The first installation is the file from the release, the updates are found by Pages. An installation knows the
address; it has to stay the same.

The project's page is `tools/pages/`: `make-ahl pages` puts the version, the site's address and the links to the release's files into its `index.html` and leaves out the
lines marked `pending`, apps whose picture is still missing. It loads nothing from elsewhere; its pictures together stay below 6 MB (`tests/release.sh`).
