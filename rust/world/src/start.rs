//! init's steps, each begun as soon as what it needs is there: the table `needs` is the whole order.

use crate::broker::{self, Preparation};
use crate::desktop::{self, Desktop};
use crate::events::{Child, Events};
use crate::folders::Folders;
use crate::graphics;
use crate::linker::{self, Real};
use crate::props::{self, Props};
use crate::{data, log, log_line, relink, starter, webview_address, MountPoints, Paths};
use base::dir::Dir;
use base::{About, Failed, Result};
use rustix::io::{fcntl_setfd, FdFlags};
use rustix::net::sockopt::set_socket_passcred;
use sandbox::filter;
use sandbox::render::{Of, Server};
use std::ffi::OsString;
use std::fs::File;
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixDatagram, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// A step is done when what it names is there.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Step {
    /// what the kernel has (ahl_check)
    Kernel,
    /// the render server's socket: the GPU of system_server's own windows (hwui's RenderThread)
    Gpu,
    /// what AOSP's policy lets the apps' domains read of /proc, as the mounts of their sandboxes
    Views,
    /// the property area with every property (ahl_property_area)
    Properties,
    /// the property service's socket; the same program, after the domains' views of the area
    PropertyService,
    /// logd reads. The socket it reads is there before it (log_socket), so that no line of an earlier writer is lost
    Log,
    /// aconfigd.rc: the flag storage the services read, of the system and then of the mainline modules
    SystemFlags,
    Flags,
    /// init.rc: the levels of the SDK extensions from the APEXes' versions (build.version.extensions.*)
    SdkLevels,
    Classpath,
    /// what Vulkan and OpenGL ES the world has, which the PackageManager and system_server read
    Vulkan,
    Gles,
    /// ART's boot image of this start
    BootImage,
}
use Step::*;

const STEPS: [Step; 13] = [Kernel, Gpu, Views, Properties, PropertyService, Log, SystemFlags, Flags, SdkLevels, Classpath, Vulkan, Gles, BootImage];

/// What has to be done before a step begins. The broker begins after all of them and the desktop's answers.
fn needs(step: Step) -> &'static [Step] {
    match step {
        Kernel | Gpu | Views | Properties => &[],
        PropertyService | SystemFlags | Classpath => &[Properties],
        Log | SdkLevels => &[PropertyService], // they set properties (logd.ready)
        Flags => &[SystemFlags],
        Vulkan | Gles => &[Flags, Gpu],
        BootImage => &[Kernel, Flags, Classpath],
    }
}

/// How long a socket is waited for while its server lives.
const SERVER: Duration = Duration::from_secs(60);

struct Start<'a> {
    p: &'a Paths,
    begun: Instant,
    events: Events,
    /// begun and not done; done
    open: Vec<Step>,
    done: Vec<Step>,
    /// the programs of the steps that are done when theirs ends
    programs: Vec<(Step, Child)>,
    properties: Option<Child>,
    log_socket: OwnedFd,
    logd: Option<Child>,
    gpu: Server,
    env: Vec<(OsString, OsString)>,
    logs: String,
    classpath: Vec<(OsString, OsString)>,
    boot_image: Option<OsString>,
    /// when that was begun
    asked_image: Instant,
}

pub fn world(p: &Paths, numbers: broker::Numbers) -> Result<()> {
    let begun = Instant::now();
    let events = Events::new()?;
    // first what others need time for: the desktop's answers, the GPU, the kernel's
    let mut session: Session = webview_address()?.into_iter().map(|a| ("AHL_WEBVIEW_ADDRESS", a.into())).collect();
    let mut desktop = Desktop::ask(p, &session)?;
    let venus = p.v.join("venus");
    session.extend(graphics::choose(p, &events)?);
    let card = session.iter().find(|(n, _)| *n == sandbox::gpu::CARD).and_then(|(_, c)| c.to_str()).filter(|c| !c.is_empty()).map(String::from);
    let gpu = Server::start_on(&p.w, venus.clone(), &p.w.at.home.join("venus-cache/venus"), Of::Other, card.as_deref())?;

    let mut mounts = MountPoints::default();
    root(p, &mut mounts)?;
    relink(&gpu.socket(), Path::new("/dev/socket/venus"))?;
    let real = |d: &Path| d.canonicalize().about(d.display());
    let (sys, home, reg) = (&p.w.at.sys, &p.w.at.home, &p.w.at.reg);
    for d in [sys, reg] {
        std::fs::create_dir_all(d).about(d.display())?;
    }
    linker::configure(&p.w.device, &p.public("linkerconfig"), &Real { sys: &real(sys)?, home: &real(home)?, reg: &real(reg)? })?;
    let starter = starter(p);
    let props = Props::of_world(&p.w.device, &p.w.tree, sys, starter.as_deref())?;
    std::fs::write(p.v.join("props.txt"), props.lines()).about("props.txt")?;

    let mut s = Start {
        p,
        begun,
        events,
        open: vec![],
        done: vec![],
        programs: vec![],
        properties: None,
        log_socket: log_socket(p)?,
        logd: None,
        gpu,
        env: exported(&p.w.device.join("init.environ.rc"))?,
        logs: props.logs().into(),
        classpath: vec![],
        boot_image: None,
        asked_image: begun,
    };
    s.env.push(("DOWNLOAD_CACHE".into(), "/data/cache".into())); // (init.rc's own export)
    for d in DOMAINS {
        let view = p.w.at.view(&format!("props-{d}"));
        std::fs::create_dir(&view).about(view.display())?;
        relink(&view, &p.v.join("propviews").join(d))?;
    }
    s.begin()?;

    // meanwhile what nothing before the broker reads, or no step that has begun: /data and the shared storage, /product, the apps' system calls
    data::prepare(p)?;
    mounts.link(sys, "/data")?;
    std::fs::create_dir_all("/storage/self").about("/storage")?;
    mounts.link(&p.w.at.store, "/storage/emulated")?;
    relink(Path::new("/storage/emulated/0"), Path::new("/storage/self/primary"))?;
    relink(Path::new("/storage/self/primary"), Path::new("/sdcard"))?;
    let folders = data::folders(p)?;
    mounts.append(&folders.list("/storage/emulated/0/", true));
    product(p, starter.as_deref())?;
    let names = filter::keeps_names();
    for (name, program) in [("app", filter::apps(names)), ("other", filter::others(names)), ("alone", filter::alone())] {
        let f = p.v.join(format!("{name}-seccomp.bpf"));
        std::fs::write(&f, program).about(f.display())?;
    }
    session.extend(shared(p, &folders)?);
    // a read-only descriptor handed to an app of another uid group stays read only by it; ends with this sandbox
    let reader = reader(p, &session)?;

    s.until_done(&mut desktop)?;
    let metadata = p.v.join("metadata");
    mounts.link(&metadata, "/metadata")?;
    desktop.settle(p)?;
    desktop::features(p)?;
    s.graphics()?;
    let classes = test_world(p, &session)?;
    let views = Path::new("/appviews/product");
    let mut mounts_of_product = vec![];
    product_view(&p.public("product"), Path::new("/product"), &mut mounts_of_product)?;
    std::fs::write(views, mounts_of_product.concat()).about(views.display())?;
    log_line!("ready for the broker in {} ms", s.begun.elapsed().as_millis());
    s.events.no_more_files();
    let Start { events, properties, logd, gpu, env, classpath, boot_image, .. } = s;
    broker::run(
        p,
        Preparation {
            numbers,
            events,
            desktop,
            properties,
            others: [logd, Some(reader)].into_iter().flatten().collect(),
            gpu,
            session,
            env,
            classpath,
            boot_image,
            mounts,
            classes,
        },
    )
}

/// The domains whose view of the property area an app's sandbox and the broker (system_server) show.
const DOMAINS: [&str; 4] = ["untrusted_app", "priv_app", "platform_app", "system_server"];

impl Start<'_> {
    fn is_done(&self, s: Step) -> bool {
        self.done.contains(&s)
    }

    /// Begins every step that has what it needs.
    fn begin(&mut self) -> Result<()> {
        // (the steps are in an order in which none needs a later one)
        for s in STEPS {
            if !self.open.contains(&s) && !self.is_done(s) && needs(s).iter().all(|n| self.is_done(*n)) {
                self.open.push(s);
                self.first(s)?;
            }
        }
        Ok(())
    }

    fn finish(&mut self, s: Step) {
        self.open.retain(|o| *o != s);
        self.done.push(s);
    }

    /// A program of the device build as init starts its own, with what it says in device.log.
    fn device(&self, program: &str) -> Result<Command> {
        let mut c = Command::new(program);
        c.env_clear().envs([("PATH", "/system/bin"), (broker::PRELOAD, broker::IDS), ("AHL_UID", "1000")]);
        c.stdin(Stdio::null()).stderr(append(&self.p.w.at.log.join("device.log"))?);
        Ok(c)
    }
    fn service(&self, program: &str) -> Result<Command> {
        let mut c = self.device(program)?;
        c.env("HOME", self.p.v.join("home")).envs(self.env.iter().cloned());
        Ok(c)
    }

    fn first(&mut self, s: Step) -> Result<()> {
        let p = self.p;
        let begin = |c: Command, limit: Option<u64>| Child::start(c, limit.map(Duration::from_secs));
        let to_file = |c: &mut Command, name: &str| -> Result<()> {
            c.stdout(File::create(p.v.join(name)).about(name)?);
            Ok(())
        };
        let child = match s {
            Kernel => {
                let mut c = Command::new(p.w.helper("ahl_check"));
                c.arg("kernel").stdin(Stdio::null()).stderr(Stdio::null());
                to_file(&mut c, "kernel")?;
                begin(c, Some(20))
            }
            Gpu => return self.events.look_in(&p.v.join("venus")),
            Views => {
                let mut c = Command::new("/system/bin/ahl_proc_view");
                c.args(["/vendor/etc/selinux/precompiled_sepolicy", "/appviews"]).args(&DOMAINS[..3]).stdin(Stdio::null());
                c.stderr(append(&p.w.at.log.join("device.log"))?);
                begin(c, None)
            }
            Properties => {
                // the area is whole when the program goes on to the first domain's view of it
                self.events.look_in(&p.w.at.view(&format!("props-{}", DOMAINS[0])))?;
                self.events.look_in(&p.v.join("socket"))?;
                let mut c = self.device("/system/bin/ahl_property_area")?;
                c.arg("serve").arg(p.v.join("propviews")).args(DOMAINS).stdin(File::open(p.v.join("props.txt")).about("props.txt")?);
                c.envs([("AHL_SELINUX_POLICY", "/vendor/etc/selinux/precompiled_sepolicy"), ("AHL_SELINUX_CONTEXT", "u:r:init:s0"), ("AHL_LOGS", &self.logs)]);
                self.properties = Some(begin(c, None)?);
                return Ok(());
            }
            PropertyService => return Ok(()),
            Log => {
                let mut c = self.device("/system/bin/logd")?;
                fcntl_setfd(&self.log_socket, FdFlags::empty()).about("logd's socket")?;
                c.env("ANDROID_SOCKET_logdw", self.log_socket.as_raw_fd().to_string());
                self.logd = Some(begin(c, None)?);
                fcntl_setfd(&self.log_socket, FdFlags::CLOEXEC).about("logd's socket")?;
                return Ok(());
            }
            SystemFlags => {
                for d in ["flags", "maps", "boot"] {
                    let d = Path::new("/metadata/aconfig").join(d);
                    std::fs::create_dir_all(&d).about(d.display())?;
                }
                let mut c = self.service("/system/bin/aconfigd-system")?;
                c.arg("platform-init");
                begin(c, None)
            }
            Flags => {
                let mut c = self.service("/apex/com.android.configinfrastructure/bin/aconfigd-mainline")?;
                c.arg("init");
                begin(c, None)
            }
            SdkLevels => begin(self.service("/apex/com.android.sdkext/bin/derive_sdk")?, None),
            Classpath => {
                let mut c = self.service("/apex/com.android.sdkext/bin/derive_classpath")?;
                c.arg(p.public("classpath.env"));
                begin(c, None)
            }
            Vulkan => {
                let mut c = self.service("/system/bin/ahl_vulkan_features")?;
                to_file(&mut c, "vulkan")?;
                begin(c, Some(20))
            }
            Gles => {
                let mut c = self.service("/system/bin/ahl_gles_version")?;
                to_file(&mut c, "gles")?;
                begin(c, Some(20))
            }
            BootImage => match self.boot_image()? {
                Some(c) => begin(c, None),
                None => {
                    self.finish(s);
                    return Ok(());
                }
            },
        };
        match child {
            Ok(c) => self.programs.push((s, c)),
            // one that does not start counts as one that failed
            Err(e) => {
                log(&e.text);
                self.last(s, 127)?;
                self.finish(s);
            }
        }
        Ok(())
    }

    /// What follows from the end of a step's program.
    fn last(&mut self, s: Step, status: i32) -> Result<()> {
        let p = self.p;
        match (s, status) {
            (Views, 0) => {}
            (Views, _) => return Err(Failed::new("no view of /proc for the apps' sandboxes (ahl_proc_view)")),
            (Kernel, _) => {}
            (Vulkan, 1) => std::fs::write(p.v.join("vulkan"), "devices 0\n").about("vulkan")?,
            (Gles, 1) => std::fs::write(p.v.join("gles.none"), "").about("gles.none")?,
            (BootImage, _) => self.relocated(status)?,
            (_, 0) => {}
            _ => {}
        }
        match (s, status) {
            (_, 0) | (Kernel | Views | BootImage, _) => {}
            (Vulkan, r) => log_line!("vulkan: not asked (rc {r})"),
            (Gles, r) => log_line!("gles: not asked (rc {r})"),
            (SystemFlags, r) => log_line!("aconfigd-system platform-init: rc {r}"),
            (Flags, r) => log_line!("aconfigd-mainline init: rc {r}"),
            (SdkLevels, r) => log_line!("derive_sdk: rc {r}"),
            (s, r) => log_line!("{s:?}: rc {r}"),
        }
        match s {
            Flags => self.flags(),
            Classpath => {
                self.classpath = exported(&p.public("classpath.env"))?;
                let line = |(n, v): &(OsString, OsString)| format!("{}={}\n", n.to_string_lossy(), v.to_string_lossy());
                let all: String = self.env.iter().chain(&self.classpath).map(line).collect();
                std::fs::write(p.public("environ"), all).about("environ")
            }
            _ => Ok(()),
        }
    }

    /// Whether what a step without a program of its own names is there now.
    fn is_there(&self, s: Step) -> bool {
        let socket = |name: &str| self.p.v.join("socket").join(name).exists();
        match s {
            Gpu => self.gpu.socket().exists(),
            Properties => std::fs::read_dir(self.p.w.at.view(&format!("props-{}", DOMAINS[0]))).is_ok_and(|mut d| d.next().is_some()),
            PropertyService => socket("property_service"),
            Log => socket("logd"),
            _ => false,
        }
    }

    /// Until every step is done and the desktop has answered or had its time.
    fn until_done(&mut self, desktop: &mut Desktop) -> Result<()> {
        loop {
            loop {
                let there: Vec<Step> = self.open.iter().copied().filter(|s| self.is_there(*s)).collect();
                let mut ended = vec![];
                self.programs.retain_mut(|(s, c)| match c.ended() {
                    Some(e) => {
                        ended.push((*s, e.status));
                        false
                    }
                    None => true,
                });
                if there.is_empty() && ended.is_empty() {
                    break;
                }
                for s in there {
                    if s == PropertyService {
                        relink(Path::new("property_service"), Path::new("/dev/socket/property_service_for_system"))?;
                    }
                    self.finish(s);
                }
                for (s, status) in ended {
                    self.last(s, status)?;
                    self.finish(s);
                }
                self.begin()?;
            }
            self.servers()?;
            desktop.take()?;
            let asked = desktop.waiting().filter(|until| Instant::now() < *until);
            if self.open.is_empty() && asked.is_none() {
                return Ok(());
            }
            let servers = [self.properties.as_ref(), self.logd.as_ref()].into_iter().flatten();
            let programs = self.programs.iter().map(|(_, c)| c).chain(servers).chain(desktop.children());
            let until = until(asked, self.begun + SERVER, Instant::now());
            if self.events.wait(programs, until)? {
                return Err(Failed::new("SIGTERM: the world does not start"));
            }
        }
    }

    /// The servers that have to live, and to have their sockets in time.
    fn servers(&mut self) -> Result<()> {
        let late = self.begun.elapsed() >= SERVER;
        let ended = self.properties.as_mut().is_some_and(|c| c.ended().is_some());
        if ended || (late && !self.is_done(PropertyService)) {
            return Err(Failed::new(format!("no property service ({})", if ended { "ended" } else { "still starting after 60 s" })));
        }
        if self.open.contains(&Gpu) && (late || self.gpu.ended()) {
            return Err(self.gpu.failed());
        }
        if self.open.contains(&Log) && (late || self.logd.as_mut().is_some_and(|c| c.ended().is_some())) {
            log("logd does not read");
            self.logd = None;
            self.finish(Log);
            self.begin()?;
        }
        Ok(())
    }

    /// The flags in the view of all sandboxes, links where aconfigd writes; its overrides stay its own. Made in this sandbox's tmpfs and
    /// copied: aconfigd syncs each of its files to the disk, which these, made anew at every start, need not be.
    fn flags(&self) -> Result<()> {
        let (from, to) = (Path::new("/metadata"), self.p.v.join("metadata"));
        for d in ["maps", "boot"] {
            let view = self.p.public("aconfig").join(d);
            copy(&from.join("aconfig").join(d), &view)?;
            std::fs::remove_dir_all(from.join("aconfig").join(d)).about(d)?;
            relink(&view, &to.join("aconfig").join(d))?;
        }
        copy(from, &to)?;
        std::fs::remove_dir_all(from).about(from.display())
    }

    /// The image one of this start in a view, relocated at a random address: the broker and every zygote load it as it is and share its pages; else
    /// each would relocate its own. None: there is none to make.
    fn boot_image(&mut self) -> Result<Option<Command>> {
        let art = self.p.w.at.dir(&self.p.w.at.sys.join("misc/apexdata/com.android.art"))?;
        art.no_link("dalvik-cache")?;
        if std::fs::read_to_string(self.p.v.join("kernel")).is_ok_and(|k| k.lines().any(|l| l == "userfaultfd no")) {
            self.compiled_image(&art)?;
            return Ok(None);
        }
        self.asked_image = Instant::now();
        art.remove("dalvik-cache")?;
        let view = self.p.w.at.view("boot");
        std::fs::create_dir_all(&view).about(view.display())?;
        symlink(&view, art.path.join("dalvik-cache")).about(view.display())?;
        let mut c = self.service("/system/bin/relocate_boot_image")?;
        c.envs(self.classpath.iter().cloned()).arg("/data/misc/apexdata/com.android.art/dalvik-cache");
        c.stdout(File::create(self.p.v.join("boot-image")).about("boot-image")?);
        Ok(Some(c))
    }

    fn relocated(&mut self, status: i32) -> Result<()> {
        let took = self.asked_image.elapsed().as_millis();
        let path = std::fs::read_to_string(self.p.v.join("boot-image")).unwrap_or_default();
        self.boot_image = Some(path.trim_end().into()).filter(|p: &OsString| status == 0 && !p.is_empty());
        match self.boot_image {
            Some(_) => log_line!("boot image: relocated in {took} ms"),
            None => log("boot image: not relocated, each process relocates its own"),
        }
        Ok(())
    }

    /// The build compiles the boot classpath and system_server for ART's collector on userfaultfd. Where the kernel has none (Alpine's for x86-64)
    /// ART takes another one and leaves that code out: AOSP's odrefresh then compiles it for this kernel, once, as odsign has it do on a
    /// device; it sees by itself when an update of AHL makes it old.
    fn compiled_image(&mut self, art: &Dir) -> Result<()> {
        let begun = Instant::now();
        art.make("dalvik-cache", 0o777)?;
        let sys = &self.p.w.at.sys;
        std::fs::create_dir_all(sys.join("misc/odrefresh")).about("odrefresh")?;
        let odrefresh = |args: &[&str]| -> Result<i32> {
            let mut c = self.service("/apex/com.android.art/bin/odrefresh")?;
            let status = c.envs(self.classpath.iter().cloned()).args(args).status().about("odrefresh")?;
            Ok(status.code().unwrap_or(-1))
        };
        // odrefresh's exit statuses
        const COMPILATION_REQUIRED: i32 = 79;
        const COMPILATION_SUCCESS: i32 = 80;
        let mut r = odrefresh(&["--check"])?;
        if r == COMPILATION_REQUIRED {
            log("boot image: compiled for a kernel without userfaultfd, once");
            let splash = self.p.w.at.run.join("splash");
            if splash.exists() {
                use std::io::Write;
                File::options().append(true).open(&splash).and_then(|mut f| f.write_all(b"first\n")).about(splash.display())?;
            }
            // as for CompOS, whose files have no SELinux labels either: into a directory beside it, in its place once whole
            art.remove("compos-pending")?;
            r = odrefresh(&["--compilation-os-mode", "--dalvik-cache=compos-pending", "--force-compile"])?;
            if r == COMPILATION_SUCCESS {
                art.remove("dalvik-cache")?;
                art.rename("compos-pending", art, "dalvik-cache")?;
                r = odrefresh(&["--check"])?;
            }
        }
        if r == 0 {
            self.boot_image = Some("1".into());
            log_line!("boot image: ready after {} ms", begun.elapsed().as_millis());
        } else {
            log_line!("boot image: odrefresh: rc {r}");
        }
        Ok(())
    }

    /// What the graphics of the world have, and the properties that say that all is ready.
    fn graphics(&self) -> Result<()> {
        let p = self.p;
        let set = |name: &str, value: &str| {
            if let Err(e) = props::set(name, value) {
                log(&e.text);
            }
        };
        let said = |name: &str| std::fs::read_to_string(p.v.join(name)).unwrap_or_default();
        let (vulkan, gles) = (said("vulkan"), said("gles"));
        let number = |all: &str, name: &str| all.lines().find_map(|l| l.strip_prefix(name)?.strip_prefix(' ')?.parse::<u32>().ok());
        let one_line = |all: &str| all.replace('\n', ";");
        // the features of what Vulkan in the world has (Mesa's Venus over this render server); none without a GPU device
        let features: Vec<String> = vulkan
            .lines()
            .filter_map(|l| {
                let (k, n) = l.split_once(' ')?;
                let is = matches!(k, "level" | "version" | "compute") && n.parse::<u32>().is_ok();
                is.then(|| format!("name=\"android.hardware.vulkan.{k}\" version=\"{n}\""))
            })
            .collect();
        if !features.is_empty() {
            p.permissions("android.hardware.vulkan", features.into_iter())?;
        }
        log_line!("vulkan: {}", one_line(&vulkan));
        // Without a context SurfaceFlinger ends again and again (a kernel without sync files, as a distribution's cloud kernel; a driver that lacks an extension): said at once
        if p.v.join("gles.none").exists() || vulkan.lines().any(|l| l == "devices 0") {
            let devices: Vec<&str> = vulkan.lines().filter_map(|l| Some(l.strip_prefix("device ")?.rsplit_once(" api ")?.0)).collect();
            let devices = if devices.is_empty() { "none found".into() } else { devices.join(",") };
            return Err(Failed::new(format!(
                "no window can show: Android's graphics do not run with the Vulkan driver of this computer ({devices}); in a virtual machine use the distribution's normal kernel, not its cloud kernel"
            )));
        }
        let version = number(&gles, "version");
        if let Some(v) = version {
            set("ro.opengles.version", &v.to_string());
        }
        if gles.lines().any(|l| l == "aep 1") {
            p.feature("android.hardware.opengles.aep", &["android.hardware.opengles.aep"])?;
        }
        log_line!("gles: {} ro.opengles.version {}", one_line(&gles), version.map_or(String::new(), |v| v.to_string()));
        // what odsign sets on a device: ART trusts the directory
        if self.boot_image.is_some() {
            set("odsign.verification.success", "1");
        }
        // as init.rc: SurfaceFlinger keeps its shaders there, and waits 5 s for this property
        set("service.sf.cache_dir_available", "1");
        Ok(())
    }
}

/// FROM and what is in it below TO.
fn copy(from: &Path, to: &Path) -> Result<()> {
    std::fs::create_dir_all(to).about(to.display())?;
    std::fs::set_permissions(to, from.metadata().about(from.display())?.permissions()).about(to.display())?;
    for e in std::fs::read_dir(from).about(from.display())? {
        let e = e.about(from.display())?;
        let to = to.join(e.file_name());
        if e.path().is_dir() {
            copy(&e.path(), &to)?
        } else {
            std::fs::copy(e.path(), &to).map(|_| ()).about(to.display())?
        }
    }
    Ok(())
}

/// How long the next wait is, at NOW: until the servers' time is over (SERVER, then servers() decides) or the desktop's, ASKED; none of the two to come: until
/// something happens. A step may take longer than the servers, and a time that is over ends no wait.
fn until(asked: Option<Instant>, servers: Instant, now: Instant) -> Option<Instant> {
    [asked, Some(servers)].into_iter().flatten().filter(|t| now < *t).min()
}

pub fn append(log: &Path) -> Result<File> {
    File::options().append(true).create(true).open(log).about(log.display())
}

/// The variables of a file with init's lines: export NAME VALUE
fn exported(file: &Path) -> Result<Vec<(OsString, OsString)>> {
    let all = std::fs::read_to_string(file).about(file.display())?;
    let export = |l: &str| {
        let mut words = l.trim().splitn(3, char::is_whitespace);
        (words.next() == Some("export")).then(|| (words.next().unwrap_or("").into(), words.next().unwrap_or("").trim().into()))
    };
    Ok(all.lines().filter_map(export).collect())
}

/// The device's fixed paths in this sandbox's root and /dev.
fn root(p: &Paths, mounts: &mut MountPoints) -> Result<()> {
    let device = |d: &str| p.w.device.join(d);
    for (target, at) in [
        (device("system"), "/system"),
        (device("vendor"), "/vendor"),
        (device("apex"), "/apex"),
        (p.public("product"), "/product"),
        (device("system/system_ext"), "/system_ext"),
        (p.public("linkerconfig"), "/linkerconfig"),
        (p.w.props.clone(), "/dev/__properties__"),
        (p.v.join("socket"), "/dev/socket"),
    ] {
        mounts.link(&target, at)?;
    }
    // (its files are links into the system's: product())
    mounts.add("/product", &device("system/product").canonicalize().about("/product")?);
    // logd keeps statsd's socket, which does not run here: libstatssocket tries a message of a system process again every 5 ms for as long as it is missing
    // (by its name on a device: a zygote takes over only connections to the names AOSP lists)
    if let Err(e) = dropped(Path::new("/dev/socket/statsdw")) {
        log(&e.text);
    }
    Ok(())
}

/// The socket every process writes its log lines to, as init makes it for logd (logd.rc: dgram+passcred 0222): what is written before logd reads
/// waits in it, as many lines as on a device (ahl sandbox logdw). Where that sandbox cannot start, a socket of the desktop's queue length.
fn log_socket(p: &Paths) -> Result<OwnedFd> {
    let dir = p.v.join("socket");
    match device_log_socket(p, &dir) {
        Ok(s) => return Ok(s),
        Err(e) => log(&format!("logd's socket with the desktop's queue length: {}", e.text)),
    }
    let at = Path::new("/dev/socket/logdw"); // (logd compares its socket's name)
    let s = UnixDatagram::bind(at).about(at.display())?;
    set_socket_passcred(&s, true).about(at.display())?;
    let file = dir.join("logdw");
    std::fs::set_permissions(&file, PermissionsExt::from_mode(0o222)).about(file.display())?;
    Ok(s.into())
}

fn device_log_socket(p: &Paths, dir: &Path) -> Result<OwnedFd> {
    use rustix::net::{recvmsg, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags};
    let (mine, theirs) = UnixStream::pair().about("a socket pair")?;
    let mut c = p.w.command(&p.w.helper("ahl"));
    c.args(["sandbox", "logdw"]).arg(dir).stdin(OwnedFd::from(theirs)).stdout(Stdio::null());
    let status = c.status().about("ahl sandbox logdw")?;
    if !status.success() {
        let _ = std::fs::remove_file(dir.join("logdw"));
        return Err(Failed::new(format!("ahl sandbox logdw: {status}")));
    }
    let mut space = [std::mem::MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut control = RecvAncillaryBuffer::new(&mut space);
    mine.set_nonblocking(true).about("logdw")?; // (the sandbox has ended: what it sent is there)
    recvmsg(&mine, &mut [std::io::IoSliceMut::new(&mut [0; 1])], &mut control, RecvFlags::CMSG_CLOEXEC).about("logdw")?;
    let s = control.drain().find_map(|m| if let RecvAncillaryMessage::ScmRights(mut fds) = m { fds.next() } else { None });
    s.ok_or_else(|| Failed::new("ahl sandbox logdw: no socket"))
}

/// A datagram socket at PATH whose messages the kernel drops as sent, for as long as this process lives.
fn dropped(path: &Path) -> Result<()> {
    use socket2::{Domain, SockAddr, SockFilter, Socket, Type};
    let bind = || {
        let s = Socket::new(Domain::UNIX, Type::DGRAM, None)?;
        // (keeps 0 bytes; before it has a name: nothing is ever queued)
        s.attach_filter(&[SockFilter::new(0x06, 0, 0, 0)])?;
        s.bind(&SockAddr::unix(path)?)?;
        std::fs::set_permissions(path, PermissionsExt::from_mode(0o222))?;
        std::mem::forget(s);
        std::io::Result::Ok(())
    };
    bind().about(path.display())
}

/// /product as the device build's plus AHL Settings as a privileged app (a device's installer and launcher), named by its device path so app
/// sandboxes show it too. Its directories are links as a whole but those the world adds to: a file below is the file itself, which
/// MediaProvider opens with O_NOFOLLOW.
fn product(p: &Paths, starter: Option<&Path>) -> Result<()> {
    let (from, to) = (Path::new("/system/product"), p.public("product"));
    for d in ["", "etc", "etc/default-permissions", "etc/permissions", "priv-app"] {
        std::fs::create_dir_all(to.join(d)).about(d)?;
        let Ok(entries) = std::fs::read_dir(from.join(d)) else { continue };
        for e in entries.flatten() {
            let below = Path::new(d).join(e.file_name());
            if !["etc", "etc/default-permissions", "etc/permissions", "priv-app"].iter().any(|own| below == Path::new(own)) {
                relink(&from.join(&below), &to.join(&below))?;
            }
        }
    }
    let Some(apk) = starter else { return Ok(()) };
    let (dir, name) = (to.join("priv-app/AhlSettings"), "privapp-permissions-ahl-settings.xml");
    std::fs::create_dir(&dir).about(dir.display())?;
    let own = dir.join("AhlSettings.apk");
    // the same time at every start, else the PackageManager collects its certificates again and its cache entry is stale
    let time = apk.metadata().about(apk.display())?;
    std::fs::copy(apk, &own).about(own.display())?;
    use rustix::fs::{utimensat, AtFlags, Timespec, Timestamps, CWD};
    let time = Timespec { tv_sec: time.mtime(), tv_nsec: time.mtime_nsec() as _ };
    utimensat(CWD, &own, &Timestamps { last_access: time, last_modification: time }, AtFlags::empty()).about(own.display())?;
    for f in [Path::new("etc/permissions").join(name), "etc/default-permissions/default-permissions-ahl-settings.xml".into()] {
        std::fs::copy(p.w.broker.join(&f), to.join(&f)).about(f.display())?;
    }
    Ok(())
}

/// /product as an app's sandbox mounts it: what is a link into the system's is mounted there, so that its canonical path is below /product.
fn product_view(dir: &Path, at: &Path, out: &mut Vec<String>) -> Result<()> {
    let mut names: Vec<_> = std::fs::read_dir(dir).about(dir.display())?.flatten().map(|e| e.file_name()).collect();
    names.sort();
    for n in names {
        let (f, at) = (dir.join(&n), at.join(&n));
        if f.is_dir() && !f.is_symlink() && has_link(&f) {
            product_view(&f, &at, out)?;
        } else {
            out.push(format!("--ro-bind\n{}\n{}\n", f.display(), at.display()));
        }
    }
    Ok(())
}
fn has_link(dir: &Path) -> bool {
    std::fs::read_dir(dir).is_ok_and(|d| d.flatten().any(|e| e.path().is_symlink() || (e.path().is_dir() && has_link(&e.path()))))
}

/// What the programs of the world's side find in their environment beyond the desktop session's and AHL's paths.
type Session = Vec<(&'static str, OsString)>;

fn shared(p: &Paths, folders: &Folders) -> Result<Session> {
    let view = |name: &str| -> Result<PathBuf> {
        let d = p.w.at.view(name);
        std::fs::create_dir_all(&d).about(d.display())?;
        Ok(d)
    };
    let mut session = vec![
        // shown (ANDROID=DESKTOP:...); all there are
        ("AHL_FOLDERS", folders.list("/storage/emulated/0/", true)),
        ("AHL_DESKTOP_DIRS", folders.list("", false)),
        ("AHL_STORAGE", view("fuse")?.join("sock").into()),
        ("AHL_READER", view("reader")?.join("sock").into()),
        ("AHL_READER_COPIES", view("copies")?.into()),
    ];
    if appnet::wanted() {
        session.push(("AHL_APPNET", view("appnet")?.join("sock").into()));
    }
    Ok(session)
}

fn reader(p: &Paths, session: &[(&'static str, OsString)]) -> Result<Child> {
    let mut c = p.w.command(&p.w.helper("ahl"));
    c.args(["sandbox", "reader"]).arg(p.w.at.view("reader").join("sock")).envs(session.iter().cloned());
    let log = append(&p.w.at.log.join("reader.log"))?;
    c.env("AHL_TREE", &p.w.tree).stdin(Stdio::null()).stdout(log.try_clone().about("reader.log")?).stderr(log);
    Child::start(c, None)
}

/// A CTS test world (tests/cts): its adbd and test networks are the tree's test part, which the package does not have, a script that ends when
/// they are prepared. What of them the broker loads: (a further preload, a further part of its classes)
fn test_world(p: &Paths, session: &[(&'static str, OsString)]) -> Result<(OsString, OsString)> {
    let (taps, adbd) = (base::env("AHL_TEST_TAPS").is_some(), base::env("AHL_TEST_ADBD").is_some());
    let script = p.w.device.join("test/adbd/world.sh");
    let (mut preload, mut classes) = (OsString::new(), OsString::new());
    if !(taps || adbd) || !script.is_file() {
        return Ok((preload, classes));
    }
    let mut c = p.w.command(Path::new("bash"));
    c.arg(&script).env("DEVICE", &p.w.device).env("PUBLIC", &p.w.public).envs(session.iter().cloned()).stdin(Stdio::null());
    if !c.status().about(script.display())?.success() {
        return Err(Failed::new(format!("{} failed", script.display())));
    }
    if taps {
        preload.push(":");
        preload.push(p.w.device.join("test/lib64/libahl_t_testtap.so"));
    }
    if adbd {
        classes.push(":");
        classes.push(p.w.broker.join("test/adbd.dex"));
    }
    Ok((preload, classes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_step_can_begin() {
        let mut done: Vec<Step> = vec![];
        for s in STEPS {
            assert!(needs(s).iter().all(|n| done.contains(n)), "{s:?} needs a later one");
            done.push(s);
        }
    }

    #[test]
    fn a_socket_that_drops() {
        let at = std::env::temp_dir().join(format!("ahl-drops-{}", std::process::id()));
        dropped(&at).unwrap();
        let s = std::os::unix::net::UnixDatagram::unbound().unwrap();
        s.set_nonblocking(true).unwrap();
        s.connect(&at).unwrap();
        // more than any queue has room for
        for _ in 0..5000 {
            s.send(&[1; 4096]).unwrap();
        }
        assert_eq!(at.metadata().unwrap().mode() & 0o777, 0o222);
        std::fs::remove_file(at).unwrap();
    }

    /// A step that takes longer than the servers have does not make the wait end again and again.
    #[test]
    fn a_time_that_is_over_ends_no_wait() {
        let now = Instant::now();
        let (before, soon, later) = (now - Duration::from_secs(1), now + Duration::from_secs(1), now + Duration::from_secs(2));
        assert_eq!((until(None, soon, now), until(None, before, now), until(None, now, now)), (Some(soon), None, None));
        assert_eq!((until(Some(soon), before, now), until(Some(before), before, now)), (Some(soon), None));
        assert_eq!((until(Some(later), soon, now), until(Some(soon), later, now)), (Some(soon), Some(soon)));
    }
}
