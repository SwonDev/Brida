//! `motivos_encendido.py`: por qué no se enciende un modelo, en el idioma de la persona.
//!
//! Por dentro los motivos están en español y con los identificadores de los modelos: así quedan en los registros y en
//! `cargas.json`. El gestor los dice una vez, al contestar ([`para_la_persona`]), en el idioma que eligió la persona y con
//! el nombre visible de cada modelo.

use std::sync::LazyLock;

use brida_nucleo::{RutasBrida, frases, idioma};
use regex::{Captures, Regex};

use super::gestor::Gestor;
use crate::modelos_control::servidores::nombre_visible;

/// `_MOTOR_DELANTE`: el motor que se probó, que el gestor pone delante («mlx-vlm: «modelo» trae…»).
static MOTOR_DELANTE: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^[\w ().+-]{1,60}: («)").ok());
/// `_DE_MEMORIA`.
static DE_MEMORIA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new("no caben? |límite seguro|no liberó su memoria|se libere memoria").ok()
});
/// `_INTERNO`: rutas, órdenes y piezas de Brida que la persona no conoce.
static INTERNO: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"(?:^|[\s(«:])~?/\w|\blaunch(?:ctl|d)\b|\bkickstart\b|vm_stat|pesos_gib|\bbackend\b|arrancar el motor: |en el motor y responde",
    )
    .ok()
});
/// `_CITADO`.
static CITADO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new("[«“]([^«»“”]+)[»”]").ok());
/// `_EN_ESPANOL`: lo que delata que un texto sigue en español.
static EN_ESPANOL: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"\b(?:el|la|los|las|del|que|un|una|está|para|con|pero|por|cabe|caben)\b").ok()
});

/// `_decir(motivo, codigo)`: `motivo` entero en `codigo`, sin el motor que se probó; `None` si no se sabe decir. De
/// varios intentos vale el último. Uno que ya venía en ese idioma se queda como está.
fn decir(motivo: &str, codigo: &str) -> Option<String> {
    let ultimo = motivo.rsplit(" · ").next().unwrap_or(motivo).trim();
    let motivo = MOTOR_DELANTE.as_ref()?.replace(ultimo, "$1");
    if codigo == "es" {
        return Some(motivo.into_owned());
    }
    if let Some(dicho) = frases::conocida(&motivo, codigo) {
        return Some(dicho);
    }
    let sin_citas = CITADO.as_ref()?.replace_all(&motivo, "");
    let chino = motivo
        .chars()
        .any(|c| ('\u{4e00}'..='\u{9fff}').contains(&c));
    let en_espanol = EN_ESPANOL.as_ref()?.is_match(&sin_citas);
    (!en_espanol && (codigo != "zh-Hans" || chino)).then(|| motivo.into_owned())
}

/// `_rematado(dicho, codigo)`: con la inicial en mayúscula y su punto final.
fn rematado(dicho: &str, codigo: &str) -> String {
    let primera = dicho.split(' ').next().unwrap_or_default();
    // «macOS» empieza por minúscula.
    let marca = primera.chars().skip(1).any(char::is_uppercase);
    let mut letras = dicho.chars();
    let mut texto = match letras.next() {
        Some(inicial) if !marca => inicial.to_uppercase().chain(letras).collect(),
        _ => dicho.to_owned(),
    };
    if !texto.ends_with(['.', '!', '?', '。', '！', '？']) {
        texto.push(if codigo == "zh-Hans" { '。' } else { '.' });
    }
    texto
}

/// `con_nombres(texto, nombre_de)`: `texto` con el nombre visible de cada modelo que va citado por su identificador.
pub(crate) fn con_nombres(texto: &str, nombre_de: impl Fn(&str) -> Option<String>) -> String {
    let Some(citado) = CITADO.as_ref() else {
        return texto.to_owned();
    };
    citado
        .replace_all(texto, |c: &Captures<'_>| {
            nombre_de(&c[1]).map_or_else(|| c[0].to_owned(), |nombre| c[0].replace(&c[1], &nombre))
        })
        .into_owned()
}

/// `para_la_persona(motivo, ident, nombre_visible)`: lo que lee quien pidió `ident` y no lo tuvo. Un motivo que no se
/// sabe decir en su idioma, o que nombra rutas u órdenes, se resume: entero queda en el registro.
pub(super) fn para_la_persona(gestor: &Gestor, ident: &str, motivo: &str) -> String {
    let codigo = idioma::de_la_persona(gestor.rutas().entorno());
    let (rutas, catalogo) = (gestor.rutas(), gestor.catalogo());
    en_idioma((motivo, codigo), ident, |i| {
        nombre_visible(rutas, &catalogo, i)
    })
}

fn en_idioma(
    (motivo, codigo): (&str, &str),
    ident: &str,
    nombre_de: impl Fn(&str) -> Option<String>,
) -> String {
    let interno = INTERNO.as_ref().is_none_or(|i| i.is_match(motivo));
    if let Some(dicho) = decir(motivo, codigo).filter(|_| !motivo.is_empty() && !interno) {
        return rematado(&con_nombres(&dicho, nombre_de), codigo);
    }
    if DE_MEMORIA.as_ref().is_some_and(|m| m.is_match(motivo)) {
        return idioma::texto("chat_no_cabe", codigo, &[]);
    }
    let nombre = nombre_de(ident).unwrap_or_else(|| ident.to_owned());
    idioma::texto("texto_no_encendio", codigo, &[("nombre", &nombre)])
}

/// `motivo_ocupado(ident, otro)`: por qué `ident` no entra: `otro` está respondiendo y no se le corta.
pub(super) fn ocupado(rutas: &RutasBrida, ident: &str, otro: Option<&str>) -> String {
    por_otro(
        rutas,
        ["modelo_ocupado", "modelo_ocupado_sin_nombre"],
        ident,
        otro,
    )
}

/// `motivo_encendiendose(ident, otro)`: por qué `ident` no entra: antes tiene que acabar de encenderse `otro`.
pub(super) fn encendiendose(rutas: &RutasBrida, ident: &str, otro: Option<&str>) -> String {
    let claves = ["modelo_encendiendose", "modelo_encendiendose_sin_nombre"];
    por_otro(rutas, claves, ident, otro)
}

fn por_otro(
    rutas: &RutasBrida,
    [con_nombre, sin_nombre]: [&str; 2],
    ident: &str,
    otro: Option<&str>,
) -> String {
    let codigo = idioma::resolver(rutas.entorno());
    match otro.filter(|o| !o.is_empty()) {
        Some(otro) => idioma::texto(con_nombre, codigo, &[("modelo", ident), ("otro", otro)]),
        None => idioma::texto(sin_nombre, codigo, &[("modelo", ident)]),
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::super::banco::Banco;
    use super::*;

    fn nombres(ident: &str) -> Option<String> {
        match ident {
            "alfa-7b" => Some("Alfa 7B".to_owned()),
            "beta-9b" => Some("Beta 9B".to_owned()),
            _ => None,
        }
    }

    fn lee(motivo: &str, codigo: &str) -> String {
        en_idioma((motivo, codigo), "beta-9b", nombres)
    }

    fn texto(clave: &str, codigo: &str, modelo: &str, otro: &str) -> String {
        idioma::texto(clave, codigo, &[("modelo", modelo), ("otro", otro)])
    }

    #[test]
    fn cada_motivo_se_dice_en_su_idioma_y_con_los_nombres() {
        for clave in [
            "modelo_ocupado",
            "modelo_ocupado_sin_nombre",
            "modelo_ocupado_imagen",
            "modelo_encendiendose",
            "modelo_encendiendose_sin_nombre",
            "modelo_encendido",
            "modelo_no_se_apaga",
            "modelo_de_fuera",
            "modelo_se_cierra",
            "modelo_no_genera",
        ] {
            let motivo = texto(clave, "es", "beta-9b", "alfa-7b");
            for codigo in ["es", "en", "zh-Hans"] {
                assert_eq!(
                    lee(&motivo, codigo),
                    texto(clave, codigo, "Beta 9B", "Alfa 7B"),
                    "{clave} {codigo}"
                );
            }
        }
    }

    /// Quien estorba puede ser un modelo de imagen: también se dice con su nombre, nunca con su identificador.
    #[test]
    fn los_modelos_de_imagen_tambien_se_llaman_por_su_nombre() {
        let banco = Banco::nuevo(&json!({"beta-9b": {"nombre": "Beta 9B"}}), Vec::new());
        let rutas = banco.gestor.rutas();
        let imagenes = json!({"modelos": {"trazo-2b": {"nombre": "Trazo Dos"}, "tinta-3b": {"nombre": "tinta-3b"}}});
        let archivo = std::path::PathBuf::from(rutas.catalogo_imagen());
        std::fs::create_dir_all(archivo.parent().unwrap()).unwrap();
        std::fs::write(archivo, imagenes.to_string()).unwrap();
        for (ident, nombre) in [("trazo-2b", "Trazo Dos"), ("tinta-3b", "Tinta 3B")] {
            let motivo = texto("modelo_ocupado_imagen", "es", "beta-9b", ident);
            let dicho = para_la_persona(&banco.gestor, "beta-9b", &motivo);
            assert!(
                dicho.contains(&format!("«{nombre}» está creando")),
                "{dicho}"
            );
        }
    }

    #[test]
    fn de_varios_intentos_queda_el_ultimo_y_sin_el_motor() {
        let cierra = texto("modelo_se_cierra", "es", "beta-9b", "");
        let motivo =
            format!("mlx-serve (versión anterior): {cierra} · respaldo llamacpp: {cierra}");
        assert_eq!(
            lee(&motivo, "es"),
            texto("modelo_se_cierra", "es", "Beta 9B", "")
        );
    }

    #[test]
    fn las_rutas_y_las_ordenes_no_salen_del_registro() {
        for motivo in [
            "no existe el binario /opt/motor/llama-server",
            "se esperaba «beta-9b» en el motor y responde «otro»",
            "no se pudo arrancar el motor: [Errno 8] Exec format error",
            "macOS no ha podido encender «beta-9b»: launchctl kickstart no respondió en 20 s",
        ] {
            assert_eq!(
                lee(motivo, "es"),
                "Beta 9B no llegó a encenderse. Vuelve a intentarlo.",
                "{motivo}"
            );
            assert_eq!(lee(motivo, "en"), "Beta 9B didn’t start. Try again.");
        }
    }

    #[test]
    fn un_motivo_que_se_entiende_llega_entero() {
        assert_eq!(
            lee(
                "no se puede medir la memoria disponible, así que no se carga el modelo",
                "es"
            ),
            "No se puede medir la memoria disponible, así que no se carga el modelo."
        );
        assert_eq!(
            lee("no se pudo conectar con el servicio local", "es"),
            "No se pudo conectar con el servicio local."
        );
    }

    #[test]
    fn lo_que_no_se_sabe_decir_se_resume_y_lo_ya_dicho_no_se_toca() {
        assert_eq!(
            lee("algo que ningún gestor dice", "en"),
            "Beta 9B didn’t start. Try again."
        );
        assert_eq!(
            lee("«beta-9b» no cabe por algo que el catálogo no lleva", "en"),
            idioma::texto("chat_no_cabe", "en", &[])
        );
        let dicho = texto("modelo_ocupado", "en", "Beta 9B", "Alfa 7B");
        assert_eq!(lee(&dicho, "en"), dicho);
        assert_eq!(lee("algo falla", "es"), "Algo falla.");
        assert_eq!(lee("macOS no puede", "es"), "macOS no puede.");
    }
}
