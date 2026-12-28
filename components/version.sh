# version.sh: (sourced with R set) which AHL is built here
# ahl_commit: the runtime's commit (AHL_RUNTIME_COMMIT, else git)
ahl_commit() { echo ${AHL_RUNTIME_COMMIT:-$(git -C $R ls-files --error-unmatch build > /dev/null 2>&1 && git -C $R rev-parse --short=12 HEAD || echo unknown)}; }
# ahl_version: VERSION in a release (AHL_RELEASE=1), else VERSION-dev+COMMIT; its Android half and its Linux half run together only when it is the same
ahl_version() { local v=$(cat $R/VERSION) c=$(ahl_commit); [ "${AHL_RELEASE:-}" = 1 ] || v=$v-dev+${c:0:8}; echo $v; }
