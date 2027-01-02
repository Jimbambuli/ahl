# sources.sh: (sourced with ARCH and R set) what the AppImage has beside the build's tree and what the Linux half is built from, each FILE with its address and checksum (make-ahl fetches them)
LINUX_SOURCES="bubblewrap-0.13.1.tar.xz virglrenderer-1.3.0.tar.gz"   # make-ahl linux (components/linux.sh); virglrenderer: the commit of components/venus.sh
AI_SDK=26.08   # the branch of org.freedesktop.Sdk (Flathub) its programs are built in
AI_RUNTIME=runtime-$ARCH-20251108
# the programs of others (sdk.sh)
AI_PROGRAMS="bubblewrap-0.13.1.tar.xz xdg-dbus-proxy-0.1.9.tar.xz ffmpeg-9.1.tar.xz zsync-0.6.6.tar.bz2 pcsc-lite-2.5.6.tar.xz"
# AppImageUpdate's tool and all it is made of (updatetool.sh)
AI_PROGRAMS+=" AppImageUpdate-20251018.tar.gz zsync2-20250926.tar.gz curl-8.24.0.tar.xz openssl-3.5.10.tar.gz libgpg-error-1.62.tar.bz2 libassuan-3.0.2.tar.bz2 libgcrypt-1.12.5.tar.bz2 gpgme-2.3.1.tar.bz2 cpr-1.15.1.tar.gz json-3.12.0.tar.xz argagg-0.4.7.tar.gz libappimage-b3b37ba.tar.gz"
# the headers of every FFmpeg the packages' video codecs are built for, one version of each major one (components/linux.sh: linux_codecs); what the program uses is in the same places in all of a series. A new major version: one more here
PACKAGES_FFMPEG="ffmpeg-6.0.1.tar.xz ffmpeg-7.0.3.tar.xz ffmpeg-8.1.4.tar.xz ffmpeg-9.1.tar.xz"
# Alpine, with whose libraries the packages for musl are linked, and its apk, which makes its packages (components/packaged.sh): the branch and its root file system for this machine
ALPINE=3.24 ALPINE_URL=https://dl-cdn.alpinelinux.org/alpine/v3.24 ALPINE_ROOT=alpine-minirootfs-3.24.4-$(uname -m).tar.gz
declare -A AI_URL=(
  [ffmpeg-6.0.1.tar.xz]=https://ffmpeg.org/releases/ffmpeg-6.0.1.tar.xz
  [ffmpeg-7.0.3.tar.xz]=https://ffmpeg.org/releases/ffmpeg-7.0.3.tar.xz
  [ffmpeg-9.1.tar.xz]=https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
  [alpine-minirootfs-3.24.4-x86_64.tar.gz]=$ALPINE_URL/releases/x86_64/alpine-minirootfs-3.24.4-x86_64.tar.gz
  [alpine-minirootfs-3.24.4-aarch64.tar.gz]=$ALPINE_URL/releases/aarch64/alpine-minirootfs-3.24.4-aarch64.tar.gz
  [virglrenderer-1.3.0.tar.gz]=https://github.com/Jimbambuli/ahl/releases/download/virglrenderer-1.3.0/virglrenderer-1.3.0.tar.gz   # (GitLab's own archive of the tag, kept: it makes them anew, not always with the same bytes)
  [bubblewrap-0.13.1.tar.xz]=https://github.com/containers/bubblewrap/releases/download/v0.13.1/bubblewrap-0.13.1.tar.xz
  [xdg-dbus-proxy-0.1.9.tar.xz]=https://github.com/flatpak/xdg-dbus-proxy/releases/download/0.1.9/xdg-dbus-proxy-0.1.9.tar.xz
  [ffmpeg-8.1.4.tar.xz]=https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz
  [zsync-0.6.6.tar.bz2]=http://zsync.moria.org.uk/download/zsync-0.6.6.tar.bz2
  [pcsc-lite-2.5.6.tar.xz]=https://pcsclite.apdu.fr/files/pcsc-lite-2.5.6.tar.xz
  [runtime-x86_64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
  [runtime-aarch64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-aarch64
  [AppImageUpdate-20251018.tar.gz]=https://github.com/AppImageCommunity/AppImageUpdate/archive/refs/tags/2.0.0-alpha-1-20251018.tar.gz
  [zsync2-20250926.tar.gz]=https://github.com/AppImageCommunity/zsync2/archive/refs/tags/2.0.0-alpha-1-20250926.tar.gz
  [curl-8.24.0.tar.xz]=https://curl.se/download/curl-8.24.0.tar.xz
  [openssl-3.5.10.tar.gz]=https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz
  [libgpg-error-1.62.tar.bz2]=https://gnupg.org/ftp/gcrypt/libgpg-error/libgpg-error-1.62.tar.bz2
  [libassuan-3.0.2.tar.bz2]=https://gnupg.org/ftp/gcrypt/libassuan/libassuan-3.0.2.tar.bz2
  [libgcrypt-1.12.5.tar.bz2]=https://gnupg.org/ftp/gcrypt/libgcrypt/libgcrypt-1.12.5.tar.bz2
  [gpgme-2.3.1.tar.bz2]=https://gnupg.org/ftp/gcrypt/gpgme/gpgme-2.3.1.tar.bz2
  [cpr-1.15.1.tar.gz]=https://github.com/libcpr/cpr/archive/refs/tags/1.15.1.tar.gz
  [json-3.12.0.tar.xz]=https://github.com/nlohmann/json/releases/download/v3.12.0/json.tar.xz
  [argagg-0.4.7.tar.gz]=https://github.com/vietjtnguyen/argagg/archive/refs/tags/0.4.7.tar.gz
  [libappimage-b3b37ba.tar.gz]=https://github.com/AppImageCommunity/libappimage/archive/b3b37bae1a87bb2c104d51173475c0a488e43b66.tar.gz
)
declare -A AI_SHA=(
  [ffmpeg-6.0.1.tar.xz]=9b16b8731d78e596b4be0d720428ca42df642bb2d78342881ff7f5bc29fc9623
  [ffmpeg-7.0.3.tar.xz]=bbb18f3cc5c1c34b21cf176c0168c4d9aa97697542a97f60d491a58a814dea65
  [ffmpeg-9.1.tar.xz]=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
  [alpine-minirootfs-3.24.4-x86_64.tar.gz]=cdaa38cb8de3537967ee5b6c9b6cd00cc962da2b018e6eea48696bb274923012
  [alpine-minirootfs-3.24.4-aarch64.tar.gz]=4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de
  [virglrenderer-1.3.0.tar.gz]=56170f8caa1bb642a2624b649e3bcca095ec2834814e5c308efc8a85a709e4ce
  [bubblewrap-0.13.1.tar.xz]=0e85c8702248b8dd64144f594147553650cdd0e4c951690345faace79c217c4d
  [xdg-dbus-proxy-0.1.9.tar.xz]=5450dda586ec3bb3ca709d311e845487883faa3b09cf562608d7e84f4311dced
  [ffmpeg-8.1.4.tar.xz]=8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
  [zsync-0.6.6.tar.bz2]=876df4826fd128e72a38a81a6b13f919b76d0c40ad0b67993c526f0e26d904c8
  [pcsc-lite-2.5.6.tar.xz]=4ad7f7a59008f3fc1b9aa13e258794835c0b0f24427e33a93d02b45e4f76a71a
  [runtime-x86_64-20251108]=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
  [AppImageUpdate-20251018.tar.gz]=d0781b40d2383014830e758a71e4f4957503b0a168edfef7b246e0152468c9f5
  [zsync2-20250926.tar.gz]=7a24a9ce812e1ae10e8eb75cde576870412633da51c7df60124404f9b2f8254c
  [runtime-aarch64-20251108]=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444
  [curl-8.24.0.tar.xz]=fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174
  [openssl-3.5.10.tar.gz]=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
  [libgpg-error-1.62.tar.bz2]=d83366a8b18ed79fcd8225bf5711bf7091edde40728b6a490b8ad0a7c012efd7
  [libassuan-3.0.2.tar.bz2]=d2931cdad266e633510f9970e1a2f346055e351bb19f9b78912475b8074c36f6
  [libgcrypt-1.12.5.tar.bz2]=e44f3071bd66b6b06b7982af42bef28001984f7ea240f9fa74b575202686cbdd
  [gpgme-2.3.1.tar.bz2]=2bf94e0e677e5a8fc31f79dd323f91c5416b36fb851058bc1e8bce39f2642434
  [cpr-1.15.1.tar.gz]=c2fc62a030c4ca5d7c3517e8068531297f938bf4ab52bf951d4fc9bbc9222716
  [json-3.12.0.tar.xz]=42f6e95cad6ec532fd372391373363b62a14af6d771056dbfc86160e6dfff7aa
  [argagg-0.4.7.tar.gz]=5e740b904128eb2716750c72f19d33da49d904d34f1734f7e9113e9943cf3f7c
  [libappimage-b3b37ba.tar.gz]=6cbc6fe226db72e2b8aacc01b106b5d2f6c4fc76bc0a41a76a8636d73147f3d1
)
# the Rust AHL's programs are built with, newer than rust/Cargo.toml asks for: this machine's compiler with the libraries of ARCH, musl's too, which the SDK's extension
# has not (components/linux.sh: linux_static). No part of the AppImage's sources
AI_RUST=
rust_archive() { AI_URL[$1-1.101.0-$2.tar.xz]=https://static.rust-lang.org/dist/2026-12-24/$1-1.101.0-$2.tar.xz AI_SHA[$1-1.101.0-$2.tar.xz]=$3; }
rust_archive rustc x86_64-unknown-linux-gnu e4b015cbd2cc8abd44ab79e97f813e9f6053069ef1cb3093829d2f25e1a6baed
rust_archive cargo x86_64-unknown-linux-gnu 3e345d27736d3fd84da125f6d9023c493bceaa3a8a6d5007cb3988a28fbca20e
rust_archive rust-std x86_64-unknown-linux-gnu 6114df92459b012144a6cdefd7779549344a115cb145d55541a51cba7719b3b4
rust_archive rust-std x86_64-unknown-linux-musl 51845309afbdfe1f5b4139f82c9843ad848ad3f909a54feb7ed5f5d28f60d368
rust_archive rustc aarch64-unknown-linux-gnu accc191a7172350b5e14938f3469e56eabd61be07633546dbd7d8191d226a16a
rust_archive cargo aarch64-unknown-linux-gnu 4fcfeadf7d1bf075a53fc34f2aa9bbecb8e31eb67b94703238b7c74ce6583dd8
rust_archive rust-std aarch64-unknown-linux-gnu dab6c2ead08407a4c2ab2b28939811caa30d52d5119ef514f38cbef621748926
rust_archive rust-std aarch64-unknown-linux-musl 3202ef1435128e17bfea24abbd542467c1028b9769682b9868f0142b37c85b74
for n in {rustc,cargo,rust-std}-1.101.0-$(uname -m)-unknown-linux-gnu rust-std-1.101.0-$ARCH-unknown-linux-{gnu,musl}; do
  [[ "$AI_RUST " = *" $n.tar.xz "* ]] || AI_RUST+=" $n.tar.xz"
done
# the crates of rust/, with crates.io's checksums as Cargo.lock has them (components/linux.sh: linux_rust)
AI_CRATES=
while read -r n v c; do n=$n-$v.crate; AI_CRATES+=" $n"; AI_URL[$n]=https://static.crates.io/crates/${n%-"$v.crate"}/$n AI_SHA[$n]=$c
done < <(awk -F'"' '/^name = /{n=$2} /^version = /{v=$2} /^checksum = /{print n, v, $2}' $R/rust/Cargo.lock)
LINUX_SOURCES+=$AI_CRATES AI_SOURCES=$AI_PROGRAMS$AI_CRATES
