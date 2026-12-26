//! `ajustes-guardar` y `auto-guardar` con el motor de prueba parado: validan, escriben
//! `ajustes-motores.json` bajo su cerrojo como `ajustes_motores.py` (`indent=2`, `sort_keys`, un
//! temporal y `os.replace`) y anotan el cambio en el registro del motor de prueba.
//!
//! Lo que arrancaría el motor (`auto-guardar` con `aplicar` y el autoarranque activado) deriva antes
//! de escribir nada: el original repite entonces la orden entera sin encontrar nada a medias.

use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Cerrojo, RutasBrida, json_py};
use serde_json::{Map, Value};

use super::SIMULADA;
use super::ajustes::{self, ARCHIVO, Limites, MTPLX_DEFECTO, Problema, invalido, normalizar};
use super::error;
use super::lectura::{self, Datos};

type Campos = Map<String, Value>;
type Respuesta = Result<Campos, Fallo>;

/// Los campos que admite `normalizar` (`CAMPOS`), en su orden.
const CAMPOS: [&str; 7] = [
    "contexto",
    "paralelismo",
    "puerto",
    "ttl_s",
    "razonamiento_profundo",
    "ssd_offload",
    "mtplx_s_mode",
];
const VERSION_ESQUEMA: i64 = 1;

/// `guardar_ajustes(entrada)` del motor de prueba parado.
pub(super) fn guardar_ajustes(rutas: &RutasBrida, entrada: &Campos, datos: Datos) -> Respuesta {
    // `_datos_de(nombre)` ya aplica el puerto guardado; un estado ilegible no lo captura nadie.
    let datos = lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?;
    lectura::resumen(rutas, datos)?;
    let guardados =
        match escribir_ajustes(rutas, entrada.get("ajustes"), datos.limites(), datos.puerto)
            .and_then(|guardados| {
                if let Some(auto @ Value::Object(_)) = entrada.get("auto") {
                    escribir_auto(rutas, &Value::Bool(arranque(Some(auto))?))?;
                }
                Ok(guardados)
            }) {
            Ok(guardados) => guardados,
            Err(Problema::Invalidos(mensaje)) => return Ok(error("ajustes", &mensaje, None)),
            Err(Problema::Estado(mensaje)) => return Ok(error("estado", &mensaje, None)),
            Err(Problema::Fallo(fallo)) => return Err(fallo),
        };
    let ficha = ficha(
        rutas,
        lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?,
    )?;
    Ok(lectura::salida([
        ("ajustes", Value::Object(guardados)),
        ("aplicado", Value::from("al_arrancar")),
        (
            "aviso",
            Value::from("Los límites se aplican la próxima vez que arranques el servidor."),
        ),
        ("ficha", Value::Object(ficha)),
    ]))
}

/// `guardar_auto(entrada)` del motor de prueba parado. Con `aplicar` y el autoarranque activado
/// arrancaría el motor: eso lo resuelve el original.
pub(super) fn guardar_auto(rutas: &RutasBrida, entrada: &Campos, datos: Datos) -> Respuesta {
    let datos = lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?;
    lectura::resumen(rutas, datos)?;
    // `entrada.get("auto") or {}`.
    let auto = entrada.get("auto").filter(|a| json_py::verdadero(Some(a)));
    let arranque = match arranque_de(auto) {
        Ok(arranque) => arranque,
        Err(Problema::Invalidos(mensaje)) => return Ok(error("auto", &mensaje, None)),
        Err(otro) => return Err(otro.into()),
    };
    if arranque && entrada.get("aplicar") == Some(&Value::Bool(true)) {
        return Err(Fallo::Original);
    }
    // Aquí un estado ilegible tampoco lo captura nadie.
    escribir_auto(rutas, &Value::Bool(arranque)).map_err(Fallo::from)?;
    let auto = ajustes::auto_simulada(rutas, SIMULADA).map_err(Fallo::from)?;
    let ficha = ficha(rutas, datos)?;
    Ok(lectura::salida([
        ("auto", Value::Object(auto)),
        ("aplicado", Value::from(false)),
        ("aviso", Value::Null),
        ("ficha", Value::Object(ficha)),
    ]))
}

/// `_ficha_de(nombre, datos)` fuera de un `try`: lo que lance es una excepción.
fn ficha(rutas: &RutasBrida, datos: Datos) -> Result<Campos, Fallo> {
    lectura::ficha_de(rutas, datos).map_err(Fallo::from)
}

/// La comprobación de `guardar_auto(…)` en `ajustes_motores`: un objeto con `arranque` booleano.
fn arranque_de(auto: Option<&Value>) -> Result<bool, Problema> {
    match auto {
        None | Some(Value::Object(_)) => arranque(auto),
        Some(_) => Err(invalido("el autoarranque no tiene el formato esperado")),
    }
}

/// `auto.get("arranque")` si es un booleano.
fn arranque(auto: Option<&Value>) -> Result<bool, Problema> {
    match auto.and_then(|a| a.get("arranque")) {
        Some(Value::Bool(arranque)) => Ok(*arranque),
        _ => Err(invalido("autoarranque: sí o no")),
    }
}

/// `ajustes_motores.guardar_ajustes(instancia, entrada.get("ajustes") or {}, …)`: valida, guarda
/// y anota.
fn escribir_ajustes(
    rutas: &RutasBrida,
    ajustes: Option<&Value>,
    limites: Limites,
    puerto_actual: i64,
) -> Result<Campos, Problema> {
    let vacio = Campos::new();
    let ajustes = match ajustes.filter(|a| json_py::verdadero(Some(a))) {
        None => &vacio,
        Some(Value::Object(ajustes)) => ajustes,
        Some(_) => return Err(invalido("los ajustes no tienen el formato esperado")),
    };
    let mut desconocidos: Vec<&str> = ajustes
        .keys()
        .map(String::as_str)
        .filter(|c| !CAMPOS.contains(c))
        .collect();
    if !desconocidos.is_empty() {
        desconocidos.sort_unstable();
        return Err(invalido(&format!(
            "ajuste desconocido: {}",
            desconocidos.join(", ")
        )));
    }
    let normalizados = normalizar(ajustes, limites, puerto_actual)?;
    modificar(rutas, |entrada| {
        entrada.insert("ajustes".to_owned(), Value::Object(normalizados.clone()));
    })?;
    let numero = |campo: &str| normalizados.get(campo).map_or_default(ToString::to_string);
    let mut mensaje = format!(
        "ajustes guardados: contexto {}, paralelismo {}, puerto {}, TTL {} s",
        numero("contexto"),
        numero("paralelismo"),
        numero("puerto"),
        numero("ttl_s")
    );
    if normalizados.get("razonamiento_profundo") == Some(&Value::Bool(true)) {
        mensaje.push_str(", razonamiento profundo (loop 3, solo Qwen4)");
    }
    if normalizados.get("ssd_offload") == Some(&Value::Bool(true)) {
        mensaje.push_str(", descarga por SSD explícita");
    }
    if normalizados.get("mtplx_s_mode").and_then(Value::as_str) != Some(MTPLX_DEFECTO) {
        mensaje.push_str(", S-Mode MTPLX explícito (más rápido, con pérdida)");
    }
    registrar(rutas, &mensaje);
    Ok(normalizados)
}

/// El resto de `ajustes_motores.guardar_auto(…)`: guarda `auto.arranque` (ya un booleano) y lo
/// anota.
fn escribir_auto(rutas: &RutasBrida, arranque: &Value) -> Result<(), Problema> {
    modificar(rutas, |entrada| {
        if let Some(Value::Object(auto)) = entrada.get_mut("auto") {
            auto.insert("arranque".to_owned(), arranque.clone());
        }
    })?;
    registrar(
        rutas,
        &format!(
            "autoarranque {}",
            if *arranque == Value::Bool(true) {
                "activado"
            } else {
                "desactivado"
            }
        ),
    );
    Ok(())
}

/// `with _Cerrojo(ruta_estado()): datos = _leer_sin_cerrojo(); entrada = _entrada(datos, …)`,
/// el cambio y `_escribir_sin_cerrojo(datos)`.
pub(super) fn modificar(
    rutas: &RutasBrida,
    cambio: impl FnOnce(&mut Campos),
) -> Result<(), Problema> {
    let ruta = rutas.estado(ARCHIVO);
    // Un cerrojo que no se puede tomar es una excepción que el original no captura con su texto.
    let _cerrojo =
        Cerrojo::tomar(Path::new(&format!("{ruta}.lock"))).map_err(|_| Fallo::Original)?;
    let mut datos = match ajustes::leer_archivo(Path::new(&ruta))? {
        None => [
            ("version_esquema".to_owned(), Value::from(VERSION_ESQUEMA)),
            ("instancias".to_owned(), Value::Object(Campos::new())),
        ]
        .into_iter()
        .collect(),
        Some(mut datos) => {
            datos
                .entry("version_esquema")
                .or_insert(Value::from(VERSION_ESQUEMA));
            for clave in ["instancias", "motores"] {
                if !datos.get(clave).is_some_and(Value::is_object) {
                    datos.insert(clave.to_owned(), Value::Object(Campos::new()));
                }
            }
            datos
        }
    };
    if let Some(Value::Object(instancias)) = datos.get_mut("instancias") {
        let entrada = instancias
            .entry(SIMULADA)
            .or_insert_with(|| Value::Object(Campos::new()));
        if !entrada.is_object() {
            *entrada = Value::Object(Campos::new());
        }
        if let Value::Object(entrada) = entrada {
            entrada.entry("version_activa").or_insert(Value::Null);
            for clave in ["ajustes", "auto"] {
                if !entrada.get(clave).is_some_and(Value::is_object) {
                    entrada.insert(clave.to_owned(), Value::Object(Campos::new()));
                }
            }
            cambio(entrada);
        }
    }
    escribir(&ruta, &Value::Object(datos)).map_err(|_| Problema::Fallo(Fallo::Original))
}

/// `_escribir_sin_cerrojo(datos)`: `json.dump(…, ensure_ascii=False, indent=2, sort_keys=True)`
/// y un salto de línea en `<ruta>.<pid>.tmp`, que luego sustituye al archivo.
fn escribir(ruta: &str, datos: &Value) -> std::io::Result<()> {
    if let Some(carpeta) = Path::new(ruta).parent() {
        std::fs::create_dir_all(carpeta)?;
    }
    let momentaneo = format!("{ruta}.{}.tmp", std::process::id());
    let mut texto = json_py::volcar_con_sangria(&json_py::ordenar_claves(datos), 2);
    texto.push('\n');
    std::fs::write(&momentaneo, texto)?;
    std::fs::rename(&momentaneo, ruta)
}

/// `registrar_log_simulado(texto)`: una línea con la hora local al final del registro del motor
/// de prueba. Solo en una prueba aislada; un fallo al escribir no cuenta.
pub(super) fn registrar(rutas: &RutasBrida, texto: &str) {
    use std::io::Write as _;
    if !rutas.aislado() {
        return;
    }
    let ruta = rutas.estado("servidor-simulado.log");
    if let Some(carpeta) = Path::new(&ruta).parent()
        && std::fs::create_dir_all(carpeta).is_err()
    {
        return;
    }
    let hora = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    if let Ok(mut archivo) = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(&ruta)
    {
        let _ = archivo.write_all(format!("[{hora}] {texto}\n").as_bytes());
    }
}
