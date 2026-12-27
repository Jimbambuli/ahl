# sources.sh: (sourced with ARCH set) what the AppImage has beside the build's tree, each FILE with its address and checksum (make-ahl fetches them, build.sh and sdk.sh build them)
AI_SDK=26.08   # the branch of org.freedesktop.Sdk (Flathub) its programs are built in
AI_RUNTIME=runtime-$ARCH-20251108
AI_SOURCES="bubblewrap-0.13.1.tar.xz xdg-dbus-proxy-0.1.9.tar.xz ffmpeg-8.1.4.tar.xz zsync-0.6.3.tar.bz2 pcsc-lite-2.5.5.tar.xz"
declare -A AI_URL=(
  [bubblewrap-0.13.1.tar.xz]=https://github.com/containers/bubblewrap/releases/download/v0.13.1/bubblewrap-0.13.1.tar.xz
  [xdg-dbus-proxy-0.1.9.tar.xz]=https://github.com/flatpak/xdg-dbus-proxy/releases/download/0.1.9/xdg-dbus-proxy-0.1.9.tar.xz
  [ffmpeg-8.1.4.tar.xz]=https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz
  [zsync-0.6.3.tar.bz2]=http://zsync.moria.org.uk/download/zsync-0.6.3.tar.bz2
  [pcsc-lite-2.5.5.tar.xz]=https://pcsclite.apdu.fr/files/pcsc-lite-2.5.5.tar.xz
  [runtime-x86_64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
  [runtime-aarch64-20251108]=https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-aarch64
)
declare -A AI_SHA=(
  [bubblewrap-0.13.1.tar.xz]=0e85c8702248b8dd64144f594147553650cdd0e4c951690345faace79c217c4d
  [xdg-dbus-proxy-0.1.9.tar.xz]=5450dda586ec3bb3ca709d311e845487883faa3b09cf562608d7e84f4311dced
  [ffmpeg-8.1.4.tar.xz]=8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
  [zsync-0.6.3.tar.bz2]=293b6191821641d3ed6248206f8f9df0bf46e6ee2cf8b4dd97cfd1d5909edb9a
  [pcsc-lite-2.5.5.tar.xz]=388142b5908763afacbe8fff25f50f025c30a45697e1314e0a113f2e7e6eee4d
  [runtime-x86_64-20251108]=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
  [runtime-aarch64-20251108]=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444
)
