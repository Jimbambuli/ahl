# Quirks

Workarounds for faults of others: of a driver, a desktop, a library that is the system's and not AHL's.

AHL changes nothing for a fault that is not its own: it is to be fixed where it is. The only exception is here, for a fault without
whose workaround AHL does not work for many. Each is one file, and taking it away is deleting that file: the build goes on without it.

- `NAME.diff`: in code that AHL builds but did not write (a project of AOSP, virglrenderer). Applied after all other patches, in the order of the names.
- `NAME.rs`, `NAME.java`, `NAME.cpp`: in AHL's own code, a source file that is called at one place, which goes on by itself without it
  (`rust/vaapi_codec/build.rs`: `cfg(quirk = "NAME")`; `ahl.Quirks`; a weak function in `aosp/vendor/ahl/composer3`).

No quirks: what Linux or a desktop does otherwise than a device, within its own rules (the patches of `aosp/patches` and AHL's own code), and the faults of
AOSP, Venus and virglrenderer themselves, which AHL delivers and so corrects in place.

## The header

The first paragraph of the file, up to the first empty line, with the fields of Debian's
[DEP-3](https://dep-team.pages.debian.net/deps/dep3/); in a source file as `//` comments. A line that begins with a space goes on. The build ends if one of these is missing:

| Field | |
| --- | --- |
| `Description` | what goes wrong, and what this does about it |
| `Bug` | the report to the project whose fault it is, or that there is none |
| `Applied-Upstream` | the version with the fix, or that it is not fixed |
| `Affects` | that project and its versions |
| `Test` | the test of the function it is for, or "none of its own": no test only for the fault of another |
| `Applies-To` | a `.diff` alone: the project of AOSP by its path, or `virglrenderer` |

DEP-3's others (`Author` or `Origin`, `Bug-AHL`, `Forwarded`, `Last-Update`) as they are useful. `make-ahl quirks` lists all, and so does every release:
one goes when every supported distribution has the version of `Applied-Upstream`.
