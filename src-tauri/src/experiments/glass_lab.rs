//! Etapa 2.1.2 — PoC de transparência nativa (EXPERIMENTAL).
//!
//! Este módulo apenas controla o ciclo de vida da janela `glass-lab`.
//! As propriedades da janela (transparência, dimensões, posição etc.) ficam
//! declaradas em `tauri.conf.json`, com `create: false`, para que o Tauri não a
//! abra automaticamente.
//!
//! Abertura: somente quando o executável recebe a flag `--glass-lab`.
//! Fechamento: nativo (Alt+F4) ou junto com a janela principal.
//! Nenhum comando IPC ou permissão de capability é necessário.

use std::error::Error;
use std::ffi::OsStr;

use tauri::{AppHandle, Manager, WebviewWindowBuilder, Window, WindowEvent};

/// Label da janela experimental, igual ao declarado em `tauri.conf.json`.
pub const LABEL: &str = "glass-lab";

/// Flag de linha de comando que habilita a janela experimental.
pub const CLI_FLAG: &str = "--glass-lab";

/// Label da janela principal, cujo encerramento também encerra a PoC.
const MAIN_LABEL: &str = "main";

/// Indica se a flag `--glass-lab` está presente nos argumentos.
///
/// O primeiro item (caminho do executável) é ignorado. Recebe `OsStr` em vez
/// de `String` porque `std::env::args()` entra em pânico com argumentos que não
/// são UTF-8 válidos; `args_os()` não.
pub fn is_requested<I, S>(args: I) -> bool
where
    I: IntoIterator<Item = S>,
    S: AsRef<OsStr>,
{
    args.into_iter()
        .skip(1)
        .any(|arg| arg.as_ref() == OsStr::new(CLI_FLAG))
}

/// Cria a janela `glass-lab` a partir da configuração declarada.
///
/// Como só é chamada uma vez, durante o `setup`, não existe caminho que crie
/// uma segunda instância. Se mesmo assim o label já existir, o Tauri retorna
/// erro em vez de duplicar a janela.
pub fn open(app: &AppHandle) -> Result<(), Box<dyn Error>> {
    let config = app
        .config()
        .app
        .windows
        .iter()
        .find(|window| window.label == LABEL)
        .ok_or("janela 'glass-lab' ausente em tauri.conf.json")?;

    WebviewWindowBuilder::from_config(app, config)?.build()?;
    Ok(())
}

/// Encerra a janela experimental quando a janela principal é destruída.
///
/// A `glass-lab` não aparece na barra de tarefas (`skipTaskbar`). Sem este
/// vínculo, fechar a janela principal manteria o processo vivo, com uma janela
/// difícil de localizar.
pub fn close_with_main(window: &Window, event: &WindowEvent) {
    if window.label() != MAIN_LABEL || !matches!(event, WindowEvent::Destroyed) {
        return;
    }

    let app = window.app_handle();
    let Some(lab) = app.get_webview_window(LABEL) else {
        return;
    };

    // `destroy` (em vez de `close`) não emite `CloseRequested`, portanto não
    // pode ser cancelado. Se falhar, encerramos o aplicativo para não deixar a
    // janela órfã.
    if let Err(error) = lab.destroy() {
        eprintln!("[glass-lab] falha ao destruir a janela experimental: {error}");
        app.exit(0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_flag_after_executable_path() {
        assert!(is_requested(["app.exe", "--glass-lab"]));
        assert!(is_requested(["app.exe", "--other", "--glass-lab"]));
    }

    #[test]
    fn ignores_missing_or_different_flag() {
        assert!(!is_requested(["app.exe"]));
        assert!(!is_requested(["app.exe", "--glass-lab=1"]));
        assert!(!is_requested(["app.exe", "--GLASS-LAB"]));
        assert!(!is_requested(Vec::<&str>::new()));
    }

    #[test]
    fn ignores_flag_in_executable_position() {
        assert!(!is_requested(["--glass-lab"]));
    }
}
