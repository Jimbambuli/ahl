# Venus render server: virglrenderer with Venus, the desktop side of the Android world's GPU. Mesa's Venus driver in a bionic process (vulkan.virtio,
# components/device.sh) sends Vulkan over vtest to a render server of its own, a glibc process with the GPU and the desktop's Vulkan driver
# (rust/sandbox hal). Upstream release 1.3.0 plus components/venus/virglrenderer-0001 (vtest protocol 5: a client's dmabuf imported as a blob resource,
# a submit's fence exported as a sync_file; counterpart of patch external/mesa3d venus-vtest-dmabuf-and-fences) and -0002 (checks of what a client
# sends, from the main branch; a release that has them makes it superfluous), -0004 and -0005 (memory that is not to be had is an answer; a software
# driver such as lavapipe shares its memory as sealed memfds, without /dev/udmabuf; counterparts of external/mesa3d venus-failed-allocations and
# venus-shared-memory-of-a-software-renderer), -0006 (DRM syncobjs for the composer: aosp/vendor/ahl/composer3 SyncObjects; only with --sync-objects).
# Source: $C/src/virglrenderer (git checkout of VR_URL, make-ahl setup clones it at VR_TAG), the tag's commit checked. Result: bin/virgl_test_server,
# libexec/virgl_render_server, lib/libvirglrenderer.so.1.
DEPS=""
# clang, the cross compiler, takes as an error what gcc accepts in 1.3.0
VENUS_ARGS=${CROSS:+$CROSS -Dc_args=-Wno-incompatible-pointer-types-discards-qualifiers}
VR=${AHL_VIRGL_SRC:-$C/src/virglrenderer}
VR_URL=https://gitlab.freedesktop.org/virgl/virglrenderer.git VR_TAG=1.3.0 VR_COMMIT=ca50e008863837e094747a69974dde3ae148aeaa
keytext() {
  echo "virglrenderer $VR_TAG $VR_COMMIT"; hashfiles components/venus components/linux.sh components/quirks.sh; hashfiles quirks -name "*.diff"
  [ -z "$CROSS" ] || { hashfiles cross; echo "sysroot $SYSROOT_ID"; echo "args $VENUS_ARGS" | sed "s|$C|C|g"; clang --version | head -1; }
  cc --version | head -1; meson --version; ninja --version; pkg-config --modversion vulkan
}
build() {
  [ "$(git -C $VR rev-parse $VR_TAG^{commit})" = $VR_COMMIT ] || { echo "venus: $VR: tag $VR_TAG is not $VR_COMMIT"; return 1; }
  . $R/components/linux.sh
  local B=$BUILD/venus-$ARCH; git -C $VR archive --prefix=virglrenderer/ -o $B.tar $VR_COMMIT
  take_slots 1
  renice -n 19 -p $BASHPID > /dev/null; ionice -c3 -p $BASHPID   # (build runs this in a shell of its own)
  linux_venus $B $OUT $B.tar $VENUS_ARGS
  release_slots; rm $B.tar
}
