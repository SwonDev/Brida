//! `brida_mcp/marcas.py`: lo que ya ha entrado en la conversación, algo de la persona y texto
//! escrito por otros.
//!
//! El servidor lo anota al leerlo y la app, cuando llega por otro lado: un documento, una imagen, una
//! búsqueda suya o una conversación que se retoma con otro servidor. La app deja un archivo vacío por
//! marca en la carpeta de la sesión. Una marca puesta no se quita, salvo `HABLADO`: dice cómo se pide
//! el turno en marcha.

use std::cell::Cell;
use std::fs::OpenOptions;
use std::io::{self, Write as _};
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::PathBuf;

/// `VARIABLE_MARCAS`.
pub(super) const VARIABLE_MARCAS: &str = "BRIDA_MARCAS_SESION";
/// `HABLADO`.
const HABLADO: &str = "de-viva-voz";

#[derive(Debug, Clone, Copy)]
pub(super) enum Marca {
    /// `DE_FUERA`.
    DeFuera,
    /// `PRIVADO`.
    Privado,
}

impl Marca {
    const fn archivo(self) -> &'static str {
        match self {
            Self::DeFuera => "texto-de-fuera",
            Self::Privado => "algo-privado",
        }
    }
}

/// `Marcas`.
#[derive(Debug, Default)]
pub(super) struct Marcas {
    carpeta: Option<PathBuf>,
    de_fuera: Cell<bool>,
    privado: Cell<bool>,
}

impl Marcas {
    pub(super) fn new(carpeta: Option<String>) -> Self {
        Self {
            carpeta: carpeta.filter(|c| !c.is_empty()).map(PathBuf::from),
            ..Self::default()
        }
    }

    const fn celda(&self, marca: Marca) -> &Cell<bool> {
        match marca {
            Marca::DeFuera => &self.de_fuera,
            Marca::Privado => &self.privado,
        }
    }

    pub(super) fn poner(&self, marca: Marca) {
        if self.celda(marca).replace(true) {
            return;
        }
        let Some(carpeta) = &self.carpeta else { return };
        let archivo = carpeta.join(marca.archivo());
        let creado = OpenOptions::new()
            .append(true)
            .create(true)
            .mode(0o600)
            .open(archivo);
        if creado.is_err() {
            let _ = writeln!(
                io::stderr(),
                "WARNING:brida_mcp:no se pudo guardar la marca {} de la sesión",
                marca.archivo()
            );
        }
    }

    /// Sin la carpeta que dijo la app no se sabe qué ha entrado: cuenta como puesta.
    pub(super) fn puesta(&self, marca: Marca) -> bool {
        let celda = self.celda(marca);
        if !celda.get()
            && let Some(carpeta) = &self.carpeta
            && (!carpeta.is_dir() || carpeta.join(marca.archivo()).exists())
        {
            celda.set(true);
        }
        celda.get()
    }

    /// `hablando`: lo que se pide ahora se ha oído, no leído. La app la pone y la quita en cada turno,
    /// así que se mira cada vez.
    pub(super) fn hablando(&self) -> bool {
        self.carpeta
            .as_ref()
            .is_some_and(|carpeta| !carpeta.is_dir() || carpeta.join(HABLADO).exists())
    }
}
