# missing.sh (sourced): missing_wrong FILE [CALL...]: which of the answers of tests/apps/missing.h in FILE are not ENOENT at once and after a malloc(),
# or "none"; a CALL may be refused (EPERM, EACCES), but its error stays as well.
missing_wrong() {
  local f=$1; shift
  awk -F'[=,]' -v refused=" $* " '$2 != $3 || $2 != 2 && !($1 == "openat2" && $2 == 38) && !(index(refused, " " $1 " ") && ($2 == 1 || $2 == 13)) { w = w " " $0 } END { if (NR < 27) w = w " (" NR " of 27)"; print w == "" ? "none" : substr(w, 2) }' $f
}
