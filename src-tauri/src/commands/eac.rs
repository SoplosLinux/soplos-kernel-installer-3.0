// Provisional Easy Anti-Cheat v2 support using the signed Debian kernel and
// shim. GRUB gets an extra entry; systemd-boot gets shim in front of it, so the
// EAC entry can be picked from its menu; Limine keeps a separate firmware entry.

use crate::build::nvidia;
use crate::privileged::{self, Op};
use serde::Serialize;
use std::fs;
use std::io::{BufRead, BufReader};
use std::path::Path;
use std::process::{Command, Stdio};
use tauri::{AppHandle, Emitter};

const EAC_CONF: &str = "/etc/soplos-eac.conf";
pub const INSTALLED_SCRIPT: &str = "/usr/lib/soplos-kernel-installer/soplos-eac.sh";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EacCheck {
    pub id: String,
    pub ok: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EacState {
    pub efi: bool,
    pub configured: bool,
    pub configured_loader: Option<String>,
    pub detected_loader: String,
    pub debian_kernel: Option<String>,
    pub running_kernel: String,
    pub running_debian_kernel: bool,
    pub has_nvidia: bool,
    pub personal_mok: bool,
    pub grub_saved_default: bool,
    pub checks: Vec<EacCheck>,
}

fn output_of(program: &str, args: &[&str]) -> String {
    Command::new(program)
        .args(args)
        .env("LC_ALL", "C")
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).to_string() + &String::from_utf8_lossy(&o.stderr))
        .unwrap_or_default()
}

fn read_trimmed(path: &str) -> String {
    fs::read_to_string(path).map(|s| s.trim().to_string()).unwrap_or_default()
}

pub fn valid_loader(loader: &str) -> bool {
    matches!(loader, "grub" | "systemd-boot" | "limine")
}

fn configured_loader() -> Option<String> {
    let text = fs::read_to_string(EAC_CONF).ok()?;
    text.lines()
        .find_map(|l| l.trim().strip_prefix("LOADER="))
        .map(|v| v.trim_matches(['"', '\'']).to_string())
        .filter(|v| valid_loader(v))
}

/// The boot loader of this computer, read from the EFI partition as the Secure
/// Boot page does: as root when it is mounted with `umask=0077`, as SLI leaves
/// it. The one the firmware started this time wins; with shim in front (its
/// folder holds no boot loader) the only kind found is the answer. "unknown"
/// when it cannot be told, so the page never guesses one.
fn detect_loader() -> String {
    let ids: Vec<String> = crate::commands::secure_boot::read_esp_state(None, None, false)
        .bootloaders
        .into_iter()
        .map(|l| if l.active { format!("*{}", l.id) } else { l.id })
        .collect();
    pick_loader(&ids, Path::new("/etc/limine-soplos/install.conf").is_file())
}

/// `ids` are the kinds found on the EFI partition, the active one marked with `*`.
fn pick_loader(ids: &[String], limine_soplos: bool) -> String {
    if let Some(active) = ids.iter().find_map(|id| id.strip_prefix('*')) {
        return active.to_string();
    }
    match ids {
        [only] => only.clone(),
        [] if limine_soplos => "limine".to_string(),
        _ => "unknown".to_string(),
    }
}

fn newest_debian_kernel() -> Option<String> {
    let mut versions: Vec<String> = fs::read_dir("/boot")
        .ok()?
        .filter_map(|e| e.ok())
        .filter_map(|e| e.file_name().to_str()?.strip_prefix("vmlinuz-").map(str::to_string))
        .filter(|v| v.ends_with("-amd64") && !v.ends_with("-rt-amd64") && !v.ends_with("-cloud-amd64"))
        .collect();
    versions.sort_by(|a, b| privileged::version_cmp(b, a));
    versions.into_iter().next()
}

fn has_personal_mok() -> bool {
    let out = output_of("mokutil", &["--list-enrolled"]);
    out.lines()
        .filter(|l| l.trim_start().starts_with("Subject:"))
        .any(|l| !l.contains("Debian"))
}

fn iommu_ok() -> bool {
    let Ok(entries) = fs::read_dir("/sys/kernel/iommu_groups") else {
        return false;
    };
    let mut any = false;
    for entry in entries.filter_map(|e| e.ok()) {
        let kind = read_trimmed(&entry.path().join("type").to_string_lossy());
        if kind.is_empty() {
            continue;
        }
        any = true;
        if kind != "DMA" && kind != "DMA-FQ" {
            return false;
        }
    }
    any
}

fn check(id: &str, ok: bool) -> EacCheck {
    EacCheck { id: id.to_string(), ok }
}

#[tauri::command(async)]
pub fn get_eac_state() -> EacState {
    let efi = Path::new("/sys/firmware/efi").exists();
    let configured = Path::new(EAC_CONF).is_file();
    let configured_loader = configured_loader();
    // Once configured, the loader is known: no need to ask for the password again.
    let detected_loader = configured_loader.clone().unwrap_or_else(detect_loader);
    let debian_kernel = newest_debian_kernel();
    let running_kernel = read_trimmed("/proc/sys/kernel/osrelease");
    let running_debian_kernel = running_kernel.ends_with("-amd64");
    let has_nvidia = nvidia::has_nvidia_gpu();
    let personal_mok = has_personal_mok();
    let grub_saved_default = fs::read_to_string("/etc/default/grub")
        .map(|t| t.lines().any(|l| l.trim().starts_with("GRUB_DEFAULT=saved")))
        .unwrap_or(false);

    let sb_enabled = output_of("mokutil", &["--sb-state"]).contains("SecureBoot enabled");
    let tpm2 = read_trimmed("/sys/class/tpm/tpm0/tpm_version_major") == "2";
    let lockdown = read_trimmed("/sys/kernel/security/lockdown").contains("[integrity]");
    let bpf_lsm = read_trimmed("/sys/kernel/security/lsm").contains("bpf");
    let sig_enforce = read_trimmed("/sys/module/module/parameters/sig_enforce") == "Y";
    let kexec_disabled = read_trimmed("/proc/sys/kernel/kexec_load_disabled") == "1";
    let btf = Path::new("/sys/kernel/btf/vmlinux").exists();
    let iommu = iommu_ok();

    let checks = vec![
        check("secureBoot", sb_enabled),
        check("tpm2", tpm2),
        check("lockdown", lockdown),
        check("bpfLsm", bpf_lsm),
        check("sigEnforce", sig_enforce),
        check("kexec", kexec_disabled),
        check("btf", btf),
        check("iommu", iommu),
        check("noPersonalMok", !personal_mok),
        check("debianKernel", running_debian_kernel),
    ];

    EacState {
        efi,
        configured,
        configured_loader,
        detected_loader,
        debian_kernel,
        running_kernel,
        running_debian_kernel,
        has_nvidia,
        personal_mok,
        grub_saved_default,
        checks,
    }
}

pub fn run_script(action: &str, loader: Option<&str>) -> Result<(), String> {
    let script = [
        INSTALLED_SCRIPT,
        concat!(env!("CARGO_MANIFEST_DIR"), "/resources/eac/soplos-eac.sh"),
    ]
    .into_iter()
    .find(|p| Path::new(p).is_file())
    .ok_or("soplos-eac.sh not found")?;

    let mut cmd = Command::new("bash");
    cmd.arg(script).arg(action).env("SOPLOS_EAC_YES", "1").env("DEBIAN_FRONTEND", "noninteractive");
    if let Some(l) = loader {
        if !valid_loader(l) {
            return Err(format!("Unknown boot loader: {l}"));
        }
        cmd.env("SOPLOS_EAC_LOADER", l);
    }
    // stderr is read here to keep the reason the script gives ("ERROR: ..."), and
    // passed on, so the log of the administrator step still has every line.
    let mut child = cmd.stderr(Stdio::piped()).spawn().map_err(|e| format!("soplos-eac.sh: {e}"))?;
    let mut reason: Option<String> = None;
    if let Some(stderr) = child.stderr.take() {
        for line in BufReader::new(stderr).lines().map_while(Result::ok) {
            eprintln!("{line}");
            if let Some(text) = error_text(&line) {
                reason = Some(text);
            }
        }
    }
    let status = child.wait().map_err(|e| format!("soplos-eac.sh: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(reason.unwrap_or_else(|| format!("soplos-eac.sh {action} failed")))
    }
}

/// The reason of a line of the script that stops it: "ERROR: <reason>".
fn error_text(line: &str) -> Option<String> {
    line.trim().strip_prefix("ERROR:").map(str::trim).filter(|t| !t.is_empty()).map(str::to_string)
}

fn emit_line(app: &AppHandle) -> impl FnMut(&str) + '_ {
    move |line| {
        let _ = app.emit("ops-line", line.to_string());
    }
}

#[tauri::command(async)]
pub fn eac_setup(app: AppHandle, loader: String) -> Result<(), String> {
    if !valid_loader(&loader) {
        return Err(format!("Unknown boot loader: {loader}"));
    }
    privileged::run_as_root(&[Op::EacSetup { loader }], emit_line(&app))
}

#[tauri::command(async)]
pub fn eac_boot(app: AppHandle) -> Result<(), String> {
    privileged::run_as_root(&[Op::EacBoot], emit_line(&app))
}

#[tauri::command(async)]
pub fn eac_remove(app: AppHandle) -> Result<(), String> {
    privileged::run_as_root(&[Op::EacRemove], emit_line(&app))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn the_active_loader_wins() {
        assert_eq!(pick_loader(&ids(&["grub", "*systemd-boot"]), false), "systemd-boot");
    }

    #[test]
    fn a_single_loader_behind_shim_is_the_answer() {
        assert_eq!(pick_loader(&ids(&["systemd-boot"]), false), "systemd-boot");
    }

    #[test]
    fn nothing_readable_or_several_loaders_is_unknown() {
        assert_eq!(pick_loader(&ids(&[]), false), "unknown");
        assert_eq!(pick_loader(&ids(&["grub", "limine"]), false), "unknown");
    }

    #[test]
    fn the_reason_of_the_script_is_kept() {
        assert_eq!(error_text("ERROR: no se pudo reinstalar shim-signed").as_deref(), Some("no se pudo reinstalar shim-signed"));
        assert_eq!(error_text("AVISO: algo"), None);
        assert_eq!(error_text("ERROR:   "), None);
    }

    #[test]
    fn limine_soplos_tells_limine_when_nothing_is_found() {
        assert_eq!(pick_loader(&ids(&[]), true), "limine");
    }
}
