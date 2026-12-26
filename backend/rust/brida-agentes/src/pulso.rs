//! Lo que el cuidador de una tarea va contando de su programa, para quien no está mirando.
//!
//! Es un archivo junto al registro de la copia, donde el agente no llega. Con Brida cerrada nadie más lo sabe: al volver, de
//! aquí sale si sigue, cómo acabó, cuánta memoria pide el proyecto y si lleva un rato sin hacer nada.

use std::path::{Path, PathBuf};

use brida_nucleo::{Error, memoria_sistema, util};
use serde::{Deserialize, Serialize};

/// Cómo acabó el programa.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Salida {
    /// Su código, o 128 más la señal que lo cerró.
    pub codigo: u8,
    /// Segundos desde 1970.
    pub cuando: u64,
}

/// Lo que gasta una tarea.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Gasto {
    /// Lo que ha estado abierto su programa.
    pub segundos: u64,
    /// Peticiones al modelo.
    pub peticiones: u64,
    /// Lo que ha escrito el modelo.
    pub tokens: u64,
}

impl std::ops::Add for Gasto {
    type Output = Self;

    fn add(self, otro: Self) -> Self {
        Self {
            segundos: self.segundos + otro.segundos,
            peticiones: self.peticiones + otro.peticiones,
            tokens: self.tokens + otro.tokens,
        }
    }
}

/// Lo que llevaba gastado al empezar un día, para saber lo de hoy sin guardar cada petición.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Diario {
    dia: String,
    antes: Gasto,
}

impl Diario {
    /// Si ha cambiado el día, empieza a contar desde `total`. Hay que llamarlo antes de sumar nada nuevo.
    pub fn abrir(&mut self, total: Gasto, dia: &str) {
        if self.dia != dia {
            dia.clone_into(&mut self.dia);
            self.antes = total;
        }
    }

    /// Lo gastado ese `dia`, si ahora lleva `total`.
    #[must_use]
    pub fn de(&self, total: Gasto, dia: &str) -> Gasto {
        if self.dia != dia {
            return Gasto::default();
        }
        Gasto {
            segundos: total.segundos.saturating_sub(self.antes.segundos),
            peticiones: total.peticiones.saturating_sub(self.antes.peticiones),
            tokens: total.tokens.saturating_sub(self.antes.tokens),
        }
    }
}

/// El día de hoy en este Mac.
#[must_use]
pub fn hoy() -> String {
    jiff::Timestamp::now()
        .to_zoned_datetime(jiff::tz::TimeZone::system())
        .date()
        .to_string()
}

/// El pulso de una tarea.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Pulso {
    /// El proceso del cuidador y cuándo nació: un PID se reutiliza.
    pub pid: u32,
    /// La marca de inicio de ese proceso.
    pub nacio: u64,
    /// Cuándo se abrió el programa, más lo que el Mac ha dormido desde entonces: ese rato no ha trabajado.
    pub abierto: u64,
    /// Lo que lleva abierto en total, contando las otras veces, sin esta.
    pub antes_s: u64,
    /// Peticiones al modelo.
    pub peticiones: u64,
    /// Espera ahora mismo a que el modelo conteste.
    pub pidiendo: bool,
    /// Lo que ocupaba la conversación en la última petición, en tokens.
    pub contexto: u64,
    /// Tokens que ha escrito el modelo.
    pub escritos: u64,
    /// La última petición al modelo.
    pub ultima_peticion: u64,
    /// La última vez que hizo algo: escribir en el terminal, pedir algo al modelo o usar el procesador.
    pub ultima_actividad: u64,
    /// La memoria de sus procesos ahora, en GiB.
    pub memoria_gib: f64,
    /// Lo más que ha llegado a pedir.
    pub pico_gib: f64,
    /// Cómo acabó, si ya no está.
    pub salida: Option<Salida>,
    /// Lo que llevaba al empezar el día.
    pub diario: Diario,
}

impl Pulso {
    /// Lo gastado en total.
    #[must_use]
    pub fn gasto(&self, ahora: u64) -> Gasto {
        Gasto {
            segundos: self.trabajado_s(ahora),
            peticiones: self.peticiones,
            tokens: self.escritos,
        }
    }

    /// Dónde se guarda el de la copia que vive en `copia`.
    #[must_use]
    pub fn archivo(copia: &Path) -> PathBuf {
        copia.join("pulso.json")
    }

    /// El de una copia; `None` si nunca se ha abierto nada en ella o no se entiende.
    #[must_use]
    pub fn leer(copia: &Path) -> Option<Self> {
        serde_json::from_value(util::leer_json(&Self::archivo(copia))?).ok()
    }

    /// Lo guarda.
    ///
    /// # Errors
    ///
    /// `Io` si no se puede escribir junto a la copia.
    pub fn escribir(&self, copia: &Path) -> Result<(), Error> {
        let datos = serde_json::to_value(self)
            .map_err(|causa| Error::io("escribir el pulso", causa.into()))?;
        util::guardar_json(&Self::archivo(copia), &datos, None)
    }

    /// ¿Sigue vivo su cuidador?
    #[must_use]
    pub fn vive(&self) -> bool {
        self.salida.is_none()
            && self.pid != 0
            && marca(self.pid).is_some_and(|nacio| nacio == self.nacio)
    }

    /// Lo que lleva abierto en total. Si el cuidador murió sin decirlo, hasta lo último que se sabe que hizo.
    #[must_use]
    pub fn trabajado_s(&self, ahora: u64) -> u64 {
        let hasta = match self.salida {
            Some(salida) => salida.cuando,
            None if self.vive() => ahora,
            None => self.ultima_actividad,
        };
        self.antes_s + hasta.saturating_sub(self.abierto)
    }
}

/// La marca de inicio de un proceso, que lo distingue de otro con el mismo PID.
#[must_use]
pub fn marca(pid: u32) -> Option<u64> {
    memoria_sistema::inicio(i64::from(pid)).ok().flatten()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn lo_de_hoy_empieza_de_cero_cada_dia() {
        let gasto = |n| Gasto {
            segundos: n,
            peticiones: n,
            tokens: n * 10,
        };
        let mut diario = Diario::default();
        assert_eq!(diario.de(gasto(5), "2026-12-25"), Gasto::default());
        diario.abrir(gasto(0), "2026-12-25");
        diario.abrir(gasto(3), "2026-12-25");
        assert_eq!(diario.de(gasto(5), "2026-12-25"), gasto(5));
        assert_eq!(
            diario.de(gasto(5), "2026-12-26"),
            Gasto::default(),
            "aún nada"
        );
        diario.abrir(gasto(5), "2026-12-26");
        assert_eq!(diario.de(gasto(9), "2026-12-26"), gasto(4));
    }

    #[test]
    fn un_pid_reutilizado_no_pasa_por_el_cuidador() {
        let pid = std::process::id();
        let nacio = marca(pid).expect("este proceso existe");
        let mio = Pulso {
            pid,
            nacio,
            ..Pulso::default()
        };
        assert!(mio.vive());
        let otro = Pulso {
            nacio: nacio + 1,
            ..mio
        };
        assert!(!otro.vive(), "es otro proceso con el mismo número");
        let mio = Pulso {
            pid,
            nacio,
            ..Pulso::default()
        };
        let acabado = Pulso {
            salida: Some(Salida {
                codigo: 0,
                cuando: 9,
            }),
            ..mio
        };
        assert!(!acabado.vive());
    }
}
