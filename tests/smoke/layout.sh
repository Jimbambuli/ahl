# layout.sh: (sourced by the tests) the paths of AHL's data directory as rust/base/src/layout.rs has them. ahl_layout HOME [RUN] exports AHL_HOME, AHL_REG, ...
ahl_layout() {   # HOME [RUN: tests name another one]
  export AHL_HOME=$1 AHL_REG=$1/reg AHL_APPS=$1/apps AHL_SYS=$1/broker AHL_STORE=$1/storage AHL_LOG=$1/log AHL_RUN=${2:-$1/run} \
    AHL_SHELL=$1/shell AHL_VIEW=$1/run- AHL_OUTSIDE=$1.outside
}
# what `ahl` does between two worlds for AHL Settings' «Clear the cache» (rust/host/src/data.rs), for a test that starts its worlds itself
ahl_app_caches() {
  local a c e l d; for a in $AHL_APPS/*/; do a=$(readlink -f "$a"); for e in ce de; do l=$(readlink "$a/$e" || echo $e); for c in cache code_cache; do
    d=$(realpath -ms "$a/$l/$c"); [ ! -d "$d" ] || [ "$(readlink -f "$d")" != "$d" ] || echo "$d"; done; done; done
}
ahl_clear_caches() {
  find $AHL_HOME/dalvik-cache $AHL_SYS/system/package_cache -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true
  find $AHL_REG -mindepth 2 -maxdepth 2 -name oat -type d -exec rm -r --one-file-system {} + 2> /dev/null || true
  local d; while IFS= read -r d; do find "$d" -mindepth 1 -maxdepth 1 -exec rm -r --one-file-system {} + 2> /dev/null || true; done < <(ahl_app_caches)
  echo "ahl: the world's caches cleared" >> $AHL_OUTSIDE/log/broker.log
}
