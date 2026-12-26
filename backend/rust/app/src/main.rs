//! Puerta de entrada de Brida en Rust: `brida <orden> [argumentos…]`.
//!
//! La generó `rust-anything app front-door`. Responde en Rust las órdenes que tiene
//! (`units::dispatch`, que reescribe `rust-anything app wire`) y deriva el resto al CLI original de
//! `backend/bin` mediante `original`. `cli` y `units` se regeneran; `original` es nuestro desde el
//! andamiaje, salvo su módulo `journal`, que debe seguir igual al de rust-anything.

mod agentes;
#[expect(
    unreachable_pub,
    clippy::too_many_lines,
    reason = "código generado por rust-anything; se reescribe en cada wire"
)]
mod cli;
#[expect(
    unreachable_pub,
    clippy::format_push_string,
    clippy::as_conversions,
    clippy::cast_sign_loss,
    clippy::cast_possible_truncation,
    clippy::single_match_else,
    clippy::print_stderr,
    reason = "andamiaje de rust-anything; el diario de derivaciones debe coincidir con su lector"
)]
mod original;
mod reenvio;
#[expect(
    unreachable_pub,
    reason = "código generado por rust-anything; se reescribe en cada wire"
)]
mod units;

use std::ffi::OsString;
use std::process::ExitCode;

/// Lo que ve quien lanza `brida` sin ninguna orden: la puerta no tiene nada que hacer sola.
const USO: &str = "uso: brida <orden> [argumentos…]
La puerta de las órdenes de Brida (modelos-control, mcode-servidor y las demás de backend/bin):
responde en Rust las que tiene y pasa el resto a su versión en Python.
Normalmente la lanzan esas órdenes; no hace falta llamarla a mano.
";

fn main() -> ExitCode {
    original::report_fallbacks();
    let argv: Vec<OsString> = std::env::args_os().collect();
    // Sin orden no hay nada que derivar: el lanzador del original respondería con su nombre interno.
    if argv.len() < 2 {
        use std::io::Write as _;
        let _ = std::io::stderr().lock().write_all(USO.as_bytes());
        return ExitCode::from(2);
    }
    if argv[1] == agentes::ORDEN {
        return agentes::ejecutar(&argv[2..]);
    }
    if std::env::var_os("RUST_ANYTHING_MODE").is_none_or(|mode| mode != "old")
        && let Ok(matches) = cli::command().try_get_matches_from(&argv)
    {
        let (command, sub) = matches.subcommand().unwrap_or((cli::ROOT, &matches));
        if let Some(code) = units::dispatch(command, sub) {
            return code;
        }
    }
    original::run(&argv[1..])
}
