# Security

## Reporting

Please do not open a public issue for a hole in the security. Report it in confidence through GitHub:
[Report a vulnerability](https://github.com/Jimbambuli/ahl/security/advisories/new) (the tab "Security" of this repository, "Report a vulnerability").

Helpful are the version of AHL (AHL Settings, About AHL), the desktop and the kernel, what an attacker needs, what they gain, and steps or a small app that shows it.
Please give us time to correct it before you publish it.

Please test only on your own machine and with your own data.

## Versions

| Version | Gets fixes |
| --- | --- |
| the newest release, also a beta | yes, with the next release |
| the branch `main` | yes |
| older releases | no: please update |

## What belongs here

- an app reaches files, processes or services of the desktop that AHL does not give it
- an app reads or changes the data of another app, or acts as another app
- an app does something Android's permissions refuse it
- an isolated process, such as one that handles a web page, gets out of its confinement
- an update or a downloaded file is accepted although its signature or checksum is wrong
- the error report contains data it promises to leave out

What the walls are, and what is none, is described in [How AHL works](docs/architecture.md#what-keeps-things-apart).

## What belongs elsewhere

- **Holes in Android itself:** AHL takes AOSP's fixes from the monthly bulletins ([how](runtime/aosp/security/README.md)). If one is missing here, tell us; a new one belongs to
  [Android's security team](https://source.android.com/docs/security/overview/updates-resources).
- **The WebView** is Chromium's: [report it there](https://www.chromium.org/Home/chromium-security/reporting-security-bugs/). If AHL's version is out of date, tell us.
- **An app's own faults** belong to its maker.
- That an app refuses to run because AHL is no certified device is no security problem but a [known limit](README.md#known-limits).
