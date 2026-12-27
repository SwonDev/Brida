//! Los modelos con servidor dedicado: los de `compartido` (un servidor con su `LaunchAgent`, que
//! comparten todos los harnesses), los de motor `externo` y los de LM Studio (`proxy_externo`). El
//! gestor no los arranca: comprueba que su servidor responde (o enciende los que tienen servicio con
//! `launchctl kickstart`) y les reenvía la petición a su puerto. Al arrancar, un servidor puede
//! cambiar de puerto: quien lo espera lo relee y lo sigue. LM Studio no se enciende nunca: si está
//! apagado, se dice.
//!
//! Divergencia intencionada: el original (`_usar_externo`) los trata como el backend de la
//! instancia (para el suyo, fija `backend_modelo`, `puerto_activo` y la etiqueta, y su turno
//! compite en la única caché KV con el resto). Así, un subagente con otro modelo dedicado espera a
//! que acabe el principal, y una petición a un dedicado descarga el modelo propio. Aquí una
//! petición a un dedicado no toca el estado del backend de la instancia. Los dedicados comparten
//! una cola de admisión, que permite solapar solo los pares que caben en memoria.

use std::collections::{HashMap, HashSet};
use std::process::Command;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime};

use brida_nucleo::libproc::Ilegible;
use brida_nucleo::motores::siempre_ultima;
use brida_nucleo::puertos::{self, Arranque, EnLaunchd};
use brida_nucleo::servicios::{self, Registro};
use brida_nucleo::{convivencia, idioma, json_py, libproc, memoria_sistema};
use serde_json::{Map, Value};

use super::asegurar::{Asegurado, texto_de};
use super::cerrojo_cargas;
use super::codigo_modelo;
use super::gestor::{Fallo, Gestor};
use super::huella;
use super::liberar;
use super::prever::{Medidas, Mundo, Techos};
use super::turno::{PresupuestoKV, Turno};
use crate::harness::proceso::{self, FalloHijo};
use crate::http_local::{self, Contacto, Peticion};
use crate::modelos_control::puerto::quien_impide;

/// Lo que se espera por defecto a que el servidor responda (`espera_s`), en segundos.
const ESPERA_POR_DEFECTO: u64 = 120;

/// Lo que la instancia sabe de los servidores dedicados que usa.
#[derive(Default)]
pub(super) struct Dedicados(Mutex<Estado>);

#[derive(Default)]
struct Estado {
    /// La cola KV compartida por los servidores dedicados de esta instancia.
    kv: Option<Arc<PresupuestoKV>>,
    /// Los que ya se aseguraron y siguen respondiendo: `backend_vivo() and backend_modelo ==
    /// ident` del original, por modelo. Con ellos no se repite la espera ni la medida de
    /// `capacidad`.
    listos: HashSet<String>,
    /// `comprobados`: el proceso que ya se comprobó que sirve a un modelo en un puerto y cuándo empezó.
    /// Mientras viva no se vuelve a mirar.
    comprobados: HashMap<(String, u16), (i64, u64)>,
    /// `ajenos`: dónde contesta otro programa, ya anotado en el registro.
    ajenos: HashSet<(String, u16)>,
}

impl Dedicados {
    fn bloquear(&self) -> MutexGuard<'_, Estado> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// El presupuesto compartido por los servidores dedicados de esta instancia.
    pub(super) fn kv(&self, _ident: &str) -> Arc<PresupuestoKV> {
        let mut estado = self.bloquear();
        Arc::clone(
            estado
                .kv
                .get_or_insert_with(|| Arc::new(PresupuestoKV::default())),
        )
    }

    /// Modelos dedicados que pueden ocupar la cola junto a `ident`, con la guardia de memoria en
    /// ambos sentidos. Sin estimación fiable, datos de catálogo válidos o pareja dedicada, espera.
    pub(super) fn conviven(gestor: &Gestor, ident: &str) -> HashSet<String> {
        const WIRED_SISTEMA_GIB: f64 = 6.0;

        let catalogo = gestor.catalogo();
        let Some(Value::Object(spec_uno)) = catalogo.get(ident) else {
            return HashSet::new();
        };
        if !Dedicado::de_spec(spec_uno).is_ok_and(|d| d.is_some_and(|d| d.puerto() > 0)) {
            return HashSet::new();
        }
        let Some(contexto_uno) = spec_uno.get("contexto").and_then(Value::as_i64) else {
            return HashSet::new();
        };
        let mundo = Mundo {
            rutas: gestor.rutas(),
            home: gestor.home(),
            catalogo: &catalogo,
            instancia: gestor.instancia(),
        };
        let mut medidas = Medidas::SinLeer;
        let Some((pide_uno, _)) =
            mundo.memoria_estimada(ident, spec_uno, contexto_uno, &mut medidas)
        else {
            return HashSet::new();
        };
        if pide_uno <= 0.0 {
            return HashSet::new();
        }
        let cabe = |spec: &Map<String, Value>, pide: f64, ya: f64| {
            Techos::de(spec).is_some_and(|techos| techos.admiten(WIRED_SISTEMA_GIB + ya, pide))
        };
        catalogo
            .iter()
            .filter_map(|(otro, spec_otro)| {
                if otro == ident {
                    return None;
                }
                let Value::Object(spec_otro) = spec_otro else {
                    return None;
                };
                if !Dedicado::de_spec(spec_otro).is_ok_and(|d| d.is_some_and(|d| d.puerto() > 0)) {
                    return None;
                }
                let contexto_otro = spec_otro.get("contexto").and_then(Value::as_i64)?;
                let (pide_otro, _) =
                    mundo.memoria_estimada(otro, spec_otro, contexto_otro, &mut medidas)?;
                if pide_otro <= 0.0
                    || !cabe(spec_uno, pide_uno, pide_otro)
                    || !cabe(spec_otro, pide_otro, pide_uno)
                {
                    None
                } else {
                    Some(otro.clone())
                }
            })
            .collect()
    }

    fn listo(&self, ident: &str) -> bool {
        self.bloquear().listos.contains(ident)
    }

    fn asegurado(&self, ident: &str) {
        self.bloquear().listos.insert(ident.to_owned());
    }

    fn caido(&self, ident: &str) {
        self.bloquear().listos.remove(ident);
    }

    /// El proceso que ya se comprobó que sirve a un modelo en un puerto, si sigue vivo.
    fn comprobado(&self, clave: &(String, u16)) -> Option<i64> {
        let comprobado = self.bloquear().comprobados.get(clave).copied();
        comprobado
            .filter(|(pid, desde)| inicio(*pid) == Some(*desde))
            .map(|(pid, _)| pid)
    }

    /// `quien_contesta(ident, spec, puerto)`: si quien contesta en `puerto` es el servidor de `ident`. A otro programa no
    /// se le manda lo que escribe la persona, y sin saberlo tampoco. Si launchd conoce su servicio, tiene que ser ese
    /// proceso o un descendiente; si no, `/v1/models` tiene que anunciar el modelo, o vale `sin_servicio`. Se recuerda por
    /// proceso.
    pub(super) fn quien_contesta(
        &self,
        gestor: &Gestor,
        (ident, puerto): (&str, u16),
        identidad: &Identidad,
        sin_servicio: Option<bool>,
    ) -> Quien {
        let clave = (ident.to_owned(), puerto);
        if self.comprobado(&clave).is_some() {
            return Quien::Suyo;
        }
        let (quien, oyentes) = identidad.quien_es(puerto, sin_servicio);
        let proceso = oyentes
            .ok()
            .filter(|_| quien == Quien::Suyo)
            .and_then(|pids| pids.first().copied())
            .and_then(|pid| Some((pid, inicio(pid)?)));
        let mut estado = self.bloquear();
        estado.comprobados.remove(&clave);
        if let Some(proceso) = proceso {
            estado.comprobados.insert(clave.clone(), proceso);
        }
        let nuevo = match quien {
            Quien::Suyo => {
                estado.ajenos.remove(&clave);
                false
            }
            Quien::Ajeno => estado.ajenos.insert(clave),
            Quien::NoSeSabe => false,
        };
        drop(estado);
        if nuevo {
            gestor.log(&format!(
                "{ident}: en el puerto {puerto} contesta otro programa; no le mando nada"
            ));
        }
        quien
    }
}

/// Cuándo empezó el proceso `pid`, si sigue vivo: un PID se reutiliza.
fn inicio(pid: i64) -> Option<u64> {
    memoria_sistema::inicio(pid).ok().flatten()
}

/// De quién es el servidor que contesta en el puerto de un modelo.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Quien {
    Suyo,
    Ajeno,
    /// No se ha podido comprobar. No es un «no»: ni se le manda nada, ni se enciende otro.
    NoSeSabe,
}

impl From<Result<bool, Ilegible>> for Quien {
    fn from(suyo: Result<bool, Ilegible>) -> Self {
        match suyo {
            Ok(true) => Self::Suyo,
            Ok(false) => Self::Ajeno,
            Err(Ilegible) => Self::NoSeSabe,
        }
    }
}

/// Cómo está el servidor de un modelo cuando se le mira ([`Dedicado::mirar`]).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mirada {
    /// Contesta, y es el suyo.
    Atiende,
    /// Está en marcha y escucha en su puerto, pero aún no contesta: carga o el Mac va apretado.
    Tarda,
    /// En su puerto contesta otro programa.
    Ajeno,
    /// No se ha podido comprobar.
    NoSeSabe,
    /// No está en marcha, o aún no ha abierto su puerto.
    Apagado,
}

impl Mirada {
    /// Si solo queda encenderlo. No saberlo no basta: puede estar encendido.
    const fn hay_que_encender(self) -> bool {
        matches!(self, Self::Apagado | Self::Ajeno)
    }
}

/// Con qué se reconoce al servidor de un modelo.
#[derive(Default)]
pub(crate) struct Identidad {
    /// `srv.get("servicio") or spec.get("servicio")`: su `LaunchAgent`.
    servicio: Option<String>,
    /// `nombres_anunciados(ident, spec)` sin el identificador: los de sus pesos.
    nombres: Vec<String>,
    ident: String,
}

impl Identidad {
    pub(crate) fn de(ident: &str, spec: &Map<String, Value>) -> Self {
        let servicio = [
            spec.get("compartido").and_then(|c| c.get("servicio")),
            spec.get("servicio"),
        ]
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .find(|s| !s.is_empty());
        let nombres = ["ruta", "pesos"]
            .iter()
            .filter_map(|clave| spec.get(*clave).and_then(Value::as_str))
            .filter(|ruta| !ruta.is_empty())
            .flat_map(|ruta| {
                let base = ruta.trim_end_matches('/').rsplit('/').next();
                [ruta, base.unwrap_or_default()]
            })
            .map(str::to_owned)
            .collect();
        Self {
            servicio: servicio.map(str::to_owned),
            nombres,
            ident: ident.to_owned(),
        }
    }

    /// `_anuncia(puerto, nombres)`: si `/v1/models` de ese puerto dice servir el modelo. El que no contesta a tiempo no
    /// ha dicho que no.
    fn anunciado_en(&self, puerto: u16) -> Quien {
        let modelos = match http_local::preguntar(puerto, "/v1/models", Duration::from_secs(3)) {
            Contacto::Atiende(cuerpo) => serde_json::from_slice::<Value>(&cuerpo),
            Contacto::Nadie => return Quien::Ajeno,
            Contacto::Tarda => return Quien::NoSeSabe,
        };
        let modelos = modelos.as_ref().ok().and_then(|m| m.get("data"));
        let anunciado = modelos.and_then(Value::as_array).is_some_and(|modelos| {
            modelos
                .iter()
                .filter_map(|m| m.get("id").and_then(Value::as_str))
                .any(|id| id == self.ident || self.nombres.iter().any(|n| n == id))
        });
        Ok(anunciado).into()
    }

    /// De quién es quien contesta en `puerto`, sin recordar nada: el suyo, otro programa o no se sabe. Si launchd
    /// conoce su servicio, tiene que ser ese proceso o un descendiente; si no, `/v1/models` tiene que anunciar el
    /// modelo, o vale `sin_servicio`. Que no se pueda comprobar no es un «no»: es un [`Quien::NoSeSabe`].
    fn quien_es(
        &self,
        puerto: u16,
        sin_servicio: Option<bool>,
    ) -> (Quien, Result<Vec<i64>, Ilegible>) {
        let servicio = self.servicio.as_deref();
        let dicho = match servicio.map_or(EnLaunchd::Desconocido, puertos::en_launchd) {
            EnLaunchd::Vivo(pid) => libproc::escucha_el_proceso(puerto, pid).into(),
            EnLaunchd::Parado => Quien::Ajeno,
            EnLaunchd::Desconocido => match sin_servicio {
                Some(vale) => Ok(vale).into(),
                None => self.anunciado_en(puerto),
            },
            // Que lo anuncie basta; que no lo anuncie, sin saber de quién es el servicio, no dice que sea otro.
            EnLaunchd::SinRespuesta => match self.anunciado_en(puerto) {
                Quien::Suyo => Quien::Suyo,
                Quien::Ajeno | Quien::NoSeSabe => Quien::NoSeSabe,
            },
        };
        let oyentes = libproc::oyentes(puerto);
        let quien = match (dicho, &oyentes) {
            // Contestó y ya no escucha nadie: el suyo se estaba cerrando.
            (Quien::Ajeno, Ok(pids)) if pids.is_empty() && !puertos::ocupado(puerto) => {
                Quien::NoSeSabe
            }
            (Quien::Ajeno, Err(Ilegible)) => Quien::NoSeSabe,
            (quien, _) => quien,
        };
        (quien, oyentes)
    }

    /// `atiende_en(ident, spec, puerto)`: si quien contesta en `puerto` es su servidor, confirmado. No saberlo no
    /// cuenta como suyo: es un «no se sabe», no un «sí».
    pub(crate) fn atiende_en(&self, puerto: u16, sin_servicio: Option<bool>) -> bool {
        matches!(self.quien_es(puerto, sin_servicio).0, Quien::Suyo)
    }
}

/// El servidor dedicado de un modelo, leído de su spec.
pub(super) struct Dedicado {
    /// `int(srv.get("puerto") or spec.get("puerto") or 0)`; 0 si el catálogo no lo dice. Cambia si el
    /// servidor arranca en otro ([`Dedicado::seguir`]).
    puerto: AtomicU16,
    /// `srv.get("servicio") or spec.get("servicio")`: su `LaunchAgent`.
    servicio: Option<String>,
    /// La spec con la que se reconoce a su servidor ([`Identidad::de`]).
    spec: Map<String, Value>,
    /// `modalidades.ruta_salud(spec.get("motor"))`.
    ruta_salud: &'static str,
    /// `int(spec.get("espera_s") or 120)`.
    espera_s: u64,
    /// El contexto y el motor con los que `capacidad` anota la huella de su
    /// servidor.
    para_huella: (Option<Value>, Option<Value>),
    /// `spec.get("proxy_externo")`: el servidor es LM Studio, que esta pasarela no arranca ni para.
    lmstudio: bool,
}

/// Cómo acabó de encenderse un servidor dedicado.
enum Encendido {
    Listo,
    /// Está en marcha o launchd lo aceptó, pero no respondió a tiempo.
    SinRespuesta,
    /// Se acabó la espera sin poder comprobar que quien contesta es el suyo.
    SinComprobar,
    /// Se esperaba a uno en marcha y ya no lo está: hay que encenderlo.
    Apagado,
    /// Avisó de que no iba a cargar, con su motivo.
    NoEntra(String),
    /// Contesta otro programa y nadie va a encender el suyo.
    Ajeno,
    /// Su servicio se cerró al arrancar.
    Cerrado,
    /// launchd no lo encendió, con su motivo.
    Rechazado(String),
}

/// A qué se espera en [`Dedicado::esperar_respuesta`].
#[derive(Clone, Copy, PartialEq, Eq)]
enum EnMarcha {
    /// A uno que ya lo estaba: si deja de estarlo, hay que encenderlo.
    Si,
    /// A uno que se acaba de encender.
    Aun,
}

/// Lo que no se puede leer de la spec de un dedicado deriva antes de cualquier efecto.
fn texto(valor: Option<&Value>, que: &'static str) -> Result<Option<String>, Fallo> {
    match valor {
        None => Ok(None),
        Some(Value::String(texto)) => Ok(Some(texto.clone())),
        Some(_) => Err(Fallo::NoPortado(que)),
    }
}

impl Dedicado {
    /// `spec.get("motor") == "externo" or spec.get("compartido")`: el servidor dedicado del modelo,
    /// o `None` si no lo tiene. Un `compartido` que no es un objeto, un puerto que no es un entero
    /// de 16 bits, un servicio o un `espera_s` raros derivan.
    pub(super) fn de_spec(spec: &Map<String, Value>) -> Result<Option<Self>, Fallo> {
        if json_py::verdadero(spec.get("proxy_externo")) {
            return Self::de_lmstudio(spec).map(Some);
        }
        let externo = spec.get("motor").and_then(Value::as_str) == Some("externo");
        let srv = match spec.get("compartido") {
            Some(Value::Object(srv)) if !srv.is_empty() => Some(srv),
            Some(valor) if json_py::verdadero(Some(valor)) => {
                return Err(Fallo::NoPortado("un «compartido» que no es un objeto"));
            }
            _ => None,
        };
        if !externo && srv.is_none() {
            return Ok(None);
        }
        Self::leer(spec, srv).map(Some)
    }

    /// Lo que `recuperar_compartido` lee de un modelo sin servidor dedicado: su `servicio` y su
    /// `puerto`, con los que reinicia ese servicio si el backend de la instancia perdió el
    /// modelo. Sin ninguno de los dos, `None`; lo que no se puede leer deriva.
    pub(super) fn recuperable(spec: &Map<String, Value>) -> Result<Option<Self>, Fallo> {
        if !json_py::verdadero(spec.get("servicio")) && !json_py::verdadero(spec.get("puerto")) {
            return Ok(None);
        }
        Self::leer(spec, None).map(Some)
    }

    /// El servidor de `spec`, con lo de `srv` (su `compartido`) por delante.
    fn leer(spec: &Map<String, Value>, srv: Option<&Map<String, Value>>) -> Result<Self, Fallo> {
        let de_srv = |clave: &str| srv.and_then(|srv| srv.get(clave));
        let puerto = match liberar::primero(&[de_srv("puerto"), spec.get("puerto")]) {
            None => 0,
            Some(Value::Number(n)) => {
                n.as_u64()
                    .and_then(|p| u16::try_from(p).ok())
                    .ok_or(Fallo::NoPortado(
                        "un puerto dedicado que no cabe en 16 bits",
                    ))?
            }
            Some(_) => return Err(Fallo::NoPortado("un puerto dedicado que no es un entero")),
        };
        let servicio = texto(
            liberar::primero(&[de_srv("servicio"), spec.get("servicio")]),
            "un servicio dedicado que no es un texto",
        )?;
        let espera_s = match liberar::primero(&[spec.get("espera_s")]) {
            None => ESPERA_POR_DEFECTO,
            Some(Value::Number(n)) if n.is_i64() || n.is_u64() => n.as_u64().unwrap_or(0),
            Some(_) => return Err(Fallo::NoPortado("un espera_s que no es un entero")),
        };
        let ruta_salud = liberar::ruta_salud(spec.get("motor"))
            .map_err(|_| Fallo::NoPortado("un motor que no se puede usar como clave"))?;
        let motor = huella::motor_de(spec.get("motor_elegido"), spec.get("motor")).cloned();
        Ok(Self {
            puerto: puerto.into(),
            servicio,
            spec: spec.clone(),
            ruta_salud,
            espera_s,
            para_huella: (spec.get("contexto").cloned(), motor),
            lmstudio: false,
        })
    }

    /// `spec.get("proxy_externo")`: LM Studio en `int(spec.get("puerto_proxy") or 0)`, que
    /// `_usar_proxy_externo` comprueba en `/v1/models`. Un puerto que no se puede leer como `int()`
    /// vale 0, como en el original; uno en texto o decimal deriva. Con `compartido` o `servicio`,
    /// el relay del original lo reiniciaría al perder el modelo, y eso deriva.
    fn de_lmstudio(spec: &Map<String, Value>) -> Result<Self, Fallo> {
        if json_py::verdadero(spec.get("compartido")) || json_py::verdadero(spec.get("servicio")) {
            return Err(Fallo::NoPortado(
                "un modelo de LM Studio con servicio o servidor compartido",
            ));
        }
        let puerto = match spec.get("puerto_proxy") {
            valor if !json_py::verdadero(valor) => 0,
            Some(Value::Bool(_)) => 1,
            Some(Value::Number(n)) if n.is_i64() || n.is_u64() => {
                n.as_u64().and_then(|p| u16::try_from(p).ok()).unwrap_or(0)
            }
            Some(Value::Number(_) | Value::String(_)) => {
                return Err(Fallo::NoPortado("un puerto_proxy que no es un entero"));
            }
            // `int()` de una lista o un objeto lanza TypeError, que el original toma por 0.
            _ => 0,
        };
        let motor = huella::motor_de(spec.get("motor_elegido"), spec.get("motor")).cloned();
        Ok(Self {
            puerto: puerto.into(),
            servicio: None,
            spec: Map::new(),
            ruta_salud: "/v1/models",
            espera_s: 0,
            para_huella: (spec.get("contexto").cloned(), motor),
            lmstudio: true,
        })
    }

    /// Dónde escucha, que se sepa.
    pub(super) fn puerto(&self) -> u16 {
        self.puerto.load(Ordering::Relaxed)
    }

    /// `puerto_vigente(ident, puerto)`: dónde hay que buscar ahora a `ident`.
    fn seguir(&self, gestor: &Gestor, ident: &str) {
        let Some(vigente) = gestor.puerto_dedicado(ident) else {
            return;
        };
        let anterior = self.puerto.swap(vigente, Ordering::Relaxed);
        if anterior != vigente {
            gestor.log(&format!(
                "{ident}: su puerto ha cambiado de {anterior} a {vigente}; lo sigo"
            ));
        }
    }

    /// `_asegurar_dedicado(ident, spec, turno)` sin el estado del backend: si su servidor está apagado y
    /// tiene servicio, lo enciende (bajo el cerrojo de cargas del Mac y el del servicio, que cubren
    /// también la espera) y espera hasta `espera_s` a que responda. A uno en marcha que tarda, o del que no se
    /// sabe, lo espera sin ningún cerrojo: no enciende nada, y los demás modelos no lo esperan. Si queda servido,
    /// `turno` cuenta como una respuesta suya.
    pub(super) fn asegurar(
        &self,
        gestor: &Gestor,
        ident: &str,
        turno: &mut Turno<'_>,
    ) -> Asegurado {
        let asegurado = self.asegurar_sin_anotar(gestor, ident, turno);
        if let Ok(Err(motivo)) = &asegurado {
            gestor.log(&format!("{ident}: no se enciende: {motivo}"));
        }
        asegurado
    }

    fn asegurar_sin_anotar(
        &self,
        gestor: &Gestor,
        ident: &str,
        turno: &mut Turno<'_>,
    ) -> Asegurado {
        if self.lmstudio {
            let asegurado = self.asegurar_lmstudio(gestor, ident);
            if asegurado.is_ok() {
                turno.responde(gestor.respuestas());
            }
            return Ok(asegurado);
        }
        self.seguir(gestor, ident);
        if self.puerto() == 0 {
            return Ok(Err(format!(
                "«{ident}» es externo pero el catálogo no dice su puerto"
            )));
        }
        let dedicados = gestor.dedicados();
        // Antes de mirar: entre verlo encendido y contarlo, otro gestor lo daría por libre.
        turno.responde(gestor.respuestas());
        let mut encender = match self.mirar(gestor, ident) {
            Mirada::Atiende if dedicados.listo(ident) => {
                return Ok(Ok(()));
            }
            // Está respondiendo a otra petición y no dice su salud: hay motores que hasta acabar no contestan a nada más.
            Mirada::Tarda if dedicados.listo(ident) && gestor.respuestas().de(ident) > 1 => {
                return Ok(Ok(()));
            }
            mirada => mirada.hay_que_encender(),
        };
        turno.empieza_a_cargar();
        let codigo = idioma::resolver(gestor.rutas().entorno());
        // Uno que se apaga y se enciende sin parar no se persigue siempre.
        let fin = Instant::now() + Duration::from_secs(self.espera_s) * 2;
        let encendido = loop {
            if encender {
                // Uno en marcha que tarda sigue contando como respuesta: otro gestor lo apagaría por libre.
                dedicados.caido(ident);
                turno.deja_de_responder();
            }
            if encender && let Some(servicio) = &self.servicio {
                match self.encender_en_turno(gestor, (ident, servicio), turno)? {
                    Ok(Some(encendido)) => break encendido,
                    // Mientras se esperaba el turno se encendió: se le espera sin el cerrojo.
                    Ok(None) => {}
                    Err(motivo) => return Ok(Err(motivo)),
                }
            }
            let desde = self.servicio.as_ref().map(|_| turno.llegada);
            match self.esperar_respuesta(gestor, ident, (desde, EnMarcha::Si)) {
                Encendido::Apagado if Instant::now() < fin => encender = true,
                otro => break otro,
            }
        };
        Ok(match encendido {
            Encendido::Listo => {
                dedicados.asegurado(ident);
                turno.responde(gestor.respuestas());
                turno.deja_de_cargar();
                Ok(())
            }
            Encendido::NoEntra(motivo) => Err(motivo),
            Encendido::SinComprobar => {
                let puerto = self.puerto().to_string();
                gestor.log(&format!(
                    "{ident}: no se ha podido comprobar quién contesta en el puerto {puerto}; no le mando nada"
                ));
                let valores = [("modelo", ident), ("puerto", &puerto)];
                Err(idioma::texto("dedicado_sin_comprobar", codigo, &valores))
            }
            Encendido::Ajeno => {
                let valores = [("modelo", ident), ("puerto", &self.puerto().to_string())];
                Err(idioma::texto("dedicado_puerto_ajeno", codigo, &valores))
            }
            Encendido::Cerrado => {
                gestor.log(&format!(
                    "{ident}: su servicio se cerró al arrancar; mira {}/{ident}.log",
                    gestor.rutas().logs_servicios()
                ));
                Err(texto_de(gestor, "modelo_se_cierra", ident))
            }
            Encendido::Rechazado(motivo) => {
                let valores = [("modelo", ident), ("motivo", motivo.trim_end_matches('.'))];
                Err(idioma::texto("dedicado_no_enciende", codigo, &valores))
            }
            Encendido::SinRespuesta | Encendido::Apagado => {
                gestor.log(&format!(
                    "{ident}: su servidor dedicado (:{}) no respondió en {} s; mira {}/{ident}.log",
                    self.puerto(),
                    self.espera_s,
                    gestor.rutas().logs_servicios()
                ));
                let valores = [("modelo", ident), ("segundos", &self.espera_s.to_string())];
                Err(idioma::texto("dedicado_no_responde", codigo, &valores))
            }
        })
    }

    /// Enciende su servicio y espera a que responda. Es una carga: espera su turno en el cerrojo de cargas del Mac, como
    /// las del backend. `Ok(Ok(None))` si al llegarle el turno ya estaba en marcha, o si no se sabe: entonces no lo enciende.
    /// `Ok(Err)` con el motivo si no llega a pedírselo a launchd.
    fn encender_en_turno(
        &self,
        gestor: &Gestor,
        (ident, servicio): (&str, &str),
        turno: &mut Turno<'_>,
    ) -> Result<Result<Option<Encendido>, String>, Fallo> {
        let rutas = gestor.rutas();
        let catalogo = gestor.catalogo();
        if let Some(Value::Object(spec)) = catalogo.get(ident)
            && let Some(motivo) = codigo_modelo::motivo(
                rutas.entorno(),
                ident,
                spec,
                gestor.home().to_str().unwrap_or_default(),
            )
        {
            return Ok(Err(motivo));
        }
        let _carga = match cerrojo_cargas::tomar(gestor, ident, turno)? {
            Ok(carga) => carga,
            Err(motivo) => return Ok(Err(motivo)),
        };
        // Mientras se esperaba el turno pudo cambiar de puerto o encenderlo otro programa.
        self.seguir(gestor, ident);
        if !self.mirar(gestor, ident).hay_que_encender() {
            // Con el cerrojo aún tomado: después, otro que cargue lo daría por libre.
            turno.responde(gestor.respuestas());
            return Ok(Ok(None));
        }
        if let Some((puerto, programa)) = quien_impide(rutas, ident) {
            let codigo = idioma::resolver(rutas.entorno());
            let programa =
                programa.unwrap_or_else(|| idioma::texto("averia_otro_programa", codigo, &[]));
            let valores = [
                ("modelo", ident),
                ("puerto", &puerto.to_string()),
                ("programa", &programa),
            ];
            let motivo = idioma::texto("dedicado_puerto_fijado", codigo, &valores);
            return Ok(Err(motivo));
        }
        gestor.log(&format!(
            "{ident}: enciendo su servidor dedicado ({servicio})"
        ));
        if let Some(pid) = convivencia::quien_no_cargo(rutas, ident) {
            puertos::esperar_a_que_salga(servicio, pid);
        }
        let desde = SystemTime::now();
        let mut encendido = Self::encender(gestor, (ident, servicio), (&["kickstart"], 20), || {
            self.esperar_respuesta(gestor, ident, (Some(desde), EnMarcha::Aun))
        });
        // Si lo que falta es sitio, la versión de su motor no tiene la culpa.
        if matches!(encendido, Ok(Encendido::Cerrado | Encendido::SinRespuesta))
            && convivencia::espera_desde(rutas, ident, desde).is_none()
            && self.con_el_motor_anterior(gestor, (ident, servicio))
        {
            encendido = Ok(Encendido::Listo);
        }
        let origen = if matches!(encendido, Ok(Encendido::Listo)) {
            // Con el cerrojo aún tomado: después, otro que cargue lo daría por libre.
            turno.responde(gestor.respuestas());
            "modelo-cargado"
        } else {
            "modelo-no-cargado"
        };
        gestor.avisar_cambio_de_modelo(origen);
        encendido.map(|encendido| Ok(Some(encendido)))
    }

    /// `_con_el_motor_anterior`: si su motor siempre va con la última versión y no arranca, lo
    /// intenta con la anterior.
    fn con_el_motor_anterior(&self, gestor: &Gestor, (ident, servicio): (&str, &str)) -> bool {
        let motor = self.spec.get("motor").and_then(Value::as_str);
        siempre_ultima::recuperar(gestor.rutas(), motor.unwrap_or_default(), || {
            gestor.log(&format!(
                "{ident}: su motor no arranca; pruebo la versión anterior"
            ));
            let desde = SystemTime::now();
            let orden: (&[&str], u64) = (&["kickstart", "-k"], 30);
            let encendido = Self::encender(gestor, (ident, servicio), orden, || {
                self.esperar_respuesta(gestor, ident, (Some(desde), EnMarcha::Aun))
            });
            matches!(encendido, Ok(Encendido::Listo))
        })
    }

    /// `_usar_proxy_externo(ident, spec)` sin el estado del backend: comprueba que LM Studio
    /// responde y nada más. No suelta el modelo propio, así que no hay nada que restaurar si LM
    /// Studio cae después; tampoco lo arranca, lo para ni toca launchd.
    fn asegurar_lmstudio(&self, gestor: &Gestor, ident: &str) -> Result<(), String> {
        if self.puerto() < 1024 {
            return Err(format!(
                "«{ident}» es externo y no declara un puerto válido"
            ));
        }
        let dedicados = gestor.dedicados();
        if dedicados.listo(ident) {
            if self.responde() {
                return Ok(());
            }
            dedicados.caido(ident);
        }
        if !self.responde() {
            return Err(format!(
                "LM Studio está apagado o no responde en 127.0.0.1:{}. Ábrelo tú desde Brida \
                 (botón «Abrir LM Studio») o desde su aplicación; Brida no lo arranca ni lo \
                 para.",
                self.puerto()
            ));
        }
        gestor.log(&format!(
            "{ident}: reenvío al servidor externo en 127.0.0.1:{}",
            self.puerto()
        ));
        dedicados.asegurado(ident);
        Ok(())
    }

    /// `recuperar_compartido(ident, detalle)`: su servidor respondió 404 «not found» (oMLX pierde
    /// el modelo tras un fallo de E/S); se reinicia (`kickstart -k`) y se espera hasta `espera_s` a
    /// que `/v1/models` lo anuncie. Sin servicio o sin puerto, no se puede.
    pub(super) fn recuperar(
        &self,
        gestor: &Gestor,
        ident: &str,
        detalle: &str,
    ) -> Result<bool, Fallo> {
        let Some(servicio) = self.servicio.as_deref().filter(|_| self.puerto() != 0) else {
            return Ok(false);
        };
        let corto: String = detalle.chars().take(120).collect();
        gestor.log(&format!(
            "{ident}: su servidor dedicado perdió el modelo ({corto}); lo reinicio"
        ));
        let espera = || self.esperar_modelo(gestor, ident);
        let orden: (&[&str], u64) = (&["kickstart", "-k"], 30);
        if let Encendido::Listo = Self::encender(gestor, (ident, servicio), orden, espera)? {
            return Ok(true);
        }
        gestor.log(&format!(
            "{ident}: el servidor dedicado no recuperó el modelo tras reiniciarlo"
        ));
        Ok(false)
    }

    /// Bajo `rutas.cerrojo_servicio(servicio, plazo=CERROJO_ARRANQUE_S)`: `launchctl <orden>
    /// gui/<uid>/<servicio>`, con su plazo en segundos (si sale con 0, el uso real olvida la parada
    /// deliberada), y `espera`.
    /// Si otro arranque o una recarga siguen en curso, solo `espera`.
    fn encender(
        gestor: &Gestor,
        (ident, servicio): (&str, &str),
        (orden, plazo): (&[&str], u64),
        espera: impl FnOnce() -> Encendido,
    ) -> Result<Encendido, Fallo> {
        let lanza = |e: brida_nucleo::Error| Fallo::Lanza(format!("OSError: {e}"));
        let Some(cerrojo) =
            servicios::cerrojo_servicio(gestor.rutas(), servicio, servicios::CERROJO_ARRANQUE)
                .map_err(lanza)?
        else {
            gestor.log(&format!(
                "{ident}: otro arranque o recarga de {servicio} está en curso; espero su respuesta"
            ));
            return Ok(espera());
        };
        // SAFETY: `getuid` no tiene precondiciones.
        let uid = unsafe { libc::getuid() };
        let codigo = idioma::resolver(gestor.rutas().entorno());
        let texto = |clave: &str, valores: &[(&str, &str)]| idioma::texto(clave, codigo, valores);
        // El motivo de launchd si no lo acepta.
        let lanzar = || {
            let mut launchctl = Command::new("launchctl");
            launchctl.args(orden).arg(format!("gui/{uid}/{servicio}"));
            match proceso::corre(launchctl, Duration::from_secs(plazo)) {
                Ok(terminado) if terminado.codigo == Some(0) => Ok(None),
                Ok(terminado) => Ok(Some(terminado.stderr.trim().to_owned())),
                // Launchd pudo aceptarlo aunque no contestara a tiempo: se espera al servidor, que es quien lo dice.
                Err(FalloHijo::Tiempo) => {
                    gestor.log(&format!(
                        "{ident}: launchctl kickstart no ha contestado en {plazo} s; espero a {servicio}"
                    ));
                    Ok(None)
                }
                Err(fallo) => Err(Fallo::Lanza(format!("launchctl: {fallo:?}"))),
            }
        };
        let mut rechazo = lanzar()?;
        if rechazo.is_some() {
            match servicios::registrar_si_falta(gestor.rutas(), uid, servicio).map_err(lanza)? {
                Registro::Hecho => rechazo = lanzar()?,
                Registro::SinArchivo(archivo) => {
                    rechazo = Some(texto("servicio_sin_archivo", &[("archivo", &archivo)]));
                }
                Registro::Rechazado(detalle) => {
                    rechazo = Some(texto("servicio_sin_registrar", &[("detalle", &detalle)]));
                }
                // launchd ya lo conocía: el motivo es el del encendido.
                _ => {}
            }
        }
        if let Some(motivo) = rechazo {
            gestor.log(&format!(
                "{ident}: no se pudo encender {servicio}: {motivo}"
            ));
            return Ok(Encendido::Rechazado(motivo));
        }
        servicios::olvidar_parada_deliberada(gestor.rutas(), servicio).map_err(lanza)?;
        let encendido = espera();
        drop(cerrojo);
        Ok(encendido)
    }

    /// `salud_backend(timeout=2, ruta=ruta)` en su puerto.
    fn responde(&self) -> bool {
        http_local::responde_200(self.puerto(), self.ruta_salud, Duration::from_secs(2))
    }

    /// Cómo está ahora su servidor. Que no conteste a tiempo no dice que esté apagado: lo dicen launchd y el núcleo.
    fn mirar(&self, gestor: &Gestor, ident: &str) -> Mirada {
        let puerto = self.puerto();
        let plazo = Duration::from_secs(2);
        if let Contacto::Atiende(_) = http_local::preguntar(puerto, self.ruta_salud, plazo) {
            let identidad = Identidad::de(ident, &self.spec);
            let dedicados = gestor.dedicados();
            return match dedicados.quien_contesta(gestor, (ident, puerto), &identidad, None) {
                Quien::Suyo => Mirada::Atiende,
                Quien::Ajeno => Mirada::Ajeno,
                Quien::NoSeSabe => Mirada::NoSeSabe,
            };
        }
        self.mirar_sin_salud(gestor, ident)
    }

    /// [`Self::mirar`] cuando no contesta en su ruta de salud: si aun así su servicio escucha en su puerto.
    fn mirar_sin_salud(&self, gestor: &Gestor, ident: &str) -> Mirada {
        let puerto = self.puerto();
        let comprobado = gestor.dedicados().comprobado(&(ident.to_owned(), puerto));
        let pid = match (comprobado, &self.servicio) {
            (Some(pid), _) => pid,
            (None, None) => return Mirada::Apagado,
            (None, Some(servicio)) => match puertos::en_launchd(servicio) {
                EnLaunchd::Vivo(pid) => pid,
                EnLaunchd::Parado | EnLaunchd::Desconocido => return Mirada::Apagado,
                // Si nadie escucha en su puerto, da igual lo que dijera launchd.
                EnLaunchd::SinRespuesta if libproc::oyentes(puerto) == Ok(Vec::new()) => {
                    return Mirada::Apagado;
                }
                EnLaunchd::SinRespuesta => return Mirada::NoSeSabe,
            },
        };
        match libproc::escucha_el_proceso(puerto, pid) {
            Ok(true) => Mirada::Tarda,
            Ok(false) => Mirada::Apagado,
            Err(Ilegible) => Mirada::NoSeSabe,
        }
    }

    /// Si su servidor está en marcha, conteste o no. Uno ya comprobado se mira sin preguntarle nada.
    pub(super) fn en_marcha(&self, gestor: &Gestor, ident: &str) -> bool {
        if self.lmstudio {
            return true;
        }
        let puerto = self.puerto();
        let comprobado = gestor.dedicados().comprobado(&(ident.to_owned(), puerto));
        comprobado.is_some_and(|pid| libproc::escucha_el_proceso(puerto, pid) == Ok(true))
            || matches!(self.mirar(gestor, ident), Mirada::Atiende | Mirada::Tarda)
    }

    /// El `turno` de una petición a `dedicado`: si ya está en marcha, no espera a que se encienda otro modelo.
    pub(super) fn sin_esperar_a_que_carguen<'k>(
        dedicado: Option<&'k Self>,
        (gestor, ident): (&'k Gestor, &'k str),
        turno: Turno<'k>,
    ) -> Turno<'k> {
        match dedicado {
            Some(dedicado) => turno.si_en_marcha(move || dedicado.en_marcha(gestor, ident)),
            None => turno,
        }
    }

    /// `espera_respuesta()`: hasta `espera_s` segundos, mirando cada uno; al responder, `capacidad` anota la
    /// huella de la carga del proceso que escucha en su puerto. Se deja antes si, desde `desde`, el servicio dice
    /// que no va a cargar o se cierra, y si se esperaba a uno en marcha que se apaga.
    fn esperar_respuesta(
        &self,
        gestor: &Gestor,
        ident: &str,
        (desde, en_marcha): (Option<SystemTime>, EnMarcha),
    ) -> Encendido {
        let mut arranque = Arranque::default();
        let mut ultima = Mirada::Apagado;
        let fin = Instant::now() + Duration::from_secs(self.espera_s);
        while Instant::now() < fin {
            self.seguir(gestor, ident);
            ultima = self.mirar(gestor, ident);
            match ultima {
                Mirada::Atiende => {
                    let (contexto, motor) = &self.para_huella;
                    huella::anotar(
                        gestor,
                        (ident, huella::Origen::Puerto(self.puerto())),
                        (contexto.as_ref(), motor.as_ref()),
                        huella::Momento::Carga,
                    );
                    return Encendido::Listo;
                }
                Mirada::Ajeno if self.servicio.is_none() => return Encendido::Ajeno,
                _ => {}
            }
            // Primero si se cerró y después su motivo: el servicio lo publica antes de salir.
            let cerrado = match &self.servicio {
                Some(servicio) if ultima.hay_que_encender() => arranque.cerrado(servicio),
                Some(_) if ultima == Mirada::Tarda => {
                    arranque.visto();
                    false
                }
                _ => false,
            };
            let motivo =
                desde.and_then(|desde| convivencia::espera_desde(gestor.rutas(), ident, desde));
            if let Some(motivo) = motivo {
                return Encendido::NoEntra(motivo);
            }
            if cerrado {
                return Encendido::Cerrado;
            }
            if en_marcha == EnMarcha::Si && self.servicio.is_some() && ultima.hay_que_encender() {
                return Encendido::Apagado;
            }
            std::thread::sleep(Duration::from_secs(1));
        }
        if ultima == Mirada::NoSeSabe {
            Encendido::SinComprobar
        } else {
            Encendido::SinRespuesta
        }
    }

    /// `espera_modelo()`: hasta `espera_s` intentos, uno por segundo, a que `/v1/models` anuncie
    /// `ident` entre sus `data`.
    fn esperar_modelo(&self, gestor: &Gestor, ident: &str) -> Encendido {
        let peticion = Peticion::get("/v1/models", Duration::from_secs(3));
        for _ in 0..self.espera_s {
            self.seguir(gestor, ident);
            let anunciado = http_local::json(self.puerto(), &peticion).is_some_and(|modelos| {
                modelos
                    .get("data")
                    .and_then(Value::as_array)
                    .is_some_and(|data| {
                        data.iter()
                            .any(|m| m.get("id").and_then(Value::as_str) == Some(ident))
                    })
            });
            if anunciado {
                return Encendido::Listo;
            }
            std::thread::sleep(Duration::from_secs(1));
        }
        Encendido::SinRespuesta
    }

    /// `capacidad` tras generar: la huella del proceso que escucha en su
    /// puerto.
    pub(super) fn huella_tras_generar(&self, gestor: &Gestor, ident: &str) {
        let (contexto, motor) = &self.para_huella;
        huella::anotar(
            gestor,
            (ident, huella::Origen::Puerto(self.puerto())),
            (contexto.as_ref(), motor.as_ref()),
            huella::Momento::Generacion,
        );
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    fn dedicado(spec: &Value) -> Result<Option<Dedicado>, Fallo> {
        Dedicado::de_spec(spec.as_object().unwrap())
    }

    #[test]
    fn el_puerto_sale_del_compartido_o_de_la_spec() {
        let compartido = json!({"compartido": {"puerto": 8812, "servicio": "ai.a"}, "puerto": 1});
        let d = dedicado(&compartido).ok().flatten().unwrap();
        assert_eq!((d.puerto(), d.servicio.as_deref()), (8812, Some("ai.a")));
        assert_eq!(d.espera_s, 120);
        let externo =
            json!({"motor": "externo", "puerto": 9000, "servicio": "ai.b", "espera_s": 5});
        let d = dedicado(&externo).ok().flatten().unwrap();
        assert_eq!(
            (d.puerto(), d.servicio.as_deref(), d.espera_s),
            (9000, Some("ai.b"), 5)
        );
        let sin_puerto = json!({"compartido": {"servicio": "ai.c"}});
        assert_eq!(dedicado(&sin_puerto).ok().flatten().unwrap().puerto(), 0);
        assert!(
            dedicado(&json!({"motor": "llamacpp", "compartido": {}})).is_ok_and(|d| d.is_none())
        );
    }

    #[test]
    fn el_registro_recuerda_los_listos() {
        let dedicados = Dedicados::default();
        assert!(!dedicados.listo("a"));
        dedicados.asegurado("a");
        assert!(dedicados.listo("a"));
        dedicados.caido("a");
        assert!(!dedicados.listo("a"));
        assert!(Arc::ptr_eq(&dedicados.kv("a"), &dedicados.kv("a")));
        assert!(Arc::ptr_eq(&dedicados.kv("a"), &dedicados.kv("b")));
    }

    #[test]
    fn lo_raro_deriva() {
        for spec in [
            json!({"compartido": "x"}),
            json!({"compartido": {"puerto": "8812"}}),
            json!({"compartido": {"puerto": 70000}}),
            json!({"compartido": {"puerto": 1, "servicio": 3}}),
            json!({"motor": "externo", "puerto": 1, "espera_s": 1.5}),
            json!({"proxy_externo": true, "puerto_proxy": "1234"}),
            json!({"proxy_externo": true, "puerto_proxy": 1234.0}),
            json!({"proxy_externo": true, "puerto_proxy": 1234, "servicio": "ai.a"}),
            json!({"proxy_externo": true, "puerto_proxy": 1234, "compartido": {"puerto": 1}}),
        ] {
            assert!(
                matches!(dedicado(&spec), Err(Fallo::NoPortado(_))),
                "{spec}"
            );
        }
    }

    /// LM Studio: su puerto es el de `puerto_proxy` (lo que `int()` no lee es 0), se comprueba en
    /// `/v1/models`, nunca se enciende y prevalece sobre el motor `externo`.
    #[test]
    fn lm_studio_va_a_su_puerto_proxy() {
        let d = dedicado(
            &json!({"proxy_externo": true, "puerto_proxy": 1234, "motor": "externo",
                                 "puerto": 9}),
        )
        .ok()
        .flatten()
        .unwrap();
        assert!(d.lmstudio);
        assert_eq!(
            (d.puerto(), d.ruta_salud, d.servicio),
            (1234, "/v1/models", None)
        );
        for (puerto, esperado) in [
            (json!(null), 0),
            (json!(0), 0),
            (json!(-5), 0),
            (json!(70000), 0),
            (json!(true), 1),
            (json!([1]), 0),
            (json!(80), 80),
        ] {
            let spec = json!({"proxy_externo": 1, "puerto_proxy": puerto});
            assert_eq!(
                dedicado(&spec).ok().flatten().unwrap().puerto(),
                esperado,
                "{spec}"
            );
        }
        assert!(
            dedicado(&json!({"proxy_externo": false, "puerto_proxy": 1234}))
                .is_ok_and(|d| d.is_none())
        );
    }
}
