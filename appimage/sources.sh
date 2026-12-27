# sources.sh: (sourced with ARCH set) what the AppImage has beside the build's tree, each FILE with its address and checksum (make-ahl fetches them, build.sh and sdk.sh build them)
AI_SDK=26.08   # the branch of org.freedesktop.Sdk (Flathub) its programs are built in
AI_RUNTIME=runtime-$ARCH-20251108
AI_SOURCES="bubblewrap-0.13.1.tar.xz xdg-dbus-proxy-0.1.9.tar.xz ffmpeg-8.1.4.tar.xz zsync-0.6.3.tar.bz2 pcsc-lite-2.5.5.tar.xz"
# AppImageUpdate's tool as its project releases it (broker/update.sh), and the sources of its parts that ask for them: its own, and Debian's packages its libraries are from
AI_TOOL=appimageupdatetool-20251018-$ARCH
AI_TOOL_SOURCES="AppImageUpdate-20251018.tar.gz zsync2-20250926.tar.gz gpgme1.0_1.14.0.orig.tar.bz2 gpgme1.0_1.14.0-1.debian.tar.xz libgcrypt20_1.8.7.orig.tar.bz2 libgcrypt20_1.8.7-6.debian.tar.xz libassuan_2.5.3.orig.tar.bz2 libassuan_2.5.3-7.1.debian.tar.xz"
declare -A AI_URL=(
  [bubblewrap-0.13.1.tar.xz]=https://github.com/containers/bubblewrap/releases/download/v0.13.1/bubblewrap-0.13.1.tar.xz
  [xdg-dbus-proxy-0.1.9.tar.xz]=https://github.com/flatpak/xdg-dbus-proxy/releases/download/0.1.9/xdg-dbus-proxy-0.1.9.tar.xz
  [ffmpeg-8.1.4.tar.xz]=https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz
  [zsync-0.6.3.tar.bz2]=http://zsync.moria.org.uk/download/zsync-0.6.3.tar.bz2
  [pcsc-lite-2.5.5.tar.xz]=https://pcsclite.apdu.fr/files/pcsc-lite-2.5.5.tar.xz
  [runtime-x86_64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
  [runtime-aarch64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-aarch64
  [appimageupdatetool-20251018-x86_64]=https://github.com/AppImageCommunity/AppImageUpdate/releases/download/2.0.0-alpha-1-20251018/appimageupdatetool-x86_64.AppImage
  [appimageupdatetool-20251018-aarch64]=https://github.com/AppImageCommunity/AppImageUpdate/releases/download/2.0.0-alpha-1-20251018/appimageupdatetool-aarch64.AppImage
  [AppImageUpdate-20251018.tar.gz]=https://github.com/AppImageCommunity/AppImageUpdate/archive/refs/tags/2.0.0-alpha-1-20251018.tar.gz
  [zsync2-20250926.tar.gz]=https://github.com/AppImageCommunity/zsync2/archive/refs/tags/2.0.0-alpha-1-20250926.tar.gz
  [gpgme1.0_1.14.0.orig.tar.bz2]=https://snapshot.debian.org/file/90a1b678703b0cabdb953035a4bee012e5685dce
  [gpgme1.0_1.14.0-1.debian.tar.xz]=https://snapshot.debian.org/file/56a15c65157f163e57f3559ad011df8a04ceb53a
  [libgcrypt20_1.8.7.orig.tar.bz2]=https://snapshot.debian.org/file/ea79a279b27bf25cb1564f96693128f8fc9f41d6
  [libgcrypt20_1.8.7-6.debian.tar.xz]=https://snapshot.debian.org/file/635303418c829162fad74c764f6330c15a803f20
  [libassuan_2.5.3.orig.tar.bz2]=https://snapshot.debian.org/file/6d81bf42fa91ed2894df8b65764ce899e39776f8
  [libassuan_2.5.3-7.1.debian.tar.xz]=https://snapshot.debian.org/file/6f8afa64a2a4db572a77d6c0b4ead3f6b03783f2
)
declare -A AI_SHA=(
  [bubblewrap-0.13.1.tar.xz]=0e85c8702248b8dd64144f594147553650cdd0e4c951690345faace79c217c4d
  [xdg-dbus-proxy-0.1.9.tar.xz]=5450dda586ec3bb3ca709d311e845487883faa3b09cf562608d7e84f4311dced
  [ffmpeg-8.1.4.tar.xz]=8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
  [zsync-0.6.3.tar.bz2]=293b6191821641d3ed6248206f8f9df0bf46e6ee2cf8b4dd97cfd1d5909edb9a
  [pcsc-lite-2.5.5.tar.xz]=388142b5908763afacbe8fff25f50f025c30a45697e1314e0a113f2e7e6eee4d
  [runtime-x86_64-20251108]=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
  [appimageupdatetool-20251018-x86_64]=d976cdac667b03dee8cb23fb95ef74b042c406c5cbab3ff294d2b16efeaff84f
  [appimageupdatetool-20251018-aarch64]=7aaf89dd4cf66ebd940d416c67e1c240c57a139cee38d9c0ed3bb9387bc435b0
  [AppImageUpdate-20251018.tar.gz]=d0781b40d2383014830e758a71e4f4957503b0a168edfef7b246e0152468c9f5
  [zsync2-20250926.tar.gz]=7a24a9ce812e1ae10e8eb75cde576870412633da51c7df60124404f9b2f8254c
  [gpgme1.0_1.14.0.orig.tar.bz2]=cef1f710a6b0d28f5b44242713ad373702d1466dcbe512eb4e754d7f35cd4307
  [gpgme1.0_1.14.0-1.debian.tar.xz]=87c9ed6a1390dbbf38708e79d701d260ba00a73eff3c925a12b98878d844bf4e
  [libgcrypt20_1.8.7.orig.tar.bz2]=03b70f028299561b7034b8966d7dd77ef16ed139c43440925fe8782561974748
  [libgcrypt20_1.8.7-6.debian.tar.xz]=3fe8290b67416579fc99648ba025b8de732c4cc541b60b5f96f53d42a38916f5
  [libassuan_2.5.3.orig.tar.bz2]=91bcb0403866b4e7c4bc1cc52ed4c364a9b5414b3994f718c70303f7f765e702
  [libassuan_2.5.3-7.1.debian.tar.xz]=c6783e12dc1fb65681c083274f52cb3286da18dcf8a5b38a6de10143003e0681
  [runtime-aarch64-20251108]=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444
)
