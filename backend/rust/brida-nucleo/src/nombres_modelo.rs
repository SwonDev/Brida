//! `nombres_modelo.py`: cómo se llama un modelo en una frase para la persona.
//!
//! El catálogo escribe el proveedor, la cuantización y, entre paréntesis, dónde corre, qué ve y su contexto. Son datos para
//! sus etiquetas; en un aviso solo estorban. La app hace lo mismo en `NombreVisible.swift`.

use std::sync::LazyLock;

use regex::{Captures, Regex};

const EXTENSIONES: [&str; 7] = [
    ".safetensors",
    ".gguf",
    ".mlpackage",
    ".onnx",
    ".pth",
    ".pt",
    ".bin",
];
const FORMATOS: [&str; 16] = [
    "gguf",
    "mlx",
    "safetensors",
    "onnx",
    "gptq",
    "awq",
    "fp8",
    "fp16",
    "bf16",
    "int4",
    "int8",
    "mxfp4",
    "mxfp8",
    "scaled",
    "convrot",
    "mtp",
];
/// Siglas que conservan las mayúsculas.
const SIGLAS: [(&str, &str); 17] = [
    ("mt3", "MT3"),
    ("a3b", "A3B"),
    ("a14b", "A14B"),
    ("vl", "VL"),
    ("tts", "TTS"),
    ("t2v", "T2V"),
    ("i2v", "I2V"),
    ("ti2v", "TI2V"),
    ("asr", "ASR"),
    ("moe", "MoE"),
    ("lora", "LoRA"),
    ("vae", "VAE"),
    ("lm", "LM"),
    ("xl", "XL"),
    ("sd", "SD"),
    ("aio", "AIO"),
    ("mflux", "MFLUX"),
];
/// Marcas y palabras pegadas que tienen su propia forma de escribirse.
const ESCRITAS: [(&str, &str); 8] = [
    ("minimax", "MiniMax"),
    ("dreamshaper", "DreamShaper"),
    ("embeddinggemma", "EmbeddingGemma"),
    ("yue2", "YuE2"),
    ("flux3", "Flux 3"),
    ("music3", "Music 3"),
    ("qwen3tts", "Qwen3 TTS"),
    ("qwen3vl", "Qwen3-VL"),
];
const VARIANTES: [&str; 10] = [
    "uncensored",
    "instruct",
    "flash",
    "next",
    "mini",
    "xl",
    "base",
    "turbo",
    "chat",
    "thinking",
];
const SIN_CENSURA: &str = "sin censura";
/// Lo más largo que se dice un nombre.
const TOPE: usize = 120;

struct Patrones {
    ajeno: Regex,
    parentesis: Regex,
    dato: Regex,
    cuantizacion: Regex,
    /// `2bit`, y `oQ4e` de oMLX.
    precision: Regex,
    activos: Regex,
    tamano: Regex,
    escala: Regex,
    version: Regex,
    origen: Regex,
}

static PATRONES: LazyLock<Option<Patrones>> = LazyLock::new(|| {
    let patron = |texto: &str| Regex::new(texto).ok();
    Some(Patrones {
        // Lo que no son letras, cifras ni puntuación simple.
        ajeno: patron(r"[^\p{L}\p{M}\p{N}\s\x1c-\x1f._\-+:/()\[\]@#&,%'~·]")?,
        parentesis: patron(r"\s*\(([^()]*)\)")?,
        dato: patron(
            r"(?i)^(?:local|visi[oó]n|(?:mlx|gguf)(?: lossless)?|(?:hf-)?safetensors|lossless|mtp|int[0-9]{1,2}|b?fp?[0-9]{1,2}|[0-9]{1,2}[ -]?bits?|(?:ud-)?i?q[0-9][a-z0-9_]*|[0-9.]+ ?bpw|[0-9]+(?:[.,][0-9]+)? ?[km])$",
        )?,
        cuantizacion: patron("^q[0-9]+$")?,
        precision: patron("^(?:[0-9]{1,2}bits?|oq[0-9]+[a-z]?)$")?,
        activos: patron("^a[0-9]+b$")?,
        tamano: patron(r"^[0-9]+(?:\.[0-9]+)?b$")?,
        escala: patron("^[0-9.]*[0-9][0-9.]*[bkm]$")?,
        version: patron(r"^v[0-9]+(?:\.[0-9]+)*$")?,
        origen: patron("^[A-Z]{2,5}$")?,
    })
});

fn de_tabla(tabla: &[(&str, &'static str)], clave: &str) -> Option<&'static str> {
    tabla
        .iter()
        .find(|(id, _)| *id == clave)
        .map(|(_, escrita)| *escrita)
}

/// `saneado(nombre)`: en una línea, con letras, cifras y puntuación simple, y como mucho `TOPE` caracteres. El de un modelo lo
/// elige quien lo publica, y lo lee otro modelo.
#[must_use]
pub fn saneado(nombre: &str) -> String {
    let Some(patrones) = PATRONES.as_ref() else {
        return String::new();
    };
    let limpio = patrones.ajeno.replace_all(nombre, "");
    // Como `str.split()` de Python, que cuenta también los separadores de información.
    let limpio = limpio
        .split(|c: char| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
        .filter(|trozo| !trozo.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    if limpio.chars().count() <= TOPE {
        return limpio;
    }
    limpio.chars().take(TOPE - 1).chain(['…']).collect()
}

/// `visible(nombre)`: el nombre con el que se habla de un modelo, a partir del que trae el catálogo o de su identificador.
#[must_use]
pub fn visible(nombre: &str) -> String {
    let saneado = saneado(nombre);
    let completo = saneado.as_str();
    let Some(patrones) = PATRONES.as_ref() else {
        return completo.to_owned();
    };
    let texto = completo.rsplit('/').next().unwrap_or(completo);
    let minusculas = texto.to_lowercase();
    let texto = EXTENSIONES
        .iter()
        .find(|e| minusculas.ends_with(**e))
        .and_then(|e| texto.get(..texto.len() - e.len()))
        .unwrap_or(texto);
    let limpio = patrones
        .parentesis
        .replace_all(texto, |grupo: &Captures<'_>| patrones.sin_datos(grupo));
    let mut dicho = String::new();
    let mut anterior = String::new();
    for palabra in patrones.palabras(&limpio) {
        let clave = palabra.to_lowercase();
        if !dicho.is_empty() {
            let guion = ["mt3", "vl", "moe"].contains(&clave.as_str())
                || patrones.activos.is_match(&clave) && patrones.tamano.is_match(&anterior);
            dicho.push(if guion { '-' } else { ' ' });
        }
        dicho.push_str(&patrones.escribir(palabra, &clave));
        anterior = clave;
    }
    if dicho.is_empty() {
        completo.to_owned()
    } else {
        dicho
    }
}

impl Patrones {
    /// Un paréntesis que solo lleva datos del catálogo desaparece, menos lo que distingue al modelo del original.
    fn sin_datos(&self, grupo: &Captures<'_>) -> String {
        let datos: Vec<&str> = grupo[1]
            .split(',')
            .map(str::trim)
            .filter(|d| !d.is_empty())
            .collect();
        let al_principio = grupo.get(0).is_none_or(|g| g.start() == 0);
        let del_catalogo = datos.len() > 1 && datos[0].eq_ignore_ascii_case("local");
        let son_datos = del_catalogo || datos.iter().all(|d| self.dato.is_match(d));
        if datos.is_empty() || al_principio || !son_datos {
            return grupo[0].to_owned();
        }
        datos
            .iter()
            .find(|d| [SIN_CENSURA, "uncensored"].contains(&d.to_lowercase().as_str()))
            .map_or_else(String::new, |d| format!(" {d}"))
    }

    fn palabras<'a>(&self, texto: &'a str) -> Vec<&'a str> {
        let trozos: Vec<&str> = texto
            .split(['-', '_', ' '])
            .filter(|t| !t.is_empty())
            .collect();
        let claves: Vec<String> = trozos.iter().map(|t| t.to_lowercase()).collect();
        let mut palabras = Vec::new();
        let mut i = 0;
        while let Some(clave) = claves.get(i).map(String::as_str) {
            let siguiente = claves.get(i + 1).map_or("", String::as_str);
            if FORMATOS.contains(&clave)
                || self.precision.is_match(clave)
                || clave == "ud" && self.cuantizacion.is_match(siguiente)
            {
                i += 1;
            } else if self.cuantizacion.is_match(clave) {
                i += 1;
                while claves
                    .get(i)
                    .is_some_and(|c| ["k", "m", "s", "l", "0", "1", "xl"].contains(&c.as_str()))
                {
                    i += 1;
                }
            } else if (clave, siguiente) == ("ace", "step") {
                palabras.push("ACE-Step");
                i += 2;
            } else if (clave, siguiente) == ("sin", "censura") {
                palabras.push(SIN_CENSURA);
                i += 2;
            } else {
                palabras.push(trozos[i]);
                i += 1;
            }
        }
        while palabras.len() > 1 && palabras.last().is_some_and(|p| self.de_origen(p)) {
            palabras.pop();
        }
        palabras
    }

    /// `GSQ`, `RCO`: cómo se hizo la conversión. No le dice nada a la persona.
    fn de_origen(&self, palabra: &str) -> bool {
        let clave = palabra.to_lowercase();
        self.origen.is_match(palabra)
            && de_tabla(&SIGLAS, &clave).is_none()
            && !FORMATOS.contains(&clave.as_str())
    }

    fn escribir(&self, palabra: &str, clave: &str) -> String {
        if ["x4plus", SIN_CENSURA].contains(&clave) || self.version.is_match(clave) {
            return palabra.to_owned();
        }
        if let Some(escrita) = de_tabla(&SIGLAS, clave).or_else(|| de_tabla(&ESCRITAS, clave)) {
            return escrita.to_owned();
        }
        if self.escala.is_match(clave) {
            return palabra.to_uppercase();
        }
        let base = if VARIANTES.contains(&clave) {
            clave
        } else {
            palabra
        };
        let mut letras = base.chars();
        letras.next().map_or_else(String::new, |inicial| {
            inicial.to_uppercase().chain(letras).collect()
        })
    }
}

#[cfg(test)]
mod pruebas {
    use super::visible;

    /// Los mismos casos que comprueban la app y el servicio de Python.
    const CASOS: &str = include_str!("../../../gestor_modelos/fixtures_prueba/nombres-modelo.json");

    #[test]
    fn el_nombre_se_dice_igual_que_en_la_app_y_en_python() {
        let casos: Vec<(String, String)> = serde_json::from_str(CASOS).expect("casos legibles");
        assert_ne!(casos.len(), 0, "sin casos la prueba no dice nada");
        for (bruto, dicho) in casos {
            assert_eq!(visible(&bruto), dicho, "{bruto}");
        }
    }
}
