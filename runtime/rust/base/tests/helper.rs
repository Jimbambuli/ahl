//! base::helper with a program as the HAL: it has the process its starter knows, its socket at the number, and the helper ends with it.

use std::process::Command;

#[test]
fn a_helper_and_its_hal() {
    let echo = std::env::current_exe().unwrap();
    let echo = echo.ancestors().map(|d| d.join("examples/echo")).find(|p| p.is_file()).expect("cargo built the example");
    let hal = r#"printf ping >&9; read -r -N 7 x <&9; echo "$x $$"; for c in /proc/[0-9]*; do
        read -r _ _ _ p _ 2>/dev/null < $c/stat && [ "$p" = $$ ] && echo "helper ${c#/proc/}"; done; exit 7"#;
    let child = Command::new(&echo).args(["9", "re-", "bash", "-c", hal]).stdout(std::process::Stdio::piped()).spawn().unwrap();
    let pid = child.id();
    let out = child.wait_with_output().unwrap();
    let said = String::from_utf8(out.stdout).unwrap();
    assert_eq!((out.status.code(), said.lines().next().unwrap()), (Some(7), &format!("re-ping {pid}")[..]), "{said}");
    let helper = said.lines().find_map(|l| l.strip_prefix("helper ")).expect("a helper beside it");
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while std::fs::read_to_string(format!("/proc/{helper}/cmdline")).is_ok_and(|c| c.contains("--serve")) {
        assert!(std::time::Instant::now() < end, "the helper outlives its HAL");
        std::thread::yield_now();
    }
}
