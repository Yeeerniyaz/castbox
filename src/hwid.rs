use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use hbb_common::config::Config;
use hbb_common::log;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const CHECK_ENDPOINTS: &[&str] = &[
    "https://dekmir.com/api/device/check",
    "http://relay.dekmir.com:21114/api/device/check",
];

const TARGET_CHECK_ENDPOINTS: &[&str] = &[
    "https://dekmir.com/api/device/check_target",
    "http://relay.dekmir.com:21114/api/device/check_target",
];

const SESSION_CLOSE_ENDPOINTS: &[&str] = &[
    "https://dekmir.com/api/device/session_close",
    "http://relay.dekmir.com:21114/api/device/session_close",
];

fn is_loopback_target_addr(target_id: &str) -> bool {
    let s = target_id.trim().to_ascii_lowercase();
    if matches!(s.as_str(), "127.0.0.1" | "localhost" | "::1" | "[::1]") {
        return true;
    }
    for prefix in ["127.0.0.1:", "localhost:", "[::1]:"] {
        if let Some(port) = s.strip_prefix(prefix) {
            return !port.is_empty() && port.chars().all(|c| c.is_ascii_digit());
        }
    }
    false
}

fn is_mobile_platform() -> bool {
    cfg!(any(target_os = "android", target_os = "ios"))
}

fn current_platform_name() -> &'static str {
    std::env::consts::OS
}

static STARTUP_CHECKED: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct HardwareInfo {
    pub hwid: String,
    pub motherboard: String,
    pub board_serial: String,
    pub smbios_uuid: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct LocalBanCache {
    banned: bool,
    permanent: bool,
    banned_until: Option<String>,
    reason: String,
    #[serde(default)]
    dialog_title: Option<String>,
    #[serde(default)]
    dialog_message: Option<String>,
}

lazy_static::lazy_static! {
    static ref CACHED_HWINFO: HardwareInfo = collect_hardware_info();
    static ref LAST_ACCESS_STATUS: Mutex<Option<Value>> = Mutex::new(None);
    static ref ACTIVE_TARGET_ID: Mutex<Option<String>> = Mutex::new(None);
    static ref LAST_VERIFIED_PEER: Mutex<Option<(String, std::time::Instant)>> = Mutex::new(None);
    static ref LOOPBACK_PEER_MAP: Mutex<HashMap<String, String>> = Mutex::new(HashMap::new());
}

pub fn set_active_target_id(target_id: Option<String>) {
    let cleaned = target_id
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .map(|s| {
            LOOPBACK_PEER_MAP
                .lock()
                .ok()
                .and_then(|m| m.get(&s).cloned())
                .unwrap_or(s)
        });
    if let Ok(mut guard) = ACTIVE_TARGET_ID.lock() {
        *guard = cleaned;
    }
}

pub fn get_active_target_id() -> Option<String> {
    ACTIVE_TARGET_ID
        .lock()
        .ok()
        .and_then(|g| g.clone())
}

fn enrich_and_store_access_status(val: &Value) {
    let hw = get_hardware_info();
    let id = Config::get_id();
    let now_ts = chrono::Utc::now().timestamp();
    let mut obj = match val.as_object() {
        Some(m) => m.clone(),
        None => serde_json::Map::new(),
    };
    obj.entry("hwid").or_insert_with(|| json!(hw.hwid));
    if obj.get("hwid").and_then(|v| v.as_str()).unwrap_or("").is_empty() {
        obj.insert("hwid".to_string(), json!(hw.hwid));
    }
    obj.insert("id".to_string(), json!(id));
    obj.insert("is_mobile".to_string(), json!(is_mobile_platform()));
    obj.insert("fetched_at_ts".to_string(), json!(now_ts));
    obj.entry("contact_telegram")
        .or_insert_with(|| json!("@yeeeerniyaz"));
    obj.entry("contact_phone")
        .or_insert_with(|| json!("+7 706 606 63 23"));
    obj.entry("contact_whatsapp")
        .or_insert_with(|| json!("https://wa.me/77066066323"));
    obj.entry("contact_site")
        .or_insert_with(|| json!("https://dekmir.com"));
    if let Ok(mut guard) = LAST_ACCESS_STATUS.lock() {
        *guard = Some(Value::Object(obj));
    }
}

pub fn get_access_status_json(force_refresh: bool) -> String {
    if force_refresh || LAST_ACCESS_STATUS.lock().ok().and_then(|g| g.clone()).is_none() {
        let payload = build_device_payload(false, None);
        if let Some(val) = post_json_blocking(CHECK_ENDPOINTS, payload) {
            enrich_and_store_access_status(&val);
        }
    }
    if let Ok(guard) = LAST_ACCESS_STATUS.lock() {
        if let Some(ref val) = *guard {
            return serde_json::to_string(val).unwrap_or_else(|_| "{}".to_string());
        }
    }
    // Offline fallback
    let hw = get_hardware_info();
    let id = Config::get_id();
    if !is_mobile_platform() {
        if let Some(c) = load_active_ban_cache() {
            let fallback = json!({
                "banned": true,
                "access_mode": "banned",
                "reason": c.reason,
                "banned_until": c.banned_until,
                "permanent": c.permanent,
                "is_mobile": false,
                "hwid": hw.hwid,
                "id": id,
                "fetched_at_ts": chrono::Utc::now().timestamp(),
                "contact_telegram": "@yeeeerniyaz",
                "contact_phone": "+7 706 606 63 23",
                "contact_whatsapp": "https://wa.me/77066066323",
                "contact_site": "https://dekmir.com"
            });
            return fallback.to_string();
        }
    }
    json!({
        "banned": false,
        "access_mode": if is_mobile_platform() { "unlimited" } else { "unknown" },
        "is_mobile": is_mobile_platform(),
        "hwid": hw.hwid,
        "id": id,
        "fetched_at_ts": chrono::Utc::now().timestamp(),
        "contact_telegram": "@yeeeerniyaz",
        "contact_phone": "+7 706 606 63 23",
        "contact_whatsapp": "https://wa.me/77066066323",
        "contact_site": "https://dekmir.com"
    })
    .to_string()
}

static MOBILE_HWINFO_OVERRIDE: Mutex<Option<HardwareInfo>> = Mutex::new(None);

pub fn set_mobile_device_id(raw_id: &str) {
    let trimmed = raw_id.trim();
    if trimmed.len() < 6 {
        return;
    }
    let platform = std::env::consts::OS;
    let hwid = sha256_hex_prefix("DEV", &format!("{}|{}", platform, trimmed));
    let info = HardwareInfo {
        hwid,
        motherboard: format!("{} Device", platform),
        board_serial: String::new(),
        smbios_uuid: trimmed.to_string(),
    };
    if let Ok(mut guard) = MOBILE_HWINFO_OVERRIDE.lock() {
        *guard = Some(info);
    }
}

pub fn get_hardware_info() -> HardwareInfo {
    if let Ok(guard) = MOBILE_HWINFO_OVERRIDE.lock() {
        if let Some(ref info) = *guard {
            return info.clone();
        }
    }
    CACHED_HWINFO.clone()
}

#[allow(dead_code)]
fn is_generic_hw_value(s: &str) -> bool {
    let t = s.trim();
    if t.is_empty() || t.len() < 3 {
        return true;
    }
    let lower = t.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "default string"
            | "to be filled by o.e.m."
            | "to be filled by oem"
            | "system serial number"
            | "system product name"
            | "system manufacturer"
            | "baseboard serial number"
            | "none"
            | "n/a"
            | "not specified"
            | "not applicable"
            | "unknown"
            | "00000000"
            | "123456789"
            | "00000000-0000-0000-0000-000000000000"
            | "ffffffff-ffff-ffff-ffff-ffffffffffff"
    ) || t.chars().all(|c| c == '0' || c == 'f' || c == 'F' || c == '-' || c == ' ')
}

fn sha256_hex_prefix(prefix: &str, seed: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(seed.as_bytes());
    let digest = hasher.finalize();
    let hex_str = hex::encode(digest).to_ascii_uppercase();
    format!("{}-{}", prefix, &hex_str[..24])
}

#[cfg(target_os = "windows")]
mod win_smbios {
    use super::*;

    const RSMB_SIG: u32 = 0x5253_4D42; // 'RSMB'

    #[link(name = "kernel32")]
    extern "system" {
        fn GetSystemFirmwareTable(
            firmware_table_provider_signature: u32,
            firmware_table_id: u32,
            p_firmware_table_buffer: *mut u8,
            buffer_size: u32,
        ) -> u32;
    }

    fn get_smbios_string(strings: &[u8], idx: u8) -> String {
        if idx == 0 {
            return String::new();
        }
        let mut cur: u8 = 1;
        let mut start = 0usize;
        for i in 0..strings.len() {
            if strings[i] == 0 {
                if cur == idx {
                    return String::from_utf8_lossy(&strings[start..i]).trim().to_string();
                }
                cur = cur.saturating_add(1);
                start = i + 1;
                if start < strings.len() && strings[start] == 0 {
                    break;
                }
            }
        }
        String::new()
    }

    fn format_smbios_uuid(b: &[u8]) -> String {
        if b.len() < 16 {
            return String::new();
        }
        if b.iter().all(|&x| x == 0x00) || b.iter().all(|&x| x == 0xFF) {
            return String::new();
        }
        format!(
            "{:02X}{:02X}{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}",
            b[3], b[2], b[1], b[0],
            b[5], b[4],
            b[7], b[6],
            b[8], b[9],
            b[10], b[11], b[12], b[13], b[14], b[15]
        )
    }

    pub fn read_smbios() -> (String, String, String, String) {
        let mut sys_uuid = String::new();
        let mut mb_vendor = String::new();
        let mut mb_product = String::new();
        let mut mb_serial = String::new();

        unsafe {
            let size = GetSystemFirmwareTable(RSMB_SIG, 0, std::ptr::null_mut(), 0);
            if size > 8 && size < 4 * 1024 * 1024 {
                let mut buf = vec![0u8; size as usize];
                let written = GetSystemFirmwareTable(RSMB_SIG, 0, buf.as_mut_ptr(), size);
                if written >= 8 {
                    let table = &buf[8..written as usize];
                    let mut pos = 0usize;
                    while pos + 4 <= table.len() {
                        let stype = table[pos];
                        let slen = table[pos + 1] as usize;
                        if slen < 4 || pos + slen > table.len() {
                            break;
                        }
                        let struct_data = &table[pos..pos + slen];
                        let str_start = pos + slen;
                        let mut str_end = str_start;
                        while str_end + 1 < table.len() {
                            if table[str_end] == 0 && table[str_end + 1] == 0 {
                                str_end += 2;
                                break;
                            }
                            str_end += 1;
                        }
                        if str_end == str_start {
                            break;
                        }
                        let strings_area = &table[str_start..str_end.min(table.len())];

                        if stype == 1 && slen >= 24 && sys_uuid.is_empty() {
                            let u = format_smbios_uuid(&struct_data[8..24]);
                            if !is_generic_hw_value(&u) {
                                sys_uuid = u;
                            }
                        } else if stype == 2 && slen >= 8 {
                            let v = get_smbios_string(strings_area, struct_data[4]);
                            let p = get_smbios_string(strings_area, struct_data[5]);
                            let s = get_smbios_string(strings_area, struct_data[7]);
                            if mb_vendor.is_empty() && !is_generic_hw_value(&v) {
                                mb_vendor = v;
                            }
                            if mb_product.is_empty() && !is_generic_hw_value(&p) {
                                mb_product = p;
                            }
                            if mb_serial.is_empty() && !is_generic_hw_value(&s) {
                                mb_serial = s;
                            }
                        } else if stype == 127 {
                            break;
                        }
                        pos = str_end;
                    }
                }
            }
        }

        // Fallback via Registry for motherboard name if SMBIOS strings were generic
        if mb_vendor.is_empty() || mb_product.is_empty() {
            use winreg::enums::HKEY_LOCAL_MACHINE;
            use winreg::RegKey;
            let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
            if let Ok(bios) = hklm.open_subkey("HARDWARE\\DESCRIPTION\\System\\BIOS") {
                if mb_vendor.is_empty() {
                    if let Ok(v) = bios.get_value::<String, _>("BaseBoardManufacturer") {
                        if !is_generic_hw_value(&v) {
                            mb_vendor = v.trim().to_string();
                        }
                    }
                }
                if mb_product.is_empty() {
                    if let Ok(p) = bios.get_value::<String, _>("BaseBoardProduct") {
                        if !is_generic_hw_value(&p) {
                            mb_product = p.trim().to_string();
                        }
                    }
                }
            }
        }

        (sys_uuid, mb_vendor, mb_product, mb_serial)
    }

    pub fn read_machine_guid() -> String {
        use winreg::enums::HKEY_LOCAL_MACHINE;
        use winreg::RegKey;
        let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
        if let Ok(crypto) = hklm.open_subkey("SOFTWARE\\Microsoft\\Cryptography") {
            if let Ok(g) = crypto.get_value::<String, _>("MachineGuid") {
                return g.trim().to_string();
            }
        }
        String::new()
    }
}

#[cfg(target_os = "windows")]
fn collect_hardware_info() -> HardwareInfo {
    let (smbios_uuid, vendor, product, board_serial) = win_smbios::read_smbios();
    let motherboard = match (vendor.is_empty(), product.is_empty()) {
        (false, false) => format!("{} {}", vendor, product),
        (false, true) => vendor.clone(),
        (true, false) => product.clone(),
        (true, true) => "Windows Motherboard".to_string(),
    };

    let mut seed_parts: Vec<String> = Vec::new();
    if !smbios_uuid.is_empty() {
        seed_parts.push(format!("UUID:{}", smbios_uuid.to_ascii_uppercase()));
    }
    if !board_serial.is_empty() {
        seed_parts.push(format!("SN:{}", board_serial.to_ascii_uppercase()));
    }
    if !vendor.is_empty() || !product.is_empty() {
        seed_parts.push(format!("MB:{}|{}", vendor.to_ascii_uppercase(), product.to_ascii_uppercase()));
    }
    if seed_parts.is_empty() {
        let mguid = win_smbios::read_machine_guid();
        if !mguid.is_empty() {
            seed_parts.push(format!("MGUID:{}", mguid.to_ascii_uppercase()));
        } else {
            seed_parts.push(format!("RUSTDESK:{}", hex::encode(hbb_common::get_uuid())));
        }
    }

    let hwid = sha256_hex_prefix("MB", &seed_parts.join("|"));
    HardwareInfo {
        hwid,
        motherboard,
        board_serial,
        smbios_uuid,
    }
}

#[cfg(target_os = "linux")]
fn collect_hardware_info() -> HardwareInfo {
    let read_trim = |p: &str| -> String {
        fs::read_to_string(p)
            .map(|s| s.trim().to_string())
            .unwrap_or_default()
    };

    let vendor = read_trim("/sys/class/dmi/id/board_vendor");
    let product = read_trim("/sys/class/dmi/id/board_name");
    let raw_serial = read_trim("/sys/class/dmi/id/board_serial");
    let raw_uuid = read_trim("/sys/class/dmi/id/product_uuid");
    let machine_id = read_trim("/etc/machine-id");

    let board_serial = if is_generic_hw_value(&raw_serial) { String::new() } else { raw_serial };
    let smbios_uuid = if is_generic_hw_value(&raw_uuid) { String::new() } else { raw_uuid };
    let v_clean = if is_generic_hw_value(&vendor) { String::new() } else { vendor };
    let p_clean = if is_generic_hw_value(&product) { String::new() } else { product };

    let motherboard = match (v_clean.is_empty(), p_clean.is_empty()) {
        (false, false) => format!("{} {}", v_clean, p_clean),
        (false, true) => v_clean.clone(),
        (true, false) => p_clean.clone(),
        (true, true) => "Linux Motherboard".to_string(),
    };

    // If root service cached the DMI HWID in /tmp/.castbox_mb_hwid, non-root UI can reuse the exact same HWID
    let shared_cache = PathBuf::from("/tmp/.castbox_mb_hwid");
    let mut seed_parts: Vec<String> = Vec::new();
    if !smbios_uuid.is_empty() {
        seed_parts.push(format!("UUID:{}", smbios_uuid.to_ascii_uppercase()));
    }
    if !board_serial.is_empty() {
        seed_parts.push(format!("SN:{}", board_serial.to_ascii_uppercase()));
    }
    if !v_clean.is_empty() || !p_clean.is_empty() {
        seed_parts.push(format!("MB:{}|{}", v_clean.to_ascii_uppercase(), p_clean.to_ascii_uppercase()));
    }

    let hwid = if !smbios_uuid.is_empty() || !board_serial.is_empty() {
        let computed = sha256_hex_prefix("MB", &seed_parts.join("|"));
        let _ = fs::write(&shared_cache, &computed);
        computed
    } else if let Ok(cached) = fs::read_to_string(&shared_cache) {
        let c = cached.trim().to_string();
        if c.starts_with("MB-") && c.len() == 27 {
            c
        } else {
            if !machine_id.is_empty() {
                seed_parts.push(format!("MID:{}", machine_id.to_ascii_uppercase()));
            } else {
                seed_parts.push(format!("RUSTDESK:{}", hex::encode(hbb_common::get_uuid())));
            }
            sha256_hex_prefix("MB", &seed_parts.join("|"))
        }
    } else {
        if !machine_id.is_empty() {
            seed_parts.push(format!("MID:{}", machine_id.to_ascii_uppercase()));
        } else {
            seed_parts.push(format!("RUSTDESK:{}", hex::encode(hbb_common::get_uuid())));
        }
        sha256_hex_prefix("MB", &seed_parts.join("|"))
    };

    HardwareInfo {
        hwid,
        motherboard,
        board_serial,
        smbios_uuid,
    }
}

#[cfg(not(any(target_os = "windows", target_os = "linux")))]
fn collect_hardware_info() -> HardwareInfo {
    let raw_uuid = hex::encode(hbb_common::get_uuid());
    let platform = std::env::consts::OS;
    let hwid = sha256_hex_prefix("DEV", &format!("{}|{}", platform, raw_uuid));
    HardwareInfo {
        hwid,
        motherboard: format!("{} Device", platform),
        board_serial: String::new(),
        smbios_uuid: raw_uuid,
    }
}

fn ban_cache_paths() -> Vec<PathBuf> {
    let mut paths = Vec::new();
    #[cfg(target_os = "windows")]
    {
        if let Ok(pd) = std::env::var("ProgramData") {
            paths.push(PathBuf::from(pd).join("Castbox").join(".cbx_state"));
        }
        if let Ok(la) = std::env::var("LOCALAPPDATA") {
            paths.push(PathBuf::from(la).join("Castbox").join(".cbx_state"));
        }
    }
    #[cfg(target_os = "linux")]
    {
        paths.push(PathBuf::from("/var/lib/castbox/.cbx_state"));
        if let Ok(home) = std::env::var("HOME") {
            paths.push(PathBuf::from(home).join(".config/castbox/.cbx_state"));
        }
    }
    paths.push(Config::path(".cbx_state"));
    paths
}

fn save_ban_cache(cache: &LocalBanCache) {
    if let Ok(data) = serde_json::to_string(cache) {
        for p in ban_cache_paths() {
            if let Some(parent) = p.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let _ = fs::write(&p, &data);
        }
    }
}

pub fn clear_ban_cache() {
    for p in ban_cache_paths() {
        let _ = fs::remove_file(&p);
    }
}

fn load_active_ban_cache() -> Option<LocalBanCache> {
    let now = chrono::Utc::now();
    for p in ban_cache_paths() {
        if let Ok(raw) = fs::read_to_string(&p) {
            if let Ok(c) = serde_json::from_str::<LocalBanCache>(&raw) {
                if !c.banned {
                    continue;
                }
                if c.permanent || c.banned_until.is_none() {
                    return Some(c);
                }
                if let Some(ref until_str) = c.banned_until {
                    if let Ok(dt) = chrono::DateTime::parse_from_rfc3339(until_str) {
                        if dt.with_timezone(&chrono::Utc) > now {
                            return Some(c);
                        }
                    }
                }
            }
        }
    }
    None
}

fn is_background_or_service_process() -> bool {
    std::env::args().any(|a| {
        matches!(
            a.as_str(),
            "--service" | "--server" | "--tray" | "--cm" | "--cm-no-ui"
        )
    })
}

fn should_skip_startup_check() -> bool {
    std::env::args().any(|a| {
        matches!(
            a.as_str(),
            "--version"
                | "-v"
                | "--help"
                | "-h"
                | "--get-id"
                | "--install-service"
                | "--uninstall-service"
                | "--install"
                | "--uninstall"
                | "--remove"
        )
    })
}

#[allow(dead_code)]
fn should_show_service_popup_now() -> bool {
    false
}

#[cfg(target_os = "windows")]
fn show_dialog_windows(title: &str, msg: &str, is_error: bool) {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;

    // MB_OK (0x0) | MB_TOPMOST (0x40000) | (MB_ICONERROR 0x10 or MB_ICONINFORMATION 0x40)
    let style: u32 = if is_error { 0x0004_0010 } else { 0x0004_0040 };

    if is_background_or_service_process() {
        if !is_error || !should_show_service_popup_now() {
            return;
        }
        #[link(name = "kernel32")]
        extern "system" {
            fn WTSGetActiveConsoleSessionId() -> u32;
        }
        #[link(name = "wtsapi32")]
        extern "system" {
            fn WTSSendMessageW(
                h_server: *mut std::ffi::c_void,
                session_id: u32,
                p_title: *const u16,
                title_length: u32,
                p_message: *const u16,
                message_length: u32,
                style: u32,
                timeout: u32,
                p_response: *mut u32,
                b_wait: i32,
            ) -> i32;
        }
        let sid = unsafe { WTSGetActiveConsoleSessionId() };
        if sid != 0xFFFF_FFFF {
            let t_wide: Vec<u16> = OsStr::new(title).encode_wide().collect();
            let b_wide: Vec<u16> = OsStr::new(msg).encode_wide().collect();
            let mut resp: u32 = 0;
            unsafe {
                WTSSendMessageW(
                    std::ptr::null_mut(),
                    sid,
                    t_wide.as_ptr(),
                    (t_wide.len() * 2) as u32,
                    b_wide.as_ptr(),
                    (b_wide.len() * 2) as u32,
                    style,
                    60,
                    &mut resp,
                    0,
                );
            }
        }
        return;
    }

    #[link(name = "user32")]
    extern "system" {
        fn MessageBoxW(
            hwnd: *mut std::ffi::c_void,
            text: *const u16,
            caption: *const u16,
            utype: u32,
        ) -> i32;
    }

    let t_wide: Vec<u16> = OsStr::new(title)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let b_wide: Vec<u16> = OsStr::new(msg)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    unsafe {
        MessageBoxW(std::ptr::null_mut(), b_wide.as_ptr(), t_wide.as_ptr(), style);
    }
}

#[cfg(target_os = "linux")]
fn show_dialog_linux(title: &str, msg: &str, is_error: bool) {
    if is_background_or_service_process() {
        return;
    }
    if std::env::var_os("DISPLAY").is_none() && std::env::var_os("WAYLAND_DISPLAY").is_none() {
        return;
    }
    let zflag = if is_error { "--error" } else { "--info" };
    if std::process::Command::new("zenity")
        .args([zflag, "--title", title, "--text", msg, "--width=440"])
        .status()
        .is_ok()
    {
        return;
    }
    let kflag = if is_error { "--error" } else { "--msgbox" };
    if std::process::Command::new("kdialog")
        .args(["--title", title, kflag, msg])
        .status()
        .is_ok()
    {
        return;
    }
    let urg = if is_error { "critical" } else { "normal" };
    let _ = std::process::Command::new("notify-send")
        .args(["-u", urg, title, msg])
        .status();
}

fn tr_hwid(key: &str) -> String {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        crate::lang::translate(key.to_owned())
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        crate::lang::translate_locale(key.to_owned(), "")
    }
}

fn current_app_lang() -> String {
    let saved = hbb_common::config::LocalConfig::get_option("lang")
        .trim()
        .to_lowercase();
    if !saved.is_empty() {
        return if saved == "kz" { "kk".to_owned() } else { saved };
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let loc = sys_locale::get_locale().unwrap_or_default().to_lowercase();
        if loc.starts_with("kk") || loc.starts_with("kz") {
            return "kk".to_owned();
        }
        if loc.starts_with("en") {
            return "en".to_owned();
        }
    }
    "ru".to_owned()
}

fn build_ban_title_and_msg(
    reason: &str,
    banned_until: Option<&str>,
    permanent: bool,
    dialog_title: Option<&str>,
    dialog_message: Option<&str>,
) -> (String, String) {
    let hw = get_hardware_info();
    let default_title = tr_hwid("dekmir_ban_title");
    let title = dialog_title
        .filter(|s| !s.trim().is_empty())
        .map(|s| s.to_string())
        .unwrap_or(default_title);

    let fallback_msg = {
        let duration_line = if permanent || banned_until.is_none() {
            tr_hwid("dekmir_ban_duration_forever")
        } else {
            tr_hwid("dekmir_ban_duration_until").replace("{}", banned_until.unwrap_or_default())
        };
        format!(
            "{}\n\n{}: {}\n{}\n\n{}:\nTelegram: @yeeeerniyaz\nWhatsApp: +7 706 606 63 23\nhttps://dekmir.com\n\n{}: {}",
            tr_hwid("dekmir_ban_body_prefix"),
            tr_hwid("dekmir_ban_reason_label"),
            reason,
            duration_line,
            tr_hwid("dekmir_ban_contact_header"),
            tr_hwid("dekmir_ban_hwid_label"),
            hw.hwid
        )
    };
    let msg = dialog_message
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(&fallback_msg)
        .to_string();
    (title, msg)
}

fn is_desktop_service_installed() -> bool {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        crate::platform::is_installed()
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        false
    }
}

pub fn enforce_ban_and_exit(
    reason: &str,
    banned_until: Option<&str>,
    permanent: bool,
    dialog_title: Option<&str>,
    dialog_message: Option<&str>,
) {
    // Smartphones never get self-banned.
    if is_mobile_platform() {
        clear_ban_cache();
        return;
    }

    let (title, msg) =
        build_ban_title_and_msg(reason, banned_until, permanent, dialog_title, dialog_message);

    save_ban_cache(&LocalBanCache {
        banned: true,
        permanent,
        banned_until: banned_until.map(|s| s.to_string()),
        reason: reason.to_string(),
        dialog_title: Some(title.clone()),
        dialog_message: Some(msg.clone()),
    });

    log::error!("{} — {}", title, msg);
    eprintln!("{}\n{}", title, msg);

    // Keep background services (--service, --server, --tray, --cm) alive so incoming
    // connections TO this banned PC continue to work.
    if is_background_or_service_process() {
        return;
    }

    #[cfg(target_os = "windows")]
    show_dialog_windows(&title, &msg, true);
    #[cfg(target_os = "linux")]
    show_dialog_linux(&title, &msg, true);

    // If the OS service is installed, close the local UI so banned users cannot connect out
    // while incoming remote connections via the background service keep working.
}

fn build_device_payload(launch: bool, target_id: Option<&str>) -> Value {
    let hw = get_hardware_info();
    let id = Config::get_id();
    let uuid = crate::encode64(hbb_common::get_uuid());
    let hostname = crate::common::hostname();
    let username = crate::common::username();
    let os_info = format!("{} {}", std::env::consts::OS, std::env::consts::ARCH);

    let mut payload = json!({
        "hwid": hw.hwid,
        "motherboard": hw.motherboard,
        "board_serial": hw.board_serial,
        "smbios_uuid": hw.smbios_uuid,
        "id": id,
        "uuid": uuid,
        "hostname": hostname,
        "username": username,
        "os": os_info,
        "platform": current_platform_name(),
        "version": crate::VERSION,
        "lang": current_app_lang(),
        "launch": launch
    });
    if let Some(tid) = target_id {
        payload["target_id"] = json!(tid);
    }
    payload
}

fn post_json_blocking(endpoints: &'static [&'static str], payload: Value) -> Option<Value> {
    std::thread::spawn(move || {
        let client = reqwest::blocking::Client::builder()
            .timeout(Duration::from_secs(2))
            .connect_timeout(Duration::from_millis(1500))
            .build()
            .ok()?;
        for endpoint in endpoints {
            if let Ok(resp) = client.post(*endpoint).json(&payload).send() {
                if resp.status().is_success() {
                    if let Ok(val) = resp.json::<Value>() {
                        return Some(val);
                    }
                }
            }
        }
        None
    })
    .join()
    .ok()
    .flatten()
}

pub fn check_and_enforce_on_startup() {
    if should_skip_startup_check() {
        return;
    }
    if STARTUP_CHECKED.swap(true, Ordering::SeqCst) {
        return;
    }

    // Run startup registration/status sync asynchronously so the app always opens
    // immediately with zero blocking error popups; status is shown directly in the UI header.
    std::thread::spawn(|| {
        let payload = build_device_payload(true, None);
        let server_result = post_json_blocking(CHECK_ENDPOINTS, payload);

        if let Some(ref val) = server_result {
            enrich_and_store_access_status(val);
        }

        if is_mobile_platform() {
            clear_ban_cache();
            return;
        }

        if let Some(val) = server_result {
            let banned = val.get("banned").and_then(|v| v.as_bool()).unwrap_or(false);
            if banned {
                let default_reason = tr_hwid("dekmir_ban_default_reason");
                let reason = val
                    .get("reason")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string())
                    .unwrap_or(default_reason);
                let until = val.get("banned_until").and_then(|v| v.as_str()).map(|s| s.to_string());
                let permanent = val
                    .get("permanent")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(until.is_none());
                let d_title = val.get("dialog_title").and_then(|v| v.as_str()).map(|s| s.to_string());
                let d_msg = val.get("dialog_message").and_then(|v| v.as_str()).map(|s| s.to_string());
                save_ban_cache(&LocalBanCache {
                    banned: true,
                    permanent,
                    banned_until: until,
                    reason,
                    dialog_title: d_title,
                    dialog_message: d_msg,
                });
            } else {
                clear_ban_cache();
            }
        }
    });
}

/// Checks whether an outgoing connection from this device to `target_id` is allowed:
/// - Banned PCs cannot connect out (allowed PCs CAN connect even to banned PCs).
/// - Smartphones have no self-ban, but can ONLY connect to non-banned PCs.
pub fn check_outgoing_connection(target_id: &str) -> Result<(), String> {
    let clean_tid: String = target_id.chars().filter(|c| !c.is_whitespace()).collect();
    if clean_tid.is_empty() {
        return Ok(());
    }

    // If CastboxMesh just rewrote a freshly verified Castbox peer ID to 127.0.0.1:<port>,
    // map the loopback proxy address to that real peer ID instead of double-billing a 2nd slot.
    if is_loopback_target_addr(&clean_tid) {
        if let Ok(mut guard) = LAST_VERIFIED_PEER.lock() {
            if let Some((real_id, ts)) = guard.take() {
                if ts.elapsed() < Duration::from_secs(15) {
                    if let Ok(mut map) = LOOPBACK_PEER_MAP.lock() {
                        map.insert(clean_tid, real_id);
                    }
                    return Ok(());
                }
            }
        }
    }

    // Always verify outgoing connections against the server Control Plane so that
    // active licence status, revocations, and concurrent session limits are enforced.
    let payload = build_device_payload(false, Some(&clean_tid));
    let server_result = post_json_blocking(TARGET_CHECK_ENDPOINTS, payload);

    if let Some(val) = server_result {
        let allowed = val.get("allowed").and_then(|v| v.as_bool()).unwrap_or(true);
        if !allowed {
            let block_side = val.get("block_side").and_then(|v| v.as_str()).unwrap_or("");
            let default_title = tr_hwid("dekmir_ban_restricted_title");
            let title = val
                .get("dialog_title")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .map(|s| s.to_string())
                .unwrap_or(default_title);
            let default_reason = tr_hwid("dekmir_ban_outgoing_reason");
            let reason = val
                .get("reason")
                .and_then(|v| v.as_str())
                .unwrap_or(&default_reason);
            let msg = val
                .get("dialog_message")
                .and_then(|v| v.as_str())
                .filter(|s| !s.trim().is_empty())
                .unwrap_or(reason)
                .to_string();

            if !is_mobile_platform() && block_side == "source" {
                save_ban_cache(&LocalBanCache {
                    banned: true,
                    permanent: val.get("permanent").and_then(|v| v.as_bool()).unwrap_or(true),
                    banned_until: val
                        .get("banned_until")
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string()),
                    reason: reason.to_string(),
                    dialog_title: Some(title.clone()),
                    dialog_message: Some(msg.clone()),
                });
            }
            return Err(format!("CASTBOX_BLOCKED\n{}\n---CBX---\n{}", title, msg));
        } else if !is_mobile_platform() {
            clear_ban_cache();
        }
        if !is_loopback_target_addr(&clean_tid) {
            if let Ok(mut guard) = LAST_VERIFIED_PEER.lock() {
                *guard = Some((clean_tid, std::time::Instant::now()));
            }
        }
        return Ok(());
    }

    // Offline fallback on PC only
    if !is_mobile_platform() {
        if let Some(c) = load_active_ban_cache() {
            let (title, msg) = build_ban_title_and_msg(
                &c.reason,
                c.banned_until.as_deref(),
                c.permanent,
                c.dialog_title.as_deref(),
                c.dialog_message.as_deref(),
            );
            return Err(format!("CASTBOX_BLOCKED\n{}\n---CBX---\n{}", title, msg));
        }
    }
    Ok(())
}

pub fn handle_heartbeat_ban_response(rsp: &HashMap<&str, Value>) {
    if let Ok(v) = serde_json::to_value(rsp) {
        if v.get("access_mode").is_some() || v.get("banned").is_some() {
            enrich_and_store_access_status(&v);
        }
    }
    if is_mobile_platform() {
        clear_ban_cache();
        return;
    }
    match rsp.get("banned").and_then(|v| v.as_bool()) {
        Some(true) => {
            let default_reason = tr_hwid("dekmir_ban_default_reason");
            let reason = rsp
                .get("reason")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string())
                .unwrap_or(default_reason);
            let until = rsp.get("banned_until").and_then(|v| v.as_str()).map(|s| s.to_string());
            let permanent = rsp
                .get("permanent")
                .and_then(|v| v.as_bool())
                .unwrap_or(until.is_none());
            let d_title = rsp.get("dialog_title").and_then(|v| v.as_str()).map(|s| s.to_string());
            let d_msg = rsp.get("dialog_message").and_then(|v| v.as_str()).map(|s| s.to_string());
            save_ban_cache(&LocalBanCache {
                banned: true,
                permanent,
                banned_until: until,
                reason,
                dialog_title: d_title,
                dialog_message: d_msg,
            });
        }
        Some(false) => {
            clear_ban_cache();
        }
        None => {}
    }
}

pub fn notify_session_closed(target_id: Option<&str>) {
    let resolved_tid = target_id
        .map(|s| s.chars().filter(|c| !c.is_whitespace()).collect::<String>())
        .filter(|s| !s.is_empty())
        .map(|s| {
            LOOPBACK_PEER_MAP
                .lock()
                .ok()
                .and_then(|mut m| m.remove(&s))
                .unwrap_or(s)
        });
    if resolved_tid.is_none() {
        if let Ok(mut m) = LOOPBACK_PEER_MAP.lock() {
            m.clear();
        }
    }
    std::thread::spawn(move || {
        let payload = build_device_payload(false, resolved_tid.as_deref());
        let _ = post_json_blocking(SESSION_CLOSE_ENDPOINTS, payload);
    });
}
