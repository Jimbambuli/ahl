use super::*;
use std::os::unix::fs::PermissionsExt;

/// A computer made up: what the start says of it, and what ahl_check and ahl_desktop answer.
struct Made {
    at: PathBuf,
    missing: Option<&'static str>,
    inside: &'static str,
    ignored: &'static str,
    /// the kernel's driver of the card, and what decodes
    driver: &'static str,
    codec: &'static str,
    knows: bool,
    own_network: bool,
}

impl Host for Made {
    fn libc(&self) -> std::result::Result<String, String> {
        self.missing.map_or(Ok("glibc 2.41".into()), |m| Err(m.into()))
    }
    fn programs(&self) -> std::result::Result<(), String> {
        self.libc().map(drop)
    }
    fn user_namespaces(&self) -> std::result::Result<(), String> {
        Ok(())
    }
    fn fuse(&self) -> std::result::Result<(), String> {
        self.libc().map(drop)
    }
    fn vulkan(&self) -> std::result::Result<(), String> {
        Ok(())
    }
    fn sandbox_closed(&self) -> bool {
        false
    }
    fn vulkan_named(&self) -> Option<std::ffi::OsString> {
        None
    }
    fn driver_inside(&self) -> Option<Command> {
        let mut c = Command::new("printf");
        c.arg(self.inside);
        Some(c)
    }
    fn codec_inside(&self) -> Option<Command> {
        let mut c = Command::new("printf");
        c.arg(self.codec);
        Some(c)
    }
    fn gpu_driver(&self) -> Option<String> {
        Some(self.driver.into())
    }
    fn gpu_card(&self) -> Option<String> {
        Some("10de:2684@0000:01:00.0".into())
    }
    fn gpu_devices(&self) -> Vec<PathBuf> {
        vec!["/dev/dri".into()]
    }
    fn gpu_device(&self, _: &Path) -> bool {
        self.knows
    }
    fn gpu_ignored(&self) -> String {
        self.ignored.into()
    }
    fn sound(&self) -> Option<&'static str> {
        None
    }
}

impl Made {
    fn new(name: &str) -> Made {
        let at = std::env::temp_dir().join(format!("ahl-checks-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&at).unwrap();
        let m = Made { at, missing: None, inside: "", ignored: "", driver: "amdgpu", codec: "", knows: true, own_network: false };
        m.says("ahl_desktop", "exit 1");
        m.answers("", "", "", "exit 1");
        m
    }
    fn says(&self, program: &str, script: &str) {
        let at = self.at.join(program);
        let _ = std::fs::remove_file(&at);
        std::fs::write(&at, format!("#!/bin/sh\n{script}\n")).unwrap();
        std::fs::set_permissions(&at, std::fs::Permissions::from_mode(0o755)).unwrap();
        // a child that another test's thread began meanwhile has the file open to write until its own exec: nobody can run it so long
        while Command::new(&at).output().is_err_and(|e| e.kind() == std::io::ErrorKind::ExecutableFileBusy) {
            std::thread::sleep(Duration::from_millis(1));
        }
    }
    fn answers(&self, kernel: &str, vulkan: &str, devices: &str, wayland: &str) {
        let say = |t: &str| if t.starts_with("exit") { t.into() } else { format!("printf '{t}'") };
        self.says(
            "ahl_check",
            &format!("case $1 in kernel) {};; vulkan) {}; exit 3;; devices) {};; wayland) {};; esac", say(kernel), say(vulkan), say(devices), say(wayland)),
        );
    }
    fn check(&self, f: impl FnOnce(&Checks)) {
        f(&Checks { host: self, programs: &self.at, home: &self.at.join("none/there"), version: "1.0", own_network: self.own_network });
    }
    /// STATE CASE ARG of POINT
    fn point(&self, point: &str) -> String {
        let mut said = String::new();
        self.check(|c| said = c.all().iter().find(|s| s.point == point).map_or("nothing".into(), |s| format!("{} {} {}", s.state.word(), s.case, s.arg)));
        said
    }
}

impl Made {
    /// MEND NAME of POINT
    fn mend(&self, point: &str) -> String {
        let mut said = String::new();
        self.check(|c| said = c.all().iter().find(|s| s.point == point).map_or("nothing".into(), |s| format!("{} {}", s.mend, s.name)));
        said
    }
}

impl Drop for Made {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.at);
    }
}

const ALL: &str = "global wl_compositor\\nglobal wl_subcompositor\\nglobal wl_shm\\nglobal xdg_wm_base\\nglobal wp_viewporter\\n";

#[test]
fn each_point_once() {
    let mut m = Made::new("once");
    m.check(|c| {
        let all = c.all();
        let points: Vec<_> = all.iter().map(|s| s.point).collect();
        let want: Vec<_> = POINTS.iter().map(|p| p.0).filter(|p| !["devices", "video"].contains(p)).collect();
        assert_eq!(points, want);
        assert!(all.iter().all(|s| s.line().matches('\t').count() == 6 && s.text.ends_with('.')));
        assert!(!c.print()); // (no Wayland session)
    });
    m.missing = Some("there is no such thing");
    m.check(|c| assert_eq!(c.all()[0].line(), "missing\tlibc\tnone\t\tThere is no such thing.\tnone\t\n"));
    assert_eq!(m.point("fuse"), "missing none ");
    assert!(!m.at.join("none").exists());
}

#[test]
fn windows_and_the_kernel() {
    let mut m = Made::new("kernel");
    assert_eq!(m.point("wayland"), "missing none ");
    for (n, want) in [("", "limited open 0"), ("landlock 5", "limited open 5"), ("landlock 7", "limited less 7"), ("landlock 10", "good good ")] {
        m.answers(n, "cpu llvmpipe\\n", "", "global wl_shm\\n");
        assert_eq!(m.point("landlock"), want);
    }
    m.own_network = true;
    for (n, want) in [("", "limited around 0"), ("landlock 7", "limited around 7"), ("landlock 10", "good good ")] {
        m.answers(n, "cpu llvmpipe\\n", "", "global wl_shm\\n");
        assert_eq!(m.point("landlock"), want);
    }
    assert_eq!(m.point("vulkan"), "limited cpu llvmpipe");
    assert_eq!(m.point("wayland"), "missing lacks wl_compositor wl_subcompositor xdg_wm_base wp_viewporter");
    m.answers("", "", "", ALL);
    assert_eq!(m.point("wayland"), "missing lacks zwp_linux_dmabuf_v1");
    m.answers("userfaultfd yes", "", "", &format!("{ALL}global zwp_linux_dmabuf_v1\\n"));
    assert!(m.point("wayland").starts_with("limited less xdg_activation_v1 ") && m.point("gc") == "good good ");
    let used =
        "global xdg_activation_v1 1\\nglobal zwp_text_input_manager_v3 1\\nglobal zwp_pointer_constraints_v1 1\\nglobal zwp_relative_pointer_manager_v1 1\\nglobal wl_data_device_manager 3\\n";
    let base = "global wl_compositor 4\\nglobal wl_subcompositor 1\\nglobal wl_shm 1\\nglobal wp_viewporter 1\\nglobal zwp_linux_dmabuf_v1 3\\n";
    m.answers("", "", "", &format!("{base}global xdg_wm_base 5\\n{used}"));
    assert_eq!(m.point("wayland"), "limited less xdg_wm_base v6");
    m.answers("", "", "", &format!("{base}global xdg_wm_base 6\\n{used}"));
    assert!(m.point("wayland").starts_with("good good "));
    m.answers("", "", "", "exit 0");
    assert!(m.point("wayland").starts_with("missing lacks"));
}

#[test]
fn a_card_only_outside_the_sandbox() {
    let mut m = Made::new("card");
    let devices = "device /dev/urandom\\ndevice /dev/dri/renderD128\\ndevice /dev/vendor1\\ndevice /dev/vendor0\\ndevice /dev/vendor0\\n";
    m.answers("", "gpu Card (Vendor), Vulkan 1.4\\ngpu Two\\n", devices, "exit 1");
    assert_eq!(m.point("vulkan"), "missing closed /dev/vendor0, /dev/vendor1");
    m.inside = "cpu llvmpipe\\n";
    assert_eq!(m.point("vulkan"), "missing closed /dev/vendor0, /dev/vendor1");
    m.inside = "gpu Card (Vendor), Vulkan 1.4\\ngpu Two\\n";
    assert_eq!(m.point("vulkan"), "good good Card (Vendor), Vulkan 1.4; Two");
    assert_eq!(m.mend("vulkan"), " Card, Two");
    m.inside = "";
    // no file lacks that the user could name
    m.knows = false;
    assert_eq!(m.point("vulkan"), "missing hidden Vendor");
    m.knows = true;
    m.answers("", "gpu NVIDIA GeForce (X) (NVIDIA), Vulkan 1.4\\nnvidia 580.196\\n", "device /dev/dri/renderD128\\n", "exit 1");
    assert_eq!(m.point("vulkan"), "missing hidden NVIDIA");
    m.check(|c| assert_eq!(c.closed().unwrap().text, "Your graphics card is not found in AHL's sandbox (driver: NVIDIA)."));
    m.answers("", "gpu Card (Vendor), Vulkan 1.4\\ngpu Two\\n", devices, "exit 1");
    m.missing = Some("no sandbox runs");
    assert_eq!(m.point("vulkan"), "good good Card (Vendor), Vulkan 1.4; Two");
    m.answers("", "", "", "exit 1");
    assert_eq!(m.point("vulkan"), "missing dead ");
    assert_eq!(m.point("devices"), "nothing");
    m.ignored = "3 (/dev/video0)";
    assert_eq!(m.point("devices"), "limited ignored 3 (/dev/video0)");
}

#[test]
fn a_driver_of_nvidia_that_is_too_old() {
    let mut m = Made::new("nvidia");
    m.inside = "gpu GeForce (NVIDIA), Vulkan 1.4\\n";
    m.driver = "nvidia";
    for (version, want) in [("550.120", "missing old 550.120"), ("570.85", "missing old 570.85"), ("570.86", "good"), ("570.124", "good"), ("580.196", "good")]
    {
        m.answers("", &format!("{}nvidia {version}\\n", m.inside), "", "");
        assert!(m.point("vulkan").starts_with(want), "{version}: {}", m.point("vulkan"));
        m.check(|c| assert_eq!(c.closed().is_some_and(|s| s.case == "old"), want != "good"));
    }
    // the other card of a laptop
    m.driver = "i915";
    m.answers("", "gpu UHD (Intel), Vulkan 1.4\\ngpu GeForce (NVIDIA), Vulkan 1.4\\nnvidia 550.120\\n", "", "");
    assert!(m.point("vulkan").starts_with("good"));
}

#[test]
fn what_a_driver_lacks() {
    let m = Made::new("lacks");
    let of = |m: &Made| {
        let mut said = vec![];
        m.check(|c| said = c.all().into_iter().filter(|s| s.point == "driver").map(|s| s.text).collect());
        said
    };
    let script = |vulkan: &str, with: &str| {
        let first = "printf 'id 1002:744c@0000:03:00.0\\ncard Card, radv Mesa 26, 1002:744c\\ntextures\\nend\\n'";
        let third =
            "printf 'id 10de:2684@0000:01:00.0\\ncard Force, NVIDIA 580, 10de:2684\\ntextures\\nlacks Android 2022: a, b\\nlacks AHL: c\\n'; kill -SEGV $$";
        m.says("ahl_check", &format!("case \"$*\" in vulkan) printf '{vulkan}';; 'lacks 0') {first};; 'lacks 2') {third};; 'textures '*) [ $vk_require_etc2 ] && echo textures {with};; esac"));
    };
    script(
        "gpu Card (radv), Vulkan 1.4\\ncpu llvmpipe\\ngpu Force (NVIDIA), Vulkan 1.4\\nnvidia 580.95\\ngpu Dead (D), Vulkan 1.3\\n",
        "textureCompressionETC2",
    );
    let want = [
        "Card, radv Mesa 26, 1002:744c; converted by the driver: textureCompressionETC2; converted by AHL: textureCompressionASTC_LDR; lacks nothing else that Android or AHL asks for.",
        "Force, NVIDIA 580, 10de:2684 (AHL draws with it); converted by the driver: textureCompressionETC2; converted by AHL: textureCompressionASTC_LDR; lacks: Android 2022: a, b; AHL: c; then no more answer from the driver.",
        "Dead (D), Vulkan 1.3; then no more answer from the driver.",
    ];
    assert_eq!(of(&m), want);
    // one alone is not marked, the processor counts only without a card
    script("cpu llvmpipe\\n", "textureCompressionETC2 textureCompressionASTC_LDR");
    assert_eq!(of(&m), ["Card, radv Mesa 26, 1002:744c; converted by the driver: textureCompressionETC2, textureCompressionASTC_LDR; lacks nothing else that Android or AHL asks for."]);
    script("cpu llvmpipe\\n", "");
    assert_eq!(of(&m), ["Card, radv Mesa 26, 1002:744c; converted by AHL: textureCompressionETC2, textureCompressionASTC_LDR; lacks nothing else that Android or AHL asks for."]);
    script("", "");
    assert!(of(&m).is_empty());
}

#[test]
fn videos() {
    let mut m = Made::new("video");
    m.inside = "gpu Card (Vendor), Vulkan 1.4\\n";
    m.answers("", m.inside, "", "");
    m.codec = "ffmpeg h264 hevc\\ndriver X\\ndecodes h264 hevc\\n";
    assert_eq!(m.point("video"), "nothing");
    m.codec = "ffmpeg h264 hevc\\ndriver X\\ndecodes h264\\n";
    assert_eq!((m.point("video"), m.mend("video")), ("limited less HEVC".into(), "card ".into()));
    m.driver = "nouveau";
    m.codec = "ffmpeg h264 hevc\\n";
    assert_eq!((m.point("video"), m.mend("video")), ("limited less H.264, HEVC".into(), "driver ".into()));
    m.driver = "msm_dpu";
    assert_eq!(m.point("video"), "nothing");
    // (who draws with the processor has another point for it)
    m.driver = "nouveau";
    m.answers("", "cpu llvmpipe\\n", "", "");
    assert_eq!(m.point("video"), "nothing");
}

/// What stands in the way, and whose name it has.
#[test]
fn what_is_missing() {
    let m = Made::new("mend");
    let running = kernel();
    let linux = format!("Linux {}.{}", version(&running).0, version(&running).1);
    m.answers("landlock 7", "gpu AMD Ryzen 9 (RADV X) (radv), Vulkan 1.4\\ngpu Two(R) (T), Vulkan 1.3\\n", "", "global wl_shm\\n");
    assert_eq!(m.mend("landlock"), format!("old {linux}"));
    m.answers("landlock 0", "", "", "");
    assert_eq!(m.mend("landlock"), format!("{} {linux}", if version(&running) >= (5, 13) { "off" } else { "old" }));
    assert_eq!((version("6.8.12"), version("7"), version("")), ((6, 8), (7, 0), (0, 0)));
    for (all, name) in [
        ("KDE", "KDE"),
        ("Phosh:GNOME", "Phosh"),
        ("ubuntu:GNOME", "GNOME"),
        ("X-Cinnamon", "Cinnamon"),
        ("sway:wlroots", "sway"),
        ("", "Wayland"),
        ("ubuntu", "Wayland"),
    ] {
        assert_eq!(desktop_name(all), name);
    }
}

#[test]
fn the_desktops_portal() {
    let m = Made::new("portal");
    assert_eq!(m.point("portals"), "limited none ");
    assert!(["none xdg-desktop-portal", "idle xdg-desktop-portal"].contains(&m.mend("portals").as_str()));
    m.says("ahl_desktop", "[ \"$*\" = \"ask 5 portal FileChooser OpenURI ScreenCast Camera Location Print Settings Usb\" ] && printf '%s 4\\n' FileChooser OpenURI ScreenCast Camera Print Settings");
    assert_eq!(m.point("portals"), "limited less Location, Usb");
    let said = m.mend("portals");
    assert!(said.starts_with("less xdg-desktop-portal-") && said.split(' ').count() == 4, "{said}");
    m.says("ahl_desktop", "shift 3; printf '%s 4\\n' $*");
    assert_eq!(m.point("portals"), "good good ");
}

#[test]
fn the_package_for_a_portal() {
    for (desktop, system, want) in [
        ("KDE", "ID=fedora\n", ("xdg-desktop-portal-kde", "kde")),
        ("KDE", "ID=\"opensuse-tumbleweed\"\nID_LIKE=\"opensuse suse\"\n", ("xdg-desktop-portal-kde6", "kde")),
        ("GNOME", "ID=\"opensuse-tumbleweed\"\n", ("xdg-desktop-portal-gnome", "gnome")),
        ("sway", "", ("xdg-desktop-portal-gtk", "gtk")),
        ("Phosh", "", ("xdg-desktop-portal-gtk", "gtk")),
    ] {
        assert_eq!(portal_part(desktop, system), want);
    }
    let file = "[portal]\nDBusName=x\nInterfaces=org.freedesktop.impl.portal.FileChooser;org.freedesktop.impl.portal.Print;\nUseIn=gnome\n";
    let state = |i, part, file| portal_state(i, part, file);
    assert_eq!(
        [state("Print", "gtk", None), state("Usb", "gtk", None), state("Usb", "kde", None), state("Camera", "kde", None)],
        ["absent", "no", "absent", "no"]
    );
    assert_eq!([state("Print", "gtk", Some(file)), state("Settings", "gtk", Some(file))], ["idle", "no"]);
}

#[test]
fn requests_are_answered() {
    let m = Made::new("serve");
    let at = Layout::at(m.at.clone(), None);
    std::fs::create_dir(&at.outside).unwrap();
    std::fs::write(at.outside.join("check.4"), "old").unwrap();
    std::fs::write(at.outside.join("check.new"), "").unwrap();
    let (stop, end) = std::os::unix::net::UnixStream::pair().unwrap();
    std::thread::scope(|s| {
        s.spawn(|| m.check(|c| c.serve(&at, stop.as_fd()).unwrap()));
        let there = |name: &str| wait::until_there(&[&at.outside.join(name)], None, Duration::from_secs(20)).unwrap() == wait::Came::There(0);
        assert!(there("check.fifo"));
        std::fs::write(at.outside.join("check.fifo"), format!("../x\n{}\n\n17\n", "9".repeat(5000))).unwrap();
        assert!(there("check.17"));
        let text = std::fs::read_to_string(at.outside.join("check.17")).unwrap();
        assert!(text.starts_with("AHL 1.0, Linux ") && text.lines().skip(1).all(|l| l.split('\t').count() == 7) && text.lines().count() == 15);
        // (no world has this pid namespace)
        std::fs::write(at.outside.join("check.fifo"), "18 x\n19 1 5 6\n").unwrap();
        assert!(there("check.19"));
        assert_eq!(std::fs::read_to_string(at.outside.join("check.19")).unwrap(), "");
        assert!(!at.outside.join("check.18").exists());
        drop(end);
    });
    assert_eq!(std::fs::read_dir(&at.outside).unwrap().count(), 2); // (the two answers)
}

#[test]
fn names_of_systems() {
    for (text, want) in [
        ("NAME=x\nPRETTY_NAME=\"Debian GNU/Linux 13 (trixie)\"\n", Some("Debian GNU/Linux 13 (trixie)")),
        ("PRETTY_NAME='a \"b\"'", Some("a \"b\"")),
        ("PRETTY_NAME=Alpine", Some("Alpine")),
        ("PRETTY_NAME=\"a \\\"b\\\"\"", Some("a \"b\"")),
        ("NAME=x", None),
        ("PRETTY_NAME=\"\"", None),
        ("PRETTY_NAME=\"", Some("\"")),
    ] {
        assert_eq!(pretty_name(text).as_deref(), want, "{text}");
    }
}
