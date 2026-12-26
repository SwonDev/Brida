//! Volumen de datos, guardas de destino, rutas de runtimes, detección de binarios y versiones,
//! selección por modalidad, candidatos, ausentes necesarios y entornos aislados
//! (`gestor_modelos/motores.py`).

use std::collections::{BTreeMap, BTreeSet};

use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use serde_json::{Map, Value};

use crate::almacenamiento::{self, IdentidadRaiz};
use crate::montajes::{self, EstadoRuta};
use crate::motores::ErrorMotor;
use crate::motores::catalogo::{
    RAIZ_DEDICADOS, es_dedicado, instalable_spec, orden_propia, preferencia_modalidad, resolver,
};
use crate::motores::decisiones::{activa_autorizada, activa_frenada, bloqueado, legado_frenado};
use crate::motores::estado::{ruta_instalados, ubicaciones};
use crate::motores::versiones::es_nombre_seguro;
use crate::pesos_estado::Estado;
use crate::{RutasBrida, idioma, posix, util};

/// `migrar_ficha_volumen()`: migra la ficha caducada `volumen-nvme.json` de `rutas`.
pub fn migrar_ficha_volumen(rutas: &RutasBrida, sello_fecha: Option<&str>) -> Map<String, Value> {
    let ruta = rutas.estado(almacenamiento::ARCHIVO_VOLUMEN_NVME);
    almacenamiento::migrar_volumen_nvme(Path::new(&ruta), rutas.entorno(), None, sello_fecha)
}

/// `identidad_nvme()`: identidad de `rutas.nvme()` resuelta contra `almacenamiento.json`.
///
/// # Errors
///
/// `NoPortado` si la verificación del volumen requiere token TOFU de red.
pub fn identidad_nvme(rutas: &RutasBrida) -> Result<IdentidadRaiz, ErrorMotor> {
    let _ = migrar_ficha_volumen(rutas, None);
    almacenamiento::identidad_raiz(rutas.nvme(), rutas.entorno(), None)
        .map_err(|e| ErrorMotor::no_portado(e.to_string()))
}

/// `volumen_confiable()`: si `rutas.nvme()` es confiable (`verificada` o `local`; en pruebas
/// aisladas siempre `true`).
pub fn volumen_confiable(rutas: &RutasBrida) -> bool {
    if rutas.aislado() {
        return true;
    }
    identidad_nvme(rutas).is_ok_and(|id| id.confianza.es_confiable())
}

/// `_accesible(ruta)`: la ruta existe y ningún tramo pasa por un montaje inaccesible.
pub fn accesible(rutas: &RutasBrida, ruta: &str) -> bool {
    montajes::realpath_seguro(
        ruta,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    )
    .is_some()
}

/// `_no_responde(ruta)`: comprobar `ruta` obligaría a entrar en un montaje inaccesible.
pub fn no_responde(rutas: &RutasBrida, ruta: &str) -> bool {
    montajes::inaccesible(
        ruta,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    )
}

/// `_no_responde_enlace(ruta)`: como [`no_responde`], sin seguir el último tramo.
pub fn no_responde_enlace(rutas: &RutasBrida, ruta: &str) -> bool {
    montajes::inaccesible_sin_seguir(
        ruta,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    )
}

/// `nvme_montado()`: `rutas.nvme()` existe como directorio accesible y es confiable.
pub fn nvme_montado(rutas: &RutasBrida) -> bool {
    let estado = montajes::estado_ruta(
        rutas.nvme(),
        montajes::UltimoTramo::Seguir,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    );
    let EstadoRuta::Existe(real) = estado else {
        return false;
    };
    if !posix::es_directorio(&real) {
        return false;
    }
    if rutas.aislado() {
        return true;
    }
    identidad_nvme(rutas).is_ok_and(|id| id.confianza.es_confiable())
}

/// `_raices_del_volumen(nvme)`: raíces de texto que cuentan como el volumen de datos.
pub fn raices_del_volumen(nvme: &str) -> Vec<String> {
    if !nvme.starts_with('/') {
        return Vec::new();
    }
    let norm = posix::normalizar(nvme);
    let mut candidatos = BTreeSet::new();
    candidatos.insert(norm.clone());
    candidatos.insert(posix::normalizar(&posix::directorio(&norm)));
    let partes: Vec<&str> = norm.split('/').collect();
    if let (Some(&"Volumes"), Some(&nombre)) = (partes.get(1), partes.get(2))
        && !nombre.is_empty()
    {
        candidatos.insert(posix::normalizar(&format!("/Volumes/{nombre}")));
    }
    candidatos.into_iter().collect()
}

/// `en_volumen_de_datos(nvme, raiz)`: comparación de texto macOS, sin tocar el disco.
pub fn en_volumen_de_datos(nvme: &str, raiz: &str) -> bool {
    if !raiz.starts_with('/') {
        return false;
    }
    raices_del_volumen(nvme)
        .iter()
        .any(|volumen| montajes::contiene(volumen, raiz))
}

/// `destino_instalable(rutas, destino)`: guarda única de destino para runtimes.
pub fn destino_instalable(rutas: &RutasBrida, destino: &str) -> bool {
    if !destino.starts_with('/') {
        return false;
    }
    let (estado, real) = montajes::real_de_la_ruta(
        destino,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    );
    if matches!(estado, EstadoRuta::Inaccesible) {
        return false;
    }
    let resuelto = real
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| posix::normalizar(destino));
    let Ok(identidad) = almacenamiento::identidad_raiz(&resuelto, rutas.entorno(), None) else {
        return false;
    };
    if identidad.tipo == "red" || !identidad.confianza.es_confiable() {
        return false;
    }
    if montajes::en_volumen_de_red(&resuelto) {
        return false;
    }
    if en_volumen_de_datos(rutas.nvme(), &resuelto) {
        nvme_montado(rutas)
    } else {
        true
    }
}

/// `destino_runtime_disponible(rutas, reg, ident)`.
pub fn destino_runtime_disponible(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> bool {
    let Ok(destino) = carpeta(rutas, reg, ident) else {
        return false;
    };
    destino_instalable(rutas, &destino)
}

/// `_exigir_destino(rutas, reg, ident, mensaje)`: falla cerrado si el destino no es instalable.
///
/// # Errors
///
/// `SinMotor` si el destino no puede resolverse, cae en red o el volumen no está conectado.
pub fn exigir_destino(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    mensaje: &str,
) -> Result<(), ErrorMotor> {
    let destino = carpeta(rutas, reg, ident).map_err(|error| {
        ErrorMotor::sin_motor(format!(
            "no se puede resolver el destino del runtime: {error}"
        ))
    })?;
    if let Ok(identidad) = almacenamiento::identidad_raiz(&destino, rutas.entorno(), None)
        && identidad.tipo == "red"
    {
        let punto = identidad.punto.as_deref().unwrap_or("un volumen de red");
        let conf = identidad.confianza.as_str();
        return Err(ErrorMotor::sin_motor(format!(
            "los runtimes nunca se instalan en red: {destino} está en {punto} ({conf}); \
             elige un disco de este Mac o uno conectado directamente"
        )));
    }
    if !destino_runtime_disponible(rutas, reg, ident) {
        let aviso = almacenamiento::aviso_sin_almacen(&destino, rutas.entorno());
        return Err(ErrorMotor::sin_motor(format!("{aviso}: {mensaje}")));
    }
    Ok(())
}

/// `en_nvme(ident)`: dedicados del registro o motores migrados al volumen de datos.
pub fn en_nvme(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> bool {
    if es_dedicado(reg, ident) {
        return true;
    }
    ubicaciones(rutas)
        .get(ident)
        .and_then(Value::as_object)
        .and_then(|u| u.get("ubicacion"))
        .and_then(Value::as_str)
        == Some("nvme")
}

/// `en_raiz_nvme(ruta)`: si la carpeta padre de `ruta` cuelga de `rutas.runtimes_dedicados()`.
pub fn en_raiz_nvme(rutas: &RutasBrida, ruta: &str) -> bool {
    let home = rutas.entorno().home_para_expandir();
    let cwd = rutas.entorno().cwd();
    let (estado_raiz, raiz) = montajes::real_de_la_ruta(rutas.runtimes_dedicados(), home, cwd);
    let Some(raiz) =
        raiz.filter(|r| !r.is_empty() && !matches!(estado_raiz, EstadoRuta::Inaccesible))
    else {
        return false;
    };
    let padre = posix::directorio(ruta);
    let (estado_ruta, real) = montajes::real_de_la_ruta(&padre, home, cwd);
    let Some(real) =
        real.filter(|r| !r.is_empty() && !matches!(estado_ruta, EstadoRuta::Inaccesible))
    else {
        return false;
    };
    posix::cuelga_de(&real, &raiz) == Some(true)
}

/// `ruta_registro(valor)`: expande `{ordenes}`, `{runtimes_dedicados}` y `~` según `rutas`.
pub fn ruta_registro(rutas: &RutasBrida, valor: &str) -> String {
    if let Some(nombre) = valor.strip_prefix("{ordenes}/") {
        return orden_propia(rutas, nombre);
    }
    let texto = if valor == RAIZ_DEDICADOS {
        rutas.runtimes_dedicados().to_owned()
    } else if let Some(cola) = valor.strip_prefix(&format!("{RAIZ_DEDICADOS}/")) {
        format!("{}/{cola}", rutas.runtimes_dedicados())
    } else {
        valor.to_owned()
    };
    rutas.entorno().expandir(&texto)
}

/// `carpeta(ident)`: carpeta base del motor bajo `runtimes` o `runtimes_dedicados`.
///
/// # Errors
///
/// `SinMotor` si el campo `carpeta` del registro no es un nombre seguro.
pub fn carpeta(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<String, ErrorMotor> {
    let clave = resolver(reg, ident);
    let nombre_campo = reg
        .get(&clave)
        .and_then(Value::as_object)
        .and_then(|m| m.get("carpeta"));
    let nombre = match nombre_campo {
        None | Some(Value::Null) => ident,
        Some(Value::String(s)) if es_nombre_seguro(s) => s.as_str(),
        _ => {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident}: la carpeta del registro no es un nombre seguro"
            )));
        }
    };
    let raiz = if en_nvme(rutas, reg, ident) {
        rutas.runtimes_dedicados()
    } else {
        rutas.runtimes()
    };
    Ok(posix::unir(raiz, &[nombre]))
}

/// `binario_instalado(m, destino)`: une `destino` y `m["binario"]`.
pub fn binario_instalado(m: &Map<String, Value>, destino: &str) -> String {
    let bin = m.get("binario").and_then(Value::as_str).unwrap_or("");
    posix::unir(destino, &[bin])
}

/// `actual_legado(m)`: enlace `actual` derivado de `binario_legado` (`…/actual/<binario>`).
pub fn actual_legado(rutas: &RutasBrida, m: &Map<String, Value>) -> Option<String> {
    let legado = m.get("binario_legado").and_then(Value::as_str)?;
    let (prefijo, _) = legado.split_once("/actual/")?;
    Some(ruta_registro(rutas, &format!("{prefijo}/actual")))
}

/// `_version_legada(m)`: destino del enlace `actual` del árbol legado, si es seguro.
pub fn version_legada(rutas: &RutasBrida, m: &Map<String, Value>) -> Option<String> {
    let enlace = actual_legado(rutas, m)?;
    if no_responde_enlace(rutas, &enlace) {
        return None;
    }
    let destino = std::fs::read_link(&enlace).ok()?;
    let texto = destino.to_string_lossy().into_owned();
    es_nombre_seguro(&texto).then_some(texto)
}

/// `version_instalada(ident)`: destino del enlace `actual` del registro o del árbol legado.
///
/// # Errors
///
/// `SinMotor` si el campo `carpeta` del registro no es un nombre seguro.
pub fn version_instalada(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let m = reg.get(&clave).and_then(Value::as_object);
    let en_raiz = m.is_some_and(|m| {
        m.get("gestion").and_then(Value::as_str) == Some("actualizador")
            && crate::json_py::verdadero(m.get("version_raiz"))
            && crate::json_py::verdadero(m.get("raiz"))
    });
    let base = if en_raiz {
        let raiz = m
            .and_then(|o| o.get("raiz"))
            .and_then(Value::as_str)
            .unwrap_or("");
        ruta_registro(rutas, raiz)
    } else {
        carpeta(rutas, reg, ident)?
    };
    let actual = posix::unir(&base, &["actual"]);
    if no_responde_enlace(rutas, &actual) {
        return Ok(None);
    }
    if let Ok(destino) = std::fs::read_link(&actual) {
        return Ok(Some(destino.to_string_lossy().into_owned()));
    }
    if let Some(m) = m
        && let Some(legado) = actual_legado(rutas, m)
        && !no_responde_enlace(rutas, &legado)
        && let Ok(destino) = std::fs::read_link(&legado)
    {
        return Ok(Some(destino.to_string_lossy().into_owned()));
    }
    Ok(m.and_then(|m| version_del_paquete(rutas, m)))
}

/// `_version_del_paquete(m)`: la de un motor de Python que se instaló por fuera del registro y sigue en uso (`binario_legado`):
/// no tiene carpetas por versión, la dice su paquete.
fn version_del_paquete(rutas: &RutasBrida, m: &Map<String, Value>) -> Option<String> {
    let paquete = m.get("origen")?.get("paquete")?.as_str()?;
    let binario = ruta_registro(rutas, m.get("binario_legado")?.as_str()?);
    if paquete.is_empty() || no_responde(rutas, &binario) || !posix::es_archivo(&binario) {
        return None;
    }
    let lib = posix::unir(&posix::directorio(&posix::directorio(&binario)), &["lib"]);
    let nombre = paquete.to_lowercase().replace(['-', '.'], "_");
    let listar = |carpeta: &str| {
        let mut nombres: Vec<String> = std::fs::read_dir(carpeta)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .collect();
        nombres.sort();
        nombres
    };
    listar(&lib)
        .iter()
        .filter(|l| l.starts_with("python3"))
        .flat_map(|l| listar(&posix::unir(&lib, &[l, "site-packages"])))
        .find_map(|n| {
            let bajo = n.to_lowercase();
            let version = bajo
                .strip_prefix(&nombre)?
                .strip_prefix('-')?
                .strip_suffix(".dist-info")?;
            let valida = version.starts_with(|c: char| c.is_ascii_digit())
                && version
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '+' | '!'));
            valida.then(|| version.to_owned())
        })
}

/// `programa(ident)`: el ejecutable que abre Brida para ese motor, esté o no y se pueda usar o no.
fn programa(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> Option<String> {
    let m = reg.get(ident)?.as_object()?;
    let binario = m.get("binario")?.as_str().filter(|b| !b.is_empty())?;
    if m.get("gestion").and_then(Value::as_str) != Some("registro") {
        return Some(ruta_registro(rutas, binario));
    }
    let propio = binario_instalado(
        m,
        &posix::unir(&carpeta(rutas, reg, ident).ok()?, &["actual"]),
    );
    let legado = m
        .get("binario_legado")
        .and_then(Value::as_str)
        .filter(|b| !b.is_empty())
        .map(|b| ruta_registro(rutas, b));
    Some(match legado {
        Some(legado)
            if !no_responde(rutas, &propio)
                && !posix::es_archivo(&propio)
                && !no_responde(rutas, &legado)
                && posix::existe(&legado) =>
        {
            legado
        }
        _ => propio,
    })
}

/// `_identidad(ruta)`: con qué programa exacto se hizo una comprobación; si se cambia, aquella deja de valer.
fn identidad(ruta: &str) -> Option<Value> {
    let info = std::fs::metadata(ruta).ok()?;
    let cambiado = i128::from(info.mtime()) * 1_000_000_000 + i128::from(info.mtime_nsec());
    Some(serde_json::json!([
        util::realpath(ruta),
        info.ino(),
        info.len(),
        i64::try_from(cambiado).ok()?
    ]))
}

/// `estado_programa(ident)`: si el motor está. Lo que no arranca lo apunta la comprobación diaria del original.
pub fn estado_programa(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> Estado {
    let clave = resolver(reg, ident);
    let Some(ruta) = programa(rutas, reg, &clave) else {
        return Estado::NoInstalado;
    };
    if no_responde(rutas, &ruta) {
        return Estado::NoSeSabe;
    }
    if !(posix::es_archivo(&ruta) && es_ejecutable(&ruta)) {
        let puesta = version_instalada(rutas, reg, &clave).ok().flatten();
        return if puesta.is_some_and(|v| !v.is_empty()) {
            Estado::AMedias
        } else {
            Estado::NoInstalado
        };
    }
    let apuntado = util::leer_json(Path::new(&rutas.estado("motores-arranque.json")));
    let falla = apuntado.as_ref().and_then(|a| a.get(&clave));
    if falla.is_some() && falla == identidad(&ruta).as_ref() {
        Estado::Danado
    } else {
        Estado::Instalado
    }
}

fn es_ejecutable(ruta: &str) -> bool {
    crate::util::es_ejecutable(Path::new(ruta))
}

/// `binario(ident)`: ruta del ejecutable del motor si está instalado. Uno bloqueado o con la versión
/// activa vetada no lo entrega, salvo que la persona haya decidido usar esa versión.
///
/// # Errors
///
/// `SinMotor` si la carpeta declarada en el registro no es segura.
pub fn binario(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Ok(None);
    };
    if bloqueado(rutas, reg, &clave)? {
        return Ok(None);
    }
    let gestion = m.get("gestion").and_then(Value::as_str);
    let ruta = match gestion {
        Some("actualizador" | "servicio") => ruta_registro(
            rutas,
            m.get("binario").and_then(Value::as_str).unwrap_or(""),
        ),
        Some("registro") => {
            if !destino_runtime_disponible(rutas, reg, &clave) {
                return Ok(None);
            }
            if activa_frenada(rutas, reg, &clave)? {
                return Ok(None);
            }
            let base = carpeta(rutas, reg, &clave)?;
            let bin = m.get("binario").and_then(Value::as_str).unwrap_or("");
            let mut ruta = posix::unir(&base, &["actual", bin]);
            if no_responde(rutas, &ruta) {
                return Ok(None);
            }
            if !es_ejecutable(&ruta)
                && let Some(legado) = m
                    .get("binario_legado")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
            {
                if legado_frenado(rutas, reg, &clave, m)? {
                    return Ok(None);
                }
                ruta = ruta_registro(rutas, legado);
            }
            ruta
        }
        _ => return Ok(None),
    };
    if !accesible(rutas, &ruta) {
        return Ok(None);
    }
    Ok(es_ejecutable(&ruta).then_some(ruta))
}

/// `binario_activo(ident)`: ejecutable activo del registro o legado, con los mismos frenos que
/// [`binario`].
///
/// # Errors
///
/// `SinMotor` si la carpeta del registro no es segura.
pub fn binario_activo(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Ok(None);
    };
    if bloqueado(rutas, reg, &clave)? {
        return Ok(None);
    }
    let gestion = m.get("gestion").and_then(Value::as_str);
    if gestion == Some("registro") && crate::json_py::verdadero(m.get("binario")) {
        let base = carpeta(rutas, reg, &clave)?;
        let ruta = binario_instalado(m, &posix::unir(&base, &["actual"]));
        if no_responde(rutas, &ruta) {
            return Ok(None);
        }
        if version_instalada(rutas, reg, &clave)?.is_some_and(|v| !v.is_empty()) {
            if !destino_runtime_disponible(rutas, reg, &clave) {
                return Ok(None);
            }
            if activa_frenada(rutas, reg, &clave)? {
                return Ok(None);
            }
            if es_ejecutable(&ruta) {
                return Ok(Some(ruta));
            }
        }
    }
    if let Some(legado) = m
        .get("binario_legado")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
    {
        if gestion == Some("registro") && legado_frenado(rutas, reg, &clave, m)? {
            return Ok(None);
        }
        return Ok(Some(ruta_registro(rutas, legado)));
    }
    Ok(None)
}

/// `sin_respuesta(ident)`: si el destino real del motor está en un almacenamiento inaccesible.
pub fn sin_respuesta(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> bool {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return false;
    };
    let gestion = m.get("gestion").and_then(Value::as_str);
    let mut rutas_motor = Vec::new();
    match gestion {
        Some("actualizador" | "servicio") => {
            if let Some(bin) = m
                .get("binario")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                rutas_motor.push(ruta_registro(rutas, bin));
            }
            if let Some(prin) = m
                .get("principal")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                rutas_motor.push(ruta_registro(rutas, prin));
            }
        }
        Some("registro") => {
            let Ok(destino) = carpeta(rutas, reg, &clave) else {
                return false;
            };
            let bin = m.get("binario").and_then(Value::as_str).unwrap_or("");
            rutas_motor.push(posix::unir(&destino, &["actual", bin]));
            if en_volumen_de_datos(rutas.nvme(), &destino) {
                rutas_motor.push(rutas.nvme().to_owned());
            }
        }
        _ => return false,
    }
    rutas_motor.iter().any(|r| no_responde(rutas, r))
}

/// `version_en_disco(ident)`: la versión más reciente que hay en la carpeta de un motor sin ninguna activa. Lo que solo
/// guarda cachés no es una versión.
///
/// # Errors
///
/// Si el registro no dice una carpeta válida para el motor.
pub fn version_en_disco(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let base = carpeta(rutas, reg, ident)?;
    if no_responde(rutas, &base) {
        return Ok(None);
    }
    let Ok(entradas) = std::fs::read_dir(&base) else {
        return Ok(None);
    };
    Ok(entradas
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .filter_map(|e| {
            let nombre = e.file_name().into_string().ok()?;
            let es_version = es_nombre_seguro(&nombre)
                && nombre.contains(|c: char| c.is_ascii_digit())
                && !nombre.ends_with(".incoming");
            es_version.then_some((e.metadata().ok()?.modified().ok()?, nombre))
        })
        .max()
        .map(|(_, nombre)| nombre))
}

/// `instalado(ident)`: si el motor está instalado y disponible.
pub fn instalado(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> bool {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return false;
    };
    let gestion = m.get("gestion").and_then(Value::as_str);
    if gestion == Some("conocido") {
        return false;
    }
    if estado_programa(rutas, reg, &clave) == Estado::Danado {
        return false;
    }
    if gestion == Some("servicio") {
        let bin = ruta_registro(
            rutas,
            m.get("binario").and_then(Value::as_str).unwrap_or(""),
        );
        let principal = m
            .get("principal")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(|p| ruta_registro(rutas, p));
        if no_responde(rutas, &bin) || principal.as_deref().is_some_and(|p| no_responde(rutas, p)) {
            return false;
        }
        return posix::es_archivo(&bin) && principal.as_deref().is_none_or(posix::es_archivo);
    }
    let Ok(Some(b)) = binario(rutas, reg, &clave) else {
        return false;
    };
    !b.is_empty() && posix::existe(&rutas.entorno().expandir(&b))
}

/// Motores cuya ficha de instalación anota avisos de seguridad (`avisos` no vacío).
fn con_avisos_instalados(rutas: &RutasBrida) -> BTreeSet<String> {
    let Some(Value::Object(mapa)) = util::leer_json(Path::new(&ruta_instalados(rutas))) else {
        return BTreeSet::new();
    };
    mapa.into_iter()
        .filter(|(_, ficha)| {
            ficha
                .as_object()
                .and_then(|o| o.get("avisos"))
                .is_some_and(|avisos| crate::json_py::verdadero(Some(avisos)))
        })
        .map(|(ident, _)| ident)
        .collect()
}

/// `para_modalidad(modalidad, base, subtipo)`.
pub fn para_modalidad(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    modalidad: &str,
    base: Option<&str>,
    subtipo: Option<&str>,
) -> Map<String, Value> {
    let codigo = idioma::resolver(rutas.entorno());
    let mut clave = modalidad.to_owned();
    if modalidad == "audio_voz"
        && let Some(sub) = subtipo.filter(|s| !s.is_empty())
    {
        clave = format!("audio_voz-{sub}");
    }
    let b = base.unwrap_or("").to_lowercase();
    if modalidad == "imagen" && b.contains("flux") {
        "imagen-flux".clone_into(&mut clave);
    } else if modalidad == "video" && (b.contains("fasth3") || b.contains("fast h3")) {
        "video-fasth3".clone_into(&mut clave);
    } else if modalidad == "musica" && b == "comfyui" {
        "musica-comfyui".clone_into(&mut clave);
    }
    let mut lista: Vec<&str> = preferencia_modalidad(&clave)
        .iter()
        .copied()
        .filter(|m| reg.contains_key(*m))
        .collect();
    let con_avisos = con_avisos_instalados(rutas);
    lista.sort_by_key(|m| {
        con_avisos.contains(*m) || activa_autorizada(rutas, reg, m).unwrap_or_default()
    });
    for m in &lista {
        if instalado(rutas, reg, m) {
            let puede = reg
                .get(*m)
                .and_then(Value::as_object)
                .is_some_and(instalable_spec);
            let mut salida = Map::new();
            salida.insert("id".to_owned(), Value::from(*m));
            salida.insert("instalado".to_owned(), Value::Bool(true));
            salida.insert("instalable".to_owned(), Value::Bool(puede));
            salida.insert("modalidad".to_owned(), Value::from(modalidad));
            salida.insert("motivo".to_owned(), Value::Null);
            return salida;
        }
    }
    if let Some(&primero) = lista.first() {
        let preferido = reg.get(primero).and_then(Value::as_object);
        let puede = preferido.is_some_and(instalable_spec);
        let nombre_pref = preferido
            .and_then(|o| o.get("nombre"))
            .and_then(Value::as_str)
            .unwrap_or(primero);
        let cola = if puede {
            String::new()
        } else {
            idioma::texto("motor_no_instalable", codigo, &[])
        };
        let mut salida = Map::new();
        salida.insert("id".to_owned(), Value::from(primero));
        salida.insert("instalado".to_owned(), Value::Bool(false));
        salida.insert("instalable".to_owned(), Value::Bool(puede));
        salida.insert("modalidad".to_owned(), Value::from(modalidad));
        salida.insert(
            "motivo".to_owned(),
            Value::from(format!(
                "{}{cola}",
                idioma::texto(
                    "motor_preferido",
                    codigo,
                    &[
                        ("modalidad", idioma::nombre_modalidad(modalidad, codigo)),
                        ("nombre", nombre_pref),
                    ],
                )
            )),
        );
        return salida;
    }
    let mut salida = Map::new();
    salida.insert("id".to_owned(), Value::Null);
    salida.insert("instalado".to_owned(), Value::Null);
    salida.insert("instalable".to_owned(), Value::Bool(false));
    salida.insert("modalidad".to_owned(), Value::from(modalidad));
    salida.insert(
        "motivo".to_owned(),
        Value::from(idioma::texto(
            "sin_motor",
            codigo,
            &[("modalidad", idioma::nombre_modalidad(modalidad, codigo))],
        )),
    );
    salida
}

/// Un candidato devuelto por [`candidatos`].
#[derive(Debug, Clone, PartialEq)]
pub struct CandidatoMotor {
    /// Identificador del motor en el registro.
    pub id: String,
    /// Entrada completa del registro.
    pub entrada: Map<String, Value>,
    /// Si su binario está disponible ahora mismo.
    pub instalado: bool,
}

/// `candidatos(formato, tipo)`: motores compatibles con `formato` y `tipo`, instalados primero y
/// después por identificador.
///
/// # Errors
///
/// Los de [`binario`] (por ejemplo [`ErrorMotor::VetosIlegibles`]).
pub fn candidatos(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    formato: &str,
    tipo: &str,
) -> Result<Vec<CandidatoMotor>, ErrorMotor> {
    let mut res = Vec::new();
    for (ident, val) in reg {
        let Some(m) = val.as_object() else {
            continue;
        };
        let tipo_ok = m.get("tipo").and_then(Value::as_str) == Some(tipo);
        let formato_ok = m
            .get("formatos")
            .and_then(Value::as_array)
            .is_some_and(|l| l.iter().any(|x| x.as_str() == Some(formato)));
        let no_conocido = m.get("gestion").and_then(Value::as_str) != Some("conocido");
        if tipo_ok && formato_ok && no_conocido {
            let inst = binario(rutas, reg, ident)?.is_some();
            res.push(CandidatoMotor {
                id: ident.clone(),
                entrada: m.clone(),
                instalado: inst,
            });
        }
    }
    res.sort_by(|a, b| {
        (!a.instalado)
            .cmp(&(!b.instalado))
            .then_with(|| a.id.cmp(&b.id))
    });
    Ok(res)
}

/// `ausentes_necesarios(catalogo, instalados)` sin consulta de red.
pub fn ausentes_necesarios(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    instalados_inyectados: Option<&Map<String, Value>>,
) -> Vec<Map<String, Value>> {
    let cargados;
    let memoria = if let Some(m) = instalados_inyectados {
        m
    } else {
        cargados = match util::leer_json(Path::new(&ruta_instalados(rutas))) {
            Some(Value::Object(m)) => m,
            _ => Map::new(),
        };
        &cargados
    };
    let mut res = Vec::new();
    for (ident, val) in reg {
        let Some(m) = val.as_object() else {
            continue;
        };
        if m.get("gestion").and_then(Value::as_str) != Some("registro")
            || !instalable_spec(m)
            || super::desinstalados::quitado(m)
        {
            continue;
        }
        let recordado = memoria.contains_key(ident);
        let requerido = crate::json_py::verdadero(m.get("requerido"))
            || crate::json_py::verdadero(m.get("necesario"));
        if !(recordado || requerido) || instalado(rutas, reg, ident) {
            continue;
        }
        let mut fila = Map::new();
        fila.insert("id".to_owned(), Value::from(ident.as_str()));
        fila.insert(
            "nombre".to_owned(),
            Value::from(
                m.get("nombre")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                    .unwrap_or(ident.as_str()),
            ),
        );
        fila.insert("accion".to_owned(), Value::from("instalar"));
        fila.insert(
            "motivo".to_owned(),
            Value::from(if recordado {
                "el usuario ya lo tenía instalado"
            } else {
                "el perfil del Mac lo marca como necesario"
            }),
        );
        res.push(fila);
    }
    res
}

/// `entorno_aislado(raiz)`: crea y devuelve las variables de entorno de caché bajo `raiz` (modo
/// `0700`).
///
/// # Errors
///
/// `SinMotor` si no se pueden crear los subdirectorios.
pub fn entorno_aislado(raiz: &str) -> Result<BTreeMap<String, String>, ErrorMotor> {
    const SUBCARPETAS: [(&str, &str); 11] = [
        ("HOME", "home"),
        ("XDG_CACHE_HOME", "cache"),
        ("XDG_CONFIG_HOME", "config"),
        ("XDG_DATA_HOME", "datos"),
        ("XDG_STATE_HOME", "estado"),
        ("PIP_CACHE_DIR", "pip"),
        ("UV_CACHE_DIR", "uv"),
        ("TORCH_HOME", "torch"),
        ("HF_HOME", "hf"),
        ("MPLCONFIGDIR", "matplotlib"),
        ("TMPDIR", "tmp"),
    ];
    let mut env = BTreeMap::new();
    for (clave, sub) in SUBCARPETAS {
        let ruta = posix::unir(raiz, &[sub]);
        posix::makedirs(&ruta, 0o700)
            .map_err(|e| ErrorMotor::sin_motor(format!("no se pudo crear {ruta}: {e}")))?;
        env.insert(clave.to_owned(), ruta);
    }
    Ok(env)
}

/// `entorno_instalacion(rutas, raiz_cache)`: entorno mínimo sin credenciales y con cachés
/// opcionalmente aisladas bajo `raiz_cache`.
///
/// # Errors
///
/// Los de [`entorno_aislado`] cuando se pasa `raiz_cache`.
pub fn entorno_instalacion(
    rutas: &RutasBrida,
    raiz_cache: Option<&str>,
) -> Result<BTreeMap<String, String>, ErrorMotor> {
    let h = rutas.home();
    let mut env = BTreeMap::new();
    env.insert(
        "PATH".to_owned(),
        format!("/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:{h}/.local/bin"),
    );
    env.insert("HOME".to_owned(), h.to_owned());
    env.insert("LANG".to_owned(), "C.UTF-8".to_owned());
    env.insert("GIT_TERMINAL_PROMPT".to_owned(), "0".to_owned());
    env.insert("GIT_CONFIG_NOSYSTEM".to_owned(), "1".to_owned());
    env.insert("HF_HUB_CACHE".to_owned(), rutas.hf_hub().to_owned());
    env.insert("HF_HUB_OFFLINE".to_owned(), "1".to_owned());
    env.insert(
        "TORCH_HOME".to_owned(),
        posix::unir(rutas.nvme(), &["torch"]),
    );
    env.insert("MAKEFLAGS".to_owned(), "-j2".to_owned());
    env.insert("CMAKE_BUILD_PARALLEL_LEVEL".to_owned(), "2".to_owned());
    env.insert("UV_NO_PROGRESS".to_owned(), "1".to_owned());
    // Un uv.toml en la carpeta actual o en la del usuario no cambia de dónde se instala.
    env.insert("UV_NO_CONFIG".to_owned(), "1".to_owned());
    // Los entornos usan un Python que instala uv en el almacén de Brida, el mismo para todos los motores. Está fuera de
    // las cachés porque cada entorno enlaza a él: borrarlo los rompería.
    env.insert("UV_PYTHON_PREFERENCE".to_owned(), "only-managed".to_owned());
    env.insert(
        "UV_PYTHON_INSTALL_DIR".to_owned(),
        posix::unir(rutas.runtimes(), &["uv-python"]),
    );
    if let Some(raiz) = raiz_cache.filter(|r| !r.is_empty()) {
        env.extend(entorno_aislado(raiz)?);
        env.insert("HF_HUB_CACHE".to_owned(), posix::unir(raiz, &["hf", "hub"]));
        env.insert("UV_TOOL_DIR".to_owned(), posix::unir(raiz, &["uv-tools"]));
    }
    Ok(env)
}

/// `aislado_para(rutas, binario, raiz)`: devuelve [`entorno_aislado`] si `binario` vive en
/// `rutas.runtimes_dedicados()`.
///
/// # Errors
///
/// Los de [`entorno_aislado`].
pub fn aislado_para(
    rutas: &RutasBrida,
    binario: Option<&str>,
    raiz: &str,
) -> Result<BTreeMap<String, String>, ErrorMotor> {
    if let Some(b) = binario.filter(|s| !s.is_empty())
        && en_raiz_nvme(rutas, b)
    {
        return entorno_aislado(raiz);
    }
    Ok(BTreeMap::new())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn en_su_sitio(texto: &str, casa: &str, motores: &str) -> String {
        texto.replace("{casa}", casa).replace("{motores}", motores)
    }

    #[test]
    fn cada_motor_esta_como_esta() {
        use std::os::unix::fs::{PermissionsExt as _, symlink};
        const CASOS: &str =
            include_str!("../../../../gestor_modelos/fixtures_prueba/motores-en-disco.json");
        let casos: Vec<Value> = serde_json::from_str(CASOS).expect("los casos");
        let raiz = std::env::temp_dir()
            .canonicalize()
            .expect("carpeta temporal")
            .join(format!("motores-en-disco-{}", std::process::id()));
        for (n, caso) in casos.iter().enumerate() {
            let casa = raiz.join(n.to_string());
            std::fs::create_dir_all(casa.join("pruebas-gestor/uno/datos")).expect("la casa");
            let casa = casa.to_string_lossy().into_owned();
            let vars = BTreeMap::from([
                ("HOME".to_owned(), casa.clone()),
                ("BRIDA_TMP".to_owned(), casa.clone()),
                (
                    "GESTOR_PRUEBA".to_owned(),
                    format!("{casa}/pruebas-gestor/uno"),
                ),
                (
                    "GESTOR_PRUEBA_RAIZ".to_owned(),
                    format!("{casa}/pruebas-gestor/uno/datos"),
                ),
            ]);
            let rutas = RutasBrida::resolver(&crate::Entorno::nuevo(vars, casa.clone()))
                .expect("rutas de prueba");
            let sitio = |texto: &str| en_su_sitio(texto, &casa, rutas.runtimes());
            for (ruta, que) in caso["disco"].as_object().expect("disco") {
                let ruta = std::path::PathBuf::from(sitio(ruta));
                std::fs::create_dir_all(ruta.parent().expect("su carpeta")).expect("carpeta");
                if let Some(destino) = que.get("enlace").and_then(Value::as_str) {
                    symlink(destino, &ruta).expect("enlace");
                    continue;
                }
                std::fs::write(&ruta, "#!/bin/sh\n").expect("archivo");
                let modo = if que == "programa" { 0o755 } else { 0o644 };
                std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(modo))
                    .expect("permisos");
            }
            let motor: Value =
                serde_json::from_str(&sitio(&caso["motor"].to_string())).expect("motor");
            let reg = Map::from_iter([("uno".to_owned(), motor)]);
            if let Some(cual) = caso["no_arranca"].as_str() {
                let ruta = programa(&rutas, &reg, "uno").expect("su programa");
                let apuntado = serde_json::json!({"uno": identidad(&ruta)});
                let donde = rutas.estado("motores-arranque.json");
                std::fs::create_dir_all(Path::new(&donde).parent().expect("estado"))
                    .expect("estado");
                std::fs::write(donde, apuntado.to_string()).expect("apuntar");
                if cual == "otro" {
                    std::fs::write(&ruta, "#!/bin/sh\nexit 0\n").expect("cambiar");
                }
            }
            assert_eq!(
                (
                    estado_programa(&rutas, &reg, "uno").id(),
                    version_instalada(&rutas, &reg, "uno")
                        .ok()
                        .flatten()
                        .as_deref()
                ),
                (
                    caso["estado"].as_str().expect("estado"),
                    caso["version"].as_str()
                ),
                "{}",
                caso["caso"]
            );
        }
        std::fs::remove_dir_all(raiz).expect("limpiar");
    }
}
