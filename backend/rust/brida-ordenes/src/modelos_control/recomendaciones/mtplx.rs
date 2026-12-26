//! MTPLX 3: los packs Qwen4 que se recomiendan, su precisión según el chip, la descripción del
//! registro en el idioma heredado, el tamaño del drafter `DFlash2` y el perfil de memoria del
//! candidato con el mínimo del pack.

use std::sync::LazyLock;

use brida_nucleo::Entorno;
use brida_nucleo::cantidades;
use brida_nucleo::estado::Fallo;
use brida_nucleo::hardware::WIRED_REPOSO_DEFECTO_GIB;
use brida_nucleo::json_py;
use brida_nucleo::primera_ejecucion::strip_py;
use regex::Regex;
use serde_json::{Map, Value};

/// Un GiB.
pub(crate) const GIB: f64 = 1_073_741_824.0;

/// Un pack Qwen4 de MTPLX: su repo canónico y la precisión de sus pesos.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Pack {
    /// El repo canónico, tal como se pide al Hub.
    pub(crate) repo: &'static str,
    /// «BF16» o «FP16».
    pub(crate) precision: &'static str,
}

impl Pack {
    /// La clave en minúsculas con la que se cruza con el listado y los instalados.
    pub(crate) fn clave(&self) -> String {
        self.repo.to_ascii_lowercase()
    }
}

/// `_PACKS_QWEN4_MTPLX`: las tres variantes y sus dos precisiones, en el orden del original.
pub(crate) const PACKS: [Pack; 6] = [
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Bare-Speed",
        precision: "BF16",
    },
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Bare-Speed-FP16",
        precision: "FP16",
    },
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Optimized-Speed",
        precision: "BF16",
    },
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Optimized-Speed-FP16",
        precision: "FP16",
    },
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Optimized-Quality",
        precision: "BF16",
    },
    Pack {
        repo: "Youssofal/Qwen4-35B-A3B-MTPLX-Optimized-Quality-FP16",
        precision: "FP16",
    },
];

/// `DRAFTER_QWEN4_MTPLX`: el drafter automático de los packs Qwen4.
pub(crate) const DRAFTER: &str = "RadixArk/Qwen4-35B-A3B-Dflash2";

/// Descripción de reserva cuando el registro no trae una utilizable.
const DESCRIPCION_POR_DEFECTO: &str = "Pack oficial de Qwen4 35B-A3B para MTPLX.";

/// El pack con ese repo, si es uno de los oficiales (sin distinguir mayúsculas).
pub(crate) fn pack_de(repo: &str) -> Option<&'static Pack> {
    PACKS.iter().find(|p| p.repo.eq_ignore_ascii_case(repo))
}

/// `_precision_qwen4_mtplx(chip)`: FP16, BF16 de M3 en adelante; `None` si el chip no es
/// reconocible.
///
/// # Errors
///
/// [`Fallo::Original`] con un chip verdadero que no es texto (el original lanza al recortarlo).
pub(crate) fn precision_qwen4_mtplx(chip: Option<&Value>) -> Result<Option<&'static str>, Fallo> {
    static RE: LazyLock<Option<Regex>> =
        LazyLock::new(|| Regex::new(r"(?i)^(?:Apple )?M([1-5])(?: (?:Pro|Max|Ultra))?$").ok());
    let texto = match chip {
        None => "",
        Some(v) if !json_py::verdadero(Some(v)) => "",
        Some(Value::String(s)) => strip_py(s),
        Some(_) => return Err(Fallo::Original),
    };
    let re = RE.as_ref().ok_or(Fallo::Original)?;
    let Some(capturas) = re.captures(texto) else {
        return Ok(None);
    };
    let Some(digito) = capturas.get(1).map(|m| m.as_str()) else {
        return Ok(None);
    };
    Ok(Some(if matches!(digito, "1" | "2") {
        "FP16"
    } else {
        "BF16"
    }))
}

/// `_idioma_descripciones()`: el idioma del locale heredado por el backend, con español como
/// reserva.
///
/// # Errors
///
/// [`Fallo::Original`] con un código que el plegado de este puerto no sabe reproducir.
pub(crate) fn idioma_descripciones(entorno: &Entorno) -> Result<String, Fallo> {
    for variable in ["LC_ALL", "LC_MESSAGES", "LANG"] {
        let Some(valor) = entorno.var(variable) else {
            continue;
        };
        let valor = strip_py(valor);
        if valor.is_empty() {
            continue;
        }
        let sin_arroba = valor.split('@').next().unwrap_or_default();
        let sin_punto = sin_arroba.split('.').next().unwrap_or_default();
        let con_guion = sin_punto.replace('-', "_");
        let codigo = con_guion.split('_').next().unwrap_or_default();
        if !codigo.is_empty() {
            return super::casefold(codigo);
        }
    }
    Ok("es".to_owned())
}

/// `_descripcion_pack_mtplx(repo)`: la del registro para el idioma pedido, su español o el
/// texto de reserva.
///
/// # Errors
///
/// [`Fallo::Original`] con un registro cuya forma no es la que el original recorre.
pub(crate) fn descripcion_pack_mtplx(
    registro: &Map<String, Value>,
    repo: &str,
    idioma: &str,
) -> Result<String, Fallo> {
    let mtplx = match registro.get("mtplx") {
        Some(v) if json_py::verdadero(Some(v)) => v.as_object().ok_or(Fallo::Original)?,
        _ => return Ok(DESCRIPCION_POR_DEFECTO.to_owned()),
    };
    let modelos: &[Value] = match mtplx.get("modelos_conocidos") {
        Some(Value::Array(lista)) => lista,
        // Un texto o un objeto se recorren por claves o caracteres: ninguno es un objeto JSON.
        None | Some(Value::String(_) | Value::Object(_)) => &[],
        Some(v) if !json_py::verdadero(Some(v)) => &[],
        Some(_) => return Err(Fallo::Original),
    };
    let buscado = super::casefold(repo)?;
    let mut descripciones: Option<&Value> = None;
    for modelo in modelos {
        let Some(m) = modelo.as_object() else {
            continue;
        };
        let nombre = match m.get("repo") {
            None => String::new(),
            Some(v) => json_py::str_py(Some(v)).ok_or(Fallo::Original)?,
        };
        if super::casefold(&nombre)? == buscado {
            descripciones = m.get("descripcion");
            break;
        }
    }
    if let Some(Value::Object(mapa)) = descripciones {
        let elegido = match mapa.get(idioma) {
            Some(v) if json_py::verdadero(Some(v)) => Some(v),
            _ => mapa.get("es"),
        };
        if let Some(Value::String(texto)) = elegido {
            let limpio = strip_py(texto);
            if !limpio.is_empty() {
                return Ok(limpio.to_owned());
            }
        }
    }
    Ok(DESCRIPCION_POR_DEFECTO.to_owned())
}

/// `_motivo_tope_mtplx(...)`: el descarte con el texto exacto del idioma activo.
pub(crate) fn motivo_tope_mtplx(
    minimo_gib: f64,
    presupuesto_gib: f64,
    disponible_gib: f64,
    margen_gib: f64,
    drafter_gib: f64,
    idioma: &str,
) -> String {
    let codigo = if idioma == "en" { "en" } else { "es" };
    let en_memoria = |gib: f64| cantidades::memoria(gib, codigo);
    let minimo = en_memoria(minimo_gib);
    let drafter = en_memoria(drafter_gib);
    let presupuesto = en_memoria(presupuesto_gib);
    let disponible = en_memoria(disponible_gib);
    let margen = en_memoria(margen_gib);
    if codigo == "en" {
        format!(
            "the MTPLX pack minimum ({minimo}) plus DFlash2 ({drafter}) exceeds the Mac \
             budget after Brida's system reserve ({presupuesto}; {disponible} currently \
             available, with {margen} reserved)"
        )
    } else {
        format!(
            "el mínimo del pack MTPLX ({minimo}) más DFlash2 ({drafter}) supera el \
             presupuesto del Mac tras la reserva del sistema de Brida ({presupuesto}; \
             {disponible} disponibles ahora, con {margen} reservados)"
        )
    }
}

/// El resultado de componer el perfil de un pack MTPLX.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum PerfilCandidato {
    /// El perfil con el techo y la base ya limitados al espacio actual.
    Listo(Map<String, Value>),
    /// El motivo del descarte.
    Rechazo(String),
}

/// Un número finito de JSON, sin aceptar booleanos (`math.isfinite(ram_gib)` con su tipo).
fn numero_finito(valor: Option<&Value>) -> Option<f64> {
    match valor {
        Some(Value::Number(n)) => n.as_f64().filter(|x| x.is_finite()),
        _ => None,
    }
}

/// Un número de JSON para `max`/`min` (los booleanos son enteros en Python).
fn numero_comparable(valor: &Value) -> Option<f64> {
    match valor {
        Value::Number(n) => n.as_f64(),
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }
}

/// `_perfil_qwen4_mtplx(perfil, disponible, wired, margen, drafter_gib, minimo_mtplx_gib)`.
///
/// # Errors
///
/// [`Fallo::Original`] con un perfil cuyos valores no son comparables en el original.
pub(crate) fn perfil_qwen4_mtplx(
    perfil: &Map<String, Value>,
    disponible: Option<f64>,
    wired: Option<f64>,
    margen: f64,
    drafter_gib: f64,
    minimo_gib: f64,
    idioma: &str,
) -> Result<PerfilCandidato, Fallo> {
    let sin_memoria =
        "no hay una medición de memoria suficiente para calcular el mínimo MTPLX del pack";
    let (Some(disponible), Some(wired)) = (disponible, wired) else {
        return Ok(PerfilCandidato::Rechazo(sin_memoria.to_owned()));
    };
    if !disponible.is_finite()
        || !wired.is_finite()
        || !minimo_gib.is_finite()
        || disponible <= 0.0
        || minimo_gib <= 0.0
    {
        return Ok(PerfilCandidato::Rechazo(sin_memoria.to_owned()));
    }
    let Some(ram_gib) = numero_finito(perfil.get("ram_gib")) else {
        return Ok(PerfilCandidato::Rechazo(
            "no se conoce la RAM física para calcular el mínimo MTPLX del pack".to_owned(),
        ));
    };
    let presupuesto = ram_gib - margen;
    let requerido = minimo_gib + drafter_gib;
    if requerido > presupuesto || requerido + margen > disponible {
        let visible = if presupuesto > 0.0 { presupuesto } else { 0.0 };
        return Ok(PerfilCandidato::Rechazo(motivo_tope_mtplx(
            minimo_gib,
            visible,
            disponible,
            margen,
            drafter_gib,
            idioma,
        )));
    }
    let wired_reposo = match perfil.get("wired_reposo_gib") {
        None => WIRED_REPOSO_DEFECTO_GIB,
        Some(v) => numero_comparable(v).ok_or(Fallo::Original)?,
    };
    let base = if wired_reposo > wired {
        wired_reposo
    } else {
        wired
    };
    let techo_perfil = perfil
        .get("techo_wired_gib")
        .and_then(numero_comparable)
        .ok_or(Fallo::Original)?;
    let mut techo = techo_perfil;
    let por_minimo = base + minimo_gib;
    if por_minimo < techo {
        techo = por_minimo;
    }
    let por_disponible = base + disponible - margen - drafter_gib;
    if por_disponible < techo {
        techo = por_disponible;
    }
    let mut nuevo = perfil.clone();
    nuevo.insert("techo_wired_gib".to_owned(), Value::from(techo));
    nuevo.insert("wired_reposo_gib".to_owned(), Value::from(base));
    nuevo.insert("_mtplx_drafter_gib".to_owned(), Value::from(drafter_gib));
    nuevo.insert("_mtplx_tope_gib".to_owned(), Value::from(minimo_gib));
    Ok(PerfilCandidato::Listo(nuevo))
}

/// `int(round(ram_gib * GIB))` para `plan_memoria_qwen4`: `None` si no es positiva.
///
/// # Errors
///
/// [`Fallo::Original`] si el entero no cabe en el rango que este puerto maneja.
pub(crate) fn ram_total_bytes(ram_gib: f64) -> Result<Option<i128>, Fallo> {
    let bytes = json_py::redondear(ram_gib * GIB, 0);
    if !bytes.is_finite() || bytes <= 0.0 {
        return Ok(None);
    }
    format!("{bytes:.0}")
        .parse::<i128>()
        .map(Some)
        .map_err(|_| Fallo::Original)
}

/// El nombre base de una ruta del Hub (`Path(ruta).name` en POSIX).
pub(crate) fn nombre_base(ruta: &str) -> &str {
    let recortada = ruta.trim_end_matches('/');
    recortada.rsplit('/').next().unwrap_or(recortada)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn la_precision_depende_del_chip() {
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!("Apple M1 Max"))),
            Ok(Some("FP16"))
        );
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!(" M2 "))),
            Ok(Some("FP16"))
        );
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!("Apple M3 Ultra"))),
            Ok(Some("BF16"))
        );
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!("Apple M5"))),
            Ok(Some("BF16"))
        );
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!("M3\u{1c}"))),
            Ok(Some("BF16"))
        );
        assert_eq!(
            precision_qwen4_mtplx(Some(&json!("\u{1f}M2 "))),
            Ok(Some("FP16"))
        );
        assert_eq!(precision_qwen4_mtplx(Some(&json!("Apple M6"))), Ok(None));
        assert_eq!(precision_qwen4_mtplx(Some(&json!(null))), Ok(None));
        assert_eq!(precision_qwen4_mtplx(Some(&json!(7))), Err(Fallo::Original));
    }

    #[test]
    fn el_motivo_del_tope_cambia_de_idioma() {
        let es = motivo_tope_mtplx(42.0, 120.0, 10.0, 8.0, 2.0, "es");
        assert!(es.starts_with("el mínimo del pack MTPLX (42 GB)"));
        let en = motivo_tope_mtplx(42.0, 120.0, 10.0, 8.0, 2.0, "en");
        assert!(en.starts_with("the MTPLX pack minimum (42 GB)"));
    }

    #[test]
    fn la_descripcion_sale_del_registro_o_del_texto_seguro() {
        let registro = json!({"mtplx": {"modelos_conocidos": [{
            "repo": "Youssofal/Qwen4-35B-A3B-MTPLX-Bare-Speed",
            "descripcion": {"es": "  Hola  ", "en": "Hello"}
        }]}});
        let mapa = registro.as_object().unwrap();
        assert_eq!(
            descripcion_pack_mtplx(mapa, "youssofal/qwen4-35b-a3b-mtplx-bare-speed", "en"),
            Ok("Hello".to_owned())
        );
        assert_eq!(
            descripcion_pack_mtplx(mapa, "Youssofal/Qwen4-35B-A3B-MTPLX-Bare-Speed", "fr"),
            Ok("Hola".to_owned())
        );
        assert_eq!(
            descripcion_pack_mtplx(mapa, "otro/repo", "es"),
            Ok(DESCRIPCION_POR_DEFECTO.to_owned())
        );
        let con_control = json!({"mtplx": {"modelos_conocidos": [{
            "repo": "Youssofal/Qwen4-35B-A3B-MTPLX-Bare-Speed",
            "descripcion": {"es": "\u{1c}  Hola  \u{1f}", "en": "\u{1f}Hello\u{1c}"}
        }]}});
        let mapa = con_control.as_object().unwrap();
        assert_eq!(
            descripcion_pack_mtplx(mapa, "youssofal/qwen4-35b-a3b-mtplx-bare-speed", "es"),
            Ok("Hola".to_owned())
        );
        assert_eq!(
            descripcion_pack_mtplx(mapa, "youssofal/qwen4-35b-a3b-mtplx-bare-speed", "en"),
            Ok("Hello".to_owned())
        );
    }

    #[test]
    fn el_idioma_recorta_como_python() {
        let mut variables = std::collections::BTreeMap::new();
        variables.insert("LC_ALL".to_owned(), "\u{1c} en_US.UTF-8 \u{1f}".to_owned());
        let entorno = Entorno::nuevo(variables, "/tmp");
        assert_eq!(idioma_descripciones(&entorno), Ok("en".to_owned()));
        let mut variables = std::collections::BTreeMap::new();
        variables.insert("LC_ALL".to_owned(), "\u{1c}  \u{1f}".to_owned());
        variables.insert("LANG".to_owned(), "es_ES.UTF-8".to_owned());
        let entorno = Entorno::nuevo(variables, "/tmp");
        assert_eq!(idioma_descripciones(&entorno), Ok("es".to_owned()));
    }

    #[test]
    fn el_perfil_rechaza_sin_memoria_o_sin_ram() {
        let perfil = json!({"ram_gib": 128.0, "techo_wired_gib": 1992.0,
            "wired_reposo_gib": 1000.0});
        let mapa = perfil.as_object().unwrap();
        assert!(matches!(
            perfil_qwen4_mtplx(mapa, None, Some(10.0), 8.0, 2.0, 42.0, "es"),
            Ok(PerfilCandidato::Rechazo(_))
        ));
        let sin_ram = json!({"techo_wired_gib": 1992.0});
        assert!(matches!(
            perfil_qwen4_mtplx(
                sin_ram.as_object().unwrap(),
                Some(60.0),
                Some(10.0),
                8.0,
                2.0,
                42.0,
                "es"
            ),
            Ok(PerfilCandidato::Rechazo(m)) if m.contains("RAM física")
        ));
        let listo = perfil_qwen4_mtplx(mapa, Some(60.0), Some(10.0), 8.0, 2.0, 42.0, "es");
        let Ok(PerfilCandidato::Listo(mapa)) = listo else {
            unreachable!("debía caber");
        };
        assert_eq!(mapa["techo_wired_gib"], json!(1042.0));
        assert_eq!(mapa["wired_reposo_gib"], json!(1000.0));
        assert_eq!(mapa["_mtplx_drafter_gib"], json!(2.0));
        assert_eq!(mapa["_mtplx_tope_gib"], json!(42.0));
    }
}
