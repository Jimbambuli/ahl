//! appzygote PACKAGE UID SOCK: the app's sandbox with AOSP's zygote in the device ART, unchanged; every process of the app is forked from it
//! on ActivityManagerService's requests. The device's layout as for a native service, the app's broker socket SOCK as its service manager,
//! its data at /data, every installed package's code read only at /data/app, its own render server, only its uid mapped, no capabilities;
//! isolated processes' sockets at /dev/socket/isolated/UID. The packages of the system's partitions share one sandbox and zygote as on a
//! device (AHL_APP_SHARED), and see the whole shared storage; any other app what MediaProvider lets it see, and its own Android/data and
//! obb directories. The network only for an app of group inet (AHL_APP_NET).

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
        let text = |s: &OsStr| s.to_str().map(String::from).ok_or_else(|| Failed::new("appzygote: a name that is no text"));
        let (package, uid) = (text(package)?, text(uid)?);
        let others = env("AHL_APP_PACKAGES").unwrap_or_default();
        let others: Vec<String> = text(&others)?.split_whitespace().filter(|p| *p != package).map(String::from).collect();
        let system = match env("AHL_APP_SHARED") {
            Some(list) => Some(lines(Path::new(&list))?.iter().map(|p| text(p)).collect::<Result<_>>()?),
            None => None,
        };
        let dir = match env("AHL_APP_DIR") {
            _ if !others.is_empty() => w.at.apps.join(format!("uid-{uid}")),
            Some(d) => d.into(),
            None => w.at.apps.join(&package),
        };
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

pub fn run(w: &World, package: &OsStr, uid: &OsStr, sock: &Path) -> Result<()> {
    // init's (init.cpp), which a device's zygote and every app process inherit: new files 0600, directories 0700
    rustix::process::umask(Mode::from_raw_mode(0o077));
    let mut app = App::of_environment(w, package, uid)?;
    resources(&app);
    for p in std::iter::once(&app.package).chain(&app.others).chain(app.system.iter().flatten()) {
        own_dirs(w, &w.at.apps.join(p), &["ce", "de", "prof"])?;
    }
    own_dirs(w, &app.dir, &["root", "gpu"])?;
    mkdir(&app.dir)?;
    app.dir = app.dir.canonicalize().about(app.dir.display())?;
    // (ready below, when the sandbox takes its socket; its cache goes with the app)
    let gpu = Server::start(w, w.at.view(&format!("venus-app-{}", app.uid)), &app.dir.join("gpu"))?;
    let root = prepare_data(w, &app)?;
    if app.system.is_none() {
        prepare_storage(w, &app)?;
    }
    let mount = w.at.view(&format!("mnt-{}", app.uid));
    mkdir(&mount)?;

    let mut a = Args::new();
    rights(w, &app, &mut a)?;
    partitions(w, &app, &mut a)?;
    devices(w, &app, &mut a);
    data(w, &app, &root, &mut a)?;
    sockets(w, &app, sock, &mut a);
    gpu.ready()?;
    a.rw(gpu.socket(), "/dev/socket/venus");
    network(w, &mut a);
    let isolated = sock.with_extension("iso");
    if isolated.is_dir() {
        a.rw(isolated, "/dev/socket/isolated");
    }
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
    zygote(w, &app, &mut a)?;

    let mut mounted = Args::new();
    mounted.rw(&mount, "/mnt");
    mounted.inside(w)?;
    a.inside(w)?;
    let mut c = match app.system {
        Some(_) => w.storage_mount("processes", &mount, std::iter::empty()),
        None => w.storage_mount(&app.uid, &mount, app.owners()),
    };
    c.env("AHL_APP_DIR", &app.dir);
    exec(Some(c), a, true)
}

/// In a cgroup of its own (host/src/scope.rs), and before the broker's processes the kernel's choice when memory ends, an app before the system's packages.
fn resources(app: &App) {
    if let Some(all) = env("AHL_CGROUP") {
        let c = PathBuf::from(all).join(format!("app-{}", app.uid));
        // (without it: the memory of the world's cgroup)
        let _ = std::fs::create_dir_all(&c);
        let _ = std::fs::write(c.join("memory.max"), env("AHL_APP_MEMORY").unwrap_or_default().to_string_lossy().as_bytes());
        let _ = std::fs::write(c.join("cgroup.procs"), "0");
    }
    const SCORE: &str = "/proc/self/oom_score_adj";
    let now: i32 = std::fs::read_to_string(SCORE).ok().and_then(|s| s.trim().parse().ok()).unwrap_or(0);
    let score = now + if app.system.is_some() { 100 } else { 200 };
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
/// Landlock's layer below AHL_OWN, and before it, its to change.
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
fn rights(w: &World, app: &App, a: &mut Args) -> Result<()> {
    // As on a device its processes have no no_new_privs, by which apps tell an altered system: nosuid on every mount, no capability and an empty bounding set
    // keep an exec from gaining anything. The zygote alone has the two capabilities AOSP's needs for its seccomp filter and to empty the bounding set, valid in
    // the innermost user namespace, which owns no mount, network or pid namespace; the filter refuses it mounts and namespaces too
    a.options(
        "--die-with-parent --new-session --unshare-all --hostname localhost --allow-new-privs --cap-drop ALL --cap-add CAP_SYS_ADMIN --cap-add CAP_SETPCAP",
    );
    // no user namespaces below it
    let uid = if app.system.is_some() { "1000" } else { &app.uid };
    a.add(&[&"--unshare-user", &"--disable-userns", &"--uid", &uid, &"--gid", &uid]);
    if has_network() {
        a.options("--share-net");
    }
    // the socket families and calls of an app (ahl world)
    let filter = a.inherit(app_filter(w)?)?;
    a.add(&[&"--seccomp", &filter]);
    Ok(())
}

fn has_network() -> bool {
    env("AHL_APP_NET").is_some_and(|n| n == "1")
}

/// The partitions as mounts, so that a canonical path is below /product as on a device, and of /proc beside the processes what AOSP's
/// policy lets the app's domain read (ahl world, ahl_proc_view). The system's packages see /product as the link it is:
/// libahl_d_path names what is in it by device paths. MediaProvider hands out the system's sounds only below /product/media.
fn partitions(w: &World, app: &App, a: &mut Args) -> Result<()> {
    let views = Path::new("/appviews");
    a.ro(w.device.join("system"), "/system");
    a.ro(w.device.join("vendor"), "/vendor");
    if app.system.is_some() {
        a.ro(w.public.join("product"), "/product");
        a.link("system/system_ext", "/system_ext");
    } else {
        a.options("--tmpfs /product");
        a.all(lines(&views.join("product"))?);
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
    match app.system {
        Some(_) => a.no_names()?,
        None => a.all(lines(&views.join(domain()).join("args"))?),
    }
    Ok(())
}

/// The app's SELinux domain, whose views of /proc and of the properties it has.
fn domain() -> String {
    env("AHL_APP_DOMAIN").map_or("untrusted_app".into(), |d| d.to_string_lossy().into_owned())
}

/// /sys and /dev.
fn devices(w: &World, app: &App, a: &mut Args) {
    a.options("--tmpfs /sys");
    for p in SYS.iter().map(|p| format!("/sys/{p}")).filter(|p| Path::new(p).exists()) {
        a.ro(&p, &p);
    }
    a.options("--remount-ro /sys --dev /dev --dev-bind /dev/null /dev/hwbinder");
    // the property area as the app's domain reads it on a device; the system's packages the whole area
    let props = if app.system.is_some() { w.props.clone() } else { w.at.view(&format!("props-{}", domain())) };
    a.ro(props, "/dev/__properties__");
    w.flags(a);
}

fn data(w: &World, app: &App, root: &Dir, a: &mut Args) -> Result<()> {
    a.rw(&root.path, "/data");
    for p in PASSED {
        a.add(&[&"--tmpfs", &format!("/data/{p}")]);
    }
    // what the broker has there for the zygote (ahl.SystemZygote.reportExits), read only: a name in the app's own /data, so the directory itself, by its
    // descriptor, which bwrap compares with what it has mounted
    if let Some(system) = root.below("system")? {
        let fd = a.inherit(system)?;
        a.add(&[&"--ro-bind-fd", &fd, &"/data/system"]);
    }
    // of the world, read only as on a device: the code artd compiles for the apps on read-only partitions, the certificate blocklists and the user's CA certificates,
    // which every app's Conscrypt reads
    a.ro(w.real.join("dalvik-cache"), "/data/dalvik-cache");
    a.ro(w.real.join("keychain"), "/data/misc/keychain");
    // the boot image made for this machine (ahl world)
    if env("AHL_BOOT_IMAGE").is_some() {
        let made = w.at.sys.join(DALVIK_CACHE);
        a.ro(crate::bwrap::real(&made)?, format!("/data/{DALVIK_CACHE}"));
    }
    // the WebView library's relro file, which the system's WebViewLoader writes and every app reads
    let relro = w.real.join("shared_relro");
    if app.system.is_some() {
        a.rw(relro, "/data/misc/shared_relro")
    } else {
        a.ro(relro, "/data/misc/shared_relro")
    }
    // the overlays' idmaps: ResourcesManager loads an enabled overlay by its idmap there
    a.ro(w.real.join("resource-cache"), "/data/resource-cache");
    // every installed package's code, of the app's packages the data
    a.ro(&w.at.reg, "/data/app");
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

fn sockets(w: &World, app: &App, sock: &Path, a: &mut Args) {
    if app.system.is_none() {
        a.rw(sock, "/dev/socket/rpc_servicemanager");
    } else {
        // the name libbinder looks for (ProcessState::init: is there a service manager socket); each process connects to its uid's (libahl_d_appzygote)
        a.rw(sock, "/dev/socket/uid");
        a.options("--dir /dev/socket/rpc_servicemanager");
        w.socket_as(a, "property_service_apps", "property_service");
    }
    w.socket(a, "logdw");
    w.socket(a, "statsdw");
    w.socket(a, "tombstoned_java_trace");
    w.socket_as(a, "tombstoned_crash_apps", "tombstoned_crash");
    // the broker's for this app: its memory maps, its own log lines, a debuggable app's debugger
    for (name, at) in [("AHL_APP_SMAPS", "ahl_smaps"), ("AHL_APP_LOGDR", "logdr"), ("AHL_APP_JDWP", "jdwp-control")] {
        if let Some(s) = env(name) {
            a.try_rw(s, format!("/dev/socket/{at}"));
        }
    }
}

fn network(w: &World, a: &mut Args) {
    if has_network() {
        if let Some(dns) = env("AHL_APP_DNS") {
            a.try_rw(dns, "/dev/socket/dnsproxyd");
        }
        w.socket(a, "fwmarkd");
    }
}

/// The shared storage as on a device. An app: the FUSE mount in front of MediaProvider, which knows it by the mount (storagemount,
/// storage), over it its own data and obb directories (vold's BindMountStorageDirs). The system's packages, MediaProvider among them,
/// have the volume's lower file system itself, also at /data/media, and at /mnt/user/0/emulated the mount, where the program answers
/// MediaProvider's process alone (its openWithFuse; ahl.SystemZygote names it), and the desktop's folders by their desktop paths.
fn storage(w: &World, app: &App, mount: &Path, a: &mut Args) {
    storage_links(a);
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
fn zygote(w: &World, app: &App, a: &mut Args) -> Result<()> {
    a.options("--chdir / --clearenv");
    a.set("PATH", DEVICE_PATH);
    exported(&w.device.join("init.environ.rc"), a)?;
    a.set("DOWNLOAD_CACHE", "/data/cache"); // (as ahl world)
    exported(&w.public.join("classpath.env"), a)?;
    match app.system {
        None => a.set("LD_PRELOAD", "/system/lib64/libahl_d_appzygote.so"),
        Some(_) => {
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
    if app.system.is_none() {
        // whose directories the app's processes make and remove entries in (jni/seal.h seal_sys_view)
        let own = if app.no_data { "" } else { &app.package };
        a.set("AHL_OWN", format!("{own} {}", app.others.join(" ")));
    } else {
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
}
