//! `brida agentes cuentas …` y `brida agentes aviso …`: los programas con los que la persona trabaja con su propia cuenta.

use std::ffi::OsString;
use std::io::Read as _;
use std::os::unix::process::CommandExt as _;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;

use brida_agentes::programa::Programa;
use brida_agentes::senales::Senales;
use brida_agentes::tareas;
use brida_nucleo::{Entorno, RutasBrida};
use serde_json::{Map, Value, json};

use crate::cuenta::ahora;
use crate::ordenes::{Fallo, NO_ENCONTRADO, codigo_de, contestar};
use crate::propios::{self, Avisos, DeSesion};
use crate::textos;

/// Lo que se lee como mucho de un aviso: puede traer entero el archivo que acaba de leer el programa.
const TOPE_AVISO: u64 = 64 << 20;
/// Lo que se conserva una sesión que nadie ha vuelto a abrir, en segundos.
const CADUCA: u64 = 60 * 86_400;

/// `brida agentes aviso <programa> <carpeta>`: la llama el propio programa, con lo que le pasa por la entrada. Siempre acaba bien y sin
/// escribir nada: no decide nada por él ni lo para.
#[must_use]
pub fn aviso(argumentos: &[OsString]) -> u8 {
    let mut texto = Vec::new();
    let leido = std::io::stdin()
        .lock()
        .take(TOPE_AVISO)
        .read_to_end(&mut texto);
    if let [programa, carpeta] = argumentos
        && let Some(programa) = programa.to_str().and_then(Programa::de)
        && leido.is_ok()
        && let Ok(aviso) = serde_json::from_slice::<Value>(&texto)
        // Solo donde Brida ha abierto uno: la copia ha podido borrarse mientras.
        && Senales::leer(Path::new(carpeta)).is_some()
    {
        let _ = Senales::avisar(Path::new(carpeta), programa, &aviso, ahora());
    }
    0
}

/// `brida agentes cuentas ver|permitir|retirar|senales|abrir …`.
#[must_use]
pub fn ejecutar(argumentos: &[OsString]) -> u8 {
    let rutas = RutasBrida::del_entorno().map_err(|causa| Fallo::sistema("es", &causa));
    if argumentos.first().is_some_and(|a| a == "abrir") {
        return codigo_de(rutas.and_then(|rutas| abrir(&rutas, &argumentos[1..])));
    }
    contestar(rutas.and_then(|rutas| atender(&rutas, argumentos)))
}

fn atender(rutas: &RutasBrida, argumentos: &[OsString]) -> Result<Map<String, Value>, Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let palabras: Vec<&str> = argumentos.iter().filter_map(|a| a.to_str()).collect();
    let datos = match palabras[..] {
        ["ver"] => ver(rutas, rutas.entorno(), idioma)?,
        ["ver", "--camino", camino, ref mas @ ..] => {
            let entorno = con_lo_suyo(rutas.entorno(), camino, mas);
            ver(rutas, &entorno.ok_or_else(|| Fallo::uso(idioma))?, idioma)?
        }
        [que @ ("permitir" | "retirar"), programa] => {
            let programa = de_cuenta(programa, idioma)?;
            let hecho = if que == "permitir" {
                tareas::permitir(rutas, programa)
            } else {
                tareas::retirar(rutas, programa)
            };
            hecho.map_err(|causa| Fallo::de_copias(&causa, idioma))?;
            json!({ "programa": programa, "permitido": que == "permitir" })
        }
        ["senales", ref sesiones @ ..] => senales(rutas, sesiones),
        _ => return Err(Fallo::uso(idioma)),
    };
    match datos {
        Value::Object(datos) => Ok(datos),
        _ => Ok(Map::new()),
    }
}

fn de_cuenta(programa: &str, idioma: &str) -> Result<Programa, Fallo> {
    Programa::de(programa)
        .filter(|p| p.es_de_cuenta())
        .ok_or_else(|| Fallo::uso(idioma))
}

/// El entorno de quien pregunta, con el `PATH` del terminal de la persona y, tras `--variable`, dónde tiene la configuración de cada uno.
fn con_lo_suyo(entorno: &Entorno, camino: &str, mas: &[&str]) -> Option<Entorno> {
    let mut variables = entorno.variables().clone();
    variables.insert("PATH".to_owned(), camino.to_owned());
    for par in mas.chunks(2) {
        let ["--variable", par] = par else {
            return None;
        };
        let (nombre, valor) = par.split_once('=')?;
        if !propios::DE_CONFIGURACION.contains(&nombre) {
            return None;
        }
        variables.insert(nombre.to_owned(), valor.to_owned());
    }
    Some(Entorno::nuevo(variables, entorno.home_canonico()))
}

/// Los que hay en este Mac y qué les deja hacer la persona. Se pregunta a los dos a la vez.
fn ver(rutas: &RutasBrida, entorno: &Entorno, idioma: &str) -> Result<Value, Fallo> {
    let fallo = |causa: brida_agentes::Fallo| Fallo::de_copias(&causa, idioma);
    let permitidos = tareas::consentidas(rutas).map_err(fallo)?;
    let paradas = tareas::paradas(rutas).map_err(fallo)?;
    let de_todos = propios::de_todos(rutas);
    let hallados = thread::scope(|hilos| {
        Programa::DE_CUENTA
            .map(|programa| hilos.spawn(move || propios::mirar(programa, entorno, de_todos)))
            .map(|hilo| hilo.join().ok().flatten())
    });
    let programas: Vec<Value> = Programa::DE_CUENTA
        .into_iter()
        .zip(hallados)
        .map(|(programa, hallado)| {
            json!({
                "programa": programa,
                "nombre": programa.nombre(),
                "instalado": hallado.is_some(),
                "version": hallado.as_ref().and_then(|h| h.version.as_deref()),
                "sesion": hallado.as_ref().and_then(|h| h.sesion),
                "permitido_desde": permitidos.get(&programa),
                "parada_en": paradas.get(&programa),
            })
        })
        .collect();
    Ok(json!({ "programas": programas }))
}

/// Donde se apunta lo que cuenta una sesión que no es de ninguna tarea.
fn carpeta_de(rutas: &RutasBrida, sesion: &str) -> Option<PathBuf> {
    let bien = sesion.len() == 36
        && sesion
            .bytes()
            .all(|b| b == b'-' || b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
    let base = Path::new(&rutas.estado("agentes")).join("sesiones");
    bien.then(|| base.join(sesion))
}

fn senales(rutas: &RutasBrida, sesiones: &[&str]) -> Value {
    let todas: Map<String, Value> = sesiones
        .iter()
        .filter_map(|id| {
            let suyas = Senales::leer(&carpeta_de(rutas, id)?)?;
            let datos = json!({ "en": suyas.en, "desde": suyas.desde, "frase": suyas.frase });
            Some(((*id).to_owned(), datos))
        })
        .collect();
    json!({ "sesiones": todas })
}

/// `brida agentes cuentas abrir <sesión> <programa> [--pregunta] [-- <encargo>]`: abre el programa de la persona en la carpeta de ahora,
/// con sus ajustes. Este proceso pasa a ser él.
fn abrir(rutas: &RutasBrida, argumentos: &[OsString]) -> Result<u8, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    let mal = || Fallo::uso(idioma);
    let palabras: Vec<&str> = argumentos
        .iter()
        .map(|a| a.to_str())
        .collect::<Option<_>>()
        .ok_or_else(mal)?;
    let (opciones, encargo) = match palabras.iter().position(|p| *p == "--") {
        Some(n) => (&palabras[..n], palabras[n + 1..].join(" ")),
        None => (&palabras[..], String::new()),
    };
    let (id, programa, pregunta) = match *opciones {
        [id, programa] => (id, programa, false),
        [id, programa, "--pregunta"] => (id, programa, true),
        _ => return Err(mal()),
    };
    let programa = de_cuenta(programa, idioma)?;
    let carpeta = carpeta_de(rutas, id).ok_or_else(mal)?;
    let ruta = que_este(programa, rutas)?;
    let disco = |causa: &brida_nucleo::Error| Fallo::sistema(idioma, causa);
    olvidar_las_viejas(rutas);
    std::fs::create_dir_all(&carpeta)
        .map_err(|causa| disco(&brida_nucleo::Error::io("preparar la sesión", causa)))?;
    let antes = Senales::leer(&carpeta).unwrap_or_default();
    let sigue = antes.guardada(programa);
    Senales::abrir(&carpeta, programa, ahora()).map_err(|causa| disco(&causa))?;
    let brida = std::env::current_exe()
        .map_err(|causa| disco(&brida_nucleo::Error::io("abrir Brida", causa)))?;
    let avisos = Avisos {
        brida: &brida,
        carpeta: &carpeta,
    };
    let argumentos = propios::argumentos_de_sesion(&DeSesion {
        programa,
        id,
        sigue,
        pregunta,
        encargo: &encargo,
        avisos,
    });
    let causa = Command::new(ruta)
        .args(argumentos)
        .env_clear()
        .envs(propios::entorno(entorno))
        .exec();
    // Solo vuelve si no se ha podido.
    Err(disco(&brida_nucleo::Error::io("abrir el programa", causa)))
}

/// Dónde está el programa, o lo que hay que decir si no está.
pub(crate) fn que_este(programa: Programa, rutas: &RutasBrida) -> Result<PathBuf, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    propios::localizar(programa, entorno, propios::de_todos(rutas)).ok_or_else(|| Fallo {
        codigo: "sin_programa_de_cuenta",
        mensaje: textos::SIN_PROGRAMA_DE_CUENTA.en(idioma, &[("programa", programa.nombre())]),
        detalle: None,
        salida: NO_ENCONTRADO,
    })
}

/// Lo apuntado de las que hace dos meses que no se abren. La conversación la tiene el programa.
fn olvidar_las_viejas(rutas: &RutasBrida) {
    let base = Path::new(&rutas.estado("agentes")).join("sesiones");
    for entrada in std::fs::read_dir(base).into_iter().flatten().flatten() {
        let vieja = Senales::leer(&entrada.path())
            .is_some_and(|s| ahora().saturating_sub(s.desde) > CADUCA);
        if vieja && entrada.file_type().is_ok_and(|t| t.is_dir()) {
            let _ = std::fs::remove_dir_all(entrada.path());
        }
    }
}
