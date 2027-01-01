# The architectures AHL is built for, and what each is called: the one place that knows. Sourced by build, make-ahl and appimage/build.sh with
# ARCH set (uname -m's and GNU's name: x86_64, aarch64). To add one: here, a product (aosp/vendor/ahl/product), cross/ARCH.ini
#   A_ISA      Android's name: Soong's, ART's (directories lib/, oat/), the WebView's APK
#   A_ABI      an APK's directory lib/ABI
#   A_PRODUCT  the AOSP product (aosp/vendor/ahl/product)
#   A_OUT      AOSP's output directory in the tree. One for each: in a common one the settings of the compiled code (dexpreopt.config of each
#              module, uffd_gc_flag.txt) have the same paths for both, and each change of the architecture would compile it again
#   A_VARIANT  a device module's variant in Soong's intermediates (android_$A_VARIANT, android_vendor_$A_VARIANT)
#   A_UAPI     bionic's directory kernel/uapi/asm-NAME
#   A_BRIDGE   1: the product runs the code of another architecture (native bridge)
#   A_CLANG    options of clang for the device programs built without Soong: arm64 has its atomics inline, their functions are in
#              compiler-rt, which is not linked (-nostdlib)
#   A_APP_ABIS the test apps' native code: "ABI:clang's name:uapi" of each ABI the world runs
arch_names() {
  case $ARCH in
    x86_64) A_ISA=x86_64 A_ABI=x86_64 A_OUT=out A_VARIANT=x86_64 A_UAPI=x86 A_BRIDGE=1 A_CLANG= A_APP_ABIS="x86_64:x86_64:x86 arm64-v8a:aarch64:arm64";;
    aarch64) A_ISA=arm64 A_ABI=arm64-v8a A_OUT=out-arm64 A_VARIANT=arm64_armv8-a A_UAPI=arm64 A_BRIDGE= A_CLANG=-mno-outline-atomics A_APP_ABIS="arm64-v8a:aarch64:arm64";;
    *) echo "architecture $ARCH? x86_64 or aarch64" >&2; return 2;;
  esac
  A_PRODUCT=ahl_$A_ISA
}
# the C compiler for an ARCH that is not this machine's, against SYSROOT, a directory with usr/ and lib of org.freedesktop.Sdk (cross/ARCH.ini has the same for Meson)
cross_cc() { local libc=${2:-gnu} who=unknown; [ $libc != musl ] || who=alpine; echo "clang --target=$ARCH-$who-linux-$libc --sysroot=$1 -fuse-ld=lld"; }   # SYSROOT [gnu|musl]
# the same for Meson: a cross file
cross_meson() {   # SYSROOT LIBC
  local cc; cc=$(cross_cc "$@"); cc=${cc% *}
  cat <<EOS
[binaries]
c = ['${cc// /\', \'}']
c_ld = 'lld'
pkg-config = 'pkg-config'
strip = 'llvm-strip'
[properties]
sys_root = '$1'
pkg_config_libdir = ['$1/usr/lib/$ARCH-linux-gnu/pkgconfig', '$1/usr/lib/pkgconfig', '$1/usr/share/pkgconfig']
[built-in options]
b_pie = true
c_args = ['-O2', '-D_FORTIFY_SOURCE=2', '-fstack-protector-strong', '-Wno-incompatible-pointer-types-discards-qualifiers']
c_link_args = ['-Wl,-z,relro,-z,now']
[host_machine]
system = 'linux'
cpu_family = '$ARCH'
cpu = '$ARCH'
endian = 'little'
EOS
}
arch_names
