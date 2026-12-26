//! Cuándo se usó cada modelo y quién lo está usando (`retencion.ultimo_uso` y `retencion.reservado`): lo que decide a
//! cuál se apaga para hacer sitio a otro.
//!
//! En `~/.config/modelos-locales/uso/` hay tres archivos por modelo: `<id>.json`, las peticiones de cada proceso, que el
//! reposo limpia al acabar los procesos, y `<id>.ultimo` y `<id>.remoto`, dos marcas vacías cuya fecha es la de su última
//! petición y la de la última que llegó de otro equipo.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::util;
use serde_json::Value;

use super::ajenos::proceso_vivo;
use super::asegurar::error_py;
use super::probar::id_valido;
use crate::modelos_control::retencion;

/// `RESERVA_S`: lo que un agente puede tardar entre dos peticiones sin que otro modelo le quite el sitio al suyo.
const RESERVA_S: f64 = 300.0;

/// Con quién se identifica lo que llega de otro equipo por el túnel, que no es un proceso.
const REMOTO: &str = "remoto";

/// La carpeta de los registros de uso.
pub(super) fn carpeta(home: &Path) -> PathBuf {
    home.join(".config/modelos-locales/uso")
}

/// Las marcas de una petición de este equipo y las de una que llega de otro.
pub(super) const DE_AQUI: &[&str] = &["ultimo"];
pub(super) const DE_OTRO_EQUIPO: &[&str] = &["ultimo", REMOTO];

/// Pone en la hora de ahora esas `marcas` de `ident`. El error, como lo dice Python.
pub(super) fn marcar(carpeta: &Path, ident: &str, marcas: &[&str]) -> Result<(), String> {
    marcas.iter().try_for_each(|marca| {
        // Sin `join`: un `ident` que empieza por `/` saldría de la carpeta.
        let ruta = format!("{}/{ident}.{marca}", carpeta.display());
        std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&ruta)
            .and_then(|archivo| archivo.set_modified(SystemTime::now()))
            .map_err(|error| error_py(&error, &ruta))
    })
}

/// Los usos de los modelos del equipo, leídos de su carpeta.
pub(super) struct Usos {
    carpeta: PathBuf,
}

impl Usos {
    pub(super) fn de(home: &Path) -> Self {
        Self {
            carpeta: carpeta(home),
        }
    }

    /// `ultimo_uso(ident)`: su última petición, en segundos desde 1970.
    fn ultimo(&self, ident: &str) -> Option<i64> {
        self.por_proceso(ident)
            .into_values()
            .map(|(ts, _)| ts)
            .chain(self.fecha(ident, "ultimo"))
            .max()
    }

    /// `usado_o_encendido(ident, carga)`: cuándo se usó por última vez o, si es después, cuándo se encendió (`desde`); el que
    /// tenga menos es el que menos falta hace. 0 si no se sabe.
    pub(super) fn usado_o_encendido(&self, ident: &str, desde: Option<i64>) -> i64 {
        let usado = self.ultimo(ident);
        usado.max(desde.and_then(fiable)).unwrap_or_default()
    }

    /// `reservado(ident, entrante)`: si un agente está usando `ident` aunque ahora no espere respuesta: entre dos
    /// peticiones ejecuta sus herramientas. Cuenta quien lo pidió hace poco y sigue abierto. Quien después pidió
    /// `entrante` cambió de modelo y ya no lo retiene; una sesión que lleva rato sin pedir nada, tampoco.
    pub(super) fn reservado(&self, ident: &str, entrante: &str) -> bool {
        let despues = self.clientes(entrante);
        self.clientes(ident).into_iter().any(|(quien, ts)| {
            util::reciente(segundos(ts), RESERVA_S, ahora())
                && despues.get(&quien).is_none_or(|luego| ts > *luego)
        })
    }

    /// La última petición de cada programa abierto que usa `ident` y la del otro equipo.
    fn clientes(&self, ident: &str) -> BTreeMap<String, i64> {
        let mut clientes: BTreeMap<String, i64> = self
            .por_proceso(ident)
            .into_iter()
            .filter(|(pid, (_, uso))| {
                pid.parse::<u32>()
                    .is_ok_and(|pid| proceso_vivo(pid) && retencion::es_el_mismo(pid.into(), uso))
            })
            .map(|(pid, (ts, _))| (pid, ts))
            .collect();
        clientes.extend(self.fecha(ident, REMOTO).map(|ts| (REMOTO.to_owned(), ts)));
        clientes
    }

    /// La última petición de cada proceso, vivo o no, y todo lo que se apuntó de ella. Un registro que no se entiende no
    /// dice nada.
    fn por_proceso(&self, ident: &str) -> BTreeMap<String, (i64, Value)> {
        let datos = self
            .ruta(ident, "json")
            .and_then(|ruta| std::fs::read(ruta).ok())
            .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok());
        let Some(Value::Object(datos)) = datos else {
            return BTreeMap::new();
        };
        datos
            .into_iter()
            .filter_map(|(pid, uso)| Some((pid, (fiable(uso.get("ts")?.as_i64()?)?, uso))))
            .collect()
    }

    fn fecha(&self, ident: &str, marca: &str) -> Option<i64> {
        fecha_de_uso(&self.ruta(ident, marca)?)
    }

    fn ruta(&self, ident: &str, marca: &str) -> Option<PathBuf> {
        id_valido(ident).then(|| self.carpeta.join(format!("{ident}.{marca}")))
    }
}

/// `fecha_de_uso(ruta)`: cuándo se tocó por última vez el archivo `ruta`, si es de fiar.
pub(super) fn fecha_de_uso(ruta: &Path) -> Option<i64> {
    let modificado = std::fs::metadata(ruta).ok()?.modified().ok()?;
    let desde = modificado.duration_since(UNIX_EPOCH).ok()?;
    fiable(i64::try_from(desde.as_secs()).ok()?)
}

/// `_fiable(marca)`: `None` si es del futuro: se escribió con el reloj adelantado y no dice cuándo fue, solo que fue antes
/// de ponerlo en hora. Creerla dejaría a ese modelo como el recién usado hasta que la hora la alcanzase.
fn fiable(marca: i64) -> Option<i64> {
    util::reciente(segundos(marca), f64::INFINITY, ahora()).then_some(marca)
}

fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// Unos segundos desde 1970 como número con decimales: caben exactos.
fn segundos(ts: i64) -> f64 {
    brida_nucleo::memoria::exacto(ts).unwrap_or_default()
}

#[cfg(test)]
mod pruebas {
    use std::time::Duration;

    use serde_json::json;

    use super::super::banco::{Banco, Contesta, Motor, RUTAS, hasta, pedir, peticion_a};
    use super::*;

    /// También al acabar: la marca de una respuesta larga es la de su final.
    #[test]
    fn se_apunta_al_empezar_y_al_acabar_por_cualquier_ruta() {
        for ruta in RUTAS {
            let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::from_secs(1)));
            let catalogo =
                json!({"alfa": {"motor": "llamacpp", "compartido": {"puerto": alfa.puerto}}});
            let banco = Banco::nuevo(&catalogo, Vec::new());
            let marca = carpeta(banco.gestor.home()).join("alfa.ultimo");
            let fecha = || std::fs::metadata(&marca).and_then(|m| m.modified()).ok();
            let puerto = banco.escuchar("omp").puerto;
            let al_empezar = std::thread::scope(|hilos| {
                hilos.spawn(|| pedir(puerto, ruta, &peticion_a("alfa")));
                alfa.esperar_a_que_responda();
                fecha()
            });
            assert!(al_empezar.is_some(), "{ruta}");
            hasta(|| fecha() > al_empezar);
        }
    }

    #[test]
    fn un_identificador_no_sale_de_la_carpeta() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let usos = Usos::de(banco.gestor.home());
        assert!(!super::super::chat::uso::marcar_uso(
            &banco.gestor,
            "../fuera"
        ));
        assert!(super::super::chat::uso::marcar_uso(&banco.gestor, "/x"));
        assert!(carpeta(banco.gestor.home()).join("x.ultimo").exists());
        assert_eq!(usos.ultimo("../fuera"), None);
        assert!(
            !usos.reservado("alfa", "beta"),
            "sin registros nadie lo usa"
        );
    }
}
