//! Lo que se comprueba cuando el agente dice que ha acabado: sus pruebas, y otro modelo que lee los cambios.
//!
//! Aquí está en qué punto va y qué se decide con lo que salga. Lo que se ejecuta está en `brida-recinto`.

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::conciliar::Visto;
use super::recado::Recado;
use super::vida::pasada_de_tope;
use super::{Causa, Fase, Motivo, Tarea};
use crate::fallo::Fallo;
use crate::pulso::{Diario, Gasto};

/// Las veces que lo que está mal vuelve solo al agente. Después decide la persona: un modelo que siempre pone pegas no acaba nunca.
pub(crate) const TOPE_VUELTAS: u32 = 2;
/// Las veces que se empieza un mismo paso. Si a la tercera no ha acabado, se da por imposible.
pub(crate) const TOPE_INTENTOS: u32 = 3;

/// En qué va el repaso.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
pub(crate) enum PasoRepaso {
    /// Espera sitio para pasar las pruebas.
    PorProbar {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        motivo: Option<Motivo>,
    },
    Probando,
    /// Espera sitio en un modelo.
    PorLeer {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        motivo: Option<Motivo>,
    },
    Leyendo(Quien),
}

/// Quién lee los cambios.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::exhaustive_structs,
    reason = "son un modelo y si es el que hizo la tarea; lo construye quien repasa"
)]
pub struct Quien {
    /// El modelo.
    pub modelo: String,
    /// Es el que hizo la tarea, en otra conversación.
    pub mismo: bool,
}

/// Cómo han ido las pruebas.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
#[non_exhaustive]
pub enum EstadoPruebas {
    /// Bien.
    Pasan,
    /// Bien, pero la tarea ha cambiado con qué se prueba, o no se puede saber si lo ha hecho. `frase` dice cuál de las dos.
    PasanCambiadas,
    /// Fallan, y sin los cambios de la tarea no fallaban.
    Fallan,
    /// También fallan sin los cambios.
    YaFallaban,
    /// Aquí no se pueden pasar, y se dice por qué.
    NoSePueden,
    /// No han acabado a tiempo.
    Tardan,
    /// El proyecto no tiene.
    SinPruebas,
}

/// De dónde sale la orden de pruebas.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
#[non_exhaustive]
pub enum DeQuien {
    /// Del proyecto como estaba al empezar.
    Proyecto,
    /// La escribió la persona.
    Persona,
    /// No había ninguna y la ha puesto la tarea.
    Tarea,
}

/// Lo que han dado las pruebas.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[non_exhaustive]
pub struct Pruebas {
    /// Cómo han ido.
    pub estado: EstadoPruebas,
    /// Lo que se ha ejecutado.
    #[serde(default)]
    pub orden: Option<String>,
    /// De dónde ha salido esa orden.
    #[serde(default)]
    pub de: Option<DeQuien>,
    /// La tarea ha cambiado cómo se pasan, y lo que cuentan `estado` y las cifras es como se pasaban antes.
    #[serde(default)]
    pub cambiada: bool,
    /// Los archivos de las pruebas que ha cambiado la tarea.
    #[serde(default)]
    pub cambiadas: Vec<String>,
    /// Cómo van tal como las deja la tarea, si se han pasado de las dos maneras.
    #[serde(default)]
    pub con_las_suyas: Option<Pasada>,
    /// Cuántas van bien y cuántas hay, si se puede leer.
    #[serde(default)]
    pub bien: Option<u64>,
    /// Las que hay en total.
    #[serde(default)]
    pub total: Option<u64>,
    /// Lo último que escribieron.
    #[serde(default)]
    pub salida: Option<String>,
    /// Por qué no se han podido pasar, o qué hay que saber de ellas.
    #[serde(default)]
    pub frase: Option<String>,
    /// Se han empezado y no han llegado a acabar: no se sabe cómo van.
    #[serde(default)]
    pub a_medias: bool,
}

/// Lo que da pasar unas pruebas una vez.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::exhaustive_structs,
    reason = "es lo que ha salido de una orden; lo construye quien la pasa"
)]
pub struct Pasada {
    /// Cómo han ido.
    pub estado: EstadoPruebas,
    /// Cuántas van bien.
    #[serde(default)]
    pub bien: Option<u64>,
    /// Las que hay en total.
    #[serde(default)]
    pub total: Option<u64>,
}

impl Pruebas {
    /// Unas que solo tienen su estado.
    #[must_use]
    pub fn nuevas(estado: EstadoPruebas) -> Self {
        Self {
            estado,
            orden: None,
            de: None,
            cambiada: false,
            cambiadas: Vec::new(),
            con_las_suyas: None,
            bien: None,
            total: None,
            salida: None,
            frase: None,
            a_medias: false,
        }
    }

    /// Unas que no han llegado a acabar, y por qué.
    pub(crate) fn a_medias(frase: String) -> Self {
        Self {
            frase: Some(frase),
            a_medias: true,
            ..Self::nuevas(EstadoPruebas::NoSePueden)
        }
    }
}

/// Lo importante que es una pega.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
#[non_exhaustive]
pub enum Gravedad {
    /// No hace lo que se pidió, rompe algo o pierde datos.
    Grave,
    /// Se puede mejorar.
    Leve,
}

/// Algo que está mal, con su sitio.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pega {
    /// El archivo, desde la raíz de la copia.
    pub archivo: String,
    /// La línea.
    pub linea: u32,
    /// Qué pasa.
    pub que: String,
    /// Lo importante que es.
    pub gravedad: Gravedad,
}

/// Lo que dice quien ha leído los cambios.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[non_exhaustive]
pub struct Lectura {
    /// Quién es.
    #[serde(flatten)]
    pub quien: Quien,
    /// Lo que opina en general. `None` si no ha llegado a contestar.
    #[serde(default)]
    pub resumen: Option<String>,
    /// Lo que está mal.
    #[serde(default)]
    pub pegas: Vec<Pega>,
    /// Por qué no se ha podido.
    #[serde(default)]
    pub frase: Option<String>,
}

impl Lectura {
    /// Una que ha contestado.
    #[must_use]
    pub fn hecha(quien: Quien, resumen: String, pegas: Vec<Pega>) -> Self {
        Self {
            quien,
            resumen: Some(resumen),
            pegas,
            frase: None,
        }
    }

    /// Una que no ha podido ser, y por qué.
    #[must_use]
    pub fn imposible(quien: Quien, frase: String) -> Self {
        Self {
            quien,
            resumen: None,
            pegas: Vec::new(),
            frase: Some(frase),
        }
    }
}

/// El repaso de una tarea.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Repaso {
    /// Se repasa al acabar.
    pub(crate) quiere: bool,
    /// El modelo que ha elegido la persona para eso.
    #[serde(default)]
    pub(crate) con: Option<String>,
    /// Las veces que ha vuelto solo al agente desde que la persona dijo algo.
    #[serde(default)]
    pub(crate) vueltas: u32,
    /// Las veces que se ha empezado el paso en el que está.
    #[serde(default)]
    pub(crate) intentos: u32,
    /// La copia de usar y tirar del paso en marcha.
    #[serde(default)]
    pub(crate) copia: Option<String>,
    /// El guardado que se repasa.
    #[serde(default)]
    pub(crate) guardado: Option<u32>,
    #[serde(default)]
    pub(crate) pruebas: Option<Pruebas>,
    #[serde(default)]
    pub(crate) lectura: Option<Lectura>,
    /// Ha acabado sin que nadie la guardara, porque no se repasa o no ha habido sitio, y falta eso.
    #[serde(default)]
    pub(crate) por_guardar: bool,
    /// Lo que han gastado en total las pruebas y quien lee.
    #[serde(default)]
    pub(crate) gastado: Gasto,
    #[serde(default)]
    pub(crate) diario: Diario,
}

impl Default for Repaso {
    fn default() -> Self {
        Self {
            quiere: true,
            con: None,
            vueltas: 0,
            intentos: 0,
            copia: None,
            guardado: None,
            pruebas: None,
            lectura: None,
            por_guardar: false,
            gastado: Gasto::default(),
            diario: Diario::default(),
        }
    }
}

impl Repaso {
    /// Lo que se sabía era de antes de los últimos cambios.
    pub(crate) fn olvidar(&mut self) {
        self.guardado = None;
        self.pruebas = None;
        self.lectura = None;
        self.copia = None;
    }

    fn graves(&self) -> impl Iterator<Item = &Pega> {
        self.lectura
            .iter()
            .flat_map(|l| &l.pegas)
            .filter(|p| p.gravedad == Gravedad::Grave)
    }

    fn fallan(&self) -> Option<&Pruebas> {
        self.pruebas
            .as_ref()
            .filter(|p| p.estado == EstadoPruebas::Fallan)
    }

    /// Queda algo que impide darla por buena.
    pub(crate) fn mal(&self) -> bool {
        self.fallan().is_some() || self.graves().next().is_some()
    }

    /// Alguien lo ha comprobado y no hay nada que lo impida: o ha leído los cambios otro, o pasan las pruebas del proyecto, que son
    /// las de antes, y consta que hay alguna. Sin lectura, y sin que haya fallado, es que no había cambios que leer. Si las pruebas no
    /// han llegado a acabar, no vale.
    fn vale(&self) -> bool {
        let Some(pruebas) = self.pruebas.as_ref().filter(|p| !p.a_medias) else {
            return false;
        };
        let leida = self.lectura.as_ref().is_none_or(|l| l.resumen.is_some());
        let probada = match pruebas.estado {
            EstadoPruebas::Pasan => {
                leida || (pruebas.de == Some(DeQuien::Proyecto) && pruebas.bien.unwrap_or(0) > 0)
            }
            EstadoPruebas::PasanCambiadas
            | EstadoPruebas::SinPruebas
            | EstadoPruebas::YaFallaban
            | EstadoPruebas::NoSePueden => leida,
            EstadoPruebas::Fallan | EstadoPruebas::Tardan => false,
        };
        probada && !self.mal()
    }

    /// Hay algo que enseñar de lo que se ha comprobado.
    pub(super) fn dice_algo(&self) -> bool {
        self.pruebas.is_some() || self.lectura.is_some()
    }

    fn recado(&self) -> Recado {
        Recado::Repaso {
            pegas: self.graves().cloned().collect(),
            pruebas: self.fallan().cloned(),
        }
    }

    /// Lo que se enseña. Nada si aún no se ha mirado.
    pub(crate) fn json(&self, idioma: &str) -> Option<Value> {
        let guardado = self.guardado?;
        let lectura = self.lectura.as_ref().map(|l| {
            let mut vista = json!(l);
            // Se eligió otro y no ha podido ser.
            let elegido = self.con.as_ref().filter(|con| **con != l.quien.modelo);
            if let (Some(elegido), None) = (elegido, &l.frase) {
                let otro = Fallo::nuevo("repaso_con_otro").con("modelo", elegido.as_str());
                vista["frase"] = json!(otro.mensaje(idioma));
            }
            vista["estado"] = json!(if l.resumen.is_some() {
                "hecha"
            } else {
                "no_se_pudo"
            });
            vista
        });
        Some(json!({
            "guardado": guardado,
            "vueltas": self.vueltas,
            "tope": TOPE_VUELTAS,
            "pruebas": self.pruebas,
            "lectura": lectura,
        }))
    }
}

impl Tarea {
    /// El agente ha acabado: se repasa, si se quiere.
    pub(super) fn fase_al_acabar(&mut self) -> Fase {
        if !self.repaso.quiere {
            return self.lista_sin_repasar();
        }
        self.repaso.intentos = 0;
        Fase::Repasando {
            paso: PasoRepaso::PorProbar { motivo: None },
        }
    }

    /// Ha acabado y no queda nada pendiente de que lo mire nadie: otra puede seguir desde aquí.
    pub(super) fn buena(&self) -> bool {
        match self.fase {
            Fase::Lista { confirmada: true } => true,
            Fase::Lista { .. } if self.repaso.guardado.is_none() => {
                // La persona no quiso que se repasara: basta con que haya acabado y esté guardada.
                self.hablado.terminado.is_some() && !self.repaso.quiere && !self.repaso.por_guardar
            }
            Fase::Lista { .. } => self.hablado.terminado.is_some() && self.repaso.vale(),
            _ => false,
        }
    }

    /// Da por imposible el paso en el que está, con su frase, y se sigue con lo demás.
    pub(super) fn dejar_el_paso(&mut self, frase: &str, visto: &Visto) {
        let quien = match &self.fase {
            Fase::Repasando {
                paso: PasoRepaso::PorProbar { .. } | PasoRepaso::Probando,
            } => {
                return self.tras_las_pruebas(Pruebas::a_medias(frase.to_owned()), visto.ahora);
            }
            Fase::Repasando {
                paso: PasoRepaso::Leyendo(quien),
            } => quien.clone(),
            _ => {
                let modelo = self.repaso.con.clone();
                let modelo = modelo.unwrap_or_else(|| self.modelo.clone());
                Quien {
                    mismo: modelo == self.modelo,
                    modelo,
                }
            }
        };
        let pasado = pasada_de_tope(self, visto);
        let lectura = Lectura::imposible(quien, frase.to_owned());
        self.tras_la_lectura(Some(lectura), pasado.as_ref(), visto.ahora);
    }

    /// Ya se sabe cómo van las pruebas: ahora lo lee un modelo.
    pub(crate) fn tras_las_pruebas(&mut self, pruebas: Pruebas, ahora: u64) {
        self.repaso.pruebas = Some(pruebas);
        self.repaso.intentos = 0;
        self.repaso.copia = None;
        let paso = PasoRepaso::PorLeer { motivo: None };
        self.pasar(Fase::Repasando { paso }, ahora);
        // Lo que han tardado las pruebas no cuenta para lo que se espera a quien lea.
        self.desde = ahora;
    }

    /// Se acabó el repaso. Si algo está mal, vuelve al agente hasta dos veces, salvo que se haya `pasado` de lo que puede trabajar.
    pub(crate) fn tras_la_lectura(
        &mut self,
        lectura: Option<Lectura>,
        pasado: Option<&Causa>,
        ahora: u64,
    ) {
        self.repaso.lectura = lectura;
        self.repaso.copia = None;
        // Que lo arregle es otro turno: con la cuenta de la persona, si ella ha dicho que pueda seguir solo.
        let no_vuelve = pasado.is_some() || self.sin_permiso();
        if !self.repaso.mal() || self.repaso.vueltas >= TOPE_VUELTAS || no_vuelve {
            // Si ni siquiera se llegó a guardar, falta eso.
            self.repaso.por_guardar = self.repaso.guardado.is_none();
            self.repaso.intentos = 0;
            self.pasar(Fase::Lista { confirmada: false }, ahora);
            return;
        }
        // Se cuenta antes de que empiece: si se corta entre medias, no hay una vuelta de más.
        self.repaso.vueltas += 1;
        self.nuevo_desde = self.repaso.guardado;
        self.decir(self.repaso.recado(), ahora);
    }

    /// Vuelve a la cola con algo que decirle al agente.
    pub(super) fn decir(&mut self, recado: Recado, ahora: u64) {
        self.recados.poner(recado);
        self.hablado.preguntado = false;
        let motivo = Motivo::Turno;
        self.pasar(Fase::EnEspera { motivo }, ahora);
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// Lo que decide si otra tarea sigue sola desde aquí por la noche.
    #[test]
    fn unas_pruebas_sin_pasar_no_son_unas_pruebas_que_pasan() {
        let quien = || Quien {
            modelo: "qwen".to_owned(),
            mismo: false,
        };
        let leida = || Lectura::hecha(quien(), "Bien".to_owned(), Vec::new());
        let sin_leer = || Lectura::imposible(quien(), "No contesta".to_owned());
        let pasan = |de, bien| Pruebas {
            de: Some(de),
            bien,
            total: bien,
            ..Pruebas::nuevas(EstadoPruebas::Pasan)
        };
        let nuevas = Pruebas::nuevas;
        for (pruebas, lectura, vale) in [
            (pasan(DeQuien::Proyecto, Some(3)), sin_leer(), true),
            // Que acaben sin fallar no dice que haya ninguna.
            (pasan(DeQuien::Proyecto, None), sin_leer(), false),
            (pasan(DeQuien::Proyecto, Some(0)), sin_leer(), false),
            (pasan(DeQuien::Proyecto, None), leida(), true),
            // Las que se pone la propia tarea no la dan por buena.
            (pasan(DeQuien::Tarea, Some(3)), sin_leer(), false),
            (pasan(DeQuien::Persona, Some(3)), sin_leer(), false),
            (pasan(DeQuien::Tarea, Some(3)), leida(), true),
            (nuevas(EstadoPruebas::PasanCambiadas), sin_leer(), false),
            (nuevas(EstadoPruebas::PasanCambiadas), leida(), true),
            (nuevas(EstadoPruebas::YaFallaban), leida(), true),
            (nuevas(EstadoPruebas::YaFallaban), sin_leer(), false),
            (nuevas(EstadoPruebas::SinPruebas), leida(), true),
            (nuevas(EstadoPruebas::SinPruebas), sin_leer(), false),
            (nuevas(EstadoPruebas::NoSePueden), leida(), true),
            (nuevas(EstadoPruebas::NoSePueden), sin_leer(), false),
            (Pruebas::a_medias("Se corta".to_owned()), leida(), false),
            (nuevas(EstadoPruebas::Tardan), leida(), false),
            (nuevas(EstadoPruebas::Fallan), leida(), false),
        ] {
            let repaso = Repaso {
                pruebas: Some(pruebas),
                lectura: Some(lectura),
                ..Repaso::default()
            };
            assert_eq!(repaso.vale(), vale, "{repaso:?}");
        }
    }
}
