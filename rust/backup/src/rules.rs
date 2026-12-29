//! What a backup never holds, and which links in the data directory are AHL's own: the same when one is made and when one is taken.

/// Parts of the data directory that are always in it ...
pub const BASE: [&str; 3] = ["broker", "reg", "keychain"];
/// ... and with the apps' data.
pub const DATA: [&str; 2] = ["apps", "storage"];

/// What an absolute link into the data directory begins with in the file: the directory has another path at another time.
pub const HOME: &[u8] = b"/AHL-HOME/";

fn names(path: &[u8]) -> Vec<&[u8]> {
    path.split(|c| *c == b'/').collect()
}

/// Is PATH, or a directory above it, never in a backup? Caches, logs, and compiled code, which ART trusts and makes anew.
pub fn never(path: &[u8]) -> bool {
    const CONTENTS: [&str; 8] = [
        "broker/system/package_cache/",
        "broker/cache/",
        "broker/anr/",
        "broker/tombstones/",
        "broker/system/dropbox/",
        "broker/app-staging/",
        "broker/misc/apexdata/com.android.art/",
        "broker/dalvik-cache/",
    ];
    if CONTENTS.iter().any(|c| path.starts_with(c.as_bytes()) && path.len() > c.len()) {
        return true;
    }
    match names(path)[..] {
        [b"reg", _, ref below @ ..] => below.contains(&&b"oat"[..]),
        // the shader cache of an app's own render server, or of a group's (rust/sandbox/src/app.rs); an app's folder of that name is its data
        [b"apps", _, b"gpu", ..] => true,
        _ => false,
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Place {
    /// among an app's files, whose sandbox alone follows its links
    App,
    /// where AHL opens and binds paths
    Ahl,
}

pub fn place(path: &[u8]) -> Place {
    match names(path)[..] {
        [b"apps", _, b"ce" | b"de" | b"prof", _, ..] => Place::App,
        _ => Place::Ahl,
    }
}

/// Files of one zone may be one file by two names: a directory of apps/, elsewhere no two.
pub fn zone(path: &[u8]) -> &[u8] {
    match names(path)[..] {
        [b"apps", app, _, ..] => &path[..b"apps/".len() + app.len()],
        _ => path,
    }
}

/// Is a link at PATH to TARGET one that AHL makes (ahl world, ahl sandbox, ahl.StandIns) in the data directory HOME?
pub fn own_link(path: &[u8], target: &[u8], home: &[u8]) -> bool {
    let at = |below: &[&[u8]]| target.strip_prefix(home).and_then(|t| t.strip_prefix(b"/")) == Some(&below.concat()[..]);
    match names(path)[..] {
        [b"broker", b"app"] => at(&[b"reg"]),
        [b"broker", b"media"] => at(&[b"storage"]),
        [b"broker", b"user", b"0"] => target == b"../data",
        [b"broker", x @ (b"dalvik-cache" | b"resource-cache")] | [b"broker", b"misc", x @ (b"keychain" | b"shared_relro")] => at(&[x]),
        [b"broker", b"data", app] => at(&[b"apps/", app, b"/ce"]),
        [b"broker", b"user_de", b"0", app] => at(&[b"apps/", app, b"/de"]),
        [b"broker", b"misc", b"profiles", b"cur", b"0", app] => at(&[b"apps/", app, b"/prof"]),
        // (the desktop's folder: made anew, or removed, before anything reads it)
        [b"storage", b"0", b"Download" | b"Documents" | b"Pictures" | b"Music" | b"Movies"] => true,
        [b"storage", b"0", b"Android", kind @ (b"data" | b"media" | b"obb"), app] => match names(target)[..] {
            [b"..", uid, k, a] => uid.strip_prefix(b".uid-").is_some_and(|n| !n.is_empty() && n.iter().all(u8::is_ascii_digit)) && k == kind && a == app,
            _ => false,
        },
        [b"apps", .., b"root", b"user", b"0"] => target == b"/data/data",
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn never_in_it() {
        for p in [
            "reg/~~a/b.c-d/oat",
            "reg/hello/oat/x86_64/base.odex",
            "broker/cache/x",
            "broker/dalvik-cache/x86_64/boot.art",
            "apps/a.b/gpu",
            "apps/a.b/gpu/x",
            "broker/misc/apexdata/com.android.art/d",
        ] {
            assert!(never(p.as_bytes()), "{p}");
        }
        for p in [
            "reg/oat",
            "reg/a/oats",
            "broker/cache",
            "broker/dalvik-cache",
            "broker/system/packages.xml",
            "apps/a.b/ce/files/gpu/x",
            "apps/gpu/ce",
            "storage/0/gpu",
        ] {
            assert!(!never(p.as_bytes()), "{p}");
        }
    }

    #[test]
    fn links_of_ahl() {
        let own = |p: &str, t: &str| own_link(p.as_bytes(), t.as_bytes(), b"/h/ahl");
        for (p, t) in [
            ("broker/app", "/h/ahl/reg"),
            ("broker/user/0", "../data"),
            ("broker/misc/keychain", "/h/ahl/keychain"),
            ("broker/data/a.b", "/h/ahl/apps/a.b/ce"),
            ("broker/user_de/0/a.b", "/h/ahl/apps/a.b/de"),
            ("broker/misc/profiles/cur/0/a.b", "/h/ahl/apps/a.b/prof"),
            ("storage/0/Music", "/home/u/Music"),
            ("storage/0/Android/data/a.b", "../.uid-10057/data/a.b"),
            ("apps/uid-10057/a.b/root/user/0", "/data/data"),
        ] {
            assert!(own(p, t), "{p}");
        }
        for (p, t) in [
            ("broker/app", "/h/ahl/reg/"),
            ("broker/app", "/h/ahl2/reg"),
            ("broker/app", "/etc"),
            ("broker/evil", "/h/ahl/reg"),
            ("broker/data/a.b", "/h/ahl/apps/c.d/ce"),
            ("broker/data/a.b/x", "/h/ahl/apps/x/ce"),
            ("storage/0/Android/data/a.b", "../.uid-10057/../a.b"),
            ("storage/0/Android/data/a.b", "../.uid-/data/a.b"),
            ("storage/0/Android/data/a.b", "../.uid-1/data/c.d"),
            ("storage/0/evil", "/etc"),
            ("apps/a.b/ce", "/etc"),
            ("apps/a.b/root/system", "../../../broker"),
        ] {
            assert!(!own(p, t), "{p} {t}");
        }
        assert!(place(b"apps/a.b/ce/x") == Place::App && place(b"apps/a.b/ce") == Place::Ahl && place(b"apps/uid-1/a.b/ce/x") == Place::Ahl);
        assert!(zone(b"apps/a.b/ce/x") == b"apps/a.b" && zone(b"reg/a/b") == b"reg/a/b");
    }
}
