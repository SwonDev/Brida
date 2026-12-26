//! `generar._comparativa_stt()`: el estado de la comparación STT entre Parakeet MLX y Whisper
//! (MLX), con lo que hay instalado de cada uno. Una medición guardada vale como «medido» solo si
//! lo instalado hoy es lo medido (versión, modelo y huella); si no, es «historica» o queda
//! invalidada. Lo que en el original lanza dentro de su `try` es «pendiente, sin medición».

use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use brida_nucleo::motores::deteccion;
use serde_json::{Map, Value, json};

use super::super::recursos_locales::{self, Corte, Inventario, es_archivo, unir};
use super::hex_sha256;
use crate::py;

/// `comparativa_stt.FRASE`, `ESTADO`, `CORPUS_WAV_SHA256`, `LIMITE_ESTADISTICO` y
/// `MODELO_PARAKEET`.
const FRASE: &str = "La brida azul cruza el río";
const ESTADO_STT: &str = "comparativa-stt.json";
const CORPUS_WAV_SHA256: &str = "4a786e641ac0585281df9a475dab66474b6ba48ffdd1c395f093e40966d5753c";
const LIMITE_STT: &str =
    "una sola frase de 6 palabras: el WER es orientativo y no una tasa estable";
const MODELO_PARAKEET: &str = "mlx-community/parakeet-tdt-0.6b-v3";

/// Los dos motores de la comparativa: su clave, su etiqueta, su paquete, el archivo de su
/// huella y el nombre de su motor (`ETIQUETA_MOTOR` y `_identidad_instalada`).
const MOTORES: [(&str, &str, &str, &str, &str); 2] = [
    (
        "parakeet",
        "Parakeet MLX",
        "parakeet-mlx",
        "model.safetensors",
        "parakeet-mlx",
    ),
    (
        "whisper",
        "Whisper (MLX)",
        "mlx-audio",
        "config.json",
        "whisper-mlx",
    ),
];

/// Por qué no sale la comparativa: «sin medición» (lo que el original atrapa) o derivar.
enum Corta {
    SinMedicion,
    Derivar,
}

impl From<Fallo> for Corta {
    fn from(_: Fallo) -> Self {
        Self::Derivar
    }
}

impl From<Corte> for Corta {
    fn from(corte: Corte) -> Self {
        match corte {
            Corte::Excepcion(_) => Self::SinMedicion,
            Corte::Derivar => Self::Derivar,
        }
    }
}

/// `_comparativa_stt()`.
pub(super) fn comparativa(
    inv: &Inventario<'_>,
    registro: &Map<String, Value>,
) -> Result<Value, Fallo> {
    match estado(&Stt { inv, registro }) {
        Ok(valor) => Ok(valor),
        Err(Corta::SinMedicion) => Ok(json!({"estado": "pendiente", "motivo": "sin medición"})),
        Err(Corta::Derivar) => Err(Fallo::Original),
    }
}

struct Stt<'a> {
    inv: &'a Inventario<'a>,
    registro: &'a Map<String, Value>,
}

/// `comparativa_stt.estado()`.
fn estado(stt: &Stt<'_>) -> Result<Value, Corta> {
    let rutas = stt.inv.rutas();
    if let Some(Value::Object(datos)) = py::leer_json(&rutas.estado(ESTADO_STT))?
        && datos.get("estado") == Some(&json!("medido"))
    {
        let whisper = match datos.get("motores") {
            m if !json_py::verdadero(m) => None,
            Some(Value::Object(motores)) => match motores.get("whisper") {
                None => None,
                Some(Value::Object(w)) => w.get("motor"),
                Some(_) => return Err(Corta::SinMedicion),
            },
            _ => return Err(Corta::SinMedicion),
        };
        if whisper == Some(&json!("whisper-mlx")) {
            return vigencia(stt, &datos);
        }
    }
    let corpus = match corpus_existente(rutas)? {
        Some(c) => {
            let campo = |k: &str| c.get(k).cloned().unwrap_or(Value::Null);
            json!({"frase": campo("frase"), "frase_sha256": campo("frase_sha256"),
                   "wav_sha256": campo("wav_sha256"), "duracion_s": campo("duracion_s")})
        }
        None => json!({"frase": FRASE, "frase_sha256": hex_sha256(FRASE.as_bytes())}),
    };
    let mut motivos = Vec::new();
    if parakeet_instalado(stt)?.is_none() {
        motivos.push("Parakeet MLX no está instalado por Brida (o falta su modelo)");
    }
    if whisper_instalado(stt)?.is_none() {
        motivos.push("Whisper (MLX) no está instalado por Brida (o falta su modelo)");
    }
    let motivo = if motivos.is_empty() {
        "sin medición".to_owned()
    } else {
        motivos.join("; ")
    };
    Ok(json!({"estado": "pendiente", "motivo": motivo, "corpus": corpus, "limite": LIMITE_STT}))
}

/// `_vigencia(datos)`: la medición guardada frente a lo instalado hoy.
fn vigencia(stt: &Stt<'_>, datos: &Map<String, Value>) -> Result<Value, Corta> {
    let guardadas = match datos.get("motores") {
        Some(Value::Object(m)) => m.clone(),
        // `estado()` solo llega aquí con `motores` un objeto con `whisper`.
        _ => return Err(Corta::Derivar),
    };
    let mut cambios = Vec::new();
    let mut presentes = 0;
    for (clave, etiqueta, ..) in MOTORES {
        let previa = match guardadas.get(clave) {
            v if !json_py::verdadero(v) => None,
            Some(Value::Object(g)) => g.get("identidad"),
            // `(guardadas.get(clave) or {}).get(...)` sobre algo que no es un `dict`.
            _ => return Err(Corta::SinMedicion),
        };
        let Some(actual) = identidad_instalada(stt, clave)? else {
            cambios.push(format!("{etiqueta} ya no está instalado"));
            continue;
        };
        presentes += 1;
        let Some(Value::Object(previa)) = previa else {
            cambios.push(format!(
                "{etiqueta}: la medición no guardó su identidad y no se puede verificar"
            ));
            continue;
        };
        let campo = |k: &str| previa.get(k).cloned().unwrap_or(Value::Null);
        if campo("version") != actual["version"] {
            cambios.push(format!(
                "{etiqueta} cambió de versión: {} → {}",
                py::texto_de(Some(&campo("version"))),
                py::texto_de(Some(&actual["version"]))
            ));
        } else if campo("modelo") != actual["modelo"] {
            cambios.push(format!(
                "{etiqueta} usa otro modelo: {} → {}",
                py::texto_de(Some(&campo("modelo"))),
                py::texto_de(Some(&actual["modelo"]))
            ));
        } else if campo("huella") != actual["huella"] {
            cambios.push(format!(
                "{etiqueta} se reinstaló con la misma versión; hay que volver a medir"
            ));
        }
    }
    let fecha = datos.get("medido").cloned().unwrap_or(Value::Null);
    let campo = |k: &str| datos.get(k).cloned().unwrap_or(Value::Null);
    if cambios.is_empty() {
        let mut salida = datos.clone();
        salida.insert("estado".to_owned(), json!("medido"));
        salida.insert("vigencia".to_owned(), json!("vigente"));
        salida.insert("fecha".to_owned(), fecha);
        return Ok(Value::Object(salida));
    }
    let texto_fecha = py::texto_de(Some(&fecha));
    if presentes == 0 {
        return Ok(json!({
            "estado": "pendiente",
            "vigencia": "invalidada",
            "motivo": format!(
                "la medición del {texto_fecha} ya no corresponde a ningún motor instalado; hay que \
                 volver a medir"
            ),
            "fecha": fecha,
            "corpus": campo("corpus"),
            "limite": campo("limite"),
        }));
    }
    let motivo = format!(
        "medición del {texto_fecha}, no vigente: {}. Vuelve a medir para actualizarla.",
        cambios.join("; ")
    );
    let mut salida = datos.clone();
    salida.insert("estado".to_owned(), json!("historica"));
    salida.insert("vigencia".to_owned(), json!("historica"));
    salida.insert("fecha".to_owned(), fecha);
    salida.insert("cambios".to_owned(), json!(cambios));
    salida.insert("motivo".to_owned(), json!(motivo));
    Ok(Value::Object(salida))
}

/// `_identidad_instalada(clave)`: motor, versión, modelo (`repo@revisión`) y huella de lo
/// instalado ahora, o `None` si falta.
fn identidad_instalada(stt: &Stt<'_>, clave: &str) -> Result<Option<Value>, Corta> {
    let Some((_, _, paquete, archivo, motor)) = MOTORES.iter().find(|m| m.0 == clave) else {
        return Err(Corta::Derivar);
    };
    let instalado = if clave == "parakeet" {
        parakeet_instalado(stt)?
    } else {
        whisper_instalado(stt)?
    };
    let Some(snap) = instalado else {
        return Ok(None);
    };
    let rutas = stt.inv.rutas();
    let version =
        deteccion::version_instalada(rutas, stt.registro, paquete).map_err(|_| Corta::Derivar)?;
    let binario = binario(stt, paquete)?.unwrap_or_default();
    Ok(Some(json!({
        "motor": motor,
        "version": version,
        "modelo": modelo_de_snapshot(&snap),
        "huella": huella(&[&binario, &unir(&snap, archivo)]),
    })))
}

/// `_parakeet_instalado()`: el binario, el `python` de su entorno y la instantánea fijada.
fn parakeet_instalado(stt: &Stt<'_>) -> Result<Option<String>, Corta> {
    let binario = binario(stt, "parakeet-mlx")?;
    let snap = snapshot_parakeet(stt)?;
    Ok(con_python(binario, snap))
}

/// `_whisper_instalado()`: el binario de mlx-audio, su `python` y una instantánea de Whisper.
fn whisper_instalado(stt: &Stt<'_>) -> Result<Option<String>, Corta> {
    let binario = binario(stt, "mlx-audio")?;
    let snap = snapshot_whisper(stt)?;
    Ok(con_python(binario, snap))
}

/// La instantánea solo si hay binario y `python` a su lado (el `(python, snap)` del original).
fn con_python(binario: Option<String>, snap: Option<String>) -> Option<String> {
    let binario = binario?;
    let carpeta = Path::new(&binario)
        .parent()
        .map_or_default(|p| p.to_string_lossy().into_owned());
    if !es_archivo(&unir(&carpeta, "python")) {
        return None;
    }
    snap
}

fn binario(stt: &Stt<'_>, motor: &str) -> Result<Option<String>, Corta> {
    deteccion::binario(stt.inv.rutas(), stt.registro, motor).map_err(|_| Corta::Derivar)
}

/// `_snapshot_parakeet()`: la instantánea de la revisión que fija el registro, con su
/// `model.safetensors` y dentro del almacenamiento. Ninguna otra carpeta de la caché cuenta.
fn snapshot_parakeet(stt: &Stt<'_>) -> Result<Option<String>, Corta> {
    let pesos = match stt.registro.get("parakeet-mlx") {
        v if !json_py::verdadero(v) => None,
        Some(Value::Object(entrada)) => entrada.get("pesos"),
        _ => return Err(Corta::Derivar),
    };
    let pesos = match pesos {
        v if !json_py::verdadero(v) => &[][..],
        Some(Value::Array(pesos)) => pesos.as_slice(),
        _ => return Err(Corta::Derivar),
    };
    let mut fijadas = std::collections::BTreeSet::new();
    for p in pesos {
        let Value::Object(p) = p else {
            return Err(Corta::Derivar);
        };
        if p.get("repo") != Some(&json!(MODELO_PARAKEET)) || !json_py::verdadero(p.get("commit")) {
            continue;
        }
        let Some(Value::String(commit)) = p.get("commit") else {
            return Err(Corta::Derivar);
        };
        fijadas.insert(commit.clone());
    }
    let carpeta = unir(
        &unir(
            stt.inv.hub(),
            &format!("models--{}", MODELO_PARAKEET.replace('/', "--")),
        ),
        "snapshots",
    );
    for rev in fijadas {
        let snap = unir(&carpeta, &rev);
        if es_archivo(&unir(&snap, "model.safetensors")) && stt.inv.dentro_nvme(&snap) {
            return Ok(Some(snap));
        }
    }
    Ok(None)
}

/// `_snapshot_whisper()`: la primera instantánea de Whisper que reconoce el inventario de audio,
/// con su `config.json` y dentro del almacenamiento.
fn snapshot_whisper(stt: &Stt<'_>) -> Result<Option<String>, Corta> {
    let hub = stt.inv.hub();
    for r in recursos_locales::recursos_audio(stt.inv)? {
        if r.get("motor") != Some(&json!("mlx-audio"))
            || r.get("familia") != Some(&json!("whisper"))
        {
            continue;
        }
        let id = recursos_locales::texto_o_vacio(r.get("id"));
        let resto: String = id.chars().skip(3).collect();
        let (repo, rev) = resto.split_once('@').unwrap_or((&resto, ""));
        let snap = unir(
            &unir(
                &unir(hub, &format!("models--{}", repo.replace('/', "--"))),
                "snapshots",
            ),
            rev,
        );
        if es_archivo(&unir(&snap, "config.json")) && stt.inv.dentro_nvme(&snap) {
            return Ok(Some(snap));
        }
    }
    Ok(None)
}

/// `_modelo_de_snapshot(snap)`: `repo@revisión`, con el repo de la primera carpeta `models--`.
fn modelo_de_snapshot(snap: &str) -> String {
    let repo = snap
        .split('/')
        .find_map(|p| p.strip_prefix("models--"))
        .map_or_default(|r| r.replace("--", "/"));
    let revision = snap.rsplit('/').next().unwrap_or_default();
    format!("{repo}@{revision}")
}

/// `_huella(*archivos)`: `tamaño:mtime_ns` de cada uno, unidos con `|`; `None` si alguno falta.
fn huella(archivos: &[&str]) -> Value {
    let mut partes = Vec::new();
    for ruta in archivos {
        let Ok(meta) = std::fs::metadata(ruta) else {
            return Value::Null;
        };
        let ns = i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec());
        partes.push(format!("{}:{ns}", meta.size()));
    }
    Value::String(partes.join("|"))
}

/// `_corpus_existente()`: la ficha del WAV fijo, validada contra el hash publicado.
fn corpus_existente(rutas: &brida_nucleo::RutasBrida) -> Result<Option<Map<String, Value>>, Corta> {
    let carpeta = rutas.estado("corpus-stt");
    let wav = format!("{carpeta}/corpus.wav");
    let ficha = format!("{carpeta}/corpus.json");
    if !Path::new(&carpeta).is_dir() || !Path::new(&wav).is_file() || !Path::new(&ficha).is_file() {
        return Ok(None);
    }
    let Some(Value::Object(datos)) = py::leer_json(&ficha)? else {
        return Ok(None);
    };
    if datos.get("frase") != Some(&json!(FRASE))
        || datos.get("wav_sha256") != Some(&json!(CORPUS_WAV_SHA256))
    {
        return Ok(None);
    }
    let crudo = std::fs::read(&wav).map_err(|_| Corta::Derivar)?;
    Ok((hex_sha256(&crudo) == CORPUS_WAV_SHA256).then_some(datos))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_modelo_de_una_instantanea() {
        assert_eq!(
            modelo_de_snapshot("/a/hub/models--org--rep--x/snapshots/abc"),
            "org/rep/x@abc",
            "como el original, todas las `--` pasan a `/`"
        );
        assert_eq!(modelo_de_snapshot("/a/b/abc"), "@abc");
    }

    #[test]
    fn la_huella_con_mtime_en_nanosegundos() {
        let ruta = std::env::temp_dir().join(format!("brida-huella-{}", std::process::id()));
        std::fs::write(&ruta, b"abc").unwrap();
        let meta = std::fs::metadata(&ruta).unwrap();
        let texto = ruta.to_string_lossy().into_owned();
        let esperada = format!(
            "3:{}",
            i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec())
        );
        assert_eq!(
            huella(&[&texto, &texto]),
            json!(format!("{esperada}|{esperada}"))
        );
        assert_eq!(huella(&[&texto, "/no/existe/brida"]), Value::Null);
        let _ = std::fs::remove_file(&ruta);
    }
}
