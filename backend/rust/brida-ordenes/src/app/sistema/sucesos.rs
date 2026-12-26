//! Qué pasó, a qué y cómo acabó, en una frase: los sucesos de motores y de pruebas
//! (`gestor_modelos/sucesos.py`). Los de operaciones los cuenta el original.

use std::collections::BTreeSet;

use brida_nucleo::{frases, idioma};

/// Lo que cuenta de una versión nueva que no se ha quedado puesta: sigue la que había.
const SIGUE_LA_DE_ANTES: [&str; 11] = [
    "no pasa el humo",
    "la prueba no pasó",
    "no se activa",
    "sin activar",
    "no hay versión corregida",
    "falló",
    "descartada",
    "vetada tras su prueba",
    "no pude compilar",
    "no se instala",
    "no se instaló",
];
const AUSENTE: [&str; 3] = ["nada activo", "no instalado", "sin instalar"];
const CON_PROBLEMA: [&str; 2] = ["instalado, sin salud", "bloqueado por síntomas"];

/// `sucesos.motor()`: lo último que anotó el actualizador de un motor, en el idioma `codigo`.
pub(super) fn motor(nombre: &str, resultado: Option<&str>, codigo: &str) -> String {
    let texto = resultado.unwrap_or_default().trim();
    let r = texto.to_lowercase();
    let empieza = |inicios: &[&str]| inicios.iter().any(|i| r.starts_with(i));
    let frase = |clave: &str| {
        idioma::texto(
            &format!("suceso_motor_{clave}"),
            codigo,
            &[("motor", nombre)],
        )
    };
    let actualizado = |antes: &str, ahora: &str| {
        let valores = [("motor", nombre), ("antes", antes), ("ahora", ahora)];
        idioma::texto("suceso_motor_actualizado", codigo, &valores)
    };
    if r == "su almacenamiento no responde" {
        return frase("disco");
    }
    if r.starts_with("no pude instalar") {
        return frase("no_instalado");
    }
    if empieza(&AUSENTE) {
        return frase("ausente");
    }
    if empieza(&CON_PROBLEMA) || r.contains("falla y no se pudo volver a") {
        return frase("problema");
    }
    // La versión siguiente, no la instalada.
    if r.contains("bloquead") {
        return frase("en_espera");
    }
    if SIGUE_LA_DE_ANTES.iter().any(|p| r.contains(p)) {
        return frase("sigue");
    }
    if let Some((antes, ahora)) = r
        .starts_with("actualizado de ")
        .then(|| texto.get("actualizado de ".len()..))
        .flatten()
        .and_then(|resto| resto.split_once(" a "))
    {
        return actualizado(antes, ahora);
    }
    let mut palabras = texto.split(' ');
    if let (Some(antes), Some("→"), Some(ahora)) =
        (palabras.next(), palabras.next(), palabras.next())
        && !antes.is_empty()
        && !ahora.is_empty()
    {
        return actualizado(antes, ahora);
    }
    if r.contains("pendiente de prueba") {
        return frase("por_probar");
    }
    if r.starts_with("al día") {
        return frase("al_dia");
    }
    if empieza(&["probado con un modelo real", "reprobada y desvetada "]) {
        return frase("probado");
    }
    if r.starts_with("reinstalado") {
        return frase("reinstalado");
    }
    frase("revisado")
}

/// `idioma_frases.traducir` deja «Explora 2 无审查版» dentro de una frase china: entre dos palabras chinas sobra el aire.
fn sin_aire_chino(texto: &str) -> String {
    let es_china = |c: Option<&char>| c.is_some_and(|c| ('\u{4e00}'..='\u{9fff}').contains(c));
    let letras: Vec<char> = texto.chars().collect();
    let sobra = |i: usize| {
        letras[i] == ' ' && i > 0 && es_china(letras.get(i - 1)) && es_china(letras.get(i + 1))
    };
    (0..letras.len())
        .filter(|&i| !sobra(i))
        .map(|i| letras[i])
        .collect()
}

/// `avisos.grupo_programado()`: los modelos que nombra el aviso de una comparativa, sin repetir y en orden.
fn grupo_programado(texto: &str) -> BTreeSet<&str> {
    texto
        .strip_prefix("Comparativa programada para ")
        .and_then(|resto| resto.split_once(':'))
        .map_or_default(|(modelos, _)| {
            modelos
                .split(',')
                .map(str::trim)
                .filter(|modelo| !modelo.is_empty())
                .collect()
        })
}

/// `sucesos.aviso()`: la de un aviso que ya ocurrió, si su texto no es una frase para la persona.
/// `nombrar` da a un modelo del catálogo el nombre con el que la persona lo conoce.
pub(super) fn aviso(
    clave: &str,
    texto: &str,
    codigo: &str,
    nombrar: &dyn Fn(&str) -> String,
) -> Option<String> {
    if clave.starts_with("comparativa:programada:") {
        let modelos = grupo_programado(texto);
        let nombres: Vec<String> = modelos
            .iter()
            .map(|m| frases::traducir(&nombrar(m), codigo))
            .collect();
        return (!nombres.is_empty()).then(|| {
            sin_aire_chino(&idioma::texto(
                "suceso_comparativa_programada",
                codigo,
                &[("que", &nombres.join(", "))],
            ))
        });
    }
    clave.starts_with("pruebas_pesadas:sesion:").then(|| {
        let frase = if texto.starts_with("ventana cerrada") {
            "suceso_pruebas_luego"
        } else {
            "suceso_pruebas_hechas"
        };
        idioma::texto(frase, codigo, &[])
    })
}

#[cfg(test)]
mod pruebas {
    use super::{aviso, motor};

    /// Los mismos casos que `test_sucesos.py`.
    #[test]
    fn cada_suceso_en_una_frase() {
        let casos =
            include_str!("../../../../../gestor_modelos/fixtures_prueba/sucesos_motores.json");
        let casos: Vec<serde_json::Value> = serde_json::from_str(casos).expect("casos legibles");
        assert!(casos.len() > 12);
        for caso in casos {
            let frase = motor("Tal", caso["resultado"].as_str(), "es");
            assert_eq!(Some(frase.as_str()), caso["frase"].as_str(), "{caso}");
        }
    }

    #[test]
    fn unas_pruebas_aplazadas_no_ensenan_lo_que_se_anoto() {
        let clave = "pruebas_pesadas:sesion:2026-12-24";
        assert_eq!(
            aviso(clave, "ventana cerrada: x", "es", &str::to_owned).as_deref(),
            Some("Las pruebas de velocidad quedaron para otro momento.")
        );
        assert_eq!(
            aviso(clave, "uno: medido", "es", &str::to_owned).as_deref(),
            Some("Terminó una tanda de pruebas de velocidad.")
        );
        assert_eq!(
            aviso(
                "memoria:presion",
                "La memoria va justa.",
                "es",
                &str::to_owned
            ),
            None
        );
    }

    #[test]
    fn una_comparativa_programada_dice_que_se_va_a_hacer_y_con_que_modelos() {
        let texto = "Comparativa programada para tal-7b, cual-3b: llamacpp b2. Se ejecutará en la próxima ventana ociosa.";
        let frase = |t: &str| {
            aviso(
                "comparativa:programada:llamacpp:2026-12-25",
                t,
                "es",
                &str::to_uppercase,
            )
        };
        assert_eq!(
            frase(texto).as_deref(),
            Some(
                "Brida va a comparar los motores de CUAL-3B, TAL-7B cuando no estés usando el Mac, para quedarse con el que mejor vaya."
            )
        );
        assert_eq!(frase("otra cosa"), None);
    }
}
