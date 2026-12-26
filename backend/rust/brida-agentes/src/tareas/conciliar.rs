//! Una vuelta: con lo que se ve, cómo queda cada tarea y qué hay que hacer. Es una función sin efectos.

use std::collections::BTreeMap;

use serde::Deserialize;

use super::{Accion, Ayuda, Causa, Tarea, cola, vida};
use crate::canal::{Canal, Pregunta};
use crate::fallo::Fallo;
use crate::pulso::Pulso;
use crate::senales::{EnQue, Senales};

/// Lo que dice de sí mismo un programa en el terminal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Senal {
    Libre,
    Trabajando,
    Terminado,
    Error,
    EsperaPermiso,
    EsperaPregunta,
    EsperaCuenta,
    /// La cuenta no da para más.
    #[serde(skip)]
    SinCupo,
    /// Abierto, y sin decir nada todavía.
    #[serde(skip)]
    Callado,
    /// La persona le ha cortado en su terminal.
    #[serde(skip)]
    Interrumpido,
}

/// Lo que tarda como mucho en decir algo un programa que no está preguntando nada.
const CALLADO_S: u64 = 10;
/// Lo que se espera antes de dar por caído su servicio: él mismo vuelve a probar unas cuantas veces.
const FALLA_S: u64 = 90;

impl Senal {
    /// Lo que cuentan los avisos de un programa que usa la cuenta de la persona.
    fn de(senales: &Senales, ahora: u64) -> Option<Self> {
        let lleva = ahora.saturating_sub(senales.desde);
        Some(match senales.en {
            EnQue::Abriendo if lleva < CALLADO_S => return None,
            EnQue::Abriendo => Self::Callado,
            EnQue::Libre => Self::Libre,
            EnQue::Trabajando => Self::Trabajando,
            EnQue::Error if lleva < FALLA_S => Self::Trabajando,
            EnQue::Error => Self::Error,
            EnQue::Terminado => Self::Terminado,
            EnQue::Interrumpido => Self::Interrumpido,
            EnQue::EsperaPermiso => Self::EsperaPermiso,
            EnQue::EsperaPregunta => Self::EsperaPregunta,
            EnQue::EsperaCuenta => Self::EsperaCuenta,
            EnQue::SinCupo => Self::SinCupo,
        })
    }
}

/// Lo que ve la app de la sesión de una tarea.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub(crate) struct Sesion {
    #[serde(default)]
    pub(crate) viva: bool,
    #[serde(default)]
    pub(crate) senal: Option<Senal>,
}

/// Lo que se sabe de la copia de una tarea.
#[derive(Debug, Clone, Default)]
pub(crate) struct Copia {
    pub(crate) existe: bool,
    pub(crate) pulso: Option<Pulso>,
    /// Hay una pregunta de internet esperando a la persona.
    pub(crate) pregunta: bool,
    /// Lo que ha dicho su agente.
    pub(crate) canal: Canal,
    /// Hay alguien haciendo un paso de su repaso.
    pub(crate) repasando: bool,
    /// Lo que cuenta su programa por sus avisos, si no es OMP.
    pub(crate) senales: Option<Senales>,
}

/// Lo que se ve en una vuelta.
#[derive(Debug, Clone, Default)]
pub(crate) struct Visto {
    /// Por tarea.
    pub(crate) sesiones: BTreeMap<String, Sesion>,
    /// La app ha podido mirar qué sesiones siguen vivas: la que no salga, no está.
    pub(crate) se_sabe: bool,
    /// Se pueden empezar tareas: Brida está abierta.
    pub(crate) empezar: bool,
    /// Por identificador de copia.
    pub(crate) copias: BTreeMap<String, Copia>,
    /// La presión de memoria de macOS: 1 normal, 2 aviso, 4 crítica.
    pub(crate) presion: u64,
    /// La memoria que queda en el Mac, en GiB.
    pub(crate) libres_gib: f64,
    /// Lo más que han pedido los procesos de cada carpeta, en GiB.
    pub(crate) picos: BTreeMap<String, f64>,
    pub(crate) ahora: u64,
    /// Desde cuándo se miran sin parar. Lo anterior, con Brida cerrada o el Mac dormido, no cuenta para ningún plazo.
    pub(crate) seguido_desde: u64,
    /// En qué idioma se deja dicho lo que no ha podido ser.
    pub(crate) idioma: &'static str,
}

impl Visto {
    /// Lo que ha pasado desde `cuando`, sin lo que Brida ha estado cerrada.
    pub(crate) fn lleva(&self, cuando: u64) -> u64 {
        self.ahora.saturating_sub(cuando.max(self.seguido_desde))
    }

    /// La frase de `clave` en el idioma de la persona.
    pub(crate) fn dice(&self, clave: &'static str) -> String {
        Fallo::nuevo(clave).mensaje(self.idioma)
    }

    /// Algo que se le hacía a su copia y no llega a acabar.
    pub(crate) fn no_acaba(&self, clave: &'static str) -> Causa {
        Causa::Copia {
            fallo: clave.to_owned(),
            frase: self.dice(clave),
        }
    }

    pub(crate) fn copia(&self, tarea: &Tarea) -> Option<&Copia> {
        self.copias.get(&tarea.copia)
    }

    /// Lo que dice de sí mismo su programa: en el terminal si es OMP, y por sus avisos si no.
    pub(crate) fn senal(&self, tarea: &Tarea) -> Option<Senal> {
        if !tarea.programa.es_de_cuenta() {
            return self.sesiones.get(&tarea.id)?.senal;
        }
        let copia = self.copia(tarea)?;
        let senales = copia.senales.as_ref();
        let senal = senales
            .filter(|s| s.programa == tarea.programa)
            .and_then(|s| Senal::de(s, self.ahora));
        // Si sus avisos no llegan, lo que dice por el canal basta para saber que ha acabado.
        let dicho = copia.canal.veces > tarea.hablado.veces && copia.canal.acabo_despues;
        if matches!(senal, None | Some(Senal::Callado)) && dicho {
            return Some(Senal::Terminado);
        }
        senal
    }

    pub(crate) fn pulso(&self, tarea: &Tarea) -> Option<&Pulso> {
        self.copia(tarea)?.pulso.as_ref()
    }

    /// El de quien está probando o leyendo lo suyo en una copia de usar y tirar.
    pub(crate) fn pulso_del_repaso(&self, tarea: &Tarea) -> Option<&Pulso> {
        self.copias
            .get(tarea.repaso.copia.as_ref()?)?
            .pulso
            .as_ref()
    }

    /// Las preguntas de su agente que nadie ha contestado.
    pub(crate) fn preguntas(&self, tarea: &Tarea) -> &[Pregunta] {
        let todas = self.copia(tarea).map_or(&[][..], |c| &c.canal.preguntas);
        let ya = todas.partition_point(|p| p.id <= tarea.hablado.contestadas);
        &todas[ya..]
    }

    /// ¿Sigue vivo su programa? `None` si no se puede saber.
    pub(crate) fn viva(&self, tarea: &Tarea) -> Option<bool> {
        if self.sesiones.get(&tarea.id).is_some_and(|s| s.viva)
            || self.pulso(tarea).is_some_and(Pulso::vive)
        {
            return Some(true);
        }
        let acabo = self.pulso(tarea).is_some_and(|p| p.salida.is_some());
        (self.se_sabe || acabo).then_some(false)
    }
}

/// Pone al día las tareas y dice qué hay que hacer. Repetirla sin que nada cambie contesta lo mismo.
pub(crate) fn conciliar(tareas: &mut [Tarea], visto: &Visto, ayuda: &dyn Ayuda) -> Vec<Accion> {
    let mut acciones = Vec::new();
    for tarea in tareas.iter_mut() {
        acciones.extend(vida::seguir(tarea, visto));
    }
    acciones.extend(cola::repartir(tareas, visto, ayuda));
    acciones
}
