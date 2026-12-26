//! `ACTIVAS`: las peticiones de chat en curso de la instancia, con su modelo, su fase y sus
//! tiempos, nunca su texto. La app las lee con `GET /actividad` y puede cortar una con `POST
//! /abortar {"id": …}`; el bombeo lo ve tras su siguiente trozo y deja de reenviar.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::json_py;
use serde_json::{Map, Value, json};

/// Lo que se sabe de una petición en curso.
struct Activa {
    id: String,
    modelo: String,
    motor: Value,
    sesion: Option<String>,
    stream: bool,
    /// `time.time()` al empezar.
    inicio: f64,
    /// `prefill`, `generando` o `cancelando`.
    fase: &'static str,
    bytes_peticion: usize,
    trozos: u64,
    ttft_s: Option<f64>,
    abortar: bool,
    /// Cuántas peticiones del mismo modelo llegaron a coincidir con esta, contándola.
    simultaneas: usize,
}

/// Lo que se anota al dar de alta una petición.
pub(super) struct Alta<'a> {
    pub(super) id: &'a str,
    pub(super) modelo: &'a str,
    pub(super) motor: Value,
    /// La sesión de Trabajar que la manda ([`sesion_de`]).
    pub(super) sesion: Option<&'a str>,
    pub(super) stream: bool,
    pub(super) bytes_peticion: usize,
}

/// Una que todavía no ha llegado al motor: espera su turno o a que su modelo se encienda.
struct Espera {
    numero: u64,
    modelo: String,
    sesion: Option<String>,
    inicio: f64,
    /// Ya tiene su turno: lo que falta es el modelo.
    admitida: bool,
}

/// `ACTIVAS` y `ESPERAS` con sus cerrojos, en el orden de llegada.
#[derive(Default)]
pub(super) struct Activas {
    peticiones: Mutex<Vec<Activa>>,
    esperas: Mutex<Vec<Espera>>,
    siguiente: AtomicU64,
}

/// Una espera apuntada, hasta que se suelta.
pub(super) struct EnEspera<'a> {
    activas: &'a Activas,
    numero: u64,
}

impl EnEspera<'_> {
    pub(super) fn admitida(&self) {
        let mut esperas = self.activas.bloquear_esperas();
        if let Some(e) = esperas.iter_mut().find(|e| e.numero == self.numero) {
            e.admitida = true;
        }
    }
}

impl Drop for EnEspera<'_> {
    fn drop(&mut self) {
        self.activas
            .bloquear_esperas()
            .retain(|e| e.numero != self.numero);
    }
}

impl Activas {
    fn bloquear(&self) -> MutexGuard<'_, Vec<Activa>> {
        self.peticiones
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn bloquear_esperas(&self) -> MutexGuard<'_, Vec<Espera>> {
        self.esperas.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// `ESPERAS[…] = {…}`: apuntada mientras viva lo que devuelve.
    pub(super) fn esperar(&self, modelo: &str, sesion: Option<&str>) -> EnEspera<'_> {
        let numero = self.siguiente.fetch_add(1, Ordering::Relaxed);
        self.bloquear_esperas().push(Espera {
            numero,
            modelo: modelo.to_owned(),
            sesion: sesion.map(str::to_owned),
            inicio: ahora(),
            admitida: false,
        });
        EnEspera {
            activas: self,
            numero,
        }
    }

    /// `ACTIVAS[pid] = {…}`: la petición empieza en `prefill`.
    pub(super) fn alta(&self, alta: &Alta<'_>) {
        let mut activas = self.bloquear();
        let simultaneas = 1 + activas.iter().filter(|a| a.modelo == alta.modelo).count();
        for otra in activas.iter_mut().filter(|a| a.modelo == alta.modelo) {
            otra.simultaneas = otra.simultaneas.max(simultaneas);
        }
        activas.push(Activa {
            id: alta.id.to_owned(),
            modelo: alta.modelo.to_owned(),
            motor: alta.motor.clone(),
            sesion: alta.sesion.map(str::to_owned),
            stream: alta.stream,
            inicio: ahora(),
            fase: "prefill",
            bytes_peticion: alta.bytes_peticion,
            trozos: 0,
            ttft_s: None,
            abortar: false,
            simultaneas,
        });
    }

    /// Cuántas peticiones de su modelo coincidieron con `id`.
    pub(super) fn simultaneas(&self, id: &str) -> usize {
        self.bloquear()
            .iter()
            .find(|a| a.id == id)
            .map_or(1, |a| a.simultaneas)
    }

    /// `ACTIVAS.pop(pid, None)`.
    pub(super) fn baja(&self, id: &str) {
        self.bloquear().retain(|a| a.id != id);
    }

    /// El primer trozo con texto: la petición pasa a `generando` con su TTFT.
    pub(super) fn primer_texto(&self, id: &str, ttft_s: f64) {
        if let Some(a) = self.bloquear().iter_mut().find(|a| a.id == id) {
            a.fase = "generando";
            a.ttft_s = Some(json_py::redondear(ttft_s, 3));
        }
    }

    /// Un trozo reenviado; responde si la app pidió cortar la petición.
    pub(super) fn trozo(&self, id: &str) -> bool {
        self.bloquear()
            .iter_mut()
            .find(|a| a.id == id)
            .is_some_and(|a| {
                a.trozos += 1;
                a.abortar
            })
    }

    /// `abortar.is_set()`: si la app pidió cortar la petición `id`.
    pub(super) fn abortada(&self, id: &str) -> bool {
        self.bloquear().iter().any(|a| a.id == id && a.abortar)
    }

    /// `POST /abortar`: marca la petición `id`, si está en curso.
    pub(super) fn abortar(&self, id: &str) -> bool {
        self.bloquear()
            .iter_mut()
            .find(|a| a.id == id)
            .map(|a| {
                a.abortar = true;
                a.fase = "cancelando";
            })
            .is_some()
    }

    /// `actividad()`: las peticiones en curso, sin la marca de abortar y con lo transcurrido.
    pub(super) fn actividad(&self, instancia: &str) -> Value {
        let ahora = ahora();
        let peticiones: Vec<Value> = self
            .bloquear()
            .iter()
            .map(|a| {
                let mut datos = Map::new();
                datos.insert("id".into(), a.id.clone().into());
                datos.insert("modelo".into(), a.modelo.clone().into());
                datos.insert("motor".into(), a.motor.clone());
                datos.insert("instancia".into(), instancia.into());
                datos.insert("sesion".into(), a.sesion.clone().into());
                datos.insert("stream".into(), a.stream.into());
                datos.insert("inicio".into(), a.inicio.into());
                datos.insert("fase".into(), a.fase.into());
                datos.insert("bytes_peticion".into(), a.bytes_peticion.into());
                datos.insert("trozos".into(), a.trozos.into());
                datos.insert("ttft_s".into(), a.ttft_s.map_or(Value::Null, Value::from));
                let transcurrido = json_py::redondear(ahora - a.inicio, 1);
                datos.insert("transcurrido_s".into(), transcurrido.into());
                Value::Object(datos)
            })
            .collect();
        let esperas: Vec<Value> = self
            .bloquear_esperas()
            .iter()
            .map(|e| {
                json!({
                    "modelo": e.modelo,
                    "instancia": instancia,
                    "sesion": e.sesion,
                    "inicio": e.inicio,
                    "fase": if e.admitida { "encendiendo" } else { "turno" },
                    "transcurrido_s": json_py::redondear(ahora - e.inicio, 1),
                })
            })
            .collect();
        json!({"instancia": instancia, "peticiones": peticiones, "esperas": esperas})
    }
}

/// `sesion_de(peticion)`: la sesión de Trabajar que la manda. OMP la dice en `user`, el campo de
/// `OpenAI` para quien pide (`herramientas_omp.js`).
pub(super) fn sesion_de(datos: &Map<String, Value>) -> Option<String> {
    let sesion = datos.get("user")?.as_str()?.strip_prefix("brida-")?;
    let trozos: Vec<&str> = sesion.split('-').collect();
    let hexadecimal = |c: char| matches!(c, '0'..='9' | 'a'..='f');
    (trozos.iter().map(|t| t.len()).eq([8, 4, 4, 4, 12])
        && trozos.iter().all(|t| t.chars().all(hexadecimal)))
    .then(|| sesion.to_owned())
}

/// `time.time()`.
fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// `str(json.loads(cuerpo[:1024] or b"{}").get("id") or "")`, para buscarlo entre las peticiones:
/// `None` si no puede coincidir con ningún id (vacío, un decimal, una lista…). `Err` si el cuerpo
/// no es un objeto (el original lanza y no responde).
pub(super) fn id_de(datos: Option<&Value>) -> Result<Option<String>, ()> {
    let Some(datos) = datos else {
        return Ok(None);
    };
    let Value::Object(datos) = datos else {
        return Err(());
    };
    Ok(match datos.get("id") {
        Some(Value::String(id)) if !id.is_empty() => Some(id.clone()),
        Some(Value::Number(n)) if n.is_i64() || n.is_u64() => {
            Some(n.to_string()).filter(|id| id != "0")
        }
        _ => None,
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn una_peticion_pasa_por_sus_fases_y_se_aborta() {
        let activas = Activas::default();
        let alta = Alta {
            id: "abc",
            modelo: "m",
            motor: Value::Null,
            sesion: Some("s"),
            stream: true,
            bytes_peticion: 7,
        };
        activas.alta(&alta);
        assert!(!activas.abortar("otro"));
        assert!(!activas.trozo("abc"));
        activas.primer_texto("abc", 0.12345);
        assert!(!activas.abortada("abc"));
        assert!(activas.abortar("abc"));
        assert!(activas.abortada("abc"));
        assert!(activas.trozo("abc"));
        let datos = activas.actividad("mcode");
        let peticion = &datos["peticiones"][0];
        assert_eq!(peticion["fase"], "cancelando");
        assert_eq!(peticion["trozos"], 2);
        assert_eq!(peticion["ttft_s"], 0.123);
        assert_eq!(peticion["sesion"], "s");
        activas.baja("abc");
        assert_eq!(activas.actividad("mcode")["peticiones"], json!([]));
    }

    #[test]
    fn cada_peticion_recuerda_con_cuantas_de_su_modelo_coincidio() {
        let activas = Activas::default();
        let alta = |id, modelo| Alta {
            id,
            modelo,
            motor: Value::Null,
            sesion: None,
            stream: false,
            bytes_peticion: 0,
        };
        activas.alta(&alta("a", "m"));
        activas.alta(&alta("b", "m"));
        activas.alta(&alta("c", "otro"));
        activas.baja("b");
        activas.alta(&alta("d", "m"));
        let vistas = ["a", "c", "d", "nadie"].map(|id| activas.simultaneas(id));
        assert_eq!(vistas, [2, 1, 2, 1]);
        assert!(
            activas.actividad("mcode")["peticiones"][0]
                .get("simultaneas")
                .is_none()
        );
    }

    #[test]
    fn lo_que_aun_no_ha_llegado_al_motor_dice_a_que_espera() {
        let activas = Activas::default();
        let vista = |activas: &Activas| activas.actividad("omp")["esperas"].clone();
        let (una, otra) = (activas.esperar("m", Some("s")), activas.esperar("m", None));
        una.admitida();
        let lista = vista(&activas);
        assert_eq!(lista[0]["fase"], "encendiendo");
        assert_eq!(lista[0]["sesion"], "s");
        assert_eq!(lista[0]["instancia"], "omp");
        assert_eq!(lista[1]["fase"], "turno");
        assert_eq!(lista[1]["sesion"], Value::Null);
        drop(una);
        assert_eq!(vista(&activas).as_array().map(Vec::len), Some(1));
        drop(otra);
        assert_eq!(vista(&activas), json!([]));
    }

    #[test]
    fn solo_es_de_una_sesion_lo_que_dice_trabajar() {
        let de = |user: Value| match json!({"user": user}) {
            Value::Object(datos) => sesion_de(&datos),
            _ => None,
        };
        let sesion = "11111111-1111-4111-8111-11111111111a";
        assert_eq!(
            de(json!(format!("brida-{sesion}"))).as_deref(),
            Some(sesion)
        );
        for ajeno in [
            json!(sesion),
            json!("brida-x"),
            json!("brida-11111111-1111-4111-8111-11111111111A"),
            json!(3),
        ] {
            assert_eq!(de(ajeno.clone()), None, "{ajeno}");
        }
    }

    #[test]
    fn el_id_que_se_busca_es_el_texto_o_el_entero() {
        let id = |v: Value| id_de(Some(&v));
        assert_eq!(id(json!({"id": "x"})), Ok(Some("x".into())));
        assert_eq!(id(json!({"id": 12})), Ok(Some("12".into())));
        assert_eq!(id(json!({"id": 0})), Ok(None));
        assert_eq!(id(json!({"id": 1.5})), Ok(None));
        assert_eq!(id(json!({})), Ok(None));
        assert_eq!(id(json!([1])), Err(()));
        assert_eq!(id_de(None), Ok(None));
    }
}
