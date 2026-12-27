//! En qué situación está un motor, en una de cinco palabras, y por qué en una frase
//! (`gestor_modelos/motores_situacion.py`).

use brida_nucleo::pesos_estado::Estado;
use brida_nucleo::{frases, idioma};

/// Lo que cuenta de una versión nueva que falló al probarla.
const NO_PASO: [&str; 5] = [
    "no pasa el humo",
    "la prueba no pasó",
    "sin activar",
    "descartada",
    "vetada tras su prueba",
];
/// La que no se ha quedado puesta sin llegar a probarla.
const NO_PUESTA: [&str; 5] = [
    "no se activa",
    "no pude instalar",
    "no pude compilar",
    "no se instala",
    "no se instaló",
];
const SIN_VUELTA: &str = "falla y no se pudo volver a";

/// `motores_situacion.de_externo()`: la de un programa que Brida ve pero no instala.
pub(super) fn de_externo(estado: &str, codigo: &str) -> (&'static str, Option<String>) {
    match estado {
        "error de conexión" => (
            "problema",
            Some(idioma::texto("situacion_no_responde", codigo, &[])),
        ),
        "en marcha" => ("en_uso", None),
        _ => ("instalado", None),
    }
}

/// Lo que se sabe de un motor al decidir su situación.
pub(super) struct Motor<'a> {
    pub instalada: Option<&'a str>,
    pub en_disco: Option<&'a str>,
    pub pendiente: bool,
    pub resultado: Option<&'a str>,
    /// Si su programa está de verdad (`motores.estado_programa`).
    pub programa: Estado,
}

/// `_ya_no_vale()`: lo que se apuntó de otra versión. Un cambio a una que ya no es la instalada, o el tropiezo con la que al
/// final se puso.
fn ya_no_vale(texto: &str, instalada: &str) -> bool {
    let sin_v = |v: &str| v.strip_prefix('v').unwrap_or(v).to_owned();
    if texto.starts_with("actualizado de ") {
        let ahora = texto.rsplit_once(" a ").map_or(texto, |(_, ahora)| ahora);
        return sin_v(ahora) != sin_v(instalada);
    }
    sin_v(texto.split_once(": ").map_or(texto, |(version, _)| version)) == sin_v(instalada)
}

/// Por qué la versión que falta no está puesta: (texto, versión, motivo). Descargada y a la espera de poder probarse, o la
/// que se intentó y no pudo ser (`versión: motivo`, lo que apunta `motores_prueba.anotar_fallo`).
fn no_puesta(texto: &str) -> Option<(&'static str, &str, &str)> {
    if let Some((version, resto)) = texto.split_once(" lista, pendiente de prueba (")
        && let Some(motivo) = resto.strip_suffix(')')
    {
        return (!version.contains(' ') && !motivo.is_empty()).then_some((
            "situacion_por_probar",
            version,
            motivo,
        ));
    }
    let (version, motivo) = texto.split_once(": ")?;
    (!version.contains(' ') && version.contains(|c: char| c.is_ascii_digit()) && !motivo.is_empty())
        .then_some(("situacion_no_se_puso", version, motivo))
}

/// `motores_situacion.de()`: (situación, por qué) en el idioma `codigo`.
pub(super) fn de(motor: &Motor<'_>, codigo: &str) -> (&'static str, Option<String>) {
    let texto = motor.resultado.unwrap_or_default().trim();
    let texto = match motor.instalada {
        Some(instalada) if ya_no_vale(texto, instalada) => "",
        _ => texto,
    };
    let r = texto.to_lowercase();
    let frase = |clave: &str, valores: &[(&str, &str)]| Some(idioma::texto(clave, codigo, valores));
    if r == "su almacenamiento no responde" {
        return ("problema", frase("situacion_disco_mudo", &[]));
    }
    if motor.instalada.is_none() {
        if r.starts_with("no pude instalar") {
            return ("problema", frase("situacion_no_se_instalo", &[]));
        }
        let quedan = motor
            .en_disco
            .filter(|v| !v.is_empty())
            .and_then(|v| frase("situacion_quedan_archivos", &[("version", v)]));
        return ("no_instalado", quedan);
    }
    match motor.programa {
        Estado::AMedias => return ("problema", frase("situacion_falta_programa", &[])),
        Estado::Danado => return ("problema", frase("situacion_no_arranca", &[])),
        _ => {}
    }
    if r == "instalado, sin salud" {
        return ("problema", frase("situacion_no_responde", &[]));
    }
    if r.starts_with("bloqueado por síntomas") {
        return ("problema", frase("situacion_dio_fallos", &[]));
    }
    if r.contains(SIN_VUELTA) {
        return ("problema", frase("situacion_sin_vuelta", &[]));
    }
    if r == "activo" {
        return ("en_uso", None);
    }
    let situacion = if motor.pendiente {
        "actualizacion"
    } else {
        "instalado"
    };
    // La nueva falló y Brida sigue con la que funcionaba. Lo que venga después es el motivo.
    if let Some((nueva, resto)) = texto
        .strip_prefix("vuelta de ")
        .and_then(|t| t.split_once(" a "))
        && let Some((actual, _)) = resto.split_once(": ")
    {
        let porque = frase("situacion_vuelta", &[("nueva", nueva), ("actual", actual)]);
        return (situacion, porque);
    }
    // La versión siguiente, no la instalada: si no la hay, no se espera a ninguna.
    if r.contains("bloquead") {
        let porque = motor
            .pendiente
            .then(|| frase("situacion_nueva_en_espera", &[]))
            .flatten();
        return ("instalado", porque);
    }
    if r.starts_with("se conserva ") && r.contains("por decisión de la persona") {
        return ("instalado", frase("situacion_elegida", &[]));
    }
    let porque = if NO_PASO.iter().any(|p| r.contains(p)) {
        frase("situacion_nueva_no_paso", &[])
    } else if NO_PUESTA.iter().any(|p| r.contains(p)) {
        frase("situacion_nueva_no_puesta", &[])
    } else if motor.pendiente {
        no_puesta(texto).and_then(|(clave, version, motivo)| {
            let motivo = frases::traducir(motivo, codigo);
            let motivo = motivo.trim_end_matches(['.', ' ']);
            frase(clave, &[("version", version), ("motivo", motivo)])
        })
    } else if r.starts_with("reprobada y desvetada ") {
        let version = texto.rsplit(' ').next().unwrap_or_default();
        frase("situacion_probada_otra_vez", &[("version", version)])
    } else if let Some((antes, ahora)) = r
        .starts_with("actualizado de ")
        .then(|| texto.get("actualizado de ".len()..))
        .flatten()
        .and_then(|resto| resto.split_once(" a "))
    {
        frase(
            "situacion_actualizado",
            &[("antes", antes), ("ahora", ahora)],
        )
    } else if r.starts_with("al día") {
        frase("situacion_al_dia", &[])
    } else if r.starts_with("probado con un modelo real") {
        frase("situacion_probado", &[])
    } else if r == "instalado, parado" || r == "instalado (se arranca bajo demanda)" {
        frase("situacion_bajo_demanda", &[])
    } else {
        None
    };
    (situacion, porque)
}

#[cfg(test)]
mod pruebas {
    use super::{Estado, Motor, de};

    /// Los mismos casos que `test_motores_situacion.py`.
    #[test]
    fn cada_motor_en_una_palabra() {
        let casos =
            include_str!("../../../../../gestor_modelos/fixtures_prueba/situacion_motores.json");
        let casos: Vec<serde_json::Value> = serde_json::from_str(casos).expect("casos legibles");
        assert!(casos.len() > 15);
        for caso in casos {
            let motor = Motor {
                instalada: caso["instalada"].as_str(),
                en_disco: caso["en_disco"].as_str(),
                pendiente: caso["pendiente"].as_bool().unwrap_or(false),
                resultado: caso["resultado"].as_str(),
                programa: match caso["programa"].as_str() {
                    Some("a_medias") => Estado::AMedias,
                    Some("danado") => Estado::Danado,
                    Some("no_se_sabe") => Estado::NoSeSabe,
                    _ => Estado::Instalado,
                },
            };
            let (situacion, porque) = de(&motor, "es");
            assert_eq!(Some(situacion), caso["situacion"].as_str(), "{caso}");
            assert_eq!(porque.as_deref(), caso["detalle"].as_str(), "{caso}");
        }
    }
}
