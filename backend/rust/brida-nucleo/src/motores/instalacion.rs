//! Primitivas deterministas de instalación, activación atómica con protección TOCTOU, limpieza
//! segura de versiones propias y selección de releases/etiquetas/ruedas sobre datos inyectados
//! (`gestor_modelos/motores.py`).

use std::collections::{BTreeMap, BTreeSet};
use std::io::Read as _;
use std::os::unix::fs::{MetadataExt as _, symlink};
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::compilar_regex;
use super::instalar::Plataforma;
use crate::motores::ErrorMotor;
use crate::motores::catalogo::resolver;
use crate::motores::deteccion::{carpeta, version_instalada};
use crate::motores::estado::{
    UsoCandado, meta_propio, revertir_pin, ruta_candado_vetos, ruta_instalados, versiones_propias,
    vetada, veto_cve,
};
use crate::motores::instalar::lleva_entorno;
use crate::motores::versiones::{
    AdmitePrerelease, NumeroVersion, VERSIONADO_COMPILACIONES, clave_version, congelada, es_commit,
    es_nombre_seguro, es_sha256, nombre_version, notas_release, numero_version, release_es_estable,
    resumen_notas_release, sha256_rueda_fijada, sin_v,
};
use crate::{Cerrojo, RutasBrida, idioma, json_py, posix, util};

fn re_rueda_mac() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"macosx_[0-9]+_[0-9]+_(arm64|universal2)\.whl\z"))
}

fn re_sep_norma_pypi() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"[-_.]+"))
}

fn re_origen_legado() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"asset oficial (?P<asset>[A-Za-z0-9._-]+) sha256 (?P<sha>[0-9a-f]{64})")
    })
}

/// Estado instantáneo de los enlaces `actual` y `anterior` de un motor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FotoEnlaces {
    /// Destino del enlace `actual`, si existía como enlace simbólico.
    pub actual: Option<String>,
    /// Destino del enlace `anterior`, si existía como enlace simbólico.
    pub anterior: Option<String>,
}

/// `_foto_enlaces(base)`: captura el destino actual de `actual` y `anterior`.
pub fn foto_enlaces(base: &str) -> FotoEnlaces {
    let leer = |nombre: &str| -> Option<String> {
        let ruta = posix::unir(base, &[nombre]);
        std::fs::read_link(ruta)
            .ok()
            .map(|p| p.to_string_lossy().into_owned())
    };
    FotoEnlaces {
        actual: leer("actual"),
        anterior: leer("anterior"),
    }
}

/// `_enlazar(base, version)`: cambia el enlace `actual` a `version` de forma atómica y guarda el
/// anterior; si falla a medias, no deja temporales.
///
/// # Errors
///
/// `SinMotor` si falla la creación o el reemplazo de los enlaces simbólicos.
pub fn enlazar(base: &str, version: &str) -> Result<(), ErrorMotor> {
    let actual = posix::unir(base, &["actual"]);
    let tmp = posix::unir(base, &[".actual.tmp"]);
    if posix::existe_sin_seguir(&tmp) {
        std::fs::remove_file(&tmp)
            .map_err(|e| ErrorMotor::sin_motor(format!("no se pudo retirar {tmp}: {e}")))?;
    }
    symlink(version, &tmp).map_err(|e| {
        ErrorMotor::sin_motor(format!("no se pudo crear enlace temporal {tmp}: {e}"))
    })?;
    let resultado = (|| -> Result<(), ErrorMotor> {
        if let Ok(previo) = std::fs::read_link(&actual)
            && previo.to_string_lossy() != version
        {
            let anterior_tmp = posix::unir(base, &[".anterior.tmp"]);
            if posix::existe_sin_seguir(&anterior_tmp) {
                std::fs::remove_file(&anterior_tmp).map_err(|e| {
                    ErrorMotor::sin_motor(format!("no se pudo retirar {anterior_tmp}: {e}"))
                })?;
            }
            symlink(&previo, &anterior_tmp).map_err(|e| {
                ErrorMotor::sin_motor(format!("no se pudo crear {anterior_tmp}: {e}"))
            })?;
            if let Err(e) = std::fs::rename(&anterior_tmp, posix::unir(base, &["anterior"])) {
                let _ = std::fs::remove_file(&anterior_tmp);
                return Err(ErrorMotor::sin_motor(format!(
                    "no se pudo actualizar enlace anterior: {e}"
                )));
            }
        }
        std::fs::rename(&tmp, &actual)
            .map_err(|e| ErrorMotor::sin_motor(format!("no se pudo actualizar enlace actual: {e}")))
    })();
    if resultado.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    resultado
}

/// `_restaurar_enlaces(base, foto)`: devuelve `actual` y `anterior` al estado capturado.
///
/// # Errors
///
/// `SinMotor` si no se puede recrear alguno de los enlaces.
pub fn restaurar_enlaces(base: &str, foto: &FotoEnlaces) -> Result<(), ErrorMotor> {
    for (nombre, destino) in [("actual", &foto.actual), ("anterior", &foto.anterior)] {
        let ruta = posix::unir(base, &[nombre]);
        let actual = std::fs::read_link(&ruta)
            .ok()
            .map(|p| p.to_string_lossy().into_owned());
        if actual == *destino {
            continue;
        }
        let Some(objetivo) = destino else {
            let _ = std::fs::remove_file(&ruta);
            continue;
        };
        let tmp = posix::unir(base, &[&format!(".{nombre}.restaurar")]);
        let _ = std::fs::remove_file(&tmp);
        symlink(objetivo, &tmp)
            .map_err(|e| ErrorMotor::sin_motor(format!("no se pudo crear {tmp}: {e}")))?;
        if let Err(e) = std::fs::rename(&tmp, &ruta) {
            let _ = std::fs::remove_file(&tmp);
            return Err(ErrorMotor::sin_motor(format!(
                "no se pudo restaurar enlace {nombre}: {e}"
            )));
        }
    }
    Ok(())
}

/// `_archivos_identidad(m)`: rutas relativas que forman la identidad probada de una versión.
pub fn archivos_identidad(m: &Map<String, Value>) -> Vec<String> {
    let origen = m.get("origen").and_then(Value::as_object);
    let mut rutas = Vec::new();
    let mut agregar = |ruta: &str| {
        if !ruta.is_empty() && !rutas.iter().any(|r| r == ruta) {
            rutas.push(ruta.to_owned());
        }
    };
    if let Some(bin) = m.get("binario").and_then(Value::as_str) {
        agregar(bin);
    }
    if origen.is_some_and(lleva_entorno) {
        agregar(".venv/bin/python");
        if let Some(ayuda) = origen
            .and_then(|o| o.get("ayuda"))
            .and_then(Value::as_array)
        {
            for item in ayuda {
                if let Some(s) = item.as_str()
                    && s.as_bytes().ends_with(b".py")
                {
                    agregar(s);
                }
            }
        }
        if let Some(prin) = m.get("principal").and_then(Value::as_str) {
            agregar(prin);
        }
    }
    rutas
}

/// `_digest_archivo(ruta)`: SHA-256 en streaming por bloques de 1 MiB; `None` si no se puede leer.
pub fn digest_archivo(ruta: &Path) -> Option<String> {
    let mut archivo = std::fs::File::open(ruta).ok()?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0_u8; 1 << 20];
    loop {
        let leidos = archivo.read(&mut buf).ok()?;
        if leidos == 0 {
            break;
        }
        hasher.update(&buf[..leidos]);
    }
    Some(super::paquete::hex(&hasher.finalize()))
}

/// Huella de identidad de una versión instalada en disco (anti-TOCTOU).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HuellaDestino {
    /// Ruta real de la carpeta de la versión.
    pub ruta: String,
    /// Dispositivo del binario (`st_dev`).
    pub dispositivo: u64,
    /// Inodo del binario (`st_ino`).
    pub inodo: u64,
    /// Tamaño del binario (`st_size`).
    pub tamano: u64,
    /// Marca de modificación en nanosegundos (`st_mtime_ns`).
    pub mtime_ns: i128,
    /// Mapa ruta relativa → SHA-256 del contenido.
    pub contenido: BTreeMap<String, Option<String>>,
}

/// `_huella_destino(ident, version)`.
///
/// # Errors
///
/// `SinMotor` si el binario no se puede inspeccionar o leer.
pub fn huella_destino(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
) -> Result<HuellaDestino, ErrorMotor> {
    let clave = resolver(reg, ident);
    let m = reg.get(&clave).and_then(Value::as_object);
    let nombre = m
        .and_then(|o| o.get("nombre"))
        .and_then(Value::as_str)
        .unwrap_or(ident);
    let base = carpeta(rutas, reg, ident)?;
    let real = rutas.entorno().real(&posix::unir(&base, &[version]));
    let bin_rel = m
        .and_then(|o| o.get("binario"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let bin_ruta = posix::unir(&real, &[bin_rel]);
    let meta = std::fs::metadata(&bin_ruta).map_err(|e| {
        ErrorMotor::sin_motor(format!(
            "{nombre} {version}: no se puede leer el binario del destino ({e}); no se activa"
        ))
    })?;
    let mut contenido = BTreeMap::new();
    let vacio = Map::new();
    for relativa in archivos_identidad(m.unwrap_or(&vacio)) {
        let digest = digest_archivo(Path::new(&posix::unir(&real, &[&relativa])));
        if digest.is_none() && relativa == bin_rel {
            return Err(ErrorMotor::sin_motor(format!(
                "{nombre} {version}: no se puede leer el contenido del binario del destino; no se activa"
            )));
        }
        contenido.insert(relativa, digest);
    }
    let mtime_ns = i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec());
    Ok(HuellaDestino {
        ruta: real,
        dispositivo: meta.dev(),
        inodo: meta.ino(),
        tamano: meta.size(),
        mtime_ns,
        contenido,
    })
}

/// `_activar(...)`: enlaza la versión bajo el cerrojo común de vetos comprobando CVE, cambio de
/// veto no-CVE y huella de destino (TOCTOU).
///
/// # Errors
///
/// `SinMotor` si apareció un veto o cambió la huella del destino; `VetosIlegibles` si los vetos no
/// son fiables.
pub fn activar(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    huella: Option<&HuellaDestino>,
    veto_previo: Option<&Map<String, Value>>,
    uso_candado: UsoCandado,
) -> Result<(), ErrorMotor> {
    let _candado = if uso_candado == UsoCandado::Tomar {
        let ruta_lock = ruta_candado_vetos(rutas);
        Some(
            Cerrojo::tomar(Path::new(&ruta_lock))
                .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?,
        )
    } else {
        None
    };
    if let Some(cve) = veto_cve(rutas, reg, ident, version)? {
        let motivo = cve.get("motivo").and_then(Value::as_str).unwrap_or("CVE");
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: vetada por seguridad ({motivo}) mientras se instalaba; no se activa"
        )));
    }
    let actual_propio = meta_propio(rutas, reg, ident, version)?;
    if actual_propio.as_ref() != veto_previo {
        let motivo = if veto_previo.is_none() {
            "está vetada"
        } else {
            "quedó vetada entre la comprobación y la activación"
        };
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: {motivo}; no se activa"
        )));
    }
    if let Some(esperada) = huella {
        let actual_huella = huella_destino(rutas, reg, ident, version)?;
        if actual_huella != *esperada {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident} {version}: el destino cambió entre la comprobación y la activación; no se activa"
            )));
        }
    }
    let base = carpeta(rutas, reg, ident)?;
    enlazar(&base, version)
}

/// `_exigir_congelada(ident, m, info)`: bloquea instalar otra versión en un motor congelado.
///
/// # Errors
///
/// `SinMotor` si el motor está congelado sin `version_fijada` o `info` no coincide con ella.
pub fn exigir_congelada(
    rutas: &RutasBrida,
    ident: &str,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
) -> Result<(), ErrorMotor> {
    let origen = m.get("origen").and_then(Value::as_object);
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or(ident);
    let Some(motivo) = congelada(origen, idioma::resolver(rutas.entorno()))? else {
        return Ok(());
    };
    let Some(valor) = origen
        .and_then(|o| o.get("version_fijada"))
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
    else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} declara origen.congelada pero no tiene version_fijada; no se instala ni se avanza"
        )));
    };
    let fijada = sin_v(valor);
    let propuesta = info.get("version").and_then(Value::as_str).unwrap_or("");
    if sin_v(propuesta) != fijada {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} está congelado en {fijada} ({motivo}); no se instala {propuesta}. \
             Para moverlo hay que retirar origen.congelada del registro"
        )));
    }
    Ok(())
}

/// `_exigir_requisitos(m)` con la plataforma inyectable.
///
/// # Errors
///
/// `SinMotor` si la arquitectura o la versión de macOS no cumplen `requiere`.
pub fn exigir_requisitos(
    m: &Map<String, Value>,
    plataforma: &Plataforma,
) -> Result<(), ErrorMotor> {
    let Some(requiere) = m.get("requiere").and_then(Value::as_object) else {
        return Ok(());
    };
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("");
    if let Some(arq) = requiere
        .get("arquitectura")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        && plataforma.arquitectura != arq
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} solo funciona en Apple Silicon ({arq})"
        )));
    }
    if let Some(minimo) = requiere
        .get("macos")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        && clave_version(&plataforma.macos).numeros < clave_version(minimo).numeros
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} requiere macOS {minimo} o posterior"
        )));
    }
    if json_py::verdadero(requiere.get("herramientas_apple")) && !plataforma.herramientas_apple {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} necesita las herramientas de desarrollo de Apple y este Mac no las tiene"
        )));
    }
    Ok(())
}

/// `_versiones_instaladas(ident)`: versiones propias conocidas, de más reciente a más antigua.
pub fn versiones_instaladas(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Vec<String> {
    let fila = util::leer_json(Path::new(&ruta_instalados(rutas)))
        .and_then(|v| v.as_object().and_then(|m| m.get(ident)).cloned())
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default();
    let mut candidatas: Vec<Option<String>> = vec![
        version_instalada(rutas, reg, ident).ok().flatten(),
        fila.get("version")
            .and_then(Value::as_str)
            .map(str::to_owned),
        fila.get("verificada")
            .and_then(Value::as_str)
            .map(str::to_owned),
        fila.get("verificada_anterior")
            .and_then(Value::as_str)
            .map(str::to_owned),
    ];
    if let Some(lista) = fila.get("versiones").and_then(Value::as_array) {
        for v in lista.iter().rev() {
            candidatas.push(v.as_str().map(str::to_owned));
        }
    }
    let mut orden = Vec::new();
    for v in candidatas.into_iter().flatten() {
        if !v.is_empty() && !orden.contains(&v) && es_nombre_seguro(&v) {
            orden.push(v);
        }
    }
    orden
}

/// `_version_anterior_buena(ident, malos, excluir)`: última versión buena anterior no vetada.
///
/// # Errors
///
/// Los de [`vetada`].
pub fn version_anterior_buena(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    malos: &BTreeSet<String>,
    excluir: &str,
) -> Result<Option<String>, ErrorMotor> {
    if ident.is_empty() {
        return Ok(None);
    }
    for version in versiones_instaladas(rutas, reg, ident) {
        if version != excluir && !vetada(rutas, reg, &version, malos, Some(ident))? {
            return Ok(Some(version));
        }
    }
    Ok(None)
}

/// `_versiones_en_uso(base, salida_ps)`: analiza una salida de `ps` inyectada para hallar qué
/// subcarpetas de versión bajo `base` están en uso. `None` si no hubo salida (falla cerrado).
pub fn versiones_en_uso(
    rutas: &RutasBrida,
    base: &str,
    salida_ps: Option<&str>,
) -> Option<BTreeSet<String>> {
    let texto = salida_ps?;
    let real = rutas.entorno().real(base);
    let mut raices = vec![base.to_owned()];
    if real != base {
        raices.push(real.clone());
    }
    let mut usadas = BTreeSet::new();
    for linea in texto.lines() {
        for token in linea.split_whitespace() {
            let coincide = raices
                .iter()
                .any(|r| token == r || token.starts_with(&format!("{r}/")));
            if !coincide {
                continue;
            }
            let resuelto = rutas.entorno().real(token);
            if let Some(rel) = resuelto
                .strip_prefix(&format!("{real}/"))
                .or_else(|| (resuelto == real).then_some(""))
                && let Some(primera) = rel.split('/').next()
                && !matches!(primera, "" | "." | ".." | "actual" | "anterior")
            {
                usadas.insert(primera.to_owned());
            }
        }
    }
    Some(usadas)
}

/// `_limpiar(ident, conservar, salida_ps)`: retira solo versiones propias fuera de `conservar` y
/// fuera de `en_uso` (con `salida_ps == None`, falla cerrado y no borra nada).
///
/// # Errors
///
/// `SinMotor` si la carpeta del registro no es segura o falla la escritura del estado.
pub fn limpiar(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    conservar: &BTreeSet<String>,
    salida_ps: Option<&str>,
) -> Result<(), ErrorMotor> {
    let base = carpeta(rutas, reg, ident)?;
    let ruta_inst = ruta_instalados(rutas);
    let mut inst = match util::leer_json(Path::new(&ruta_inst)) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let propias = versiones_propias(rutas, ident);
    let en_uso = versiones_en_uso(rutas, &base, salida_ps);
    let mut quedan = Vec::new();
    for version in &propias {
        let ruta = posix::unir(&base, &[version]);
        let es_enlace = std::fs::symlink_metadata(&ruta).is_ok_and(|m| m.file_type().is_symlink());
        let protegida = conservar.contains(version)
            || !es_nombre_seguro(version)
            || es_enlace
            || en_uso.as_ref().is_none_or(|u| u.contains(version));
        if protegida {
            quedan.push(version.clone());
            continue;
        }
        if posix::es_directorio(&ruta) {
            let _ = std::fs::remove_dir_all(&ruta);
        }
    }
    if quedan != propias
        && let Some(Value::Object(fila)) = inst.get_mut(ident)
    {
        fila.insert(
            "versiones".to_owned(),
            Value::Array(quedan.into_iter().map(Value::String).collect()),
        );
        util::guardar_json(Path::new(&ruta_inst), &Value::Object(inst), None)
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    }
    Ok(())
}

/// `_commit_instalado(ident)`: commit de 40 hex de la versión instalada en `motores-instalados.json`.
pub fn commit_instalado(rutas: &RutasBrida, ident: &str) -> Option<String> {
    let entrada = util::leer_json(Path::new(&ruta_instalados(rutas)))?
        .as_object()?
        .get(ident)?
        .as_object()?
        .clone();
    if let Some(commit) = entrada.get("commit").and_then(Value::as_str) {
        let min = commit.to_lowercase();
        if es_commit(&min) {
            return Some(min);
        }
    }
    if let Some(origen) = entrada.get("origen").and_then(Value::as_str)
        && let Some((_, candidato)) = origen.rsplit_once("/commit/")
    {
        let min = candidato.to_lowercase();
        if es_commit(&min) {
            return Some(min);
        }
    }
    None
}

/// `_revertir_pin_si_toca(ident, m, info, detalle)`.
///
/// # Errors
///
/// Los de [`revertir_pin`].
pub fn revertir_pin_si_toca(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    detalle: &str,
) -> Result<bool, ErrorMotor> {
    if m.get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("tipo"))
        .and_then(Value::as_str)
        != Some("github-commit")
    {
        return Ok(false);
    }
    let nuevo = info
        .get("commit")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_lowercase();
    let Some(anterior) = commit_instalado(rutas, ident) else {
        return Ok(false);
    };
    if !es_commit(&nuevo) || anterior == nuevo {
        return Ok(false);
    }
    revertir_pin(
        rutas,
        reg,
        ident,
        Some(&nuevo),
        &anterior,
        &format!("el humo de c-{} no pasó: {detalle}", &nuevo[..7]),
    )
}

/// `_asset_con_digest(rel, patron)`: primer asset cuyo nombre casa `patron` y trae `sha256:`.
pub fn asset_con_digest<'a>(
    rel: &'a Map<String, Value>,
    patron: &Regex,
) -> Option<&'a Map<String, Value>> {
    let assets = rel.get("assets")?.as_array()?;
    for item in assets {
        let Some(a) = item.as_object() else {
            continue;
        };
        let nombre = a.get("name").and_then(Value::as_str).unwrap_or("");
        let digest = a.get("digest").and_then(Value::as_str).unwrap_or("");
        if patron.is_match(nombre) && digest.starts_with("sha256:") {
            return Some(a);
        }
    }
    None
}

/// `_info_asset(rel, a, version)`.
pub fn info_asset(
    rel: &Map<String, Value>,
    a: &Map<String, Value>,
    version: &str,
) -> Map<String, Value> {
    let digest = a.get("digest").and_then(Value::as_str).unwrap_or("");
    let sha = digest.get(7..).unwrap_or("").to_lowercase();
    let mut mapa = Map::new();
    mapa.insert("version".to_owned(), Value::from(version));
    mapa.insert(
        "asset".to_owned(),
        a.get("name").cloned().unwrap_or(Value::Null),
    );
    mapa.insert(
        "url".to_owned(),
        a.get("browser_download_url")
            .cloned()
            .unwrap_or(Value::Null),
    );
    mapa.insert(
        "tam".to_owned(),
        Value::from(a.get("size").and_then(Value::as_i64).unwrap_or(0)),
    );
    mapa.insert("sha256".to_owned(), Value::from(sha));
    mapa.insert(
        "publicada".to_owned(),
        rel.get("published_at").cloned().unwrap_or(Value::Null),
    );
    mapa.insert(
        "notas".to_owned(),
        notas_release(&Value::Object(rel.clone())).map_or(Value::Null, Value::Object),
    );
    mapa
}

/// Si las etiquetas de la rueda admiten el Python del entorno del motor (`origen.python_binario`,
/// o 3.12). Las ruedas compiladas se publican una por versión de Python.
fn rueda_sirve_al_python(nombre: &str, m: &Map<String, Value>) -> bool {
    let python = m
        .get("origen")
        .and_then(|o| o.get("python_binario"))
        .and_then(Value::as_str)
        .filter(|p| !p.is_empty())
        .unwrap_or("3.12");
    let Some(menor) = python
        .rsplit_once("3.")
        .and_then(|(_, v)| v.parse::<u32>().ok())
    else {
        return true;
    };
    let etiquetas: Vec<&str> = nombre
        .strip_suffix(".whl")
        .unwrap_or(nombre)
        .split('-')
        .collect();
    let [_, _, .., pythons, abi, _] = etiquetas.as_slice() else {
        return true;
    };
    pythons.split('.').any(|etiqueta| {
        etiqueta
            .strip_prefix("cp3")
            .and_then(|v| v.parse::<u32>().ok())
            .is_none_or(|v| v == menor || (*abi == "abi3" && v <= menor))
    })
}

/// `_rueda_pypi(m, paquete, version, archivos)`: elige la rueda compatible con Apple Silicon y
/// `sha256` publicado por `PyPI`.
///
/// # Errors
///
/// `SinMotor` si no hay ninguna rueda válida.
pub fn rueda_pypi(
    m: &Map<String, Value>,
    paquete: &str,
    version: &str,
    archivos: &[Value],
) -> Result<Map<String, Value>, ErrorMotor> {
    let norma = re_sep_norma_pypi().replace_all(paquete, "_").to_lowercase();
    let prefijo = format!("{norma}-{version}-");
    for item in archivos {
        let Some(f) = item.as_object() else {
            continue;
        };
        let nombre = f.get("filename").and_then(Value::as_str).unwrap_or("");
        let sha = f
            .get("digests")
            .and_then(Value::as_object)
            .and_then(|d| d.get("sha256"))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_lowercase();
        let url = f.get("url").and_then(Value::as_str).unwrap_or("");
        let es_wheel = f.get("packagetype").and_then(Value::as_str) == Some("bdist_wheel");
        let yanked = crate::json_py::verdadero(f.get("yanked"));
        let plataforma_ok =
            nombre.ends_with("-py3-none-any.whl") || re_rueda_mac().is_match(nombre);
        if es_wheel
            && !yanked
            && es_sha256(&sha)
            && nombre.to_lowercase().starts_with(&prefijo)
            && plataforma_ok
            && rueda_sirve_al_python(nombre, m)
            && url.starts_with("https://files.pythonhosted.org/packages/")
        {
            let mut info = Map::new();
            info.insert("version".to_owned(), Value::from(version));
            info.insert("asset".to_owned(), Value::from(nombre));
            info.insert("tipo".to_owned(), Value::from("pypi"));
            info.insert("url".to_owned(), Value::from(url));
            info.insert(
                "tam".to_owned(),
                Value::from(f.get("size").and_then(Value::as_i64).unwrap_or(0)),
            );
            info.insert("sha256".to_owned(), Value::from(sha));
            info.insert("commit".to_owned(), Value::Null);
            info.insert(
                "publicada".to_owned(),
                f.get("upload_time_iso_8601")
                    .cloned()
                    .unwrap_or(Value::Null),
            );
            return Ok(info);
        }
    }
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("");
    Err(ErrorMotor::sin_motor(format!(
        "{nombre} {version}: no hay una rueda para este Mac con sha256 publicado; no se instala"
    )))
}

/// `_digest_esperado_pypi(m, origen, info)`: contrasta el pin `sha256_rueda` con el publicado.
///
/// # Errors
///
/// `SinMotor` si el pin está mal formado o difiere del digest publicado.
pub fn digest_esperado_pypi(
    m: &Map<String, Value>,
    origen: &Map<String, Value>,
    info: &Map<String, Value>,
) -> Result<String, ErrorMotor> {
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("");
    let version = info.get("version").and_then(Value::as_str);
    let fijada = sha256_rueda_fijada(origen, nombre, version)?;
    let publicado = info
        .get("sha256")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_lowercase();
    if let Some(ref pin) = fijada
        && publicado != *pin
    {
        let ver = version.unwrap_or("?");
        let pub_c: String = publicado.chars().take(12).collect();
        let pin_c: String = pin.chars().take(12).collect();
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {ver}: el sha256 que publica PyPI ({pub_c}…) no coincide con el fijado en \
             el registro ({pin_c}…); el pin está desfasado, no se instala"
        )));
    }
    Ok(fijada.unwrap_or(publicado))
}

/// Selección pura de `release_estable` sobre un listado de releases de GitHub ya obtenido.
pub fn seleccionar_release_estable(
    ident: &str,
    reg: &Map<String, Value>,
    releases: &[Value],
    malos: &BTreeSet<String>,
    etag: Option<&str>,
) -> Map<String, Value> {
    let versionado = reg
        .get(ident)
        .and_then(Value::as_object)
        .and_then(|m| m.get("versionado"))
        .and_then(Value::as_str);
    let mut mejor: Option<((bool, [u64; 4]), &Value)> = None;
    for r in releases {
        let Some(obj) = r.as_object() else {
            continue;
        };
        let etiqueta = obj.get("tag_name").and_then(Value::as_str).unwrap_or("");
        if !es_nombre_seguro(etiqueta) || crate::json_py::verdadero(obj.get("draft")) {
            continue;
        }
        let Some(n) = numero_version(etiqueta) else {
            continue;
        };
        let nv = nombre_version(etiqueta);
        let sv = sin_v(&nv);
        let con_v = format!("v{sv}");
        if malos.contains(&nv) || malos.contains(&sv) || malos.contains(&con_v) {
            continue;
        }
        let clave = match n {
            NumeroVersion::Compilacion(c) if versionado == Some(VERSIONADO_COMPILACIONES) => {
                (true, [c, 0, 0, 0])
            }
            NumeroVersion::Version(v) if release_es_estable(r, AdmitePrerelease::No) => (false, v),
            _ => continue,
        };
        if mejor.is_none_or(|(k, _)| clave > k) {
            mejor = Some((clave, r));
        }
    }
    let rel_vacio = Value::Object(Map::new());
    let rel = mejor.map_or(&rel_vacio, |(_, r)| r);
    let mut salida = Map::new();
    salida.insert(
        "publicada".to_owned(),
        rel.get("tag_name").cloned().unwrap_or(Value::Null),
    );
    let fecha = rel
        .get("published_at")
        .and_then(Value::as_str)
        .map(|s| s.chars().take(10).collect::<String>())
        .filter(|s| !s.is_empty());
    salida.insert("fecha".to_owned(), fecha.map_or(Value::Null, Value::String));
    salida.insert(
        "notas".to_owned(),
        resumen_notas_release(rel).map_or(Value::Null, Value::String),
    );
    salida.insert("etag".to_owned(), etag.map_or(Value::Null, Value::from));
    salida
}

/// Comprueba el texto de `ORIGEN.txt` de una versión legada contra el registro (parte pura de
/// `_comprobar_legada`).
///
/// # Errors
///
/// `SinMotor` si el texto no coincide con el repo, versión o patrón de asset del registro.
pub fn validar_origen_legado(
    ident: &str,
    m: &Map<String, Value>,
    version: &str,
    texto_origen: &str,
) -> Result<(String, String), ErrorMotor> {
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or(ident);
    let origen = m.get("origen").and_then(Value::as_object);
    let repo = origen
        .and_then(|o| o.get("repo"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let patron_asset = origen
        .and_then(|o| o.get("asset"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let cap = re_origen_legado().captures(texto_origen);
    let re_asset = Regex::new(&format!(r"\A(?:{patron_asset})\z")).ok();
    let (Some(cap), Some(re_asset)) = (cap, re_asset) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: ORIGEN.txt no coincide con el origen del registro"
        )));
    };
    let asset = &cap["asset"];
    let sha = &cap["sha"];
    if !texto_origen.contains(&format!("{version} ({repo})")) || !re_asset.is_match(asset) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: ORIGEN.txt no coincide con el origen del registro"
        )));
    }
    Ok((
        sha.to_owned(),
        format!("https://github.com/{repo}/releases/download/{version}/{asset}"),
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn rueda(etiquetas: &str) -> Value {
        json!({
            "filename": format!("mtplx-3.1.0-{etiquetas}.whl"),
            "packagetype": "bdist_wheel",
            "digests": {"sha256": "a".repeat(64)},
            "url": "https://files.pythonhosted.org/packages/x.whl",
        })
    }

    fn elegida(python: Option<&str>, etiquetas: &[&str]) -> Option<String> {
        let m = json!({"nombre": "MTPLX", "origen": {"python_binario": python}});
        let ruedas: Vec<Value> = etiquetas.iter().map(|e| rueda(e)).collect();
        rueda_pypi(m.as_object()?, "mtplx", "3.1.0", &ruedas)
            .ok()?
            .get("asset")?
            .as_str()
            .map(str::to_owned)
    }

    #[test]
    fn la_rueda_compilada_es_la_del_python_del_motor() {
        let todas = [
            "cp311-cp311-macosx_14_0_arm64",
            "cp312-cp312-macosx_14_0_arm64",
            "cp313-cp313-macosx_14_0_arm64",
        ];
        for (python, cp) in [
            (Some("3.13"), "cp313"),
            (Some("3.12"), "cp312"),
            (None, "cp312"),
        ] {
            assert_eq!(
                elegida(python, &todas),
                Some(format!("mtplx-3.1.0-{cp}-{cp}-macosx_14_0_arm64.whl"))
            );
        }
        assert_eq!(elegida(None, &todas[..1]), None);
        assert!(elegida(None, &["cp39-abi3-macosx_14_0_arm64"]).is_some());
        assert!(elegida(None, &["py3-none-any"]).is_some());
    }
}
