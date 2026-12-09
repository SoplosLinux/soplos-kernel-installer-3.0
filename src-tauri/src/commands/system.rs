use serde::Serialize;

/// The release string of the kernel that is running now, e.g. "7.3.1-soplos-bore-ntsync-v4".
#[tauri::command]
pub fn get_running_kernel() -> Result<String, String> {
    std::fs::read_to_string("/proc/sys/kernel/osrelease")
        .map(|s| s.trim().to_string())
        .map_err(|e| format!("cannot read the running kernel: {e}"))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EnvironmentInfo {
    pub desktop_environment: String,
    pub display_protocol: String,
}

pub fn desktop_environment() -> String {
    let current_desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default().to_lowercase();
    if current_desktop.contains("gnome") {
        "gnome"
    } else if current_desktop.contains("kde") || current_desktop.contains("plasma") {
        "kde"
    } else if current_desktop.contains("xfce") {
        "xfce"
    } else if std::env::var("GNOME_DESKTOP_SESSION_ID").is_ok() {
        "gnome"
    } else if std::env::var("KDE_SESSION_VERSION").is_ok() {
        "kde"
    } else if std::env::var("XFCE_PANEL_MIGRATE_DEFAULT").is_ok() {
        "xfce"
    } else {
        "unknown"
    }
    .to_string()
}

pub fn display_protocol() -> String {
    let session_type = std::env::var("XDG_SESSION_TYPE").unwrap_or_default().to_lowercase();
    if session_type == "wayland" {
        "wayland"
    } else if session_type == "x11" || std::env::var("DISPLAY").is_ok() {
        "x11"
    } else {
        "unknown"
    }
    .to_string()
}

#[tauri::command]
pub fn get_environment_info() -> EnvironmentInfo {
    EnvironmentInfo {
        desktop_environment: desktop_environment(),
        display_protocol: display_protocol(),
    }
}
