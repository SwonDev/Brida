//! `ollama-actualizar` y `omlx-actualizar` (`backend/bin`): los actualizadores legados ya solo
//! informan de la versión activa, preparan la vuelta atrás (que se confirma en la App) o delegan en
//! `motores-registro-actualizar`, que mantiene todos los motores del registro.

use std::io::Write as _;
use std::os::unix::process::CommandExt as _;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use brida_nucleo::argumentos::atender;
use brida_nucleo::motores::externo::EjecutorReal;
use brida_nucleo::motores::instalar::{Contexto, Plataforma};
use brida_nucleo::motores::legado::adoptar_legados;
use brida_nucleo::motores::red::{Consultas, RedReal};
use brida_nucleo::motores::reversible::motor_preparar;
use brida_nucleo::motores::{ErrorMotor, ModoCanal, carpeta, registro, version_instalada};
use brida_nucleo::{RutasBrida, util};
use serde_json::{Map, Value};

use crate::paquete;

const AYUDA_OLLAMA: &str = include_str!("../ayudas/ollama-actualizar.txt");
const AYUDA_OMLX: &str = include_str!("../ayudas/omlx-actualizar.txt");
const REGISTRADOR: &str = "motores-registro-actualizar";
const SIN_VALOR: &str = "—";

/// `ollama-actualizar [--estado | --volver]`.
pub(crate) fn ollama(argumentos: &[String]) -> ExitCode {
    let opciones: (&[&str], &[&str]) = (&["--estado", "--volver"], &[]);
    if let Some(codigo) = atender("ollama-actualizar", argumentos, AYUDA_OLLAMA, opciones) {
        return ExitCode::from(codigo);
    }
    let Some(rutas) = paquete::rutas("ollama-actualizar") else {
        return ExitCode::FAILURE;
    };
    let pide = |opcion: &str| argumentos.iter().any(|a| a == opcion);
    let hecho = if pide("--estado") {
        estado(&rutas, "ollama")
    } else if pide("--volver") {
        registro(&rutas)
            .and_then(|reg| motor_preparar(&rutas, &reg, "ollama"))
            .map(|datos| {
                escribir(&format!(
                    "ollama: {} de {} a {}; confirma la vuelta en la app",
                    texto(&datos, "estado"),
                    o_raya(&datos, "de"),
                    o_raya(&datos, "a")
                ));
                u8::from(texto(&datos, "estado") != "preparado")
            })
    } else {
        return adoptar_y_delegar(&rutas);
    };
    terminar("ollama-actualizar", hecho)
}

/// `omlx-actualizar [--estado | --volver <versión> | --verificar]`.
pub(crate) fn omlx(argumentos: &[String]) -> ExitCode {
    let opciones: (&[&str], &[&str]) = (&["--estado", "--volver", "--verificar"], &["--volver"]);
    if let Some(codigo) = atender("omlx-actualizar", argumentos, AYUDA_OMLX, opciones) {
        return ExitCode::from(codigo);
    }
    let Some(rutas) = paquete::rutas("omlx-actualizar") else {
        return ExitCode::FAILURE;
    };
    let posicion = |opcion: &str| argumentos.iter().position(|a| a == opcion);
    let hecho = if posicion("--estado").is_some() {
        estado(&rutas, "omlx")
    } else if posicion("--verificar").is_some() {
        Ok(verificar(&rutas))
    } else if let Some(i) = posicion("--volver") {
        // `atender` ya exige el valor de `--volver`.
        let pedida = argumentos
            .get(i + 1)
            .map_or("", |v| v.trim_start_matches('v'));
        registro(&rutas)
            .and_then(|reg| motor_preparar(&rutas, &reg, "omlx"))
            .map(|datos| volver_omlx(&datos, pedida))
    } else {
        if let Some(registrador) = backend_bin(REGISTRADOR)
            && !registrador.is_file()
        {
            escribir(&format!(
                "omlx: falta {}; el gestor de modelos no está completo (reinstálalo)",
                registrador.display()
            ));
            return ExitCode::FAILURE;
        }
        return delegar();
    };
    terminar("omlx-actualizar", hecho)
}

fn volver_omlx(datos: &Map<String, Value>, pedida: &str) -> u8 {
    let estado = texto(datos, "estado");
    if estado != "preparado" {
        let mensaje = datos
            .get("error")
            .and_then(|e| e.get("mensaje"))
            .and_then(Value::as_str)
            .filter(|m| !m.is_empty())
            .unwrap_or(estado);
        escribir(&format!("omlx: {mensaje}"));
        return 1;
    }
    let a = texto(datos, "a");
    if pedida != a.trim_start_matches('v') {
        escribir(&format!(
            "omlx: la vuelta atrás solo va a la versión anterior ({a}); pide esa"
        ));
        return 2;
    }
    escribir(&format!(
        "omlx: {estado} de {} a {}; confirma la vuelta en la app",
        o_raya(datos, "de"),
        o_raya(datos, "a")
    ));
    0
}

/// `--verificar`: solo lectura. No instala, no descarga y no anota nada.
fn verificar(rutas: &RutasBrida) -> u8 {
    let activa = match version_y_binario(rutas) {
        Ok(Some(activa)) => activa,
        Ok(None) => {
            escribir("omlx: sin versión activa en el registro");
            return 1;
        }
        Err(e) => {
            escribir(&format!("omlx: no se puede leer el registro ({e})"));
            return 1;
        }
    };
    let (version, ruta) = activa;
    if !util::es_ejecutable(Path::new(&ruta)) {
        escribir(&format!(
            "omlx {version}: el binario de la versión activa no existe o no es ejecutable"
        ));
        return 1;
    }
    // Solo se lee el estado del probador; el probador no se invoca.
    let prueba = util::leer_json(Path::new(&rutas.estado("estado.json")))
        .and_then(|e| e.get("omlx").cloned())
        .and_then(|e| e.as_object().cloned())
        .unwrap_or_default();
    let anotada = ["prueba", "resultado"]
        .iter()
        .find_map(|c| {
            prueba
                .get(*c)
                .filter(|v| brida_nucleo::json_py::verdadero(Some(v)))
        })
        .map_or_else(|| "sin prueba anotada".to_owned(), py_str);
    let comprobado = prueba
        .get("comprobado")
        .filter(|v| brida_nucleo::json_py::verdadero(Some(v)))
        .map_or_else(|| SIN_VALOR.to_owned(), py_str);
    escribir(&format!(
        "omlx {version} válida; última prueba: {anotada} ({comprobado})"
    ));
    match ultima_publicada(rutas) {
        Ok(nueva) if nueva != version => escribir(&format!("omlx: hay {nueva} publicada")),
        Ok(_) => escribir("omlx: al día"),
        Err(e) => escribir(&format!(
            "omlx: no se pudo consultar la última versión publicada ({e})"
        )),
    }
    0
}

/// La versión activa de oMLX y la ruta de su binario, o `None` si el registro no la gestiona.
fn version_y_binario(rutas: &RutasBrida) -> Result<Option<(String, String)>, ErrorMotor> {
    let reg = registro(rutas)?;
    let m = reg.get("omlx").and_then(Value::as_object);
    let version = version_instalada(rutas, &reg, "omlx")?;
    let gestionada =
        m.is_some_and(|m| m.get("gestion").and_then(Value::as_str) == Some("registro"));
    let binario = m
        .and_then(|m| m.get("binario"))
        .and_then(Value::as_str)
        .filter(|b| !b.is_empty());
    let (true, Some(binario), Some(version)) = (gestionada, binario, version) else {
        return Ok(None);
    };
    let base = carpeta(rutas, &reg, "omlx")?;
    let ruta = Path::new(&base).join("actual").join(binario);
    Ok(Some((version, ruta.to_string_lossy().into_owned())))
}

fn ultima_publicada(rutas: &RutasBrida) -> Result<String, ErrorMotor> {
    let reg = registro(rutas)?;
    let info = Consultas::new(rutas, &reg, &RedReal).ultima_version("omlx", ModoCanal::Estable)?;
    Ok(info
        .get("version")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned())
}

/// `--estado`: `<motor> instalada=<versión o —>`.
fn estado(rutas: &RutasBrida, ident: &str) -> Result<u8, ErrorMotor> {
    let reg = registro(rutas)?;
    let version = version_instalada(rutas, &reg, ident)?;
    escribir(&format!(
        "{ident} instalada={}",
        version.as_deref().unwrap_or(SIN_VALOR)
    ));
    Ok(0)
}

/// Sin opciones, Ollama adopta su instalación previa si procede y delega en el registrador.
fn adoptar_y_delegar(rutas: &RutasBrida) -> ExitCode {
    let adoptadas = registro(rutas).and_then(|reg| {
        let plataforma = Plataforma::actual();
        let ctx = Contexto {
            rutas,
            red: &RedReal,
            ejecutor: &EjecutorReal,
            raiz_cache: None,
            al_progreso: None,
            plataforma: &plataforma,
        };
        adoptar_legados(&ctx, &reg)
    });
    match adoptadas {
        Ok(avisos) => {
            for aviso in avisos {
                escribir(&aviso);
            }
            delegar()
        }
        Err(e) => terminar("ollama-actualizar", Err(e)),
    }
}

/// `os.execv(REGISTRADOR)`: la puerta vuelve a responder con el registrador.
fn delegar() -> ExitCode {
    let puerta = match std::env::current_exe() {
        Ok(puerta) => puerta,
        Err(e) => {
            avisar(&format!(
                "{REGISTRADOR}: no encuentro la puerta de Brida ({e})"
            ));
            return ExitCode::FAILURE;
        }
    };
    let error = Command::new(puerta).arg(REGISTRADOR).exec();
    avisar(&format!("{REGISTRADOR}: no se pudo ejecutar ({error})"));
    ExitCode::FAILURE
}

/// `backend/bin/<nombre>` del original, o `None` si no se sabe dónde está.
fn backend_bin(nombre: &str) -> Option<PathBuf> {
    Some(paquete::backend_del_original()?.join("bin").join(nombre))
}

/// Lo que el original deja en un traceback sale aquí como una línea en stderr y código 1.
fn terminar(nombre: &str, hecho: Result<u8, ErrorMotor>) -> ExitCode {
    match hecho {
        Ok(codigo) => ExitCode::from(codigo),
        Err(e) => {
            avisar(&format!("{nombre}: {e}"));
            ExitCode::FAILURE
        }
    }
}

fn texto<'m>(datos: &'m Map<String, Value>, clave: &str) -> &'m str {
    datos.get(clave).and_then(Value::as_str).unwrap_or_default()
}

/// `datos.get(clave) or '—'`.
fn o_raya<'m>(datos: &'m Map<String, Value>, clave: &str) -> &'m str {
    datos
        .get(clave)
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty())
        .unwrap_or(SIN_VALOR)
}

/// `str(valor)` de Python para los valores simples que anota el probador.
fn py_str(valor: &Value) -> String {
    match valor {
        Value::String(t) => t.clone(),
        Value::Bool(true) => "True".to_owned(),
        Value::Bool(false) => "False".to_owned(),
        Value::Null => "None".to_owned(),
        otro => brida_nucleo::json_py::volcar(otro),
    }
}

fn escribir(linea: &str) {
    let _ = writeln!(std::io::stdout().lock(), "{linea}");
}

fn avisar(linea: &str) {
    let _ = writeln!(std::io::stderr().lock(), "{linea}");
}
