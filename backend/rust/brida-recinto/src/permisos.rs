//! A qué sitios de internet puede salir cada tarea: lo que ha dicho la persona y lo que falta por contestar.
//!
//! Vive en dos archivos junto al almacén, donde el recinto no llega: el de la tarea, con sus preguntas, y el del proyecto, que
//! vale para todas las suyas. El cuidador pregunta ([`Permisos::pedir`]) y la persona contesta desde Brida o la consola.

use std::path::{Path, PathBuf};
use std::str::FromStr as _;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::{Cerrojo, Error, util};
use serde_json::{Map, Value, json};

use crate::destino::Destino;

/// Lo que se espera a la persona antes de contestar que no.
pub const PLAZO: Duration = Duration::from_secs(45);
/// Cada cuánto se mira si ha contestado.
const MIRADA: Duration = Duration::from_millis(200);
/// Preguntas a la vista a la vez. Un programa que pide más no las llena de ruido para colar una.
const TOPE_PREGUNTAS: usize = 20;
/// Entradas del registro que se guardan.
const TOPE_REGISTRO: usize = 500;

/// Para quién vale una respuesta.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ambito {
    /// Solo esta tarea.
    Tarea,
    /// Todas las del proyecto, también las que vengan.
    Proyecto,
}

/// Lo que dice la persona de un destino.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Respuesta {
    /// Que sí.
    Permitir,
    /// Que no.
    Negar,
}

/// Cómo acaba una petición de salida.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Resultado {
    /// Puede salir.
    Permitido,
    /// La persona ha dicho que no.
    Negado,
    /// Nadie ha contestado a tiempo.
    SinRespuesta,
}

/// Los permisos de una tarea.
#[derive(Debug, Clone)]
pub struct Permisos {
    tarea: PathBuf,
    proyecto: PathBuf,
    plazo: Duration,
}

impl Permisos {
    /// Los de la tarea que guarda sus respuestas en `tarea`, dentro del proyecto que las guarda en `proyecto`.
    pub fn nuevos(tarea: impl Into<PathBuf>, proyecto: impl Into<PathBuf>) -> Self {
        Self {
            tarea: tarea.into(),
            proyecto: proyecto.into(),
            plazo: PLAZO,
        }
    }

    /// Cambia lo que se espera a la persona.
    #[must_use]
    pub fn con_plazo(mut self, plazo: Duration) -> Self {
        self.plazo = plazo;
        self
    }

    /// Pregunta por `destino` y espera la respuesta. Lo ya contestado sale al momento, y lo que nadie contestó también: un
    /// programa que reintenta no se queda colgado otros 45 segundos por cada intento.
    ///
    /// # Errors
    ///
    /// `Io` si no se pueden leer o guardar los permisos: sin ellos no se sale.
    pub fn pedir(&self, destino: &Destino) -> Result<Resultado, Error> {
        let clave = destino.to_string();
        if let Some(resultado) = self.decidido(&clave)? {
            return Ok(resultado);
        }
        let vence = Instant::now() + self.plazo;
        if !self.preguntar(&clave)? {
            return Ok(Resultado::SinRespuesta);
        }
        while Instant::now() < vence {
            thread::sleep(MIRADA);
            if let Some(resultado) = self.decidido(&clave)? {
                return Ok(resultado);
            }
        }
        self.vencer(&clave)
    }

    /// Guarda lo que dice la persona de `destino`. Vale desde la siguiente conexión.
    ///
    /// # Errors
    ///
    /// `Io` si no se pueden guardar los permisos.
    pub fn responder(
        &self,
        destino: &Destino,
        respuesta: Respuesta,
        ambito: Ambito,
    ) -> Result<(), Error> {
        let clave = destino.to_string();
        let (pone, quita) = match respuesta {
            Respuesta::Permitir => ("permitidos", "negados"),
            Respuesta::Negar => ("negados", "permitidos"),
        };
        if ambito == Ambito::Proyecto {
            cambiar(&self.proyecto, |datos| {
                quitar(datos, quita, &clave);
                poner(datos, pone, &clave);
            })?;
        }
        cambiar(&self.tarea, |datos| {
            quitar(datos, "negados", &clave);
            quitar(datos, "permitidos", &clave);
            // Con el sí del proyecto no hace falta repetirlo en la tarea; así, quitarlo del proyecto lo quita de verdad.
            if ambito == Ambito::Tarea {
                poner(datos, pone, &clave);
            }
            let tarde = lista(datos, "preguntas")
                .iter()
                .any(|p| p["destino"] == clave && p["estado"] == "sin_respuesta");
            retirar_pregunta(datos, &clave);
            if tarde && respuesta == Respuesta::Permitir {
                poner(datos, "avisos", &clave);
            }
            apuntar(datos, &clave, pone, ambito);
        })
    }

    /// Lo que la persona permitió cuando ya se había contestado que no. Se entrega una sola vez, para decírselo al agente al
    /// empezar el turno siguiente.
    ///
    /// # Errors
    ///
    /// `Io` si no se pueden leer o guardar los permisos.
    pub fn recoger_avisos(&self) -> Result<Vec<String>, Error> {
        let del_proyecto = textos(&leer(&self.proyecto)?, "permitidos");
        let mut avisos = Vec::new();
        cambiar(&self.tarea, |datos| {
            // La persona pudo permitirlo para todo el proyecto desde otra tarea.
            pasar_a_avisos(datos, &del_proyecto);
            avisos = textos(datos, "avisos");
            datos.remove("avisos");
        })?;
        Ok(avisos)
    }

    /// Todo lo que enseña la pantalla: preguntas, respuestas y registro.
    ///
    /// # Errors
    ///
    /// `Io` si hay permisos guardados y no se pueden leer.
    pub fn ver(&self) -> Result<Value, Error> {
        let tarea = leer(&self.tarea)?;
        let proyecto = leer(&self.proyecto)?;
        let de = |datos: &Map<String, Value>| json!({"permitidos": textos(datos, "permitidos"), "negados": textos(datos, "negados")});
        let contestados = [
            textos(&proyecto, "permitidos"),
            textos(&proyecto, "negados"),
        ]
        .concat();
        let preguntas: Vec<&Value> = lista(&tarea, "preguntas")
            .iter()
            .filter(|p| !contestados.iter().any(|d| p["destino"] == *d))
            .collect();
        Ok(json!({
            "plazo_s": self.plazo.as_secs(),
            "preguntas": preguntas,
            "tarea": de(&tarea),
            "proyecto": de(&proyecto),
            "avisos": textos(&tarea, "avisos"),
            "registro": lista(&tarea, "registro"),
        }))
    }

    /// Al volver a abrir la tarea, quita las preguntas de la otra vez: si hace falta lo mismo, se pregunta de nuevo, con su plazo
    /// entero. Lo que se permitió entretanto para todo el proyecto queda como aviso.
    pub(crate) fn retomar(&self) -> Result<(), Error> {
        if !self.tarea.exists() {
            return Ok(());
        }
        let del_proyecto = textos(&leer(&self.proyecto)?, "permitidos");
        cambiar(&self.tarea, |datos| {
            pasar_a_avisos(datos, &del_proyecto);
            datos.remove("preguntas");
        })
    }

    /// Lo que ya se sabe de un destino. En la tarea manda sobre el proyecto, y el no, sobre el sí.
    fn decidido(&self, clave: &str) -> Result<Option<Resultado>, Error> {
        let tarea = leer(&self.tarea)?;
        let proyecto = leer(&self.proyecto)?;
        for datos in [&tarea, &proyecto] {
            if textos(datos, "negados").iter().any(|d| d == clave) {
                return Ok(Some(Resultado::Negado));
            }
            if textos(datos, "permitidos").iter().any(|d| d == clave) {
                return Ok(Some(Resultado::Permitido));
            }
        }
        let vencida = lista(&tarea, "preguntas")
            .iter()
            .any(|p| p["destino"] == clave && p["estado"] == "sin_respuesta");
        Ok(vencida.then_some(Resultado::SinRespuesta))
    }

    /// Deja la pregunta a la vista. `false` si ya hay demasiadas.
    fn preguntar(&self, clave: &str) -> Result<bool, Error> {
        let mut cabe = true;
        cambiar(&self.tarea, |datos| {
            let preguntas = lista_mut(datos, "preguntas");
            if preguntas.iter().any(|p| p["destino"] == clave) {
                return;
            }
            cabe = preguntas.len() < TOPE_PREGUNTAS;
            if cabe {
                let ahora = ahora();
                preguntas.push(
                    json!({"destino": clave, "estado": "esperando", "desde": ahora,
                    "vence": ahora + self.plazo.as_secs()}),
                );
            }
        })?;
        Ok(cabe)
    }

    /// Se acabó el plazo: queda apuntado, salvo que la persona haya contestado justo ahora.
    fn vencer(&self, clave: &str) -> Result<Resultado, Error> {
        cambiar(&self.tarea, |datos| {
            let mut cambia = false;
            for pregunta in lista_mut(datos, "preguntas") {
                if pregunta["destino"] == clave && pregunta["estado"] == "esperando" {
                    pregunta["estado"] = json!("sin_respuesta");
                    cambia = true;
                }
            }
            if cambia {
                apuntar(datos, clave, "sin_respuesta", Ambito::Tarea);
            }
        })?;
        Ok(self.decidido(clave)?.unwrap_or(Resultado::SinRespuesta))
    }
}

/// Lee, cambia y guarda sin que nadie se cuele en medio.
fn cambiar(ruta: &Path, cambio: impl FnOnce(&mut Map<String, Value>)) -> Result<(), Error> {
    if let Some(carpeta) = ruta.parent() {
        std::fs::create_dir_all(carpeta)
            .map_err(|causa| Error::io(format!("crear {}", carpeta.display()), causa))?;
    }
    let _cerrojo = Cerrojo::tomar(&ruta.with_extension("lock"))?;
    let mut datos = leer(ruta)?;
    cambio(&mut datos);
    datos.insert("version_contrato".to_owned(), json!(1));
    util::guardar_json(ruta, &Value::Object(datos), None)
}

/// Lo guardado; vacío si aún no hay nada. Uno que no se entiende es un error, no un permiso.
fn leer(ruta: &Path) -> Result<Map<String, Value>, Error> {
    let texto = match std::fs::read(ruta) {
        Ok(texto) => texto,
        Err(causa) if causa.kind() == std::io::ErrorKind::NotFound => return Ok(Map::new()),
        Err(causa) => return Err(Error::io(format!("leer {}", ruta.display()), causa)),
    };
    serde_json::from_slice(&texto)
        .map_err(|causa| Error::io(format!("leer {}", ruta.display()), causa.into()))
}

fn lista<'a>(datos: &'a Map<String, Value>, clave: &str) -> &'a [Value] {
    datos
        .get(clave)
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
}

fn lista_mut<'a>(datos: &'a mut Map<String, Value>, clave: &str) -> &'a mut Vec<Value> {
    let entrada = datos.entry(clave).or_insert_with(|| json!([]));
    if !entrada.is_array() {
        *entrada = json!([]);
    }
    entrada
        .as_array_mut()
        .unwrap_or_else(|| unreachable!("se acaba de poner una lista en {clave}"))
}

/// Los destinos de una lista que siguen siendo válidos.
fn textos(datos: &Map<String, Value>, clave: &str) -> Vec<String> {
    lista(datos, clave)
        .iter()
        .filter_map(Value::as_str)
        .filter(|texto| Destino::from_str(texto).is_ok())
        .map(str::to_owned)
        .collect()
}

fn poner(datos: &mut Map<String, Value>, clave: &str, destino: &str) {
    let valores = lista_mut(datos, clave);
    if !valores.iter().any(|v| v == destino) {
        valores.push(json!(destino));
    }
}

fn quitar(datos: &mut Map<String, Value>, clave: &str, destino: &str) {
    lista_mut(datos, clave).retain(|v| v != destino);
}

fn retirar_pregunta(datos: &mut Map<String, Value>, destino: &str) {
    lista_mut(datos, "preguntas").retain(|p| p["destino"] != destino);
}

/// Las preguntas sin contestar que el proyecto ya permite dejan de serlo y pasan a contarse.
fn pasar_a_avisos(datos: &mut Map<String, Value>, del_proyecto: &[String]) {
    for destino in del_proyecto {
        let preguntas = lista_mut(datos, "preguntas");
        let antes = preguntas.len();
        preguntas.retain(|p| p["destino"] != *destino || p["estado"] != "sin_respuesta");
        if preguntas.len() < antes {
            poner(datos, "avisos", destino);
        }
    }
}

fn apuntar(datos: &mut Map<String, Value>, destino: &str, que: &str, ambito: Ambito) {
    let ambito = match ambito {
        Ambito::Tarea => "tarea",
        Ambito::Proyecto => "proyecto",
    };
    let registro = lista_mut(datos, "registro");
    registro.push(json!({"destino": destino, "que": que, "ambito": ambito, "cuando": ahora()}));
    let sobran = registro.len().saturating_sub(TOPE_REGISTRO);
    registro.drain(..sobran);
}

fn ahora() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Carpeta(PathBuf);

    impl Carpeta {
        fn nueva(nombre: &str) -> Self {
            let ruta = std::env::temp_dir()
                .join(format!("brida-permisos-{}-{nombre}", std::process::id()));
            std::fs::create_dir_all(&ruta).expect("carpeta");
            Self(ruta)
        }

        /// Los permisos de una tarea del mismo proyecto, con un plazo corto.
        fn tarea(&self, nombre: &str) -> Permisos {
            Permisos::nuevos(self.0.join(nombre), self.0.join("proyecto.json"))
                .con_plazo(Duration::from_millis(400))
        }
    }

    impl Drop for Carpeta {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn destino(texto: &str) -> Destino {
        texto.parse().expect(texto)
    }

    #[test]
    fn sin_respuesta_se_dice_que_no_una_vez_y_el_si_tardio_se_avisa_una_vez() {
        let carpeta = Carpeta::nueva("tarde");
        let tarea = carpeta.tarea("a.json");
        let npm = destino("registry.npmjs.org");
        assert_eq!(tarea.pedir(&npm).expect("pedir"), Resultado::SinRespuesta);
        let antes = Instant::now();
        assert_eq!(tarea.pedir(&npm).expect("pedir"), Resultado::SinRespuesta);
        assert!(
            antes.elapsed() < Duration::from_millis(200),
            "vuelve a esperar"
        );
        assert_eq!(
            tarea.ver().expect("ver")["preguntas"][0]["estado"],
            "sin_respuesta"
        );

        tarea
            .responder(&npm, Respuesta::Permitir, Ambito::Tarea)
            .expect("permitir");
        assert_eq!(tarea.pedir(&npm).expect("pedir"), Resultado::Permitido);
        assert_eq!(
            tarea.recoger_avisos().expect("avisos"),
            ["registry.npmjs.org"]
        );
        assert!(
            tarea.recoger_avisos().expect("avisos").is_empty(),
            "se avisa dos veces"
        );
        let que: Vec<Value> = lista(&leer(&carpeta.0.join("a.json")).expect("leer"), "registro")
            .iter()
            .map(|r| r["que"].clone())
            .collect();
        assert_eq!(que, ["sin_respuesta", "permitidos"]);
    }

    #[test]
    fn la_respuesta_a_tiempo_sigue_sin_esperar_al_plazo() {
        let carpeta = Carpeta::nueva("tiempo");
        let tarea = carpeta.tarea("a.json").con_plazo(Duration::from_secs(30));
        let persona = tarea.clone();
        let contesta = thread::spawn(move || {
            while persona.ver().expect("ver")["preguntas"][0]["estado"] != "esperando" {
                thread::sleep(Duration::from_millis(20));
            }
            persona
                .responder(&destino("crates.io"), Respuesta::Permitir, Ambito::Tarea)
                .expect("permitir");
        });
        let antes = Instant::now();
        assert_eq!(
            tarea.pedir(&destino("crates.io")).expect("pedir"),
            Resultado::Permitido
        );
        assert!(antes.elapsed() < Duration::from_secs(10), "no se entera");
        contesta.join().expect("la persona");
        assert!(
            tarea.recoger_avisos().expect("avisos").is_empty(),
            "no llegó tarde"
        );
    }

    #[test]
    fn el_permiso_del_proyecto_vale_para_todas_y_la_tarea_puede_negarlo() {
        let carpeta = Carpeta::nueva("proyecto");
        let (una, otra) = (carpeta.tarea("a.json"), carpeta.tarea("b.json"));
        let pypi = destino("pypi.org");
        assert_eq!(otra.pedir(&pypi).expect("pedir"), Resultado::SinRespuesta);
        una.responder(&pypi, Respuesta::Permitir, Ambito::Proyecto)
            .expect("permitir");
        assert_eq!(otra.pedir(&pypi).expect("pedir"), Resultado::Permitido);
        assert_eq!(
            otra.ver().expect("ver")["preguntas"],
            json!([]),
            "sigue preguntando"
        );
        assert_eq!(otra.recoger_avisos().expect("avisos"), ["pypi.org"]);

        otra.responder(&pypi, Respuesta::Negar, Ambito::Tarea)
            .expect("negar");
        assert_eq!(otra.pedir(&pypi).expect("pedir"), Resultado::Negado);
        assert_eq!(una.pedir(&pypi).expect("pedir"), Resultado::Permitido);
        // Otro puerto es otro servidor.
        assert_eq!(
            una.pedir(&destino("pypi.org:22")).expect("pedir"),
            Resultado::SinRespuesta
        );
    }

    #[test]
    fn al_reabrir_se_vuelve_a_preguntar_y_no_se_pierde_lo_permitido_entretanto() {
        let carpeta = Carpeta::nueva("reabrir");
        let (una, otra) = (carpeta.tarea("a.json"), carpeta.tarea("b.json"));
        for sitio in ["pypi.org", "crates.io"] {
            assert_eq!(
                una.pedir(&destino(sitio)).expect("pedir"),
                Resultado::SinRespuesta
            );
        }
        otra.responder(&destino("pypi.org"), Respuesta::Permitir, Ambito::Proyecto)
            .expect("permitir");
        una.retomar().expect("retomar");
        assert_eq!(una.ver().expect("ver")["preguntas"], json!([]));
        assert_eq!(una.recoger_avisos().expect("avisos"), ["pypi.org"]);
        let antes = Instant::now();
        assert_eq!(
            una.pedir(&destino("crates.io")).expect("pedir"),
            Resultado::SinRespuesta
        );
        assert!(
            antes.elapsed() >= Duration::from_millis(400),
            "contesta sin preguntar"
        );
    }

    #[test]
    fn un_archivo_que_no_se_entiende_no_da_permiso() {
        let carpeta = Carpeta::nueva("roto");
        let tarea = carpeta.tarea("a.json");
        std::fs::write(carpeta.0.join("proyecto.json"), "{\"permitidos\": [").expect("romper");
        assert!(tarea.pedir(&destino("a.com")).is_err());
    }

    #[test]
    fn no_se_llena_la_pantalla_de_preguntas() {
        let carpeta = Carpeta::nueva("ruido");
        let tarea = carpeta.tarea("a.json").con_plazo(Duration::ZERO);
        for n in 0..TOPE_PREGUNTAS + 5 {
            let sitio = destino(&format!("s{n}.com"));
            assert_eq!(tarea.pedir(&sitio).expect("pedir"), Resultado::SinRespuesta);
        }
        let ver = tarea.ver().expect("ver");
        assert_eq!(
            ver["preguntas"].as_array().map(Vec::len),
            Some(TOPE_PREGUNTAS)
        );
    }
}
