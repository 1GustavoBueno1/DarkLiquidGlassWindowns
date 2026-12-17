mod experiments;

use experiments::{acrylic, glass_lab};

// Learn more about Tauri commands at https://tauri.app/develop/calling-rust/
#[tauri::command]
fn greet(name: &str) -> String {
    format!("Hello, {}! You've been greeted from Rust!", name)
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            // PoC 2.1.2/2.1.3: a janela experimental só existe com `--glass-lab`
            // ou `--glass-lab-acrylic`. Uma falha nela não deve impedir a
            // janela principal de funcionar.
            let mode = glass_lab::mode(
                std::env::args_os().collect::<Vec<_>>(),
                std::env::var_os(acrylic::ENV_VAR).as_deref(),
            );
            if mode != glass_lab::Mode::Closed
                && let Err(error) = glass_lab::open(app.handle(), mode == glass_lab::Mode::Acrylic)
            {
                eprintln!("[glass-lab] falha ao abrir a janela experimental: {error}");
            }
            Ok(())
        })
        .on_window_event(glass_lab::close_with_main)
        .invoke_handler(tauri::generate_handler![greet])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
