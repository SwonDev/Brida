//! API local unificada (`unificada`): servidor HTTP compatible con `OpenAI` (Chat/Completions/
//! Embeddings/Responses/Models), Anthropic Messages y Ollama (`/api/*`) delante de `mcode-servidor`.

mod http;
mod metricas;
mod servidor;
mod sse;
mod traduccion;

use std::io::Write as _;
use std::process::ExitCode;

use crate::Fila;
use crate::argparse::{Analizador, Opcion, Tipo, parsear_entero_py, parsear_flotante_py};
use crate::unificada::http::{ErrorConfig, analizar_host};
use crate::unificada::servidor::{
    ConfigServidor, DEFAULT_INACTIVIDAD_MIN, DEFAULT_MAX_CONEXIONES, DEFAULT_PUERTO,
    DEFAULT_TIMEOUT, SIN_CLAVE_EN_RED, ServidorUnificada, leer_token_keychain, validar_token,
};

/// Filas de la tabla de `brida-ordenes` para `unificada`.
pub(crate) const FILAS: &[Fila] = &[("unificada", None, ejecutar)];

const ANALIZADOR: Analizador = Analizador {
    programa: "unificada",
    descripcion: "API local unificada (OpenAI / Anthropic / Ollama) delante del gateway mcode-servidor. Se lanza bajo demanda y se cierra tras --inactividad minutos sin peticiones. El token se pasa solo por UNIFICADA_TOKEN o Keychain (--keychain-servicio), nunca por argv.",
    opciones: &[
        Opcion {
            nombre: "--host",
            ayuda: "host a escuchar (solo loopback: 127.0.0.1, localhost, ::1)",
            tipo: Tipo::Valor(&[]),
        },
        Opcion {
            nombre: "--puerto",
            ayuda: "puerto (por defecto 8920)",
            tipo: Tipo::Entero,
        },
        Opcion {
            nombre: "--gestor",
            ayuda: "gateway mcode-servidor, obligatorio: su URL base (p. ej. http://127.0.0.1:8790) o su nombre (p. ej. mcode)",
            tipo: Tipo::ValorRequerido,
        },
        Opcion {
            nombre: "--inactividad",
            ayuda: "minutos sin peticiones antes de cerrarse (por defecto 10; 0 desactiva)",
            tipo: Tipo::Flotante,
        },
        Opcion {
            nombre: "--keychain-servicio",
            ayuda: "nombre de servicio en el llavero de macOS para leer el token Bearer",
            tipo: Tipo::Valor(&[]),
        },
        Opcion {
            nombre: "--timeout",
            ayuda: "timeout de socket/lectura en segundos (por defecto 30.0)",
            tipo: Tipo::Flotante,
        },
        Opcion {
            nombre: "--max-conexiones",
            ayuda: "máximo de conexiones concurrentes (por defecto 64)",
            tipo: Tipo::Entero,
        },
        Opcion {
            nombre: "--red",
            ayuda: "atiende a los equipos de la red local; exige una clave en UNIFICADA_TOKEN",
            tipo: Tipo::Bandera,
        },
    ],
};

fn resolver_token(keychain_servicio: Option<&str>) -> Result<Option<String>, ErrorConfig> {
    if let Ok(valor) = std::env::var("UNIFICADA_TOKEN") {
        return validar_token(Some(&valor));
    }
    let servicio_env = std::env::var("UNIFICADA_KEYCHAIN_SERVICIO").ok();
    let servicio = keychain_servicio
        .filter(|s| !s.is_empty())
        .or_else(|| servicio_env.as_deref().filter(|s| !s.is_empty()));
    if let Some(s) = servicio {
        return leer_token_keychain(s).map(Some);
    }
    Ok(None)
}

/// Formatea un real con el formato `{x:g}` de Python (sin ceros finales innecesarios).
fn formato_g(valor: f64) -> String {
    if valor == 0.0 {
        return "0".to_owned();
    }
    let abs = valor.abs();
    if !(1e-4..1e6).contains(&abs) {
        let s = format!("{valor:.5e}");
        if let Some((mantisa, exp)) = s.split_once('e') {
            let m = mantisa.trim_end_matches('0').trim_end_matches('.');
            let exp_i: i32 = exp.parse().unwrap_or(0);
            let signo = if exp_i < 0 { '-' } else { '+' };
            return format!("{m}e{signo}{:02}", exp_i.unsigned_abs());
        }
        return s;
    }
    let s = format!("{valor:.6}");
    if s.contains('.') {
        s.trim_end_matches('0').trim_end_matches('.').to_owned()
    } else {
        s
    }
}

fn ejecutar(args: &[String]) -> ExitCode {
    let analisis = match ANALIZADOR.analiza(args) {
        Ok(a) => a,
        Err(codigo) => return codigo,
    };
    let host_raw = analisis.valor("--host").unwrap_or("127.0.0.1");
    let puerto_i64: i64 = analisis
        .valor("--puerto")
        .and_then(parsear_entero_py)
        .unwrap_or(i64::from(DEFAULT_PUERTO));
    let gestor_url = analisis.valor("--gestor").unwrap_or("");
    let inactividad_min: f64 = analisis
        .valor("--inactividad")
        .and_then(parsear_flotante_py)
        .unwrap_or(DEFAULT_INACTIVIDAD_MIN);
    let keychain_servicio = analisis.valor("--keychain-servicio");
    let timeout: f64 = analisis
        .valor("--timeout")
        .and_then(parsear_flotante_py)
        .unwrap_or(DEFAULT_TIMEOUT);
    let max_conexiones_i64: i64 = analisis
        .valor("--max-conexiones")
        .and_then(parsear_entero_py)
        .unwrap_or(i64::try_from(DEFAULT_MAX_CONEXIONES).unwrap_or(64));

    let inicio = (|| -> Result<(ServidorUnificada, Option<String>), ErrorConfig> {
        let token = resolver_token(keychain_servicio)?;
        let host = analizar_host(host_raw)?;
        let en_red = analisis.bandera("--red");
        if en_red && std::env::var_os("UNIFICADA_TOKEN").is_none() {
            return Err(ErrorConfig(SIN_CLAVE_EN_RED.to_owned()));
        }
        let puerto = u16::try_from(puerto_i64).map_err(|_| {
            ErrorConfig(format!(
                "no se puede escuchar en {host}:{puerto_i64}: puerto fuera de rango"
            ))
        })?;
        if max_conexiones_i64 <= 0 {
            return Err(ErrorConfig("max_conexiones debe ser positivo".to_owned()));
        }
        let max_conexiones = usize::try_from(max_conexiones_i64)
            .map_err(|_| ErrorConfig("max_conexiones debe ser positivo".to_owned()))?;
        let cfg = ConfigServidor {
            host,
            puerto,
            gestor_url: gestor_url.to_owned(),
            token: token.clone(),
            timeout,
            max_conexiones,
            inactividad_min,
            nombre_en_red: en_red.then(|| std::env::var("UNIFICADA_NOMBRE").unwrap_or_default()),
            ..ConfigServidor::default()
        };
        let srv = ServidorUnificada::crear(&cfg)?;
        Ok((srv, token))
    })();

    let (servidor, token) = match inicio {
        Ok(par) => par,
        Err(err) => {
            let _ = writeln!(std::io::stderr(), "error: {err}");
            return ExitCode::from(2);
        }
    };

    let auth = if token.is_some() {
        "con token (entorno/Keychain)"
    } else {
        "sin token (solo loopback + Host/Origin/CSRF)"
    };
    let inact = if inactividad_min > 0.0 {
        format!("inactividad {} min", formato_g(inactividad_min))
    } else {
        "sin cierre por inactividad".to_owned()
    };
    let _ = writeln!(
        std::io::stdout(),
        "API unificada (OpenAI/Anthropic/Ollama) — {}:{} — {auth} — {inact} — gestor {gestor_url}",
        servidor.host(),
        servidor.puerto()
    );
    let _ = std::io::stdout().flush();

    servidor.servir();
    if servidor.cerrado_por_inactividad() {
        let _ = writeln!(std::io::stdout(), "cerrada por inactividad");
        let _ = std::io::stdout().flush();
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod pruebas;
