//! `brida_mcp/procedencia.py`: los textos guardados que salieron de una conversación con texto de
//! otros. Al volver a leerlos, la marcan también.
//!
//! Un registro común guarda la huella de cada texto y de cada una de sus líneas, nunca el texto. Lo
//! escriben este servidor, al guardar algo desde una conversación marcada, y la app. Si la persona
//! reescribe el texto deja de coincidir, y vuelve a ser suyo.

use std::collections::BTreeSet;
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _};
use std::path::{Path, PathBuf};

use serde_json::Value;
use sha2::{Digest as _, Sha256};

use super::saneado::sin_marcas_de_turno;

const ARCHIVO: &str = "textos-de-fuera.txt";
const MINIMO: usize = 8;

fn limpio(texto: &str) -> String {
    texto
        .split(|c: char| c.is_whitespace() || c.is_control())
        .filter(|trozo| !trozo.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Un nombre suelto o un identificador no dicen qué hacer, y coincidirían con cualquier cosa.
fn cuenta(texto: &str) -> bool {
    texto.chars().count() >= MINIMO
        && (texto.contains(' ') || texto.chars().any(|c| c >= '\u{2e80}'))
}

fn huellas<'a>(trozos: impl IntoIterator<Item = &'a str>) -> impl Iterator<Item = String> {
    trozos
        .into_iter()
        .map(limpio)
        .filter(|texto| cuenta(texto))
        .map(|texto| super::hex(&Sha256::digest(texto.as_bytes())))
}

/// Las de un texto que se guarda: entero y línea a línea.
fn huellas_de(texto: &str) -> Vec<String> {
    let texto = sin_marcas_de_turno(texto);
    huellas([texto.as_str()].into_iter().chain(texto.split('\n'))).collect()
}

/// Las de un texto que se lee, que puede venir tras su etiqueta o dentro de una lista.
fn huellas_leidas(texto: &str) -> Vec<String> {
    let texto = sin_marcas_de_turno(texto);
    let trozos = [texto.as_str()]
        .into_iter()
        .chain(texto.split('\n'))
        .flat_map(|linea| {
            let suelta = ["- ", "· ", "• "]
                .iter()
                .find_map(|inicio| linea.strip_prefix(inicio))
                .unwrap_or(linea);
            let tras_etiqueta = suelta.split_once(": ").map_or("", |(_, resto)| resto);
            [linea, suelta, tras_etiqueta]
                .into_iter()
                .chain(suelta.split(", "))
                .chain(suelta.split(" · "))
        });
    huellas(trozos).collect()
}

/// `Procedencia`.
#[derive(Debug, Clone)]
pub(super) struct Procedencia {
    archivo: PathBuf,
}

impl Procedencia {
    pub(super) fn new(directorio: &Path) -> Self {
        Self {
            archivo: directorio.join(ARCHIVO),
        }
    }

    /// Quien guarda no sigue si no se puede anotar.
    pub(super) fn anotar(&self, textos: &[&str]) -> io::Result<()> {
        let conocidas = self.leer()?;
        let nuevas: BTreeSet<String> = textos
            .iter()
            .flat_map(|texto| huellas_de(texto))
            .filter(|huella| !conocidas.contains(huella))
            .collect();
        if nuevas.is_empty() {
            return Ok(());
        }
        if let Some(carpeta) = self.archivo.parent() {
            DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(carpeta)?;
        }
        let lineas: String = nuevas.iter().flat_map(|huella| [huella, "\n"]).collect();
        OpenOptions::new()
            .append(true)
            .create(true)
            .mode(0o600)
            .open(&self.archivo)?
            .write_all(lineas.as_bytes())
    }

    /// Si algún texto de esa respuesta salió de una conversación marcada. Un registro que no se puede
    /// leer no lo descarta.
    pub(super) fn reconoce(&self, valor: &Value) -> bool {
        self.leer().map_or(true, |conocidas| {
            !conocidas.is_empty() && conocida(valor, &conocidas)
        })
    }

    fn leer(&self) -> io::Result<BTreeSet<String>> {
        match fs::read(&self.archivo) {
            Ok(datos) => Ok(String::from_utf8_lossy(&datos)
                .split_whitespace()
                .map(str::to_owned)
                .collect()),
            Err(fallo) if fallo.kind() == io::ErrorKind::NotFound => Ok(BTreeSet::new()),
            Err(fallo) => Err(fallo),
        }
    }
}

fn conocida(valor: &Value, conocidas: &BTreeSet<String>) -> bool {
    match valor {
        Value::String(texto) => huellas_leidas(texto)
            .iter()
            .any(|huella| conocidas.contains(huella)),
        Value::Array(partes) => partes.iter().any(|parte| conocida(parte, conocidas)),
        Value::Object(partes) => partes.values().any(|parte| conocida(parte, conocidas)),
        _ => false,
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    const MUESTRAS: &str =
        include_str!("../../../../../gestor_modelos/fixtures_prueba/procedencia-textos.json");

    #[test]
    fn las_muestras_comunes_se_reconocen_como_en_python_y_en_la_app() {
        let muestras: Value = serde_json::from_str(MUESTRAS).expect("muestras legibles");
        let guardados: BTreeSet<String> = muestras["guardados"]
            .as_array()
            .expect("guardados")
            .iter()
            .flat_map(|texto| huellas_de(texto.as_str().unwrap_or_default()))
            .collect();
        let esperadas: BTreeSet<String> =
            serde_json::from_value(muestras["huellas"].clone()).expect("huellas");
        assert_eq!(guardados, esperadas);
        for caso in muestras["leidos"].as_array().expect("leidos") {
            assert_eq!(conocida(&caso[0], &guardados), caso[1] == true, "{caso}");
        }
    }
}
