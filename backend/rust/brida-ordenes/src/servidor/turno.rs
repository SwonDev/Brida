//! `PresupuestoKV` y `Turno`: que las peticiones de chat simultáneas quepan juntas en la caché
//! KV de cada modelo. Una petición del mismo modelo entra si su coste cabe; modelos dedicados
//! distintos entran juntos solo si la guardia de memoria los declara compatibles. El resto
//! espera en orden de llegada hasta que quepa o el cliente se vaya.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Map, Value, json};

use super::liberar::OCIOSO_PARA_CAMBIAR;

/// `CARACTERES_POR_TOKEN`.
const CARACTERES_POR_TOKEN: usize = 3;
/// `TOKENS_POR_IMAGEN`.
const TOKENS_POR_IMAGEN: usize = 4096;
/// `MARGEN_GENERACION_KV`: lo que se reserva para lo que genere cada petición.
const MARGEN_GENERACION_KV: u64 = 16384;

/// `respuestas`: las peticiones que ya tienen a su modelo atendiendo, por modelo. Una que espera a que se encienda no es
/// una respuesta de nadie: contarla como del modelo que la instancia tenía antes hacía esperar a otros gestores.
#[derive(Debug, Default)]
pub(super) struct Respuestas(Mutex<Map<String, Value>>);

impl Respuestas {
    fn bloquear(&self) -> MutexGuard<'_, Map<String, Value>> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// `respondiendo()`: cuántas hay de cada modelo.
    pub(super) fn todas(&self) -> Map<String, Value> {
        self.bloquear().clone()
    }

    /// `respondiendo().get(modelo, 0)`.
    pub(super) fn de(&self, modelo: &str) -> u64 {
        self.bloquear()
            .get(modelo)
            .and_then(Value::as_u64)
            .unwrap_or(0)
    }

    /// Una respuesta más de `modelo`, hasta que se suelte lo que devuelve.
    pub(super) fn contar(self: &Arc<Self>, modelo: &str) -> Respondiendo {
        let mut todas = self.bloquear();
        let antes = todas.shift_remove(modelo).and_then(|n| n.as_u64());
        todas.insert(modelo.to_owned(), (antes.unwrap_or(0) + 1).into());
        drop(todas);
        Respondiendo {
            respuestas: Arc::clone(self),
            modelo: modelo.to_owned(),
        }
    }
}

/// Una respuesta en curso ([`Respuestas::contar`]): mientras vive, nadie apaga su modelo.
#[derive(Debug)]
#[must_use]
pub(super) struct Respondiendo {
    respuestas: Arc<Respuestas>,
    modelo: String,
}

impl Drop for Respondiendo {
    fn drop(&mut self) {
        let mut todas = self.respuestas.bloquear();
        let antes = todas.shift_remove(&self.modelo).and_then(|n| n.as_u64());
        if let Some(quedan) = antes.and_then(|n| n.checked_sub(1)).filter(|n| *n > 0) {
            todas.insert(self.modelo.clone(), quedan.into());
        }
    }
}

/// `PresupuestoKV`: la caché KV que comparten las peticiones en curso.
#[derive(Default)]
pub(super) struct PresupuestoKV {
    estado: Mutex<Kv>,
    cambio: Condvar,
    /// Para dar a cada turno un número con el que buscarlo en la cola.
    siguiente: AtomicU64,
}

#[derive(Default)]
struct Kv {
    grupos: HashMap<String, GrupoKV>,
    /// Los que esperan, por orden de llegada, con su modelo.
    cola: VecDeque<(u64, String)>,
}

#[derive(Default)]
struct GrupoKV {
    en_uso: u64,
    activas: u64,
    /// De ellas, las que esperan a que su modelo se encienda.
    cargando: u64,
}

impl PresupuestoKV {
    fn bloquear(&self) -> MutexGuard<'_, Kv> {
        self.estado
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// `estado()`: lo que enseña `/health` en `kv`.
    pub(super) fn estado(&self) -> Value {
        let kv = self.bloquear();
        json!({
            "en_uso": kv.grupos.values().map(|g| g.en_uso).sum::<u64>(),
            "activas": kv.grupos.values().map(|g| g.activas).sum::<u64>(),
            "en_cola": kv.cola.len()
        })
    }
}

/// Pregunta si el modelo de un [`Turno`] ya está en marcha.
type EnMarcha<'k> = Box<dyn Fn() -> bool + Send + Sync + 'k>;

/// `Turno`: el sitio de una petición en la caché KV; se espera, se ocupa y se suelta (al soltar la
/// guarda, como el `finally` de `_chat`).
pub(super) struct Turno<'k> {
    kv: &'k PresupuestoKV,
    numero: u64,
    pub(super) capacidad: u64,
    pub(super) estimados: u64,
    modelo: String,
    conviven: HashSet<String>,
    /// Si su modelo ya está en marcha: se pregunta si algo le estorba.
    en_marcha: Option<EnMarcha<'k>>,
    coste: u64,
    admitido: bool,
    cargando: bool,
    /// `esperado`: los segundos que esperó a caber.
    pub(super) esperado: f64,
    /// `ocupado`: el modelo que no dejó sitio a tiempo.
    pub(super) ocupado: Option<String>,
    /// `llegada`: desde cuándo espera a su modelo: al salir de la cola, desde entonces.
    pub(super) llegada: SystemTime,
    /// `queda`: lo que aún puede esperar a otros modelos, aquí y en lo que venga después.
    pub(super) queda: Duration,
    respondiendo: Option<Respondiendo>,
}

impl<'k> Turno<'k> {
    #[cfg(test)]
    pub(super) fn nuevo(
        kv: &'k PresupuestoKV,
        (capacidad, estimados): (u64, u64),
        modelo: &str,
    ) -> Self {
        Self::con_conviven(kv, (capacidad, estimados), modelo, HashSet::new())
    }

    /// Crea un turno que puede compartir espacio con los modelos indicados si hay uno en curso.
    pub(super) fn con_conviven(
        kv: &'k PresupuestoKV,
        (capacidad, estimados): (u64, u64),
        modelo: &str,
        conviven: HashSet<String>,
    ) -> Self {
        Self {
            kv,
            numero: kv.siguiente.fetch_add(1, Ordering::Relaxed),
            capacidad,
            estimados,
            modelo: modelo.to_owned(),
            conviven,
            en_marcha: None,
            coste: estimados.saturating_add(MARGEN_GENERACION_KV),
            admitido: false,
            cargando: false,
            esperado: 0.0,
            ocupado: None,
            llegada: SystemTime::now(),
            queda: OCIOSO_PARA_CAMBIAR,
            respondiendo: None,
        }
    }

    /// Con su modelo ya en marcha no espera a que se encienda otro: ese no le quita nada.
    pub(super) fn si_en_marcha(mut self, mira: impl Fn() -> bool + Send + Sync + 'k) -> Self {
        self.en_marcha = Some(Box::new(mira));
        self
    }

    /// `espera_a_que_cargue(True)`: su modelo se está encendiendo. Mientras, no le quita nada a otro ya en marcha.
    pub(super) fn empieza_a_cargar(&mut self) {
        if self.admitido && !self.cargando {
            self.cargando = true;
            self.apuntar_carga(|cuantas| cuantas + 1);
        }
    }

    /// `espera_a_que_cargue(False)`: su modelo ya atiende.
    pub(super) fn deja_de_cargar(&mut self) {
        if self.admitido && self.cargando {
            self.cargando = false;
            self.apuntar_carga(|cuantas| cuantas.saturating_sub(1));
        }
    }

    fn apuntar_carga(&self, cambia: impl Fn(u64) -> u64) {
        if let Some(grupo) = self.kv.bloquear().grupos.get_mut(&self.modelo) {
            grupo.cargando = cambia(grupo.cargando);
        }
        self.kv.cambio.notify_all();
    }

    /// `gastar(inicio)`: descuenta del plazo lo esperado desde `inicio`.
    pub(super) fn gastar(&mut self, inicio: Instant) {
        self.queda = self.queda.saturating_sub(inicio.elapsed());
    }

    /// `responde(gestor)`: su modelo ya atiende: hasta que acabe cuenta como una respuesta suya y nadie lo apaga.
    pub(super) fn responde(&mut self, respuestas: &Arc<Respuestas>) {
        let modelo = &self.modelo;
        self.respondiendo
            .get_or_insert_with(|| respuestas.contar(modelo));
    }

    /// `deja_de_responder()`: su modelo se está encendiendo otra vez, o no está.
    pub(super) fn deja_de_responder(&mut self) {
        self.respondiendo = None;
    }

    /// `esperar(abandonado)`: bloquea hasta que quepa (`true`) o hasta que el cliente se vaya
    /// (`false`), mirando `abandonado` al menos cada segundo. Detrás de otra petición a su modelo espera lo que haga
    /// falta; detrás de otro modelo que no convive, lo que le `queda`, y `ocupado` dice cuál. Si el suyo ya está en
    /// marcha, no espera ni a uno que aún se enciende ni a quien hace cola por otro.
    pub(super) fn esperar(&mut self, abandonado: &AtomicBool) -> bool {
        let inicio = Instant::now();
        let mut en_marcha = self.en_marcha.is_none().then_some(false);
        let mut kv = self.kv.bloquear();
        kv.cola.push_back((self.numero, self.modelo.clone()));
        while !abandonado.load(Ordering::SeqCst) {
            let ya = en_marcha == Some(true);
            let estorba = kv
                .grupos
                .iter()
                .filter(|(_, grupo)| !ya || grupo.cargando < grupo.activas)
                .map(|(modelo, _)| modelo)
                .find(|modelo| *modelo != &self.modelo && !self.conviven.contains(*modelo))
                .cloned();
            let mut delante = kv.cola.iter().filter(|(_, m)| !ya || *m == self.modelo);
            let le_toca = delante.next().is_some_and(|(n, _)| *n == self.numero);
            let cabe_en_su_kv = kv
                .grupos
                .get(&self.modelo)
                .is_none_or(|grupo| grupo.en_uso.saturating_add(self.coste) <= self.capacidad);
            if le_toca && estorba.is_none() && cabe_en_su_kv {
                kv.cola.retain(|(n, _)| *n != self.numero);
                let grupo = kv.grupos.entry(self.modelo.clone()).or_default();
                grupo.activas += 1;
                grupo.en_uso = grupo.en_uso.saturating_add(self.coste);
                self.admitido = true;
                // Un rechazo a otro mientras hacía cola no habla de ahora.
                self.llegada = SystemTime::now();
                self.esperado = inicio.elapsed().as_secs_f64();
                self.kv.cambio.notify_all();
                return true;
            }
            if en_marcha.is_none() && (estorba.is_some() || !le_toca) {
                drop(kv);
                let desde = Instant::now();
                en_marcha = Some(self.en_marcha.as_ref().is_some_and(|mira| mira()));
                self.gastar(desde);
                kv = self.kv.bloquear();
                continue;
            }
            if estorba.is_some() && self.queda.is_zero() {
                self.ocupado = estorba;
                break;
            }
            let desde = Instant::now();
            let vuelta = Duration::from_secs(1);
            let vuelta = if estorba.is_some() {
                vuelta.min(self.queda)
            } else {
                vuelta
            };
            kv = self
                .kv
                .cambio
                .wait_timeout(kv, vuelta)
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .0;
            if estorba.is_some() {
                self.gastar(desde);
            }
        }
        kv.cola.retain(|(n, _)| *n != self.numero);
        self.kv.cambio.notify_all();
        false
    }
}

impl Drop for Turno<'_> {
    /// `soltar()`.
    fn drop(&mut self) {
        if !self.admitido {
            return;
        }
        let mut kv = self.kv.bloquear();
        if let Some(grupo) = kv.grupos.get_mut(&self.modelo) {
            grupo.activas = grupo.activas.saturating_sub(1);
            grupo.en_uso = grupo.en_uso.saturating_sub(self.coste);
            grupo.cargando = grupo.cargando.saturating_sub(u64::from(self.cargando));
            if grupo.activas == 0 {
                kv.grupos.remove(&self.modelo);
            }
        }
        self.admitido = false;
        self.kv.cambio.notify_all();
    }
}

/// `tokens_estimados(crudo)`: los tokens del prompt por lo alto; cada imagen en base64 cuenta
/// `TOKENS_POR_IMAGEN` y sus bytes no cuentan como texto.
pub(super) fn tokens_estimados(crudo: &[u8]) -> u64 {
    let (mut imagenes, mut bytes_imagen) = (0, 0);
    let mut resto = crudo;
    while let Some((inicio, largo)) = imagen_base64(resto) {
        imagenes += 1;
        bytes_imagen += largo;
        resto = &resto[inicio + largo..];
    }
    let total = (crudo.len() - bytes_imagen) / CARACTERES_POR_TOKEN + imagenes * TOKENS_POR_IMAGEN;
    u64::try_from(total).unwrap_or(u64::MAX)
}

/// La primera coincidencia de `IMAGEN_BASE64`
/// (`data:image/[\w.+-]+;base64,[A-Za-z0-9+/=]+`, sobre bytes): su comienzo y su largo.
fn imagen_base64(datos: &[u8]) -> Option<(usize, usize)> {
    const PREFIJO: &[u8] = b"data:image/";
    let mut desde = 0;
    while let Some(pos) = datos[desde..]
        .windows(PREFIJO.len())
        .position(|v| v == PREFIJO)
    {
        let inicio = desde + pos;
        let tras = &datos[inicio + PREFIJO.len()..];
        let tipo = tras
            .iter()
            .take_while(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'+' | b'-'))
            .count();
        let sigue = &tras[tipo..];
        if tipo > 0 && sigue.starts_with(b";base64,") {
            let datos_b64 = sigue[8..]
                .iter()
                .take_while(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'='))
                .count();
            if datos_b64 > 0 {
                return Some((inicio, PREFIJO.len() + tipo + 8 + datos_b64));
            }
        }
        desde = inicio + 1;
    }
    None
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_tokens_descuentan_las_imagenes() {
        assert_eq!(tokens_estimados(b"abcdefg"), 2);
        let imagen = b"[\"data:image/png;base64,AAAA\", \"data:image/;base64,B\"]";
        let texto = imagen.len() - "data:image/png;base64,AAAA".len();
        let esperado = u64::try_from(texto / 3).unwrap_or_default() + 4096;
        assert_eq!(tokens_estimados(imagen), esperado);
    }

    #[test]
    fn la_cola_respeta_el_orden_y_el_modelo() {
        let kv = PresupuestoKV::default();
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(&kv, (1 << 60, 10), "a");
        assert!(primero.esperar(&nunca));
        let abandonado = AtomicBool::new(true);
        let mut otro = Turno::nuevo(&kv, (1 << 60, 10), "b");
        assert!(!otro.esperar(&abandonado));
        assert_eq!(kv.estado()["activas"], 1);
        drop(primero);
        assert_eq!(
            kv.estado(),
            json!({"en_uso": 0, "activas": 0, "en_cola": 0})
        );
    }

    /// Detrás de otro modelo que no convive se espera un plazo y se sabe cuál es; detrás del mismo, lo que haga falta.
    #[test]
    fn otro_modelo_ocupado_se_dice_y_el_mismo_se_espera() {
        let kv = PresupuestoKV::default();
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(&kv, (1, 1), "a");
        assert!(primero.esperar(&nunca));
        let mut otro = Turno::nuevo(&kv, (1, 1), "b");
        let desde = Instant::now();
        assert!(!otro.esperar(&nunca));
        let tardo = desde.elapsed();
        assert!(
            tardo >= OCIOSO_PARA_CAMBIAR && tardo < OCIOSO_PARA_CAMBIAR * 3,
            "{tardo:?}"
        );
        assert!(otro.queda.is_zero());
        assert_eq!(otro.ocupado.as_deref(), Some("a"));
        assert_eq!(kv.estado()["en_cola"], 0);
        std::thread::scope(|hilos| {
            hilos.spawn(move || {
                std::thread::sleep(OCIOSO_PARA_CAMBIAR * 2);
                drop(primero);
            });
            let mut mismo = Turno::nuevo(&kv, (1, 1), "a");
            assert!(mismo.esperar(&nunca));
            assert!(mismo.ocupado.is_none());
        });
    }

    #[test]
    fn una_respuesta_cuenta_desde_que_su_modelo_atiende_hasta_que_acaba() {
        let (kv, respuestas) = (PresupuestoKV::default(), Arc::<Respuestas>::default());
        let hay = |esperadas: Value| assert_eq!(Value::Object(respuestas.todas()), esperadas);
        let nunca = AtomicBool::new(false);
        let mut uno = Turno::nuevo(&kv, (1 << 60, 1), "a");
        let mut dos = Turno::nuevo(&kv, (1 << 60, 1), "a");
        assert!(uno.esperar(&nunca) && dos.esperar(&nunca));
        hay(json!({}));
        uno.responde(&respuestas);
        uno.responde(&respuestas);
        dos.responde(&respuestas);
        assert_eq!(respuestas.de("a"), 2);
        dos.deja_de_responder();
        hay(json!({"a": 1}));
        let otra = respuestas.contar("b");
        hay(json!({"a": 1, "b": 1}));
        drop((uno, otra));
        hay(json!({}));
    }

    /// Con la caché KV unificada, dos peticiones del mismo modelo que no caben juntas esperan una a
    /// otra; la de un servidor dedicado, con su propio presupuesto, entra a la vez.
    #[test]
    fn la_capacidad_limita_y_cada_dedicado_tiene_la_suya() {
        let kv = PresupuestoKV::default();
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(&kv, (20_000, 10), "a");
        assert!(primero.esperar(&nunca));
        let abandonado = AtomicBool::new(false);
        let no_cabe = std::thread::scope(|hilos| {
            hilos.spawn(|| {
                std::thread::sleep(Duration::from_millis(300));
                abandonado.store(true, Ordering::SeqCst);
            });
            Turno::nuevo(&kv, (20_000, 10), "a").esperar(&abandonado)
        });
        assert!(!no_cabe);
        let suyo = PresupuestoKV::default();
        let mut dedicado = Turno::nuevo(&suyo, (20_000, 10), "b");
        assert!(dedicado.esperar(&nunca));
        assert_eq!(kv.estado()["activas"], 1);
        assert_eq!(suyo.estado()["activas"], 1);
    }
}
