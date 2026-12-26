//! El archivo de las tareas y lo que se mira en el disco para ponerlas al día.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use brida_nucleo::{Cerrojo, RutasBrida, memoria_sistema, util};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::conciliar::{Copia, Sesion, Visto};
use super::recado::Conversacion;
use super::{Causa, Fase, Motivo, Paso, Recado, Tarea};
use crate::almacen::{Lugar, lugar, lugar_de_repaso};
use crate::canal::Canal;
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::programa::Programa;
use crate::pulso::Pulso;
use crate::senales::Senales;

/// La versión del archivo.
const VERSION: u32 = 1;

/// Lo tiene tomado quien está haciendo un paso del repaso de una copia.
pub(super) const REPASANDO: &str = "repaso.lock";

/// Las vueltas de la app van cada pocos segundos. Si pasa más que esto entre dos, Brida ha estado cerrada o el Mac, dormido.
const HUECO_S: u64 = 60;

/// Todo lo que se recuerda de las tareas.
#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
pub(super) struct Libro {
    version: u32,
    pub(super) tareas: Vec<Tarea>,
    /// Lo más que han pedido los procesos de cada carpeta, en GiB.
    #[serde(default)]
    pub(super) picos: BTreeMap<String, f64>,
    /// La última vuelta y desde cuándo se dan sin parar.
    #[serde(default)]
    ultima_vuelta: u64,
    #[serde(default)]
    seguido_desde: u64,
    /// Lo que la persona ha dicho de cada carpeta.
    #[serde(default)]
    pub(super) carpetas: BTreeMap<String, DeCarpeta>,
    /// Los programas que pueden empezar y seguir solos con la cuenta de la persona, y desde cuándo lo permite.
    #[serde(default)]
    consentidos: BTreeMap<Programa, u64>,
}

/// Lo que vale para todas las tareas de una carpeta.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct DeCarpeta {
    /// La orden que pasa sus pruebas, si la ha escrito la persona.
    pub(super) pruebas: Option<String>,
    /// Si sus tareas se repasan al acabar. Sin decirlo, sí.
    pub(super) con_repaso: Option<bool>,
}

/// El libro abierto para cambiarlo: nadie más lo toca mientras tanto.
#[derive(Debug)]
pub(super) struct Abierto {
    archivo: PathBuf,
    pub(super) libro: Libro,
    _cerrojo: Cerrojo,
}

fn archivo(rutas: &RutasBrida) -> PathBuf {
    Path::new(&rutas.estado("agentes")).join("tareas.json")
}

impl Libro {
    /// Lo guardado; vacío si aún no hay nada. Uno que no se entiende no se pisa: es un fallo.
    pub(super) fn leer(rutas: &RutasBrida) -> Hecho<Self> {
        let archivo = archivo(rutas);
        if !archivo.exists() {
            return Ok(Self::default());
        }
        let datos = util::leer_json(&archivo)
            .ok_or_else(|| Fallo::nuevo("tareas_ilegibles").en(&archivo))?;
        let libro: Self = serde_json::from_value(datos)
            .map_err(|_| Fallo::nuevo("tareas_ilegibles").en(&archivo))?;
        if libro.version > VERSION {
            return Err(Fallo::nuevo("tareas_de_otra_version"));
        }
        Ok(libro)
    }

    /// Apunta una vuelta y dice desde cuándo se dan sin parar.
    pub(super) fn dar_vuelta(&mut self, ahora: u64) -> u64 {
        // También si el reloj se ha puesto en hora hacia atrás.
        if ahora.abs_diff(self.ultima_vuelta) > HUECO_S {
            self.seguido_desde = ahora;
        }
        self.ultima_vuelta = ahora;
        self.seguido_desde
    }

    /// Los que pueden trabajar solos con la cuenta de la persona.
    pub(super) fn consentido(&self, programa: Programa) -> Option<u64> {
        self.consentidos.get(&programa).copied()
    }

    /// La persona da permiso, o lo quita. Quitarlo no corta lo que está en marcha: acaba su turno y no empieza otro.
    pub(super) fn consentir(&mut self, programa: Programa, desde: Option<u64>) {
        match desde {
            Some(desde) => _ = self.consentidos.entry(programa).or_insert(desde),
            None => _ = self.consentidos.remove(&programa),
        }
        for tarea in &mut self.tareas {
            tarea.consentida = self.consentidos.contains_key(&tarea.programa);
        }
    }

    pub(super) fn tarea(&self, id: &str) -> Hecho<&Tarea> {
        self.tareas
            .iter()
            .find(|t| t.id == id)
            .ok_or_else(|| Fallo::nuevo("no_hay_tarea").con("id", id))
    }

    pub(super) fn tarea_mut(&mut self, id: &str) -> Hecho<&mut Tarea> {
        self.tareas
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or_else(|| Fallo::nuevo("no_hay_tarea").con("id", id))
    }
}

impl Abierto {
    pub(super) fn tomar(rutas: &RutasBrida) -> Hecho<Self> {
        let archivo = archivo(rutas);
        if let Some(carpeta) = archivo.parent() {
            std::fs::create_dir_all(carpeta).en_disco("al abrir las tareas", carpeta)?;
        }
        let cerrojo = Cerrojo::tomar(&archivo.with_extension("lock"))?;
        Ok(Self {
            libro: Libro::leer(rutas)?,
            archivo,
            _cerrojo: cerrojo,
        })
    }

    pub(super) fn guardar(&mut self) -> Hecho<()> {
        self.libro.version = VERSION;
        let datos = serde_json::to_value(&self.libro)
            .map_err(|causa| Fallo::interno("al guardar las tareas", causa))?;
        Ok(util::guardar_json(&self.archivo, &datos, None)?)
    }
}

/// Lo que se ve en el disco y en el Mac, junto a lo que cuenta la app. Aprende de paso lo que pide cada proyecto.
pub(super) fn mirar(
    rutas: &RutasBrida,
    libro: &mut Libro,
    sesiones: BTreeMap<String, Sesion>,
    ahora: u64,
) -> Visto {
    let mut copias = BTreeMap::new();
    for tarea in &libro.tareas {
        if tarea.fase.acabada() {
            continue;
        }
        let Ok(lugar) = lugar(rutas, &tarea.copia) else {
            continue;
        };
        let pulso = Pulso::leer(&lugar.copia);
        if let Some(pico) = pulso.as_ref().map(|p| p.pico_gib) {
            let suyo = libro.picos.entry(tarea.carpeta.clone()).or_default();
            *suyo = suyo.max(pico);
        }
        copias.insert(
            tarea.copia.clone(),
            Copia {
                existe: true,
                pulso,
                pregunta: pregunta(&lugar),
                canal: Canal::leer(&lugar.copia),
                repasando: Cerrojo::intentar(&lugar.copia.join(REPASANDO)).is_err(),
                senales: (tarea.programa.es_de_cuenta())
                    .then(|| Senales::leer(&lugar.copia))
                    .flatten(),
            },
        );
        // Lo que gastan las pruebas cuenta como lo que gasta el agente al compilar.
        if let Some(id) = &tarea.repaso.copia
            && let Ok(aparte) = lugar_de_repaso(rutas, id)
        {
            let pulso = Pulso::leer(&aparte.copia);
            if let Some(pico) = pulso.as_ref().map(|p| p.pico_gib) {
                let suyo = libro.picos.entry(tarea.carpeta.clone()).or_default();
                *suyo = suyo.max(pico);
            }
            let copia = Copia {
                existe: true,
                pulso,
                ..Copia::default()
            };
            copias.insert(id.clone(), copia);
        }
    }
    Visto {
        sesiones,
        se_sabe: false,
        empezar: false,
        copias,
        presion: memoria_sistema::presion_memoria(rutas).unwrap_or(1),
        libres_gib: libres_gib(),
        picos: libro.picos.clone(),
        ahora,
        seguido_desde: libro.seguido_desde,
        idioma: "",
    }
}

/// ¿Espera la persona contestar a una salida a internet?
fn pregunta(lugar: &Lugar) -> bool {
    util::leer_json(&lugar.copia.join("internet.json"))
        .and_then(|datos| Some(datos.get("preguntas")?.as_array()?.clone()))
        .is_some_and(|preguntas| preguntas.iter().any(|p| p["estado"] == "esperando"))
}

#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "los gigas de un Mac caben exactos"
)]
fn libres_gib() -> f64 {
    let total = memoria_sistema::ram_total_gib() as f64;
    memoria_sistema::memoria_usada_gib().map_or(0.0, |usada| (total - usada).max(0.0))
}

/// Lo que hace falta para abrir el programa de una tarea.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PorAbrir {
    /// Su copia.
    pub copia: String,
    /// Quién la hace.
    pub programa: Programa,
    /// El modelo con el que trabaja. Vacío si usa la cuenta de la persona.
    pub modelo: String,
    /// El identificador con el que sigue su conversación un programa que se lo pone él mismo.
    pub conversacion: Option<String>,
    /// Lo que pidió la persona, mientras no haya una conversación guardada. Después se retoma esa.
    pub encargo: Option<String>,
    /// Lo que hay que decirle además.
    pub recados: Vec<Recado>,
    /// La persona quiere que lea las instrucciones que tiene escritas para OMP.
    pub con_instrucciones: bool,
}

/// Apunta que se va a abrir el programa de una tarea y dice con qué.
///
/// # Errors
///
/// `no_le_toca` si no es su turno: la cola decide cuándo.
pub fn por_abrir(rutas: &RutasBrida, id: &str) -> Result<PorAbrir, Fallo> {
    let mut abierto = Abierto::tomar(rutas)?;
    let tarea = abierto.libro.tarea_mut(id)?;
    let toca = Fase::Preparando {
        paso: Paso::Programa,
    };
    if tarea.fase != toca {
        return Err(Fallo::nuevo("no_le_toca"));
    }
    let sitio = lugar(rutas, &tarea.copia).ok();
    let pulso = sitio.as_ref().and_then(|s| Pulso::leer(&s.copia));
    let peticiones = pulso.map_or(0, |p| p.peticiones);
    let senales = sitio.as_ref().and_then(|s| Senales::leer(&s.copia));
    let suya = senales.as_ref().and_then(|s| s.guardada(tarea.programa));
    let suya = suya.map(str::to_owned);
    let (peticiones, conversacion) = if !tarea.programa.es_de_cuenta() {
        let guardada = sitio.as_ref().map(|s| conversacion(s, id));
        (peticiones, guardada.unwrap_or(Conversacion::SinGuardar))
    } else if suya.is_some() {
        let turnos = senales.map_or(0, |s| s.turnos);
        (turnos, Conversacion::Guardada)
    } else {
        (0, Conversacion::SinGuardar)
    };
    let canal = sitio.map_or_default(|s| Canal::leer(&s.copia));
    // Lo que dijo de haber acabado era de antes de esto.
    tarea.hablado.veces = canal.veces;
    let recibidos = tarea.mensajes.iter().filter(|m| !m.suyo).count();
    let leidos = usize::try_from(canal.leidos).unwrap_or(usize::MAX);
    tarea.recados.sin_los_leidos(leidos, recibidos);
    tarea.ha_trabajado = false;
    let pedido = PorAbrir {
        copia: tarea.copia.clone(),
        programa: tarea.programa,
        modelo: tarea.modelo.clone(),
        conversacion: suya,
        // Que el modelo lo recibiera no basta: OMP no guarda la conversación hasta la primera respuesta, y si se corta antes
        // empieza otra sin nada de lo dicho.
        encargo: (conversacion == Conversacion::SinGuardar).then(|| tarea.encargo.clone()),
        recados: tarea.recados.dar(peticiones, conversacion),
        con_instrucciones: tarea.con_instrucciones,
    };
    abierto.guardar()?;
    Ok(pedido)
}

/// ¿Tiene OMP guardada la conversación de esta tarea? La guarda en `sessions/<carpeta>/<hora>_<tarea>.jsonl`. Esa casa es del agente:
/// aquí solo se miran nombres, y no se sigue ningún enlace.
fn conversacion(sitio: &Lugar, id: &str) -> Conversacion {
    fn mirar(carpeta: &Path, fin: &str, hondo: u8) -> bool {
        let entradas = std::fs::read_dir(carpeta).into_iter().flatten().flatten();
        entradas.take(10_000).any(|e| match e.file_type() {
            Ok(tipo) if tipo.is_dir() => hondo > 0 && mirar(&e.path(), fin, hondo - 1),
            Ok(tipo) if tipo.is_file() => {
                e.file_name().to_string_lossy().ends_with(fin)
                    && e.metadata().is_ok_and(|m| m.len() > 0)
            }
            _ => false,
        })
    }
    let sesiones = sitio.casa.join(".omp/agent/sessions");
    let normal = std::fs::symlink_metadata(&sesiones).is_ok_and(|m| m.is_dir());
    if normal && mirar(&sesiones, &format!("_{id}.jsonl"), 1) {
        Conversacion::Guardada
    } else {
        Conversacion::SinGuardar
    }
}

/// Qué hacer con una tarea que no se ha podido abrir.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum SinAbrir {
    /// Puede ser cosa del momento: la primera vez vuelve a la cola.
    Insistir,
    /// Probar otra vez no lo arregla: se para y se dice.
    Parar,
}

/// Apunta que el programa de una tarea no se ha podido abrir y por qué, para que se vea en ella.
///
/// # Errors
///
/// Si no se puede guardar.
pub fn no_se_abre(rutas: &RutasBrida, id: &str, frase: String, que: SinAbrir) -> Result<(), Fallo> {
    let mut abierto = Abierto::tomar(rutas)?;
    let tarea = abierto.libro.tarea_mut(id)?;
    // Si entretanto la persona la ha parado o la ha descartado, manda eso.
    if !matches!(tarea.fase, Fase::Preparando { .. }) {
        return Ok(());
    }
    let queda = if que == SinAbrir::Insistir && !tarea.reintentos.programa {
        tarea.reintentos.programa = true;
        let motivo = Motivo::Turno;
        Fase::EnEspera { motivo }
    } else {
        let causa = Causa::NoAbre { frase: Some(frase) };
        Fase::Parada { causa }
    };
    tarea.pasar(queda, super::ordenes::ahora());
    abierto.guardar()
}

/// Un texto JSON con sus claves, para leerlo por partes.
pub(super) fn objeto(texto: &str) -> Hecho<Value> {
    serde_json::from_str(texto).map_err(|_| Fallo::nuevo("entrada"))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn lo_que_ha_estado_dormido_el_mac_no_cuenta_para_los_plazos() {
        let mut libro = Libro::default();
        assert_eq!(libro.dar_vuelta(1_000), 1_000);
        assert_eq!(libro.dar_vuelta(1_005), 1_000);
        assert_eq!(libro.dar_vuelta(30_000), 30_000);
        assert_eq!(libro.dar_vuelta(30_059), 30_000);
        assert_eq!(libro.dar_vuelta(20_000), 20_000, "el reloj se pone en hora");
    }
}
