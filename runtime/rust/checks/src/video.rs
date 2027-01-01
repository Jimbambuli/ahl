//! Why videos do not run on the graphics card, and the package that helps, of what the video codecs' process finds in its sandbox (`ahl sandbox codec ask`).

/// The kinds that nearly every video has, as the codecs' process and a user name them.
const KINDS: [(&str, &str); 2] = [("h264", "H.264"), ("hevc", "HEVC")];

#[derive(Debug, PartialEq, Eq)]
pub struct Lacks {
    /// what the processor decodes
    pub kinds: String,
    /// absent: PACKAGES are; idle: they are installed and do nothing; card, driver: has none, and no package helps
    pub mend: &'static str,
    pub packages: String,
}

/// A package, and the file by which one sees that it is installed; none: another source's package of the same name has the same file.
type Package = (&'static str, Option<&'static str>);

#[derive(Clone, Copy, PartialEq)]
enum System {
    Debian,
    Fedora,
    Arch,
    Suse,
    Alpine,
    Other,
}

/// A value of os-release, without quotes
fn value<'a>(os_release: &'a str, name: &str) -> &'a str {
    os_release.lines().find_map(|l| l.strip_prefix(name)).unwrap_or_default().trim_matches(['"', '\''])
}

fn system(os_release: &str) -> System {
    let (id, like) = (value(os_release, "ID="), value(os_release, "ID_LIKE="));
    let known = |word: &str| match word {
        "debian" | "ubuntu" => Some(System::Debian),
        "fedora" | "rhel" => Some(System::Fedora),
        "arch" => Some(System::Arch),
        "alpine" | "postmarketos" => Some(System::Alpine),
        w if w.contains("suse") => Some(System::Suse),
        _ => None,
    };
    std::iter::once(id).chain(like.split(' ')).find_map(known).unwrap_or(System::Other)
}

/// The VA-API driver with H.264 and HEVC for a card of the kernel's driver CARD. Fedora's and openSUSE's own of Mesa leave both out.
fn driver(card: &str, os_release: &str) -> Option<Package> {
    use System::{Alpine, Arch, Debian, Fedora, Other, Suse};
    const RADEON: Option<&str> = Some("dri/radeonsi_drv_video.so");
    const INTEL: Option<&str> = Some("dri/iHD_drv_video.so");
    const NVIDIA: Option<&str> = Some("dri/nvidia_drv_video.so");
    // (that package has the video processor AHL needs from 0.0.18 on: Debian 13 and Ubuntu up to 26.04 have an older one)
    let recent = || value(os_release, "ID=") == "debian" && value(os_release, "VERSION_ID=").parse().unwrap_or(u32::MAX) > 13;
    Some(match (card, system(os_release)) {
        ("amdgpu", Fedora) => ("mesa-va-drivers-freeworld (RPM Fusion)", Some("dri-freeworld/radeonsi_drv_video.so")),
        ("amdgpu", Suse) => ("Mesa-libva (Packman)", None),
        ("amdgpu", Arch) => ("mesa", RADEON),
        ("amdgpu", Alpine) => ("mesa-va-gallium", RADEON),
        ("amdgpu", Debian | Other) => ("mesa-va-drivers", RADEON),
        ("i915" | "xe", Fedora) => ("intel-media-driver (RPM Fusion)", Some("dri-nonfree/iHD_drv_video.so")),
        ("i915" | "xe", Debian) => ("intel-media-va-driver", INTEL),
        ("i915" | "xe", _) => ("intel-media-driver", INTEL),
        ("nvidia", Debian) if recent() => ("nvidia-vaapi-driver", NVIDIA),
        ("nvidia", Other) => ("nvidia-vaapi-driver", NVIDIA),
        ("nvidia", Fedora | Arch) => ("libva-nvidia-driver", NVIDIA),
        _ => return None, // (nouveau: that package is for NVIDIA's own driver; openSUSE and Alpine have none)
    })
}

/// FFmpeg with H.264 and HEVC
fn ffmpeg(system: System) -> &'static str {
    match system {
        System::Fedora => "libavcodec-freeworld (RPM Fusion)",
        System::Suse => "libavcodec (Packman)",
        System::Alpine => "ffmpeg-libavcodec",
        _ => "ffmpeg",
    }
}

/// None: nothing lacks, or the card's driver in the kernel is none that VA-API has one for (a phone's).
/// SAID: "no ffmpeg", or "ffmpeg KIND..." (what FFmpeg decodes), then "driver NAME" and "decodes KIND..." of the VA-API driver if there is one.
pub fn lacks(card: &str, said: &str, os_release: &str, installed: impl Fn(&str) -> bool) -> Option<Lacks> {
    if !["amdgpu", "i915", "xe", "nvidia", "nouveau"].contains(&card) {
        return None;
    }
    let line = |name: &str| said.lines().find_map(|l| l.strip_prefix(name)).map(|l| l.split_whitespace().collect::<Vec<_>>());
    let system = system(os_release);
    let all = |kinds: &[(&str, &str)]| kinds.iter().map(|k| k.1).collect::<Vec<_>>().join(", ");
    if said.lines().any(|l| l == "no ffmpeg") {
        return Some(Lacks { kinds: all(&KINDS), mend: "absent", packages: ffmpeg(system).into() });
    }
    let (library, decodes) = (line("ffmpeg")?, line("decodes").unwrap_or_default()); // (without an answer nothing is known)
    let no: Vec<_> = KINDS.into_iter().filter(|k| !library.contains(&k.0) || !decodes.contains(&k.0)).collect();
    if no.is_empty() {
        return None;
    }
    let of_ffmpeg = KINDS.iter().any(|k| !library.contains(&k.0)).then(|| ffmpeg(system));
    // (a driver with H.264 is complete: what else it lacks the card does)
    let (mend, of_driver) = match driver(card, os_release) {
        _ if KINDS.iter().all(|k| decodes.contains(&k.0)) => ("absent", None),
        _ if decodes.contains(&KINDS[0].0) => ("card", None),
        None => ("driver", None),
        Some((name, Some(file))) if installed(file) => (if line("driver").is_some() { "driver" } else { "idle" }, Some(name)),
        Some((name, _)) => ("absent", Some(name)),
    };
    let packages: Vec<&str> = match mend {
        "absent" => of_driver.into_iter().chain(of_ffmpeg).collect(),
        "idle" => of_driver.into_iter().collect(),
        _ => vec![],
    };
    Some(Lacks { kinds: all(&no), mend, packages: packages.join(", ") })
}

/// Is FILE, below a library directory, where a VA-API driver may be?
pub fn installed(file: &str) -> bool {
    let name = file.rsplit('/').next().unwrap_or(file);
    let users = base::env("LIBVA_DRIVERS_PATH").unwrap_or_default();
    let machine = format!("/usr/lib/{}-linux-gnu", std::env::consts::ARCH);
    std::env::split_paths(&users).any(|d| d.join(name).exists())
        || ["/usr/lib64", "/usr/lib", &machine].iter().any(|d| std::path::Path::new(d).join(file).exists())
}

#[cfg(test)]
mod tests {
    use super::*;

    const DEBIAN: &str = "ID=debian\nVERSION_ID=\"13\"\n";
    const SID: &str = "ID=debian\n";
    const UBUNTU: &str = "ID=ubuntu\nVERSION_ID=\"26.04\"\nID_LIKE=debian\n";
    const FEDORA: &str = "NAME=\"Fedora Linux\"\nID=fedora\n";
    const CACHYOS: &str = "ID=cachyos\nID_LIKE=\"arch\"\n";
    const SUSE: &str = "ID=\"opensuse-tumbleweed\"\nID_LIKE=\"opensuse suse\"\n";
    const ALPINE: &str = "ID=alpine\n";
    const ALL: &str = "ffmpeg h264 hevc vp9\ndriver X\ndecodes h264 hevc\n";
    const NO_DRIVER: &str = "ffmpeg h264 hevc vp9\n";

    /// KINDS MEND PACKAGES
    fn said(card: &str, said: &str, system: &str, files: &[&str]) -> String {
        lacks(card, said, system, |f| files.contains(&f)).map_or("nothing".into(), |l| format!("{}: {} {}", l.kinds, l.mend, l.packages))
    }

    #[test]
    fn nothing_to_tell() {
        for card in ["amdgpu", "i915", "xe", "nvidia", "nouveau"] {
            assert_eq!(said(card, ALL, FEDORA, &[]), "nothing");
            assert_eq!(said(card, "", FEDORA, &[]), "nothing"); // (no answer)
                                                                // another driver than the distribution's, whatever its name
            assert_eq!(said(card, "ffmpeg h264 hevc\ndriver Vulkan Video\ndecodes h264 hevc av1\n", UBUNTU, &[]), "nothing");
        }
        for card in ["msm_dpu", "panfrost", "virtio_gpu", ""] {
            assert_eq!(said(card, NO_DRIVER, ALPINE, &[]), "nothing");
            assert_eq!(said(card, "no ffmpeg\n", ALPINE, &[]), "nothing");
        }
    }

    #[test]
    fn nvidias_own_driver() {
        for (system, want) in [
            (SID, "absent nvidia-vaapi-driver"),
            (DEBIAN, "driver "),
            (UBUNTU, "driver "),
            (FEDORA, "absent libva-nvidia-driver"),
            (CACHYOS, "absent libva-nvidia-driver"),
            (SUSE, "driver "),
            (ALPINE, "driver "),
            ("", "absent nvidia-vaapi-driver"),
        ] {
            assert_eq!(said("nvidia", NO_DRIVER, system, &[]), format!("H.264, HEVC: {want}"));
        }
        let there = ["dri/nvidia_drv_video.so"];
        assert_eq!(said("nvidia", NO_DRIVER, CACHYOS, &there), "H.264, HEVC: idle libva-nvidia-driver");
        assert_eq!(said("nvidia", "ffmpeg h264 hevc\ndriver X\ndecodes h264\n", CACHYOS, &there), "HEVC: card ");
    }

    /// The package for NVIDIA's own driver does nothing with nouveau.
    #[test]
    fn nouveau() {
        for system in [DEBIAN, UBUNTU, FEDORA, CACHYOS, SUSE, ALPINE, ""] {
            assert_eq!(said("nouveau", NO_DRIVER, system, &[]), "H.264, HEVC: driver ");
            assert_eq!(said("nouveau", "ffmpeg h264 hevc\ndriver Mesa\ndecodes\n", system, &["dri/nvidia_drv_video.so"]), "H.264, HEVC: driver ");
        }
    }

    #[test]
    fn amd_and_intel() {
        for (card, system, want) in [
            ("amdgpu", DEBIAN, "mesa-va-drivers"),
            ("amdgpu", UBUNTU, "mesa-va-drivers"),
            ("amdgpu", FEDORA, "mesa-va-drivers-freeworld (RPM Fusion)"),
            ("amdgpu", CACHYOS, "mesa"),
            ("amdgpu", SUSE, "Mesa-libva (Packman)"),
            ("amdgpu", ALPINE, "mesa-va-gallium"),
            ("i915", DEBIAN, "intel-media-va-driver"),
            ("xe", FEDORA, "intel-media-driver (RPM Fusion)"),
            ("i915", CACHYOS, "intel-media-driver"),
            ("xe", SUSE, "intel-media-driver"),
            ("i915", ALPINE, "intel-media-driver"),
        ] {
            assert_eq!(said(card, NO_DRIVER, system, &[]), format!("H.264, HEVC: absent {want}"));
        }
        // a distribution's own driver without the two
        let less = "ffmpeg h264 hevc\ndriver Mesa\ndecodes vp9 av1\n";
        assert_eq!(said("amdgpu", less, FEDORA, &["dri/radeonsi_drv_video.so"]), "H.264, HEVC: absent mesa-va-drivers-freeworld (RPM Fusion)");
        assert_eq!(said("amdgpu", less, FEDORA, &["dri-freeworld/radeonsi_drv_video.so"]), "H.264, HEVC: driver ");
        assert_eq!(said("amdgpu", less, SUSE, &["dri/radeonsi_drv_video.so"]), "H.264, HEVC: absent Mesa-libva (Packman)");
        assert_eq!(said("i915", "ffmpeg h264 hevc\ndriver X\ndecodes h264\n", DEBIAN, &["dri/iHD_drv_video.so"]), "HEVC: card ");
        assert_eq!(said("i915", NO_DRIVER, DEBIAN, &["dri/iHD_drv_video.so"]), "H.264, HEVC: idle intel-media-va-driver");
    }

    #[test]
    fn ffmpegs_part() {
        let full = "driver X\ndecodes h264 hevc\n";
        for (system, want) in [(DEBIAN, "ffmpeg"), (FEDORA, "libavcodec-freeworld (RPM Fusion)"), (SUSE, "libavcodec (Packman)"), (ALPINE, "ffmpeg-libavcodec")]
        {
            assert_eq!(said("amdgpu", "no ffmpeg\n", system, &[]), format!("H.264, HEVC: absent {want}"));
            assert_eq!(said("amdgpu", &format!("ffmpeg vp9\n{full}"), system, &[]), format!("H.264, HEVC: absent {want}"));
        }
        assert_eq!(
            said("amdgpu", "ffmpeg vp9\ndriver Mesa\ndecodes vp9\n", FEDORA, &[]),
            "H.264, HEVC: absent mesa-va-drivers-freeworld (RPM Fusion), libavcodec-freeworld (RPM Fusion)"
        );
    }
}
