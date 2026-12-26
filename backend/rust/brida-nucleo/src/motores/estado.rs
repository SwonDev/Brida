//! Estado persistente de motores (`motores-instalados.json`, `motores-malos.json`,
//! `motores-vetos.lock`, `motores-vetos.creado`, `motores-pin-revertido.json`,
//! `ubicacion-motores.json`), vetos con fallo cerrado, pines de identidad compuesta, huella del
//! backend y reversiones de pin (`gestor_modelos/motores.py`).

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::compilar_regex;
use crate::motores::ErrorMotor;
use crate::motores::catalogo::{orden_propia, raiz_backend, resolver};
use crate::motores::versiones::{
    CANAL_CONGELADA, CANAL_FIJADA, CANAL_VERIFICADA, base_identidad, canal, clave_version,
    es_commit, es_nombre_seguro, estable_o_compilacion, nombre_version, pin_coincide,
    pines_dependencias, repr_valor, sin_v, ultima_verificada_de, version_fijada_de,
};
use crate::{Cerrojo, RutasBrida, posix, util};

/// Días hasta que un veto normal caduca y puede reprobarse.
pub const VETO_DIAS: f64 = 7.0;

/// Causas válidas de un veto en `motores-malos.json`.
pub const CAUSAS_VETO: [&str; 5] = ["version", "persona", "entorno", "cve", "desconocida"];

/// Nombre del archivo de ubicaciones de motores migrados.
pub const ARCHIVO_UBICACIONES: &str = "ubicacion-motores.json";
/// Nombre del archivo de motores instalados por el registro.
pub const ARCHIVO_INSTALADOS: &str = "motores-instalados.json";
/// Nombre del archivo de versiones vetadas.
pub const ARCHIVO_MALOS: &str = "motores-malos.json";
/// Nombre del archivo de reversiones de pin de commit.
pub const ARCHIVO_REVERSIONES_PIN: &str = "motores-pin-revertido.json";
/// Nombre del cerrojo de mutación de vetos y activación.
pub const ARCHIVO_CANDADO_VETOS: &str = "motores-vetos.lock";
/// Nombre del marcador que certifica que este estado ya tuvo archivo de vetos.
pub const ARCHIVO_MARCADOR_VETOS: &str = "motores-vetos.creado";

fn re_fecha_veto() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z"))
}

fn re_sufijo_torch() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A\+t([0-9]+\.[0-9]+)\z"))
}

/// Ruta de `motores-instalados.json`.
pub fn ruta_instalados(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_INSTALADOS)
}

/// Ruta de `motores-malos.json`.
pub fn ruta_malos(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_MALOS)
}

/// Ruta de `motores-pin-revertido.json`.
pub fn ruta_reversiones_pin(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_REVERSIONES_PIN)
}

/// Ruta de `motores-vetos.lock`.
pub fn ruta_candado_vetos(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_CANDADO_VETOS)
}

/// Ruta de `motores-vetos.creado`.
pub fn ruta_marcador_vetos(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_MARCADOR_VETOS)
}

/// `ubicaciones()`: lee `ubicacion-motores.json` (o mapa vacío si falta o no es objeto).
pub fn ubicaciones(rutas: &RutasBrida) -> Map<String, Value> {
    match util::leer_json(Path::new(&rutas.estado(ARCHIVO_UBICACIONES))) {
        Some(Value::Object(mapa)) => mapa,
        _ => Map::new(),
    }
}

/// `_versiones_propias(ident)`: versiones instaladas y verificadas por este registro.
pub fn versiones_propias(rutas: &RutasBrida, ident: &str) -> Vec<String> {
    let Some(Value::Object(inst)) = util::leer_json(Path::new(&ruta_instalados(rutas))) else {
        return Vec::new();
    };
    let Some(lista) = inst
        .get(ident)
        .and_then(Value::as_object)
        .and_then(|f| f.get("versiones"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    lista
        .iter()
        .filter_map(Value::as_str)
        .map(str::to_owned)
        .collect()
}

/// Los módulos de Python que instalan un motor, en el orden de `_MODULOS_MOTORES`.
const MODULOS_MOTORES: [&str; 10] = [
    "motores.py",
    "motores_registro.py",
    "motores_destino.py",
    "motores_vetos.py",
    "motores_mantenimiento.py",
    "motores_versiones.py",
    "motores_entorno.py",
    "motores_construccion.py",
    "motores_estado.py",
    "motores_instalacion.py",
];

/// `_componentes_backend()` para el cálculo de [`huella_backend`].
pub fn componentes_backend(rutas: &RutasBrida) -> Vec<String> {
    let backend = raiz_backend(rutas);
    let mut componentes: Vec<String> = MODULOS_MOTORES
        .iter()
        .chain(&["instalar_motor.py", "humo_motores.py"])
        .map(|nombre| posix::unir(&backend, &["gestor_modelos", nombre]))
        .collect();
    componentes.push(orden_propia(rutas, "modelos-control"));
    componentes.push(orden_propia(rutas, "motores-registro-actualizar"));
    componentes
}

/// `huella_backend(componentes)`: primeros 16 hexadecimales del SHA-256 concatenado de los
/// componentes del backend.
pub fn huella_backend(rutas: &RutasBrida, componentes: Option<&[String]>) -> String {
    let propios;
    let lista = if let Some(c) = componentes {
        c
    } else {
        propios = componentes_backend(rutas);
        &propios
    };
    let mut hasher = Sha256::new();
    for ruta in lista {
        if let Ok(bytes) = std::fs::read(ruta) {
            hasher.update(&bytes);
        }
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(16);
    for byte in digest.iter().take(8) {
        use std::fmt::Write as _;
        let _ = write!(hex, "{byte:02x}");
    }
    hex
}

fn version_veto(valor: Option<&Value>) -> Option<String> {
    let texto = valor?.as_str()?.trim();
    es_nombre_seguro(texto).then(|| texto.to_owned())
}

fn meta_veto(entrada: &Value) -> Option<Map<String, Value>> {
    if let Some(texto) = entrada.as_str() {
        let version = version_veto(Some(entrada))?;
        let _ = texto;
        let mut mapa = Map::new();
        mapa.insert("version".to_owned(), Value::from(version));
        mapa.insert("motivo".to_owned(), Value::Null);
        mapa.insert("fecha".to_owned(), Value::Null);
        mapa.insert("backend".to_owned(), Value::Null);
        mapa.insert("causa".to_owned(), Value::from("desconocida"));
        return Some(mapa);
    }
    let obj = entrada.as_object()?;
    let version = version_veto(obj.get("version"))?;
    let mut mapa = Map::new();
    mapa.insert("version".to_owned(), Value::from(version));
    mapa.insert(
        "motivo".to_owned(),
        obj.get("motivo").cloned().unwrap_or(Value::Null),
    );
    mapa.insert(
        "fecha".to_owned(),
        obj.get("fecha").cloned().unwrap_or(Value::Null),
    );
    mapa.insert(
        "backend".to_owned(),
        obj.get("backend").cloned().unwrap_or(Value::Null),
    );
    mapa.insert(
        "causa".to_owned(),
        obj.get("causa").cloned().unwrap_or(Value::Null),
    );
    for clave in ["cve", "paquetes"] {
        if let Some(extra) = obj.get(clave)
            && (extra.is_array() || extra.is_object())
        {
            mapa.insert(clave.to_owned(), extra.clone());
        }
    }
    Some(mapa)
}

fn veto_invalido(entrada: &Value) -> Option<String> {
    if entrada.is_string() {
        return version_veto(Some(entrada))
            .is_none()
            .then(|| "no tiene una versión válida".to_owned());
    }
    let Some(obj) = entrada.as_object() else {
        return Some("no es una cadena ni un objeto".to_owned());
    };
    if version_veto(obj.get("version")).is_none() {
        return Some("no tiene una versión válida".to_owned());
    }
    let causa = obj.get("causa");
    if !causa
        .and_then(Value::as_str)
        .is_some_and(|c| CAUSAS_VETO.contains(&c))
    {
        return Some(format!(
            "tiene una causa desconocida ({})",
            causa.map_or_else(|| "None".to_owned(), repr_valor)
        ));
    }
    for clave in ["motivo", "backend"] {
        if let Some(v) = obj.get(clave)
            && !v.is_null()
            && !v.is_string()
        {
            return Some(format!("tiene «{clave}» que no es texto"));
        }
    }
    if let Some(fecha) = obj.get("fecha")
        && !fecha.is_null()
        && !fecha.as_str().is_some_and(|s| re_fecha_veto().is_match(s))
    {
        return Some("tiene una fecha que no es AAAA-MM-DDTHH:MM:SSZ".to_owned());
    }
    if let Some(cve) = obj.get("cve") {
        let valido = cve.as_array().is_some_and(|lista| {
            lista
                .iter()
                .all(|c| c.as_str().is_some_and(|s| !s.trim().is_empty()))
        });
        if !valido {
            return Some("tiene una lista de CVE que no es válida".to_owned());
        }
    }
    if let Some(paquetes) = obj.get("paquetes")
        && !paquetes.is_null()
    {
        let valido = paquetes.as_object().is_some_and(|mapa| {
            mapa.iter().all(|(k, v)| {
                !k.trim().is_empty() && v.as_str().is_some_and(|s| !s.trim().is_empty())
            })
        });
        if !valido {
            return Some("tiene «paquetes» que no es un objeto de paquete a versión".to_owned());
        }
    }
    None
}

fn error_vetos_ilegibles(rutas: &RutasBrida, detalle: &str) -> ErrorMotor {
    let malos = ruta_malos(rutas);
    let marcador = ruta_marcador_vetos(rutas);
    ErrorMotor::vetos_ilegibles(format!(
        "los vetos de motores no son fiables ({malos}): {detalle}. \
         No se activa ni se propone sola ninguna versión; la instalada y la que elija la persona \
         se pueden usar. \
         Restaura el archivo de vetos desde una copia de seguridad o, para empezar sin vetos, \
         borra también {marcador}"
    ))
}

/// `validar_vetos(datos)`: valida el documento de vetos contra su esquema (fallo cerrado).
///
/// # Errors
///
/// [`ErrorMotor::VetosIlegibles`] si el documento no es un objeto de motor → lista de vetos válidos.
pub fn validar_vetos<'a>(
    rutas: &RutasBrida,
    datos: &'a Value,
) -> Result<&'a Map<String, Value>, ErrorMotor> {
    let Some(mapa) = datos.as_object() else {
        return Err(error_vetos_ilegibles(
            rutas,
            "el documento no es un objeto de motor a lista de vetos",
        ));
    };
    for (ident, crudo) in mapa {
        if !es_nombre_seguro(ident.trim()) {
            return Err(error_vetos_ilegibles(
                rutas,
                &format!("«{ident}» no es un identificador de motor válido"),
            ));
        }
        let Some(lista) = crudo.as_array() else {
            return Err(error_vetos_ilegibles(
                rutas,
                &format!("la lista de vetos de «{ident}» no es una lista"),
            ));
        };
        for (indice, entrada) in lista.iter().enumerate() {
            if let Some(motivo) = veto_invalido(entrada) {
                let numero = indice + 1;
                return Err(error_vetos_ilegibles(
                    rutas,
                    &format!("el veto {numero} de «{ident}» {motivo}"),
                ));
            }
        }
    }
    Ok(mapa)
}

fn marcar_vetos(rutas: &RutasBrida) {
    let marcador = ruta_marcador_vetos(rutas);
    if !posix::existe(&marcador) {
        let marca = format!(
            "{}\n",
            jiff::Timestamp::now().strftime("%Y-%m-%dT%H:%M:%SZ")
        );
        let _ = std::fs::write(&marcador, marca);
    }
}

/// `_documento_vetos()`: lee y valida `motores-malos.json`, fallando cerrado si falta con marca o
/// es ilegible/corrupto.
///
/// # Errors
///
/// [`ErrorMotor::VetosIlegibles`] si el archivo falta habiéndolo tenido, no se puede leer o no
/// valida contra su esquema.
pub fn documento_vetos(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorMotor> {
    let ruta = ruta_malos(rutas);
    let texto = match std::fs::read_to_string(&ruta) {
        Ok(t) => t,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            if posix::existe(&ruta_marcador_vetos(rutas)) {
                return Err(error_vetos_ilegibles(
                    rutas,
                    "el archivo no existe y este estado ya lo tenía: se ha perdido",
                ));
            }
            return Ok(Map::new());
        }
        Err(error) => {
            return Err(error_vetos_ilegibles(
                rutas,
                &format!("no se puede leer ({error})"),
            ));
        }
    };
    let valor: Value = serde_json::from_str(&texto)
        .map_err(|_| error_vetos_ilegibles(rutas, "no es un JSON válido"))?;
    let mapa = validar_vetos(rutas, &valor)?.clone();
    marcar_vetos(rutas);
    Ok(mapa)
}

/// `_asegurar_vetos()`: deja `motores-malos.json` creado vacío y marcado si no existía. Uno perdido
/// no se repone: un archivo vacío levantaría todos los vetos en silencio.
///
/// # Errors
///
/// `SinMotor` si falla la escritura en disco.
pub fn asegurar_vetos(rutas: &RutasBrida) -> Result<(), ErrorMotor> {
    let ruta = ruta_malos(rutas);
    if !posix::existe(&ruta) && !posix::existe(&ruta_marcador_vetos(rutas)) {
        util::guardar_json(Path::new(&ruta), &Value::Object(Map::new()), None)
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    }
    marcar_vetos(rutas);
    Ok(())
}

/// Nada los retiene: ni un bloqueo del registro, ni un veto, ni un aviso (`motores_vetos.SIN_FRENOS`).
const SIN_FRENOS: [&str; 1] = ["splash"];

/// ¿Es un motor que nada automático puede retener? Lo decidió la persona.
#[must_use]
pub fn sin_frenos(ident: &str) -> bool {
    SIN_FRENOS.contains(&ident)
}

/// `vetos(ident)`: vetos normalizados por versión para `ident`. Los que guardó una Brida anterior de
/// un motor sin frenos ya no cuentan.
///
/// # Errors
///
/// [`ErrorMotor::VetosIlegibles`] si el documento de vetos no es fiable.
pub fn vetos(rutas: &RutasBrida, ident: &str) -> Result<Map<String, Value>, ErrorMotor> {
    if sin_frenos(ident) {
        return Ok(Map::new());
    }
    let doc = documento_vetos(rutas)?;
    let mut res = Map::new();
    if let Some(lista) = doc.get(ident).and_then(Value::as_array) {
        for entrada in lista {
            if let Some(meta) = meta_veto(entrada)
                && let Some(ver) = meta.get("version").and_then(Value::as_str)
            {
                res.insert(ver.to_owned(), Value::Object(meta));
            }
        }
    }
    Ok(res)
}

/// `versiones_malas(ident)`: conjunto de versiones vetadas de `ident`.
///
/// # Errors
///
/// Los de [`vetos`].
pub fn versiones_malas(rutas: &RutasBrida, ident: &str) -> Result<BTreeSet<String>, ErrorMotor> {
    Ok(vetos(rutas, ident)?.into_iter().map(|(k, _)| k).collect())
}

/// `malas(ident)`: mapa versión canónica → motivo (o `None`).
///
/// # Errors
///
/// Los de [`vetos`].
pub fn malas(rutas: &RutasBrida, ident: &str) -> Result<Map<String, Value>, ErrorMotor> {
    let mut res = Map::new();
    for meta in vetos(rutas, ident)?.values() {
        if let Some(obj) = meta.as_object()
            && let Some(ver) = obj.get("version").and_then(Value::as_str)
        {
            let motivo = obj.get("motivo").cloned().unwrap_or(Value::Null);
            res.insert(nombre_version(ver), motivo);
        }
    }
    Ok(res)
}

/// `fuentes_pines(version, ident)`: conjuntos de pines desde el sufijo (`+t2.15`) y el registro.
pub fn fuentes_pines(
    reg: &Map<String, Value>,
    version: &str,
    ident: Option<&str>,
) -> Vec<BTreeMap<String, String>> {
    let mut fuentes = Vec::new();
    let sufijo = &version[base_identidad(version).len()..];
    if let Some(cap) = re_sufijo_torch().captures(sufijo) {
        let mut mapa = BTreeMap::new();
        mapa.insert("torch".to_owned(), cap[1].to_owned());
        fuentes.push(mapa);
    }
    if let Some(ident) = ident {
        let clave = resolver(reg, ident);
        let pines = reg
            .get(&clave)
            .and_then(Value::as_object)
            .map_or_default(pines_dependencias);
        fuentes.push(pines);
    }
    fuentes
}

/// `pines_identidad(version, ident)`: primer conjunto de pines que describe la identidad.
pub fn pines_identidad(
    reg: &Map<String, Value>,
    version: &str,
    ident: Option<&str>,
) -> BTreeMap<String, String> {
    fuentes_pines(reg, version, ident)
        .into_iter()
        .next()
        .unwrap_or_default()
}

/// `_aplica_identidad(meta, version, ident)`.
pub fn aplica_identidad(
    reg: &Map<String, Value>,
    meta: &Map<String, Value>,
    version: &str,
    ident: &str,
) -> bool {
    let meta_ver = meta.get("version").and_then(Value::as_str).unwrap_or("");
    if base_identidad(meta_ver) != base_identidad(version) {
        return false;
    }
    let Some(paquetes) = meta
        .get("paquetes")
        .and_then(Value::as_object)
        .filter(|p| !p.is_empty())
    else {
        return true;
    };
    if version[base_identidad(version).len()..].is_empty() {
        return true;
    }
    let fuentes = fuentes_pines(reg, version, Some(ident));
    for (paquete, vetada_val) in paquetes {
        let vetada = vetada_val.as_str().unwrap_or("");
        if fuentes
            .iter()
            .any(|f| pin_coincide(f.get(paquete).map_or("", String::as_str), vetada))
        {
            return true;
        }
        if !fuentes
            .iter()
            .any(|f| f.get(paquete).is_some_and(|v| !v.is_empty()))
        {
            return true;
        }
    }
    false
}

/// `_vetada(version, malos, ident)`: con o sin `v` y teniendo en cuenta identidad compuesta.
///
/// # Errors
///
/// [`ErrorMotor::VetosIlegibles`] si hay `ident` y el archivo de vetos no es fiable.
pub fn vetada(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    version: &str,
    malos: &BTreeSet<String>,
    ident: Option<&str>,
) -> Result<bool, ErrorMotor> {
    let sv = sin_v(version);
    let con_v = format!("v{sv}");
    if malos.contains(version) || malos.contains(&sv) || malos.contains(&con_v) {
        return Ok(true);
    }
    let Some(ident) = ident.filter(|i| !i.is_empty() && !malos.is_empty()) else {
        return Ok(false);
    };
    let mapa = vetos(rutas, ident)?;
    Ok(mapa
        .values()
        .filter_map(Value::as_object)
        .any(|meta| aplica_identidad(reg, meta, version, ident)))
}

/// `_veto_cve(ident, version)`: el veto CVE que alcanza a esa identidad, si existe.
///
/// # Errors
///
/// Los de [`vetos`].
pub fn veto_cve(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    for meta in vetos(rutas, ident)?.values() {
        if let Some(obj) = meta.as_object()
            && let Some(mv) = obj.get("version").and_then(Value::as_str)
            && base_identidad(mv) == base_identidad(version)
            && aplica_identidad(reg, obj, version, ident)
            && obj.get("causa").and_then(Value::as_str) == Some("cve")
        {
            return Ok(Some(obj.clone()));
        }
    }
    Ok(None)
}

/// `_meta_propio(ident, version)`: veto no-CVE que alcanza a esa identidad, o `None`.
///
/// # Errors
///
/// Los de [`vetos`].
pub fn meta_propio(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    for meta in vetos(rutas, ident)?.values() {
        if let Some(obj) = meta.as_object()
            && let Some(mv) = obj.get("version").and_then(Value::as_str)
            && base_identidad(mv) == base_identidad(version)
            && obj.get("causa").and_then(Value::as_str) != Some("cve")
            && aplica_identidad(reg, obj, version, ident)
        {
            return Ok(Some(obj.clone()));
        }
    }
    Ok(None)
}

/// `_veto_alcanza(meta, version, ident)`.
pub fn veto_alcanza(
    reg: &Map<String, Value>,
    meta: &Map<String, Value>,
    version: &str,
    ident: &str,
) -> bool {
    let sv = sin_v(version);
    let con_v = format!("v{sv}");
    if let Some(mv) = meta.get("version").and_then(Value::as_str)
        && (mv == version || mv == sv || mv == con_v)
    {
        return true;
    }
    aplica_identidad(reg, meta, version, ident)
}

fn epoch_utc(fecha: Option<&str>) -> Option<f64> {
    let texto = fecha?;
    let ts: jiff::Timestamp = texto.parse().ok()?;
    let segs = ts.as_second();
    #[expect(
        clippy::cast_precision_loss,
        reason = "epoch en segundos cabe exacto en f64 hasta miles de años"
    )]
    #[expect(
        clippy::as_conversions,
        reason = "i64 a f64 necesario para aritmética de días equivalente a calendar.timegm"
    )]
    Some(segs as f64)
}

/// `vetos_vencidos(ident, ahora)`: vetos no-CVE listos para reprobar (cambió el backend, sin
/// fecha/backend o pasaron `VETO_DIAS`).
///
/// # Errors
///
/// Los de [`vetos`].
pub fn vetos_vencidos(
    rutas: &RutasBrida,
    ident: &str,
    ahora: Option<f64>,
) -> Result<Vec<Map<String, Value>>, ErrorMotor> {
    #[expect(
        clippy::cast_precision_loss,
        reason = "epoch en segundos cabe exacto en f64"
    )]
    #[expect(clippy::as_conversions, reason = "i64 a f64 equivalente a time.time()")]
    let ahora = ahora.unwrap_or_else(|| jiff::Timestamp::now().as_second() as f64);
    let actual = huella_backend(rutas, None);
    let mut res = Vec::new();
    for val in vetos(rutas, ident)?.values() {
        let Some(meta) = val.as_object() else {
            continue;
        };
        if meta.get("causa").and_then(Value::as_str) == Some("cve") {
            continue;
        }
        let fecha = epoch_utc(meta.get("fecha").and_then(Value::as_str));
        let backend_veto = meta.get("backend").and_then(Value::as_str);
        let cambio_backend = backend_veto.is_some_and(|b| b != actual);
        // reloj: una versión que falló sigue vetada
        let dias = fecha.map(|f| (ahora - f) / 86_400.0);
        if backend_veto.is_none() || cambio_backend || dias.is_none_or(|d| d >= VETO_DIAS) {
            let mut fila = meta.clone();
            let dias_red = dias.map(|d| (d * 10.0).round() / 10.0);
            fila.insert("dias".to_owned(), dias_red.map_or(Value::Null, Value::from));
            fila.insert(
                "motivo_reprueba".to_owned(),
                Value::from(if cambio_backend {
                    "cambió la versión del servicio local"
                } else {
                    "pasaron 7 días o el veto es del formato antiguo"
                }),
            );
            res.push(fila);
        }
    }
    Ok(res)
}

/// Si una rehabilitación fue iniciada por la persona o de forma automática.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OrigenRehabilitacion {
    /// Decisión explícita de la persona.
    Manual,
    /// Reprueba o saneo automático del backend.
    Automatica,
}

impl OrigenRehabilitacion {
    const fn es_automatica(self) -> bool {
        matches!(self, Self::Automatica)
    }
}

fn auditar_rehabilitacion(
    rutas: &RutasBrida,
    ident: &str,
    version: &str,
    motivo: &str,
    origen: OrigenRehabilitacion,
) -> Result<(), ErrorMotor> {
    let ruta = rutas.estado("estado.json");
    // El mismo cerrojo que `barra::anotar`: los dos escriben este archivo.
    let _cerrojo = Cerrojo::tomar(Path::new(&format!("{ruta}.lock")))
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    let mut datos = match util::leer_json(Path::new(&ruta)) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let mut fila = datos
        .get(ident)
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    let mut historial: Vec<Value> = fila
        .get("rehabilitaciones")
        .and_then(Value::as_array)
        .map_or_default(|l| l.iter().filter(|x| x.is_object()).cloned().collect());
    if historial.len() > 9 {
        let inicio = historial.len() - 9;
        historial.drain(0..inicio);
    }
    let mut registro_reh = Map::new();
    registro_reh.insert("version".to_owned(), Value::from(version));
    registro_reh.insert("fecha".to_owned(), Value::from(super::fecha_utc()));
    registro_reh.insert("motivo".to_owned(), Value::from(motivo));
    registro_reh.insert("automatica".to_owned(), Value::Bool(origen.es_automatica()));
    registro_reh.insert(
        "backend".to_owned(),
        Value::from(huella_backend(rutas, None)),
    );
    historial.push(Value::Object(registro_reh));
    fila.insert("rehabilitaciones".to_owned(), Value::Array(historial));
    datos.insert(ident.to_owned(), Value::Object(fila));
    util::guardar_json(Path::new(&ruta), &Value::Object(datos), None)
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))
}

/// Modo de toma del cerrojo de vetos (evita reentrancia en `flock`).
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UsoCandado {
    /// Adquiere `motores-vetos.lock` durante la operación.
    Tomar,
    /// Quien llama ya posee el cerrojo.
    YaTomado,
}

/// `_rehabilitar(...)`: retira vetos no-CVE que alcanzan `version`, audita y restaura pin si toca.
///
/// # Errors
///
/// `VetosIlegibles` si los vetos no son fiables o `SinMotor` si falla la escritura.
pub fn rehabilitar_interno(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    motivo: &str,
    origen: OrigenRehabilitacion,
    uso_candado: UsoCandado,
) -> Result<Map<String, Value>, ErrorMotor> {
    let _candado = if uso_candado == UsoCandado::Tomar {
        let ruta_lock = ruta_candado_vetos(rutas);
        Some(
            Cerrojo::tomar(Path::new(&ruta_lock))
                .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?,
        )
    } else {
        None
    };
    let mut doc = documento_vetos(rutas)?;
    let entradas: Vec<Value> = doc
        .get(ident)
        .and_then(Value::as_array)
        .map_or_default(|l| {
            l.iter()
                .filter(|e| meta_veto(e).is_some())
                .cloned()
                .collect()
        });
    let quedan: Vec<Value> = entradas
        .iter()
        .filter(|e| {
            let Some(meta) = meta_veto(e) else {
                return false;
            };
            meta.get("causa").and_then(Value::as_str) == Some("cve")
                || !veto_alcanza(reg, &meta, version, ident)
        })
        .cloned()
        .collect();
    let retirada = quedan.len() != entradas.len();
    if retirada {
        if quedan.is_empty() {
            doc.shift_remove(ident);
        } else {
            doc.insert(ident.to_owned(), Value::Array(quedan));
        }
        util::guardar_json(Path::new(&ruta_malos(rutas)), &Value::Object(doc), None)
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
        marcar_vetos(rutas);
        auditar_rehabilitacion(rutas, ident, version, motivo, origen)?;
        if let Some(desde) = reversion_de(rutas, ident)
            .get("desde")
            .and_then(Value::as_str)
            && desde.len() >= 7
            && base_identidad(version) == format!("c-{}", &desde[..7])
        {
            let _ = restaurar_pin(rutas, ident);
        }
    }
    let mut salida = Map::new();
    salida.insert("version".to_owned(), Value::from(version));
    salida.insert("rehabilitada".to_owned(), Value::Bool(retirada));
    salida.insert("motivo".to_owned(), Value::from(motivo));
    salida.insert("automatica".to_owned(), Value::Bool(origen.es_automatica()));
    Ok(salida)
}

/// `rehabilitar_version(ident, version, motivo, origen)`.
///
/// # Errors
///
/// `SinMotor` si el motivo está vacío o la versión tiene un veto CVE; `VetosIlegibles` si el
/// documento de vetos no es fiable.
pub fn rehabilitar_version(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    motivo: &str,
    origen: OrigenRehabilitacion,
) -> Result<Map<String, Value>, ErrorMotor> {
    let motivo = motivo.trim();
    if motivo.is_empty() {
        return Err(ErrorMotor::sin_motor(
            "rehabilitar una versión exige un motivo documentado",
        ));
    }
    let ruta_lock = ruta_candado_vetos(rutas);
    let _candado =
        Cerrojo::tomar(Path::new(&ruta_lock)).map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    if veto_cve(rutas, reg, ident, version)?.is_some() {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: el veto es de seguridad (CVE) y no se rehabilita; actualiza el motor"
        )));
    }
    rehabilitar_interno(
        rutas,
        reg,
        ident,
        version,
        motivo,
        origen,
        UsoCandado::YaTomado,
    )
}

/// `_anotar_malo(ident, version, motivo, causa)`.
///
/// # Errors
///
/// `VetosIlegibles` si el documento de vetos existente es corrupto o faltó habiéndolo tenido, o
/// `SinMotor` si falla el disco.
pub fn anotar_malo(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    motivo: Option<&str>,
    causa: &str,
) -> Result<(), ErrorMotor> {
    if sin_frenos(ident) {
        return Ok(());
    }
    let causa = if CAUSAS_VETO.contains(&causa) {
        causa
    } else {
        "version"
    };
    let ruta_lock = ruta_candado_vetos(rutas);
    let _candado =
        Cerrojo::tomar(Path::new(&ruta_lock)).map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    if causa == "entorno" {
        let _ = rehabilitar_interno(
            rutas,
            reg,
            ident,
            version,
            "el fallo fue del entorno, no de la versión",
            OrigenRehabilitacion::Automatica,
            UsoCandado::YaTomado,
        );
        return Ok(());
    }
    let mut doc = documento_vetos(rutas)?;
    let mut entradas: Vec<Map<String, Value>> = doc
        .get(ident)
        .and_then(Value::as_array)
        .map_or_default(|l| l.iter().filter_map(meta_veto).collect());
    let canonica = nombre_version(version);
    let indices_previos: Vec<usize> = entradas
        .iter()
        .enumerate()
        .filter(|(_, e)| {
            e.get("version")
                .and_then(Value::as_str)
                .is_some_and(|v| nombre_version(v) == canonica)
        })
        .map(|(i, _)| i)
        .collect();
    if indices_previos
        .iter()
        .any(|&i| entradas[i].get("causa").and_then(Value::as_str) == Some("cve"))
        && causa != "cve"
    {
        return Ok(());
    }
    let motivo_limpio: String = motivo
        .filter(|m| !m.is_empty())
        .unwrap_or("la prueba de humo no pasó")
        .chars()
        .take(300)
        .collect();
    let fecha_utc = jiff::Timestamp::now()
        .strftime("%Y-%m-%dT%H:%M:%SZ")
        .to_string();
    if let Some(&primero) = indices_previos.first() {
        if causa == "persona" {
            entradas[primero].insert("motivo".to_owned(), Value::from(motivo_limpio));
            entradas[primero].insert("causa".to_owned(), Value::from(causa));
        } else {
            // Volvió a fallar con este backend: sin renovarlo, el veto seguía vencido.
            entradas[primero].insert(
                "backend".to_owned(),
                Value::from(huella_backend(rutas, None)),
            );
        }
        entradas[primero].insert("fecha".to_owned(), Value::from(fecha_utc));
        doc.insert(
            ident.to_owned(),
            Value::Array(entradas.into_iter().map(Value::Object).collect()),
        );
        util::guardar_json(Path::new(&ruta_malos(rutas)), &Value::Object(doc), None)
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
        marcar_vetos(rutas);
        return Ok(());
    }
    let mut nueva = Map::new();
    nueva.insert("version".to_owned(), Value::from(version));
    nueva.insert("motivo".to_owned(), Value::from(motivo_limpio));
    nueva.insert("fecha".to_owned(), Value::from(fecha_utc));
    nueva.insert(
        "backend".to_owned(),
        Value::from(huella_backend(rutas, None)),
    );
    nueva.insert("causa".to_owned(), Value::from(causa));
    entradas.push(nueva);
    doc.insert(
        ident.to_owned(),
        Value::Array(entradas.into_iter().map(Value::Object).collect()),
    );
    util::guardar_json(Path::new(&ruta_malos(rutas)), &Value::Object(doc), None)
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    marcar_vetos(rutas);
    Ok(())
}

/// `retirar_version(ident, version, vuelve_a)`.
///
/// # Errors
///
/// Los de [`anotar_malo`] o fallo de disco al guardar `motores-instalados.json`.
pub fn retirar_version(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    vuelve_a: Option<&str>,
) -> Result<(), ErrorMotor> {
    anotar_malo(
        rutas,
        reg,
        ident,
        version,
        Some("retirada por la persona tras una vuelta atrás"),
        "persona",
    )?;
    if let Some(vuelve) = vuelve_a.filter(|v| !v.is_empty()) {
        let ruta = ruta_instalados(rutas);
        let mut inst = match util::leer_json(Path::new(&ruta)) {
            Some(Value::Object(m)) => m,
            _ => Map::new(),
        };
        if let Some(Value::Object(fila)) = inst.get(ident).cloned()
            && fila.contains_key("verificada")
        {
            let mut nueva = Map::new();
            for (k, v) in fila {
                if k != "verificada_anterior" {
                    nueva.insert(k, v);
                }
            }
            nueva.insert("verificada".to_owned(), Value::from(sin_v(vuelve)));
            inst.insert(ident.to_owned(), Value::Object(nueva));
            util::guardar_json(Path::new(&ruta), &Value::Object(inst), None)
                .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
        }
    }
    Ok(())
}

/// `_reversion_de(ident)`: entrada de reversión de pin para `ident`.
pub fn reversion_de(rutas: &RutasBrida, ident: &str) -> Map<String, Value> {
    match util::leer_json(Path::new(&ruta_reversiones_pin(rutas))) {
        Some(Value::Object(datos)) => datos
            .get(ident)
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default(),
        _ => Map::new(),
    }
}

/// `pin_revertido(ident)`: commit de 40 hex al que vuelve el canal, o `None`.
pub fn pin_revertido(rutas: &RutasBrida, ident: &str) -> Option<String> {
    let commit = reversion_de(rutas, ident)
        .get("commit")
        .and_then(Value::as_str)?
        .to_lowercase();
    es_commit(&commit).then_some(commit)
}

/// `revertir_pin(ident, commit_malo, commit_anterior, motivo)`.
///
/// # Errors
///
/// Los de [`anotar_malo`] o error de escritura al guardar `motores-pin-revertido.json`.
pub fn revertir_pin(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    commit_malo: Option<&str>,
    commit_anterior: &str,
    motivo: &str,
) -> Result<bool, ErrorMotor> {
    let anterior_min = commit_anterior.to_lowercase();
    if !es_commit(&anterior_min) {
        return Ok(false);
    }
    let origen_actual = reg
        .get(ident)
        .and_then(Value::as_object)
        .and_then(|m| m.get("origen"))
        .and_then(Value::as_object)
        .and_then(|o| o.get("commit"))
        .and_then(Value::as_str)
        .map(str::to_lowercase);
    if let Some(malo) = commit_malo {
        let malo_min = malo.to_lowercase();
        if es_commit(&malo_min) {
            anotar_malo(
                rutas,
                reg,
                ident,
                &format!("c-{}", &malo_min[..7]),
                Some(motivo),
                "version",
            )?;
        }
    }
    let ruta = ruta_reversiones_pin(rutas);
    let mut datos = match util::leer_json(Path::new(&ruta)) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let mut entrada = Map::new();
    entrada.insert("commit".to_owned(), Value::from(anterior_min));
    entrada.insert("revertido".to_owned(), Value::from(super::fecha_utc()));
    entrada.insert(
        "desde".to_owned(),
        commit_malo.map_or(Value::Null, |m| Value::from(m.to_lowercase())),
    );
    let motivo_corto: String = motivo.chars().take(300).collect();
    entrada.insert("motivo".to_owned(), Value::from(motivo_corto));
    entrada.insert(
        "pin_del_registro".to_owned(),
        origen_actual.map_or(Value::Null, Value::String),
    );
    datos.insert(ident.to_owned(), Value::Object(entrada));
    util::guardar_json(Path::new(&ruta), &Value::Object(datos), None)
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    Ok(true)
}

/// `restaurar_pin(ident)`: retira la reversión de pin de `ident`.
///
/// # Errors
///
/// `SinMotor` si falla la escritura en disco.
pub fn restaurar_pin(rutas: &RutasBrida, ident: &str) -> Result<bool, ErrorMotor> {
    let ruta = ruta_reversiones_pin(rutas);
    let Some(Value::Object(mut datos)) = util::leer_json(Path::new(&ruta)) else {
        return Ok(false);
    };
    if datos.shift_remove(ident).is_none() {
        return Ok(false);
    }
    util::guardar_json(Path::new(&ruta), &Value::Object(datos), None)
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    Ok(true)
}

/// `version_verificada(ident)`: última verificada efectiva (estado o semilla del registro).
///
/// # Errors
///
/// `SinMotor` si el esquema del origen del motor es inválido.
pub fn version_verificada(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let origen = reg
        .get(&clave)
        .and_then(Value::as_object)
        .and_then(|m| m.get("origen"))
        .and_then(Value::as_object);
    let canal_m = canal(origen)?;
    let fijada = version_fijada_de(origen, ident)?;
    if matches!(canal_m, CANAL_FIJADA | CANAL_CONGELADA) {
        return match fijada {
            Some(f) => Ok(Some(sin_v(&f))),
            None => ultima_verificada_de(origen, ident),
        };
    }
    let semilla = ultima_verificada_de(origen, ident)?;
    if canal_m != CANAL_VERIFICADA {
        return Ok(semilla);
    }
    let guardada = util::leer_json(Path::new(&ruta_instalados(rutas)))
        .and_then(|v| v.as_object().and_then(|m| m.get(ident)).cloned())
        .and_then(|f| f.as_object().and_then(|o| o.get("verificada")).cloned())
        .and_then(|v| v.as_str().map(sin_v))
        .unwrap_or_default();
    if !guardada.is_empty()
        && estable_o_compilacion(&guardada)
        && semilla
            .as_deref()
            .is_none_or(|s| clave_version(&guardada) >= clave_version(s))
    {
        return Ok(Some(guardada));
    }
    Ok(semilla)
}
