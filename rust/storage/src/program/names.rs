//! The places of the apps' own directories: VOLUME/Android/{data,obb}/PKG. They are mounts within the mount, so the names above them keep numbers
//! that never change: the kernel would drop a mount below a name that is gone.

/// What a directory is to the rules of the names.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Plain,
    Root,
    Volume,
    Android,
    Data,
    Obb,
    Media,
}

/// A name above the mounts within the mount; its node number is its place in Pin::ALL and one.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Pin {
    Root,
    Volume,
    Android,
    Data,
    Obb,
}

impl Pin {
    pub const ALL: [Pin; 5] = [Pin::Root, Pin::Volume, Pin::Android, Pin::Data, Pin::Obb];

    pub fn node(self) -> u64 {
        self as u64 + 1
    }
    pub fn of_node(node: u64) -> Option<Pin> {
        Pin::ALL.into_iter().find(|p| p.node() == node)
    }
    pub fn kind(self) -> Kind {
        match self {
            Pin::Root => Kind::Root,
            Pin::Volume => Kind::Volume,
            Pin::Android => Kind::Android,
            Pin::Data => Kind::Data,
            Pin::Obb => Kind::Obb,
        }
    }
    pub fn above(self) -> Option<Pin> {
        match self {
            Pin::Root => None,
            Pin::Volume => Some(Pin::Root),
            Pin::Android => Some(Pin::Volume),
            Pin::Data | Pin::Obb => Some(Pin::Android),
        }
    }
    /// VOLUME: the user's number.
    pub fn name(self, volume: &[u8]) -> &[u8] {
        match self {
            Pin::Root => b"",
            Pin::Volume => volume,
            Pin::Android => b"Android",
            Pin::Data => b"data",
            Pin::Obb => b"obb",
        }
    }
    pub fn at(parent: Kind, name: &[u8], volume: &[u8]) -> Option<Pin> {
        Pin::ALL.into_iter().find(|p| p.above().is_some_and(|a| a.kind() == parent) && p.name(volume) == name)
    }
}

/// What NAME is in a directory of the kind PARENT; as the volume, whatever the case.
pub fn child(parent: Kind, name: &[u8], volume: &[u8]) -> Kind {
    match parent {
        Kind::Root if name == volume => Kind::Volume,
        Kind::Volume if name.eq_ignore_ascii_case(b"Android") => Kind::Android,
        Kind::Android if name.eq_ignore_ascii_case(b"data") => Kind::Data,
        Kind::Android if name.eq_ignore_ascii_case(b"obb") => Kind::Obb,
        Kind::Android if name.eq_ignore_ascii_case(b"media") => Kind::Media,
        _ => Kind::Plain,
    }
}

/// The directories that hold the apps' own; nobody sees them.
pub fn holds_own(parent: Kind, name: &[u8]) -> bool {
    parent == Kind::Android && name.get(..5).is_some_and(|n| n.eq_ignore_ascii_case(b".uid-"))
}

/// What does not exist for an app: those, and another app's data. OWN: the packages with directories of their own at this mount.
pub fn hidden(parent: Kind, name: &[u8], own: &[Vec<u8>]) -> bool {
    (holds_own(parent, name) || parent == Kind::Data) && !own.iter().any(|o| o == name)
}

/// What tells the places of the apps' own directories is moved, replaced or removed by nobody: EBUSY, as the kernel answers for a mount.
pub fn fixed(parent: Kind, name: &[u8], own: &[Vec<u8>], volume: &[u8]) -> bool {
    parent == Kind::Root || child(parent, name, volume) != Kind::Plain || own_place(parent, name, own).is_some()
}

const OWN: u64 = 1 << 63;

/// The number of an own directory's place, over which it is mounted.
pub fn own_place(parent: Kind, name: &[u8], own: &[Vec<u8>]) -> Option<u64> {
    let obb = match parent {
        Kind::Data => 0,
        Kind::Obb => 1,
        _ => return None,
    };
    own.iter().position(|o| o == name).map(|i| OWN | ((i as u64) << 1) | obb)
}
pub fn is_own_place(node: u64) -> bool {
    node & OWN != 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pins() {
        for (i, p) in Pin::ALL.into_iter().enumerate() {
            assert!(p.node() == i as u64 + 1 && Pin::of_node(p.node()) == Some(p));
            assert!(p.above().is_none_or(|a| Pin::at(a.kind(), p.name(b"0"), b"0") == Some(p)));
        }
        assert!(Pin::of_node(0).is_none() && Pin::of_node(6).is_none());
        assert!(
            Pin::at(Kind::Root, b"10", b"0").is_none() && Pin::at(Kind::Volume, b"android", b"0").is_none() && Pin::at(Kind::Plain, b"data", b"0").is_none()
        );
    }

    #[test]
    fn rules() {
        let own = [b"org.a".to_vec(), b"org.b".to_vec()];
        assert!(hidden(Kind::Android, b".UID-10102", &own) && hidden(Kind::Data, b"org.c", &own) && !hidden(Kind::Data, b"org.b", &own));
        assert!(!hidden(Kind::Obb, b"org.c", &own) && !hidden(Kind::Plain, b".uid-1", &own) && !hidden(Kind::Android, b".uid", &own));
        for (kind, name) in [(Kind::Root, &b"x"[..]), (Kind::Volume, b"ANDROID"), (Kind::Android, b"media"), (Kind::Data, b"org.a"), (Kind::Obb, b"org.b")] {
            assert!(fixed(kind, name, &own, b"0"), "{kind:?}");
        }
        assert!(!fixed(Kind::Volume, b"DCIM", &own, b"0") && !fixed(Kind::Obb, b"org.c", &own, b"0") && !fixed(Kind::Media, b"org.a", &own, b"0"));
        let places =
            [(Kind::Data, b"org.a"), (Kind::Obb, b"org.a"), (Kind::Data, b"org.b"), (Kind::Obb, b"org.b")].map(|(k, n)| own_place(k, n, &own).unwrap());
        assert!(places.iter().all(|p| is_own_place(*p)) && (1..4).all(|i| !places[..i].contains(&places[i])));
        assert!(own_place(Kind::Media, b"org.a", &own).is_none() && own_place(Kind::Data, b"org.c", &own).is_none());
    }
}
