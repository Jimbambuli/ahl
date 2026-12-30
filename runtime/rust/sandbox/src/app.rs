//! The sandbox of an app's processes, made in two steps, for every app and always the same way:
//!
//! neutral NAME: a sandbox before its app is known: the device's layout as for a native service, its own render server, the machine's network, no uid, nothing of any app. In it
//! AOSP's zygote in the device ART, unchanged, loads its classes and waits. AHL_APP_SHARED: of the kind for the packages of the system's partitions, which share one sandbox and
//! zygote as on a device; what they load before all else and see of /product is fixed when the program starts.
//!
//! appzygote PACKAGE UID SOCK, with AHL_APP_INTO (PID ZYGOTE NAME: that sandbox' bwrap and zygote): it becomes the app's (storagemount --into): the app's uid alone mapped, its data
//! at /data, its broker socket SOCK as its service manager, its own Android/data and obb directories in the shared storage, of which it sees what MediaProvider lets it (the
//! system's packages: the whole), isolated processes' sockets at /dev/socket/isolated/UID, the views of its domain. An app without INTERNET (AHL_APP_NET) loses the network, and with
//! AHL_APPNET every app: the sockets of one that has INTERNET are then made outside (appnet). Every
//! process of the app is then forked from the zygote on ActivityManagerService's requests. If that fails the sandbox is of no use.

use crate::bwrap::{exec, stray, Args, DEVICE_PATH};
use crate::render::{app_filter, Server};
use crate::shell::{storage_links, test_args};
use crate::{lines, mkdir, World};
use base::dir::Dir;
use base::{env, About, Failed, Result};
use rustix::fs::{FileType, Mode};
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::path::{Path, PathBuf};

/// The current profiles of each package (ART's ProfileSaver writes primary.prof there) as installd prepares them, and its reference profile (artd's).
const PROFILES: &str = "misc/profiles/cur/0";
const REFERENCE: &str = "misc/profiles/ref";
/// What an app passes through but neither lists nor changes (a device: root's 0751 tmpfs): 0111 mounts.
const PASSED: [&str; 4] = ["data", "user_de/0", PROFILES, REFERENCE];
/// What an app domain reads of /sys on a device; the parts the kernel has, nothing else (no devices, interfaces, firmware tables).
const SYS: [&str; 6] = [
    "devices/system/cpu",
    "kernel/mm/transparent_hugepage",
    "devices/virtual/misc/hw_random",
    "fs/fuse/features",
    "fs/incremental-fs/features",
    "kernel/mm/pgsize_migration",
];
const DALVIK_CACHE: &str = "misc/apexdata/com.android.art/dalvik-cache";

struct App {
    package: String,
    uid: String,
    /// the other installed packages of its uid (a shared user id): their data beside the app's
    others: Vec<String>,
    /// an app of android.internal.PROPERTY_NO_APP_DATA_STORAGE has no directories of its own, nor in the shared storage
    no_data: bool,
    /// the packages of the system's partitions, for their one sandbox
    system: Option<Vec<String>>,
    /// the sandbox' directory: the package's, or the uid's, so that one package's removal removes no other's data
    dir: PathBuf,
}

impl App {
    fn of_environment(w: &World, package: &OsStr, uid: &OsStr) -> Result<App> {
        let (package, uid) = (text(package)?, text(uid)?);
        let others = env("AHL_APP_PACKAGES").unwrap_or_default();
        let others: Vec<String> = text(&others)?.split_whitespace().filter(|p| *p != package).map(String::from).collect();
        let system = match env("AHL_APP_SHARED") {
            Some(list) => Some(lines(Path::new(&list))?.iter().map(|p| text(p)).collect::<Result<_>>()?),
            None => None,
        };
        let dir = w.at.apps.join(if others.is_empty() { package.clone() } else { format!("uid-{uid}") });
        Ok(App { no_data: env("AHL_APP_NO_DATA").is_some(), package, uid, others, system, dir })
    }

    /// The packages of its uid that have directories of their own.
    fn owners(&self) -> impl Iterator<Item = &String> {
        std::iter::once(&self.package).filter(|_| !self.no_data).chain(&self.others)
    }
    /// The packages whose data the sandbox has.
    fn with_data(&self) -> Vec<&String> {
        match &self.system {
            Some(all) => all.iter().chain(&self.others).collect(),
            None => self.owners().collect(),
        }
    }
}

/// neutral NAME
pub fn neutral(w: &World, name: &OsStr) -> Result<()> {
    // init's (init.cpp), which a device's zygote and every app process inherit: new files 0600, directories 0700
    rustix::process::umask(Mode::from_raw_mode(0o077));
    let system = env("AHL_APP_SHARED").is_some();
    resources(&text(name)?, system);
    let server = server_at(w, &text(name)?);
    // (ready below, when the sandbox takes its socket)
    let gpu = Server::start_neutral(w, server.clone(), &cache_at(&server), &info_at(&server))?;
    // (the system's packages hand files to apps, as the broker does: with its limit)
    if !system {
        crate::app_files()?;
    }
    let mut a = Args::new();
    rights(w, &mut a)?;
    partitions(w, system, &mut a)?;
    devices(w, system, &mut a);
    a.options("--tmpfs /data");
    world_data(w, system, false, &mut a)?;
    sockets(w, system, &mut a);
    gpu.ready()?;
    a.rw(gpu.socket(), "/dev/socket/venus");
    storage_links(&mut a);
    zygote(w, system, &mut a)?;
    a.inside(w)?;
    let mut c = w.command(&w.helper("storagemount"));
    c.args(["neutral", "--"]);
    exec(Some(c), a, true)
}

/// A sandbox' render server by the sandbox' name; what bwrap says of it; where it has its cache, until its app's is put there (--cache).
fn server_at(w: &World, name: &str) -> PathBuf {
    w.at.view(&format!("venus-app-{name}"))
}
fn info_at(server: &Path) -> PathBuf {
    server.with_extension("info")
}
fn cache_at(server: &Path) -> PathBuf {
    server.with_extension("cache")
}

/// appzygote PACKAGE UID SOCK
pub fn assign(w: &World, package: &OsStr, uid: &OsStr, sock: &Path) -> Result<()> {
    rustix::process::umask(Mode::from_raw_mode(0o077));
    let into = text(&env("AHL_APP_INTO").unwrap_or_default())?;
    let [pid, zygote, name] = into.split(' ').collect::<Vec<_>>()[..] else { return Err(Failed::new(format!("AHL_APP_INTO: {into:?}"))) };
    let mut app = App::of_environment(w, package, uid)?;
    for p in std::iter::once(&app.package).chain(&app.others).chain(app.system.iter().flatten()) {
        own_dirs(w, &w.at.apps.join(p), &["ce", "de", "prof"])?;
    }
    own_dirs(w, &app.dir, &["root", "gpu"])?;
    mkdir(&app.dir.join("gpu"))?;
    app.dir = app.dir.canonicalize().about(app.dir.display())?;
    let root = prepare_data(w, &app)?;
    if app.system.is_none() {
        prepare_storage(w, &app)?;
    }
    let mount = w.at.view(&format!("mnt-{}", app.uid));
    mkdir(&mount)?;

    let mut a = Args::new();
    views(w, &app, &mut a)?;
    data(w, &app, &root, &mut a)?;
    own_sockets(w, &app, sock, &mut a)?;
    let server = server_at(w, name);
    let info = info_at(&server);
    let said = std::fs::read_to_string(&info).about(info.display())?;
    let first = number_after(&said, "\"child-pid\":").ok_or_else(|| Failed::new(format!("{}: {said}", info.display())))?;
    a.add(&[&"--cache", &app.dir.join("gpu"), &cache_at(&server), &first.to_string()]);
    storage(w, &app, &mount, &mut a);
    // an app of a CTS test world: what adb's shell shares with it (run-as, /data/local/tmp) is the tree's test part, which the package does not have
    if env("AHL_TEST_ADBD").is_some() {
        for (wanted, f) in [(true, "app.args"), (env("AHL_APP_JDWP").is_some(), "app-debug.args")] {
            let f = w.device.join("test/adbd").join(f);
            if wanted && f.is_file() {
                a.all(test_args(w, &f)?);
            }
        }
    }
    // whose directories the app's processes make and remove entries in (jni/seal.h seal_sys_view)
    a.add(&[&"--own", &own_names(&app)]);
    a.inside(w)?;

    let mut c = w.command(&w.helper("storagemount"));
    c.arg(w.at.view("fuse").join("sock"));
    match app.system {
        Some(_) => c.arg("processes").arg(&mount),
        None => c.arg(&app.uid).arg(&mount).args(app.owners()),
    };
    c.args(["--into", pid, zygote, "--"]);
    let (list, _held) = a.into_list();
    c.args(list);
    let e = std::os::unix::process::CommandExt::exec(&mut c);
    Err(Failed { status: 127, text: format!("storagemount: {e}") })
}

fn text(s: &OsStr) -> Result<String> {
    s.to_str().map(String::from).ok_or_else(|| Failed::new("appzygote: a name that is no text"))
}

/// In a cgroup of its own (host/src/scope.rs), and before the broker's processes the kernel's choice when memory ends, an app before the system's packages.
fn resources(name: &str, system: bool) {
    if let Some(all) = env("AHL_CGROUP") {
        let c = PathBuf::from(all).join(format!("app-{name}"));
        // (without it: the memory of the world's cgroup)
        let _ = std::fs::create_dir_all(&c);
        let _ = std::fs::write(c.join("memory.max"), env("AHL_APP_MEMORY").unwrap_or_default().to_string_lossy().as_bytes());
        let _ = std::fs::write(c.join("cgroup.procs"), "0");
    }
    const SCORE: &str = "/proc/self/oom_score_adj";
    let now: i32 = std::fs::read_to_string(SCORE).ok().and_then(|s| s.trim().parse().ok()).unwrap_or(0);
    let score = now + if system { 100 } else { 200 };
    let _ = std::fs::write(SCORE, score.min(1000).to_string());
}

/// An app's DIR and what of it is mounted are directories, or links that stay in DIR.
fn own_dirs(w: &World, dir: &Path, names: &[&str]) -> Result<()> {
    if dir.is_symlink() {
        return Err(stray(dir, dir.read_link().ok().as_deref()));
    }
    let own = w.real.join("apps").join(dir.file_name().unwrap_or_default());
    for d in names.iter().map(|n| dir.join(n)).filter(|d| d.is_symlink()) {
        let is = crate::bwrap::real(&d).ok();
        if !is.as_ref().is_some_and(|i| i.starts_with(&own) && *i != own) {
            return Err(stray(&d, is.as_deref()));
        }
    }
    Ok(())
}

/// The app's directories before its sandbox shows them. No link of its own leads this start elsewhere: root/ is its /data, without
/// Landlock's layer, and before it, its to change.
fn prepare_data(w: &World, app: &App) -> Result<Dir> {
    let root = w.dir(&app.dir.join("root"))?;
    let places =
        ["app", "cache", "system", "system_de", "data", "user", "user_de", "user_de/0", "misc", "misc/profiles", "misc/profiles/cur", PROFILES, REFERENCE];
    for p in places.iter().chain(&[
        "misc/apexdata",
        "misc/apexdata/com.android.art",
        "dalvik-cache",
        "resource-cache",
        "misc/keychain",
        "misc/shared_relro",
        DALVIK_CACHE,
    ]) {
        root.no_link(p)?;
    }
    for d in ["app", "user", "user_de/0", PROFILES, REFERENCE, "dalvik-cache", "misc/keychain", "misc/shared_relro"] {
        root.make(d, 0o777)?;
    }
    if env("AHL_BOOT_IMAGE").is_some() {
        root.make(DALVIK_CACHE, 0o777)?;
    }
    // /data/data holds user 0's credential protected data and /data/user/0 links to it, as in an app's mount namespace on a device (Zygote isolateAppData), so that
    // /data/data/PKG/... is the same file by either name; an older root's user/0 directory becomes data
    if root.kind("user/0")? == Some(FileType::Directory) && root.kind("data")?.is_none() {
        root.rename("user/0", &root, "data")?;
    }
    root.make("data", 0o777)?;
    if root.kind("user/0")?.is_none() {
        root.link("/data/data", "user/0")?;
    }
    for d in PASSED {
        root.make(d, 0o777)?.chmod(0o700)?;
    }
    // (there, but not for an app)
    for d in ["cache", "system_de"] {
        if root.kind(d)?.is_none() {
            root.make(d, 0o555)?.chmod(0o555)?;
        }
    }
    if root.kind("resource-cache")? == Some(FileType::Directory) {
        let d = root.make("resource-cache", 0o777)?;
        d.chmod(d.mode()? | 0o200)?;
    }
    // of each package: its credential and its device protected data and its profiles
    let mut packages = app.with_data();
    if app.system.is_some() {
        packages.insert(0, &app.package);
    }
    for p in packages {
        for d in ["ce", "de", "prof"] {
            mkdir(&w.at.apps.join(p).join(d))?;
        }
    }
    Ok(root)
}

/// The app's directories of the shared storage, of all packages of its uid, live in one hidden directory (.uid-UID, with .nomedia) with
/// Android/TYPE/PKG a link there; the broker sees them by the link's name, as the directory it is on a device (jni/ahlpath.c:
/// StorageManagerService.mkdirs uses the canonical path). A link that is gone (a file manager's «Delete», a copy without links, a machine that went down in
/// between) is made anew; a directory with files in its place is kept beside it, PKG.earlier-N.
fn prepare_storage(w: &World, app: &App) -> Result<()> {
    let hidden = format!(".uid-{}", app.uid);
    let android = w.dir(&w.at.store.join("0/Android"))?;
    let own = android.make(&hidden, 0o777)?;
    for t in ["data", "media", "obb"] {
        own.no_link(t)?;
        for p in app.owners() {
            let own = own.make(t, 0o777)?;
            let public = android.make(t, 0o777)?;
            own.no_link(p)?;
            if !public.is_link(p)? {
                if own.kind(p)?.is_none() {
                    public.make(p, 0o777)?;
                    public.rename(p, &own, p)?;
                } else {
                    public.put_aside(p)?;
                }
                public.link(&format!("../{hidden}/{t}/{p}"), p)?;
            }
            own.make(p, 0o777)?;
        }
    }
    own.touch(".nomedia")?;
    // what an app has made there before: as on a device none (jni/seal.h)
    own.remove_special_below()
}

/// Namespaces, users, capabilities, system calls.
fn rights(w: &World, a: &mut Args) -> Result<()> {
    // The zygote is the first process of its pid namespace: nothing else in the sandbox stays in the machine's network, which the app may not have. The user namespaces are
    // storagemount's: a uid can be said once, and nobody knows it yet
    a.options("--die-with-parent --new-session --unshare-ipc --unshare-pid --as-pid-1 --unshare-uts --unshare-cgroup-try --userns 97 --userns2 98");
    // As on a device its processes have no no_new_privs, by which apps tell an altered system: nosuid on every mount, no capability and an empty bounding set
    // keep an exec from gaining anything. The zygote alone has the two capabilities AOSP's needs for its seccomp filter and to empty the bounding set, valid in
    // the innermost user namespace, which owns no mount, network or pid namespace; the filter refuses it mounts and namespaces too. A third, CAP_NET_ADMIN, it has
    // until its first fork, for the loopback device of an app without INTERNET (jni/appzygote_device.c settle)
    a.options("--hostname localhost --allow-new-privs --cap-drop ALL --cap-add CAP_SYS_ADMIN --cap-add CAP_SETPCAP --cap-add CAP_NET_ADMIN");
    // the socket families and calls of an app (ahl world)
    let filter = a.inherit(app_filter(w)?)?;
    a.add(&[&"--seccomp", &filter]);
    Ok(())
}

/// The partitions as mounts, so that a canonical path is below /product as on a device, and of /proc beside the processes what AOSP's
/// policy lets the app's domain read (ahl world, ahl_proc_view). The system's packages see /product as the link it is:
/// libahl_d_path names what is in it by device paths. MediaProvider hands out the system's sounds only below /product/media.
fn partitions(w: &World, system: bool, a: &mut Args) -> Result<()> {
    a.ro(w.device.join("system"), "/system");
    a.ro(w.device.join("vendor"), "/vendor");
    if system {
        a.ro(w.public.join("product"), "/product");
        a.link("system/system_ext", "/system_ext");
    } else {
        a.options("--tmpfs /product");
        a.all(lines(&Path::new(VIEWS).join("product"))?);
        a.options("--remount-ro /product");
        a.ro(w.device.join("system/system_ext"), "/system_ext");
    }
    a.ro(w.device.join("apex"), "/apex");
    a.link("/system/bin", "/bin");
    a.link("/system/etc", "/etc"); // (the native zygote reads the list of public libraries there)
    a.ro(w.public.join("linkerconfig"), "/linkerconfig");
    a.ro(w.device.join("odm"), "/odm");
    a.ro(w.device.join("oem"), "/oem");
    a.options("--proc /proc");
    match system {
        true => a.no_names()?,
        false => a.all(proc_view(NEUTRAL_DOMAIN)?),
    }
    Ok(())
}

/// What of /proc is closed to an app of DOMAIN (aosp/vendor/ahl/hal/ProcView.cpp): --ro-bind FROM TO each.
fn proc_view(domain: &str) -> Result<Vec<OsString>> {
    lines(&Path::new(VIEWS).join(domain).join("args"))
}
const VIEWS: &str = "/appviews";

/// The domain that most apps have, whose views every app's sandbox has first.
const NEUTRAL_DOMAIN: &str = "untrusted_app";

/// The app's SELinux domain has other views of /proc and of the properties.
fn views(w: &World, app: &App, a: &mut Args) -> Result<()> {
    let domain = env("AHL_APP_DOMAIN").map_or(Ok(NEUTRAL_DOMAIN.into()), |d| text(&d))?;
    if app.system.is_some() || domain == NEUTRAL_DOMAIN {
        return Ok(());
    }
    for closed in proc_view(NEUTRAL_DOMAIN)?.chunks(3) {
        a.add(&[&"--uncover", &closed[closed.len() - 1]]);
    }
    a.all(proc_view(&domain)?);
    a.options("--uncover /dev/__properties__");
    a.ro(w.at.view(&format!("props-{domain}")), "/dev/__properties__");
    a.options("--properties");
    Ok(())
}

/// /sys and /dev.
fn devices(w: &World, system: bool, a: &mut Args) {
    a.options("--tmpfs /sys");
    for p in SYS.iter().map(|p| format!("/sys/{p}")).filter(|p| Path::new(p).exists()) {
        a.ro(&p, &p);
    }
    a.options("--remount-ro /sys --dev /dev --dev-bind /dev/null /dev/hwbinder");
    // the property area as the app's domain reads it on a device; the system's packages the whole area
    let props = if system { w.props.clone() } else { w.at.view(&format!("props-{NEUTRAL_DOMAIN}")) };
    a.ro(props, "/dev/__properties__");
    w.flags(a);
}

/// ROOT, the app's /data, takes the place of the sandbox' first, whose view of the world's directories stays: the zygote has files of them open and mapped.
fn data(w: &World, app: &App, root: &Dir, a: &mut Args) -> Result<()> {
    a.add(&[&"--replace", &root.path, &"/data"]);
    for p in PASSED {
        a.add(&[&"--tmpfs", &format!("/data/{p}")]);
    }
    // what the broker has there for the zygote (ahl.SystemZygote.reportExits), read only: a name in the app's own /data, so the directory itself, by its
    // descriptor, which bwrap compares with what it has mounted
    if let Some(system) = root.below("system")? {
        let fd = a.inherit(system)?;
        a.add(&[&"--ro-bind-fd", &fd, &"/data/system"]);
    }
    world_data(w, app.system.is_some(), true, a)?;
    for p in app.with_data() {
        let own = w.at.apps.join(p);
        a.rw(own.join("ce"), format!("/data/data/{p}"));
        a.rw(own.join("de"), format!("/data/user_de/0/{p}"));
        a.rw(own.join("prof"), format!("/data/{PROFILES}/{p}"));
    }
    for p in app.owners().chain(app.system.iter().flatten()) {
        a.try_ro(w.at.sys.join(REFERENCE).join(p), format!("/data/{REFERENCE}/{p}"));
    }
    for p in PASSED {
        a.add(&[&"--chmod", &"0111", &format!("/data/{p}")]);
    }
    Ok(())
}

/// What of the world every sandbox has in /data; KEPT: it is there.
fn world_data(w: &World, system: bool, kept: bool, a: &mut Args) -> Result<()> {
    let show = |a: &mut Args, from: PathBuf, to: &str| if kept { a.add(&[&"--keep", &to]) } else { a.ro(from, to) };
    // of the world, read only as on a device: the code artd compiles for the apps on read-only partitions, the certificate blocklists and the user's CA certificates,
    // which every app's Conscrypt reads
    show(a, w.real.join("dalvik-cache"), "/data/dalvik-cache");
    show(a, w.real.join("keychain"), "/data/misc/keychain");
    // the boot image made for this machine (ahl world)
    if env("AHL_BOOT_IMAGE").is_some() {
        let made = w.at.sys.join(DALVIK_CACHE);
        show(a, crate::bwrap::real(&made)?, &format!("/data/{DALVIK_CACHE}"));
    }
    // the WebView library's relro file, which the system's WebViewLoader writes and every app reads
    let relro = w.real.join("shared_relro");
    if system && !kept {
        a.rw(relro, "/data/misc/shared_relro")
    } else {
        show(a, relro, "/data/misc/shared_relro")
    }
    // the overlays' idmaps: ResourcesManager loads an enabled overlay by its idmap there
    show(a, w.real.join("resource-cache"), "/data/resource-cache");
    // every installed package's code
    show(a, w.at.reg.clone(), "/data/app");
    Ok(())
}

/// The world's for every sandbox.
fn sockets(w: &World, system: bool, a: &mut Args) {
    if system {
        // the name libbinder looks for (ProcessState::init: is there a service manager socket); each process connects to its uid's (libahl_d_appzygote)
        a.options("--dir /dev/socket/rpc_servicemanager");
        w.socket_as(a, "property_service_apps", "property_service");
    }
    w.socket(a, "logdw");
    w.socket(a, "statsdw");
    w.socket(a, "tombstoned_java_trace");
    w.socket_as(a, "tombstoned_crash_apps", "tombstoned_crash");
}

/// The broker's for this app: its service manager, its memory maps, its own log lines, a debuggable app's debugger; and what comes with INTERNET.
fn own_sockets(w: &World, app: &App, sock: &Path, a: &mut Args) -> Result<()> {
    a.rw(sock, if app.system.is_some() { "/dev/socket/uid" } else { "/dev/socket/rpc_servicemanager" });
    for (name, at) in [("AHL_APP_SMAPS", "ahl_smaps"), ("AHL_APP_LOGDR", "logdr"), ("AHL_APP_JDWP", "jdwp-control")] {
        if let Some(s) = env(name) {
            a.try_rw(s, format!("/dev/socket/{at}"));
        }
    }
    if env("AHL_APP_NET").is_some_and(|n| n == "1") {
        match env("AHL_APPNET").map(PathBuf::from) {
            None => a.options("--net"),
            // its sockets are made outside by the program that listens there (appnet)
            Some(program) => {
                let door = program.with_file_name(format!("{}.sock", app.uid));
                let uid = app.uid.parse().map_err(|_| Failed::new(format!("appzygote: uid {}", app.uid)))?;
                appnet::door(&program, &appnet::Sandbox { uid, shared: app.system.is_some(), name: &app.package }, &door)?;
                a.rw(door, "/dev/socket/appnet");
                a.options("--net-served");
            }
        }
        if let Some(dns) = env("AHL_APP_DNS") {
            a.try_rw(dns, "/dev/socket/dnsproxyd");
        }
        w.socket(a, "fwmarkd");
    }
    isolated(sock, a);
    Ok(())
}

fn isolated(sock: &Path, a: &mut Args) {
    let isolated = sock.with_extension("iso");
    if isolated.is_dir() {
        a.rw(isolated, "/dev/socket/isolated");
    }
}

/// The shared storage as on a device. An app: the FUSE mount in front of MediaProvider, which knows it by the mount (storagemount,
/// storage), over it its own data and obb directories (vold's BindMountStorageDirs). The system's packages, MediaProvider among them,
/// have the volume's lower file system itself, also at /data/media, and at /mnt/user/0/emulated the mount, where the program answers
/// MediaProvider's process alone (its openWithFuse; ahl.SystemZygote names it), and the desktop's folders by their desktop paths.
fn storage(w: &World, app: &App, mount: &Path, a: &mut Args) {
    if app.system.is_some() {
        a.rw(&w.at.store, "/storage/emulated");
        a.rw(&w.at.store, "/data/media");
        a.rw(mount, "/mnt/user/0/emulated");
        w.folders().iter().for_each(|f| a.rw(f, f));
        return;
    }
    a.rw(mount.join("0"), "/storage/emulated/0");
    for t in ["data", "obb"] {
        for p in app.owners() {
            a.rw(w.at.store.join("0/Android").join(t).join(p), format!("/storage/emulated/0/Android/{t}/{p}"));
        }
    }
    a.options("--chmod 0555 /storage/emulated");
}

/// Its environment and its program.
fn zygote(w: &World, system: bool, a: &mut Args) -> Result<()> {
    a.options("--chdir / --clearenv");
    a.set("PATH", DEVICE_PATH);
    exported(&w.device.join("init.environ.rc"), a)?;
    a.set("DOWNLOAD_CACHE", "/data/cache"); // (as ahl world)
    exported(&w.public.join("classpath.env"), a)?;
    match system {
        false => a.set("LD_PRELOAD", "/system/lib64/libahl_d_appzygote.so"),
        true => {
            a.set("LD_PRELOAD", "/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_path.so");
            // a shared user id's directories in the storage and the desktop's folders are links there: what is in them by device paths (jni/ahlpath.c)
            let mut paths = OsString::from("/product=/system/product:/system_ext=/system/system_ext:/storage/emulated=/storage/emulated");
            if let Some(folders) = env("AHL_FOLDERS") {
                paths.push(":");
                paths.push(folders);
            }
            a.set("AHL_PATHS", paths);
        }
    }
    a.set("AHL_ZYGOTE_SOCKETS", "1");
    // the zygote's Landlock layer leaves only these parts of /sys. For it a descriptor of the storage directory, so that a file handed to an app opens again by
    // /proc/self/fd/N, as on a device, without a path to the storage; and one of the system's packages' mount (AHL_HANDED_FD, storagemount)
    a.set("AHL_SYS", SYS.join(":"));
    if let Some(address) = env("AHL_WEBVIEW_ADDRESS") {
        a.set("AHL_WEBVIEW_ADDRESS", address);
    }
    let store = a.inherit(File::open(&w.at.store).about(w.at.store.display())?)?;
    a.set("AHL_STORE_FD", store);
    if env("AHL_STORAGE_SYSTEM").is_some() {
        a.set("AHL_HANDED_FD", "99");
    }
    if system {
        a.set("AHL_UIDS", "1");
    }
    let image = env("AHL_BOOT_IMAGE");
    if let Some(image) = &image {
        a.set("AHL_BOOT_IMAGE", image); // also tells libahl_d_appzygote that it is to be trusted, as odsign does
    }
    a.options("/system/bin/app_process64 -Xzygote");
    // the one relocated at this start: a path, loaded where it is, so that its clean pages are every zygote's
    if let Some(image) = image.filter(|i| Path::new(i).is_absolute()) {
        let mut option = OsString::from("-Ximage:");
        option.push(image);
        a.add(&[&option, &"-Xnorelocate"]);
    }
    a.options("/system/bin --zygote --socket-name=zygote");
    // no preload of classes and resources, to measure what it costs and gives (tests/smoke/zygcost.sh), not a product setting
    if env("AHL_ZYGOTE_PRELOAD").is_some_and(|p| p == "lazy") {
        a.options("--enable-lazy-preload");
    }
    Ok(())
}

/// The variables of a file with init's lines: export NAME VALUE
fn exported(file: &Path, a: &mut Args) -> Result<()> {
    for l in std::fs::read_to_string(file).about(file.display())?.lines() {
        let mut words = l.trim().splitn(3, char::is_whitespace);
        if let (Some("export"), Some(name)) = (words.next(), words.next()) {
            a.set(name, words.next().unwrap_or("").trim());
        }
    }
    Ok(())
}

fn own_names(app: &App) -> String {
    let own = if app.no_data { "" } else { &app.package };
    format!("{own} {}", app.others.join(" "))
}

/// The number after NAME in what bwrap says of a sandbox (JSON of its own form).
fn number_after(text: &str, name: &str) -> Option<i32> {
    let rest = text.split_once(name)?.1.trim_start();
    rest[..rest.find(|c: char| !c.is_ascii_digit())?].parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The app's directory of the shared storage, whatever became of the link to it: what was in either is still there.
    #[test]
    fn a_link_that_is_gone() {
        let at = std::env::temp_dir().join(format!("ahl-storage-{}", std::process::id()));
        std::fs::create_dir(&at).unwrap();
        let at = at.canonicalize().unwrap();
        let layout = base::layout::Layout::at(at.join("d"), None);
        let none = PathBuf::new;
        let w =
            World { tree: none(), broker: none(), native: none(), device: none(), real: at.join("d"), made: none(), public: none(), props: none(), at: layout };
        let app = App { no_data: false, package: "a.b".into(), uid: "10057".into(), others: vec![], system: None, dir: none() };
        let data = at.join("d/storage/0/Android/data");
        let start = || {
            prepare_storage(&w, &app).unwrap();
            assert_eq!(std::fs::read_link(data.join("a.b")).unwrap(), Path::new("../.uid-10057/data/a.b"));
        };
        start();
        std::fs::write(data.join("a.b/save"), "1").unwrap();
        start();
        std::fs::remove_file(data.join("a.b")).unwrap();
        start();
        // copied without links: once an empty directory, once one with files, once a file
        for (i, made) in [None, Some("a.b/save"), Some("a.b")].into_iter().enumerate() {
            std::fs::remove_file(data.join("a.b")).unwrap();
            if i < 2 {
                std::fs::create_dir(data.join("a.b")).unwrap();
            }
            made.map(|f| std::fs::write(data.join(f), "2").unwrap());
            start();
            assert_eq!(std::fs::read(data.join("a.b/save")).unwrap(), b"1");
        }
        assert_eq!(std::fs::read(data.join("a.b.earlier-1/save")).unwrap(), b"2");
        assert_eq!(std::fs::read(data.join("a.b.earlier-2")).unwrap(), b"2");
        std::fs::remove_dir_all(at).unwrap();
    }

    #[test]
    fn what_bwrap_says() {
        assert_eq!(number_after("{\n    \"child-pid\": 4711\n}\n", "\"child-pid\":"), Some(4711));
        assert_eq!((number_after("{}", "\"child-pid\":"), number_after("\"child-pid\": x", "\"child-pid\":")), (None, None));
    }
}
