//! `brida agentes tareas …`: lo que piden la app y la consola. Contesta en JSON, como el resto de `brida agentes`.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::io::Read as _;
use std::path::Path;
use std::sync::OnceLock;

use brida_nucleo::modelo_omision::{self, Uso};
use brida_nucleo::{Cerrojo, RutasBrida, convivencia, idioma, logs};
use regex::{Captures, Regex};
use serde::Deserialize;
use serde_json::{Map, Value, json};

use super::conciliar::{Sesion, Visto, conciliar};
use super::cuantas::cuantas;
use super::guardar::{Abierto, Libro, mirar, objeto};
use super::pasos;
use super::pedir::DeProyecto;
use super::repaso::{PasoRepaso, Quien};
use super::{
    Accion, Avance, Ayuda, Causa, Fase, Motivo, Que, Recado, Reintentos, Tarea, Topes, cola, frase,
    mensajes,
};
use crate::almacen::{Lugar, lugar, nuevo_id};
use crate::canal::{Canal, Pregunta};
use crate::carpeta::Carpeta;
use crate::copia::{Perdida, Taller};
use crate::fallo::{Fallo, Hecho};
use crate::llevar::Modo;
use crate::orden::{contestar, una_linea};
use crate::programa::Programa;
use crate::pulso::{Pulso, hoy};
use crate::registro::Copia;
use crate::resumen;
use crate::senales::Senales;

const USO: &str = "\
brida agentes tareas ver [<id>]
brida agentes tareas crear --json-stdin        {carpeta, encargo, modelo | programa, [id], [titulo], [tras], [minutos],
                                               [tokens], [instrucciones], [seguir_sola], [con_repaso], [repasa]}
brida agentes tareas crear-varias --json-stdin {comun: {carpeta, modelo | programa, …}, tareas: [{titulo, encargo, [tras: [<n>…]]}]}
brida agentes tareas repartir --json-stdin     {carpeta, encargo, modelo} [--programa <ruta de OMP>]
brida agentes tareas prever --json-stdin       {carpeta, modelo | programa}
brida agentes tareas caben [<modelo>…]
brida agentes tareas conciliar --json-stdin    {sesiones: {<id>: {viva, senal}}}
brida agentes tareas preparar <id>
brida agentes tareas abrir <id> [--programa <ruta de OMP>]
brida agentes tareas mover <id> [--antes <id>]
brida agentes tareas repaso <id> [--programa <ruta de OMP>]
brida agentes tareas contestar <id> --json-stdin   {pregunta, respuesta}
brida agentes tareas arreglos <id> --json-stdin    {[texto], [comentarios: [{id, archivo, texto, [linea], [hasta], [cita]}]]}
brida agentes tareas proyecto ver --json-stdin     {carpeta}
brida agentes tareas proyecto poner --json-stdin   {carpeta, [pruebas], [con_repaso]}
brida agentes tareas tras <id> [<id>…] [--sola]
brida agentes tareas modelo <id> <modelo>
brida agentes tareas programa <id> omp|claude|codex [<modelo>]
brida agentes tareas topes <id> [--minutos <n>] [--tokens <n>]
brida agentes tareas parar|seguir|confirmar|repasar|recuperar|deshacer <id>
brida agentes tareas llevar <id> [--probar | --esperada <foto>]
brida agentes tareas volver <id> <guardado>
brida agentes tareas resolver <id>
brida agentes tareas descartar <id> [--confirmado]
brida agentes tareas quitar <id> [<id>…] [--confirmado]
brida agentes tareas devolver <id> [<id>…]";

/// Lo más largo que puede ser un encargo: macOS no abre un programa con más de 1 MB de argumentos.
const TOPE_ENCARGO: usize = 900_000;
/// Lo que se lee como mucho de la entrada.
const TOPE_ENTRADA: u64 = 2 << 20;
/// Lo que se puede tardar en devolver a la lista lo último que se quitó.
const DEVOLVER_S: u64 = 24 * 60 * 60;
/// Lo largo que es un título sacado del encargo.
const TITULO: usize = 60;

/// Ejecuta la orden y escribe la respuesta. Devuelve el código de salida: 0 bien, 1 no se pudo y 2 mal escrita.
pub fn ejecutar(argumentos: &[OsString], ayuda: &dyn Ayuda) -> u8 {
    contestar(|rutas| {
        let palabras: Vec<&str> = argumentos
            .iter()
            .map(|a| a.to_str().ok_or_else(uso))
            .collect::<Hecho<_>>()?;
        Tareas {
            idioma: idioma::resolver(rutas.entorno()),
            ahora: ahora(),
            rutas,
            ayuda,
        }
        .atender(&palabras)
    })
}

pub(super) fn uso() -> Fallo {
    Fallo::nuevo("uso").con("uso", USO)
}

pub(super) fn ahora() -> u64 {
    u64::try_from(jiff::Timestamp::now().as_second()).unwrap_or(0)
}

/// Lo que llega para crear una tarea.
#[derive(Debug, Deserialize)]
pub(super) struct Pedido {
    #[serde(default)]
    id: Option<String>,
    carpeta: String,
    #[serde(default)]
    encargo: String,
    #[serde(default)]
    titulo: Option<String>,
    #[serde(default)]
    modelo: String,
    #[serde(default)]
    programa: Programa,
    #[serde(default)]
    tras: Vec<String>,
    #[serde(default)]
    minutos: Option<u32>,
    #[serde(default)]
    tokens: Option<u64>,
    #[serde(default)]
    instrucciones: bool,
    #[serde(default)]
    seguir_sola: bool,
    #[serde(default)]
    con_repaso: Option<bool>,
    #[serde(default)]
    repasa: Option<String>,
}

/// Lo que cuenta la app en cada vuelta.
#[derive(Debug, Deserialize)]
struct Contado {
    sesiones: BTreeMap<String, Sesion>,
}

pub(super) struct Tareas<'a> {
    pub(super) rutas: RutasBrida,
    pub(super) idioma: &'static str,
    pub(super) ahora: u64,
    ayuda: &'a dyn Ayuda,
}

impl Tareas<'_> {
    fn atender(&self, palabras: &[&str]) -> Hecho<Value> {
        let palabras: Vec<&str> = palabras
            .iter()
            .copied()
            .filter(|p| *p != "--json")
            .collect();
        match palabras[..] {
            ["ver"] => self.ver(),
            ["ver", id] => {
                let libro = Libro::leer(&self.rutas)?;
                let mut una = self.ficha(libro.tarea(id)?, &libro);
                una["encargo"] = json!(libro.tarea(id)?.encargo);
                Ok(json!({ "tarea": una }))
            }
            ["crear", "--json-stdin"] => self.crear(&entrada()?),
            ["crear-varias", "--json-stdin"] => self.crear_varias(&entrada()?),
            ["prever", "--json-stdin"] => self.prever(&entrada()?),
            ["caben", ref modelos @ ..] => self.caben(modelos),
            ["conciliar", "--json-stdin"] => self.conciliar(&entrada()?),
            ["preparar", id] => self.preparar(id),
            ["mover", id] => self.mover(id, None),
            ["mover", id, "--antes", otra] => self.mover(id, Some(otra)),
            ["tras", id, ref otras @ ..] => self.tras(id, otras),
            ["contestar", id, "--json-stdin"] => self.contestar_pregunta(id, &entrada()?),
            ["arreglos", id, "--json-stdin"] => self.arreglos(id, &entrada()?),
            ["repasar", id] => self.repasar(id),
            ["volver", id, guardado] => self.volver(id, guardado),
            ["resolver", id] => self.resolver(id),
            ["proyecto", que @ ("ver" | "poner"), "--json-stdin"] => {
                let que = if que == "poner" {
                    DeProyecto::Poner
                } else {
                    DeProyecto::Ver
                };
                self.proyecto(que, &entrada()?)
            }
            ["modelo", id, modelo] => self.modelo(id, modelo),
            ["programa", id, programa] => self.programa(id, programa, ""),
            ["programa", id, programa, modelo] => self.programa(id, programa, modelo),
            ["topes", id, ref resto @ ..] => self.topes(id, resto),
            ["parar", id] => self.cambiar(id, |t, ahora| {
                t.que_siga()?;
                t.pasar(
                    Fase::Parada {
                        causa: Causa::Pedida,
                    },
                    ahora,
                );
                Ok(())
            }),
            ["seguir", id] => self.seguir(id),
            ["confirmar", id] => self.cambiar(id, |t, ahora| {
                t.que_siga()?;
                t.pasar(Fase::Lista { confirmada: true }, ahora);
                t.fase = Fase::Lista { confirmada: true };
                Ok(())
            }),
            ["llevar", id] => self.llevar(id, Modo::Hacer, None),
            ["llevar", id, "--esperada", foto] => self.llevar(id, Modo::Hacer, Some(foto)),
            ["llevar", id, "--probar"] => self.llevar(id, Modo::Probar, None),
            ["deshacer", id] => self.deshacer(id),
            ["descartar", id] => self.descartar(id, Perdida::Preguntar),
            ["descartar", id, "--confirmado"] => self.descartar(id, Perdida::Aceptada),
            ["recuperar", id] => self.recuperar(id),
            ["quitar", una, ref ids @ .., "--confirmado"] => {
                self.quitar(&[&[una], ids].concat(), Perdida::Aceptada)
            }
            ["quitar", ref ids @ ..] if !matches!(ids, [] | ["--confirmado"]) => {
                self.quitar(ids, Perdida::Preguntar)
            }
            ["devolver", ref ids @ ..] if !ids.is_empty() => self.devolver(ids),
            _ => Err(uso()),
        }
    }

    pub(super) fn taller(&self) -> Hecho<Taller> {
        Taller::nuevo(self.rutas.clone())
    }

    fn ver(&self) -> Hecho<Value> {
        let libro = Libro::leer(&self.rutas)?;
        Ok(self.lista(&libro))
    }

    fn lista(&self, libro: &Libro) -> Value {
        let (quitadas, tareas): (Vec<&Tarea>, Vec<&Tarea>) =
            libro.tareas.iter().partition(|t| t.quitada.is_some());
        // Las últimas que se quitaron se pueden devolver durante un día, también tras cerrar Brida.
        let ultima = quitadas
            .iter()
            .filter_map(|t| t.quitada)
            .max()
            .filter(|cuando| self.ahora.saturating_sub(*cuando) < DEVOLVER_S);
        let quitadas: Vec<Value> = quitadas
            .iter()
            .filter(|t| ultima.is_some() && t.quitada == ultima)
            .map(|t| json!({ "id": t.id, "titulo": t.titulo }))
            .collect();
        json!({
            "tareas": tareas.iter().map(|t| self.ficha(t, libro)).collect::<Vec<_>>(),
            "quitadas": quitadas,
        })
    }

    /// Lo que enseña la app de una tarea.
    fn ficha(&self, tarea: &Tarea, libro: &Libro) -> Value {
        let sitio = lugar(&self.rutas, &tarea.copia).ok();
        let pulso = sitio.as_ref().and_then(|s| Pulso::leer(&s.copia));
        let pasos = sitio.as_ref().map(|s| pasos::leer(s, &tarea.id));
        let mut ficha = Map::new();
        if let Ok(Value::Object(fase)) = serde_json::to_value(&tarea.fase) {
            ficha.extend(fase);
        }
        let limites: Vec<Value> = sitio
            .as_ref()
            .map_or_else(Vec::new, |s| self.ayuda.limites(&s.casa, self.idioma))
            .into_iter()
            .map(|(codigo, frase)| json!({ "codigo": codigo, "frase": frase }))
            .collect();
        for (clave, valor) in [
            ("id", json!(tarea.id)),
            ("titulo", json!(tarea.titulo)),
            ("carpeta", json!(tarea.carpeta)),
            ("modelo", json!(tarea.modelo)),
            ("programa", json!(tarea.programa)),
            ("consentida", json!(tarea.consentida)),
            ("dice", json!(lo_que_dice(tarea, sitio.as_ref()))),
            ("mensajes", json!(tarea.mensajes)),
            ("copia", json!(sitio.as_ref().map(|_| &tarea.copia))),
            (
                "arbol",
                json!(sitio.as_ref().map(|s| s.arbol.to_string_lossy())),
            ),
            ("tras", json!(tarea.tras)),
            ("creada", json!(tarea.creada)),
            ("desde", json!(tarea.desde)),
            ("frase", json!(self.dicho(tarea, libro))),
            (
                "turno",
                json!(en_cola(libro).iter().position(|id| *id == tarea.id)),
            ),
            ("terminado", json!(tarea.hablado.terminado)),
            (
                "preguntas",
                json!(
                    sitio
                        .as_ref()
                        .map_or_else(Vec::new, |s| pendientes(tarea, s))
                ),
            ),
            ("repaso", json!(tarea.repaso.json(self.idioma))),
            ("con_repaso", json!(tarea.repaso.quiere)),
            ("repasa", json!(tarea.repaso.con)),
            ("nuevo_desde", json!(tarea.nuevo_desde)),
            ("sigue_sola", json!(tarea.avance == Avance::Sola)),
            ("parte_de", json!(tarea.parte_de)),
            ("la_esperan", json!(la_esperan(tarea, libro))),
            ("llevada_con", json!(tarea.llevada_con)),
            ("quieta_desde", json!(tarea.quieta_desde)),
            ("minutos", json!(tarea.topes.minutos)),
            ("tokens", json!(tarea.topes.tokens)),
            ("limites", json!(limites)),
            ("gasto", json!(pulso.map(|p| self.gasto(tarea, &p)))),
            (
                "cambios",
                json!(
                    sitio
                        .as_ref()
                        .and_then(|s| resumen::cambios(|| self.taller(), s))
                ),
            ),
            ("pasos", json!(pasos)),
        ] {
            ficha.insert(clave.to_owned(), valor);
        }
        Value::Object(ficha)
    }

    /// Lo suyo y lo de quien la ha comprobado, en total y hoy.
    fn gasto(&self, tarea: &Tarea, pulso: &Pulso) -> Value {
        let (dia, repaso) = (hoy(), &tarea.repaso);
        let suyo = pulso.gasto(self.ahora);
        let mut gasto = json!(suyo + repaso.gastado);
        gasto["hoy"] = json!(pulso.diario.de(suyo, &dia) + repaso.diario.de(repaso.gastado, &dia));
        gasto["memoria_gib"] = json!(if pulso.vive() { pulso.memoria_gib } else { 0.0 });
        gasto
    }

    /// Por qué está así, si hace falta decirlo.
    fn dicho(&self, tarea: &Tarea, libro: &Libro) -> Option<String> {
        let de = |id: &str| {
            libro
                .tarea(id)
                .map_or_else(|_| id.to_owned(), |t| t.titulo.clone())
        };
        let sola = tarea.avance == Avance::Sola;
        let dicho = match &tarea.fase {
            Fase::EnEspera {
                motivo: Motivo::Tras { tarea },
            } => {
                let otra = libro.tarea(tarea).ok().map(|t| &t.fase);
                let prefijo = match (otra, sola) {
                    (Some(Fase::Parada { .. }), _) => "espera_parada",
                    (Some(Fase::Lista { .. }), false) => "espera_lista",
                    (Some(Fase::Lista { .. }), true) => "espera_dudosa",
                    (_, true) => "espera_sola",
                    _ => "espera",
                };
                frase(&Motivo::Tras { tarea: de(tarea) }, prefijo, self.idioma)
            }
            Fase::Repasando { paso } => match paso {
                PasoRepaso::PorProbar { motivo: Some(m) }
                | PasoRepaso::PorLeer { motivo: Some(m) } => frase(m, "espera", self.idioma),
                PasoRepaso::Leyendo(Quien { mismo: true, .. }) => {
                    frase(&json!({ "codigo": "leyendo_mismo" }), "repaso", self.idioma)
                }
                paso => frase(paso, "repaso", self.idioma),
            },
            Fase::EnEspera { motivo } => frase(motivo, "espera", self.idioma),
            Fase::TeEspera {
                que: Que::Descartada { tarea },
            } => frase(
                &Que::Descartada { tarea: de(tarea) },
                "persona",
                self.idioma,
            ),
            Fase::TeEspera { que } => frase(que, "persona", self.idioma),
            Fase::Parada { causa } => frase(causa, "parada", self.idioma),
            _ => return None,
        };
        (!dicho.is_empty()).then_some(dicho)
    }

    fn crear(&self, texto: &str) -> Hecho<Value> {
        let pedido: Pedido =
            serde_json::from_value(objeto(texto)?).map_err(|_| Fallo::nuevo("entrada"))?;
        let tras = pedido.tras.clone();
        let avance = if pedido.seguir_sola {
            Avance::Sola
        } else {
            Avance::EnLaCarpeta
        };
        let tarea = self.por_crear(pedido)?;
        let id = tarea.id.clone();
        let mut abierto = Abierto::tomar(&self.rutas)?;
        apuntar(&mut abierto.libro, tarea)?;
        self.poner_tras(&mut abierto.libro, &id, &tras, avance)?;
        abierto.guardar()?;
        Ok(json!({ "tarea": self.ficha(abierto.libro.tarea(&id)?, &abierto.libro) }))
    }

    /// Una tarea como la pide la persona, sin apuntar.
    pub(super) fn por_crear(&self, pedido: Pedido) -> Hecho<Tarea> {
        let encargo = pedido.encargo.trim();
        if encargo.is_empty() || encargo.len() > TOPE_ENCARGO || encargo.contains('\0') {
            return Err(Fallo::nuevo("encargo"));
        }
        let id = pedido.id.map_or_else(uuid, |id| id.to_lowercase());
        que_sea_uuid(&id)?;
        que_tenga_modelo(pedido.programa, &pedido.modelo)?;
        if let Some(repasa) = &pedido.repasa {
            que_sea_modelo(repasa)?;
        }
        // Antes de ponerla en la cola: si en esa carpeta no puede haber copias, se dice ya.
        let carpeta = self.taller()?.carpeta(Path::new(&pedido.carpeta))?;
        let titulo = pedido
            .titulo
            .map(|t| sin_claves(&una_linea(&t)))
            .filter(|t| !t.is_empty())
            .unwrap_or_else(|| titulo_de(encargo));
        let mut tarea = Tarea {
            titulo,
            encargo: encargo.to_owned(),
            copia: nuevo_id(),
            topes: Topes {
                minutos: pedido.minutos,
                tokens: pedido.tokens,
                ..Topes::default()
            },
            con_instrucciones: pedido.instrucciones,
            programa: pedido.programa,
            repaso_dicho: pedido.con_repaso.is_some(),
            ..Tarea::nueva(id, nombre_de(&carpeta), pedido.modelo, self.ahora)
        };
        tarea.repaso.quiere = pedido.con_repaso.unwrap_or(true);
        tarea.repaso.con = pedido.repasa;
        Ok(tarea)
    }

    /// Si una tarea así empezaría ya o qué esperaría. No crea nada.
    fn prever(&self, texto: &str) -> Hecho<Value> {
        #[derive(Deserialize)]
        struct Pregunta {
            carpeta: String,
            #[serde(default)]
            modelo: String,
            #[serde(default)]
            programa: Programa,
        }
        let pregunta: Pregunta =
            serde_json::from_value(objeto(texto)?).map_err(|_| Fallo::nuevo("entrada"))?;
        que_tenga_modelo(pregunta.programa, &pregunta.modelo)?;
        let mut libro = Libro::leer(&self.rutas)?;
        let mut visto = mirar(&self.rutas, &mut libro, BTreeMap::new(), self.ahora);
        visto.empezar = true;
        let id = "prevision";
        libro.tareas.push(Tarea {
            programa: pregunta.programa,
            // Aquí solo se quiere saber si cabe.
            consentida: true,
            ..Tarea::nueva(id.to_owned(), pregunta.carpeta, pregunta.modelo, self.ahora)
        });
        cola::repartir(&mut libro.tareas, &visto, self.ayuda);
        let tarea = libro.tarea(id)?;
        let empieza = !matches!(tarea.fase, Fase::EnEspera { .. });
        Ok(json!({ "empieza": empieza, "frase": self.dicho(tarea, &libro) }))
    }

    /// Cuántas tareas más caben con cada modelo y lo que gasta cada programa. Sin modelos, los encendidos y, si no hay ninguno, el
    /// que usa Brida por omisión.
    fn caben(&self, pedidos: &[&str]) -> Hecho<Value> {
        for modelo in pedidos {
            que_sea_modelo(modelo)?;
        }
        let mut libro = Libro::leer(&self.rutas)?;
        let mut visto = mirar(&self.rutas, &mut libro, BTreeMap::new(), self.ahora);
        visto.empezar = true;
        let mut modelos: BTreeSet<String> = pedidos.iter().map(|&m| m.to_owned()).collect();
        if modelos.is_empty() {
            modelos.extend(convivencia::vivas(&self.rutas).keys().cloned());
        }
        if modelos.is_empty() {
            modelos.extend(modelo_omision::instalado(&self.rutas, Uso::Chat));
        }
        let modelos: Vec<Value> = modelos
            .into_iter()
            .map(|modelo| {
                let c = cuantas(&libro.tareas, &modelo, &visto, self.ayuda);
                // Mientras quepa otra no hay nada que explicar.
                let frase = c
                    .motivo
                    .filter(|_| c.mas.is_none_or(|mas| mas == 0))
                    .map(|m| frase(&m, "espera", self.idioma));
                json!({ "modelo": modelo, "trabajan": c.trabajan, "mas": c.mas, "frase": frase })
            })
            .collect();
        let programas: Vec<Value> = libro
            .tareas
            .iter()
            .filter_map(|t| {
                let pulso = visto.pulso(t).filter(|p| p.vive())?;
                Some(json!({ "tarea": t.id, "titulo": t.titulo, "memoria_gib": pulso.memoria_gib }))
            })
            .collect();
        Ok(json!({ "modelos": modelos, "programas": programas }))
    }

    fn conciliar(&self, texto: &str) -> Hecho<Value> {
        let contado: Contado =
            serde_json::from_value(objeto(texto)?).map_err(|_| Fallo::nuevo("entrada"))?;
        let mut abierto = Abierto::tomar(&self.rutas)?;
        let mut visto = mirar(
            &self.rutas,
            &mut abierto.libro,
            contado.sesiones,
            self.ahora,
        );
        visto.se_sabe = true;
        visto.empezar = true;
        visto.idioma = self.idioma;
        visto.seguido_desde = abierto.libro.dar_vuelta(self.ahora);
        mensajes::repartir(&self.rutas, &mut abierto.libro, &visto);
        let mut acciones = conciliar(&mut abierto.libro.tareas, &visto, self.ayuda);
        self.descartar_las_cerradas(&mut abierto.libro, &visto);
        self.rematar_las_cerradas(&mut abierto.libro, &visto);
        // Mientras quede una por descartar o por cambiar hay algo que hacer: si no se pidiera nada, la app dejaría de mirar y no se acabaría.
        let quedan = |t: &&Tarea| t.por_descartar || t.al_cerrar.is_some();
        for tarea in abierto.libro.tareas.iter().filter(quedan) {
            let cerrar = Accion::Cerrar {
                id: tarea.id.clone(),
            };
            if !acciones.contains(&cerrar) {
                acciones.push(cerrar);
            }
        }
        abierto.guardar()?;
        let mut respuesta = self.lista(&abierto.libro);
        respuesta["acciones"] = json!(acciones);
        respuesta["presion"] = json!(visto.presion);
        respuesta["gasta_mas"] = json!(gasta_mas(&abierto.libro, &visto));
        Ok(respuesta)
    }

    /// Las que se descartaron con su programa abierto se descartan de verdad cuando ya no está.
    fn descartar_las_cerradas(&self, libro: &mut Libro, visto: &Visto) {
        for tarea in &mut libro.tareas {
            if !tarea.por_descartar || visto.viva(tarea) == Some(true) {
                continue;
            }
            // Si no se puede ahora, sigue apuntada y se repite en la vuelta siguiente.
            if self.descartar_copia(tarea, Perdida::Aceptada).is_ok() {
                tarea.por_descartar = false;
                tarea.pasar(Fase::Descartada, self.ahora);
            }
        }
    }

    fn descartar_copia(&self, tarea: &Tarea, perdida: Perdida) -> Hecho<Value> {
        if lugar(&self.rutas, &tarea.copia).is_err() {
            return Ok(json!({ "resultado": "descartada" }));
        }
        match self.taller()?.abrir(&tarea.copia)?.descartar(perdida) {
            Err(fallo) if fallo.codigo() == "descartada" => {
                Ok(json!({ "resultado": "descartada" }))
            }
            otro => otro,
        }
    }

    /// Hace la copia de una tarea a la que le ha tocado. Repetirla no hace otra.
    fn preparar(&self, id: &str) -> Hecho<Value> {
        let carpeta = Path::new(&self.rutas.estado("agentes")).to_path_buf();
        // Dos a la vez harían la misma copia: la segunda espera y la encuentra hecha.
        let _una = Cerrojo::tomar(&carpeta.join("preparar.lock"))?;
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        if lugar(&self.rutas, &tarea.copia).is_ok() {
            return Ok(json!({ "copia": tarea.copia }));
        }
        // Mientras esperaba, la persona ha podido pararla o descartarla.
        if !matches!(tarea.fase, Fase::Preparando { .. }) {
            return Err(Fallo::nuevo("no_le_toca"));
        }
        // La que sigue sola sale de la copia de la anterior, salvo que la persona ya la haya llevado a su carpeta.
        let anterior = if tarea.avance == Avance::Sola {
            let libro = Libro::leer(&self.rutas)?;
            let anterior = tarea.tras.first().and_then(|a| libro.tarea(a).ok());
            anterior.filter(|a| a.fase != Fase::EnCarpeta).cloned()
        } else {
            None
        };
        let hecha = self.taller().and_then(|taller| match &anterior {
            Some(anterior) => taller.crear_desde(&tarea.copia, &anterior.copia, &tarea.titulo),
            None => taller
                .crear_con(&tarea.copia, Path::new(&tarea.carpeta), &tarea.titulo, &[])
                .map(drop),
        });
        if let Err(fallo) = hecha {
            let mut abierto = Abierto::tomar(&self.rutas)?;
            let causa = Causa::Copia {
                fallo: fallo.codigo().to_owned(),
                frase: fallo.mensaje(self.idioma),
            };
            let tarea = abierto.libro.tarea_mut(id)?;
            // Si entretanto la persona la ha parado o la ha descartado, manda eso.
            if matches!(tarea.fase, Fase::Preparando { .. }) {
                tarea.pasar(Fase::Parada { causa }, ahora());
                abierto.guardar()?;
            }
            return Err(fallo);
        }
        if let Some(anterior) = anterior {
            let mut abierto = Abierto::tomar(&self.rutas)?;
            abierto.libro.tarea_mut(id)?.parte_de = Some(anterior.id);
            abierto.guardar()?;
        }
        self.quitar_si_se_descarto(id)?;
        Ok(json!({ "copia": tarea.copia }))
    }

    /// La que se descarta mientras se hace su copia no tenía ninguna que quitar: si llega a existir, se quita.
    fn quitar_si_se_descarto(&self, id: &str) -> Hecho<()> {
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        if tarea.fase == Fase::Descartada {
            self.descartar_copia(&tarea, Perdida::Aceptada)?;
        }
        Ok(())
    }

    /// Cambia una tarea y contesta con su ficha y con lo que hay que hacer con su sesión.
    pub(super) fn cambiar(
        &self,
        id: &str,
        cambio: impl FnOnce(&mut Tarea, u64) -> Hecho<()>,
    ) -> Hecho<Value> {
        let mut abierto = Abierto::tomar(&self.rutas)?;
        cambio(abierto.libro.tarea_mut(id)?, self.ahora)?;
        abierto.guardar()?;
        self.contestar(&abierto.libro, id)
    }

    pub(super) fn contestar(&self, libro: &Libro, id: &str) -> Hecho<Value> {
        let tarea = libro.tarea(id)?;
        let sobra = matches!(
            tarea.fase,
            Fase::EnCarpeta
                | Fase::Descartada
                | Fase::EnEspera { .. }
                | Fase::Parada {
                    causa: Causa::Pedida
                }
        ) || tarea.por_descartar;
        let acciones: Vec<Accion> = (sobra && self.vive(tarea))
            .then(|| Accion::Cerrar { id: id.to_owned() })
            .into_iter()
            .collect();
        Ok(json!({ "tarea": self.ficha(tarea, libro), "acciones": acciones }))
    }

    pub(super) fn vive(&self, tarea: &Tarea) -> bool {
        lugar(&self.rutas, &tarea.copia)
            .ok()
            .and_then(|s| Pulso::leer(&s.copia))
            .is_some_and(|p| p.vive())
    }

    fn mover(&self, id: &str, antes: Option<&str>) -> Hecho<Value> {
        let mut abierto = Abierto::tomar(&self.rutas)?;
        abierto.libro.tarea(id)?;
        let mut orden: Vec<String> = en_cola(&abierto.libro)
            .into_iter()
            .filter(|otra| otra != id)
            .collect();
        let sitio = match antes {
            None => orden.len(),
            Some(otra) => orden
                .iter()
                .position(|o| o == otra)
                .ok_or_else(|| Fallo::nuevo("no_hay_tarea").con("id", otra))?,
        };
        orden.insert(sitio, id.to_owned());
        for (n, cual) in (0_i64..).zip(&orden) {
            abierto.libro.tarea_mut(cual)?.turno = Some(n);
        }
        abierto.guardar()?;
        Ok(self.lista(&abierto.libro))
    }

    fn tras(&self, id: &str, otras: &[&str]) -> Hecho<Value> {
        let mut abierto = Abierto::tomar(&self.rutas)?;
        let avance = if otras.contains(&"--sola") {
            Avance::Sola
        } else {
            Avance::EnLaCarpeta
        };
        let otras: Vec<String> = otras
            .iter()
            .filter(|o| **o != "--sola")
            .map(|o| (*o).to_owned())
            .collect();
        self.poner_tras(&mut abierto.libro, id, &otras, avance)?;
        abierto.guardar()?;
        self.contestar(&abierto.libro, id)
    }

    fn modelo(&self, id: &str, modelo: &str) -> Hecho<Value> {
        que_sea_modelo(modelo)?;
        self.cambiar(id, |t, _| {
            // Con el programa abierto lo cambia Trabajar, que lo vuelve a abrir.
            if !t.sin_programa_abierto() || t.programa.es_de_cuenta() {
                return Err(Fallo::nuevo("ahora_no"));
            }
            modelo.clone_into(&mut t.modelo);
            Ok(())
        })
    }

    /// Que siga con otro. Sus cambios están en la copia; la conversación no pasa de uno a otro, así que recibe el encargo entero.
    fn programa(&self, id: &str, programa: &str, modelo: &str) -> Hecho<Value> {
        let programa = Programa::de(programa).ok_or_else(uso)?;
        que_tenga_modelo(programa, modelo)?;
        let consentida = Libro::leer(&self.rutas)?.consentido(programa).is_some();
        self.cambiar(id, |t, _| {
            if !t.sin_programa_abierto() {
                return Err(Fallo::nuevo("ahora_no"));
            }
            if t.programa != programa && lugar(&self.rutas, &t.copia).is_ok() {
                t.recados.poner(Recado::Relevo);
                t.reintentos = Reintentos::default();
            }
            t.programa = programa;
            t.consentida = consentida;
            let suyo = if programa.es_de_cuenta() { "" } else { modelo };
            suyo.clone_into(&mut t.modelo);
            Ok(())
        })
    }

    fn topes(&self, id: &str, resto: &[&str]) -> Hecho<Value> {
        let (mut minutos, mut tokens) = (None, None);
        for par in resto.chunks(2) {
            match par {
                ["--minutos", n] => minutos = Some(n.parse().map_err(|_| uso())?),
                ["--tokens", n] => tokens = Some(n.parse().map_err(|_| uso())?),
                _ => return Err(uso()),
            }
        }
        self.cambiar(id, |t, _| {
            t.topes.minutos = minutos;
            t.topes.tokens = tokens;
            Ok(())
        })
    }

    /// Vuelve a la cola con la misma copia y la misma conversación, y con sus reintentos y su tope enteros.
    fn seguir(&self, id: &str) -> Hecho<Value> {
        let sitio = Libro::leer(&self.rutas)?.tarea(id)?.copia.clone();
        let pulso = lugar(&self.rutas, &sitio)
            .ok()
            .and_then(|s| Pulso::leer(&s.copia))
            .unwrap_or_default();
        self.cambiar(id, |t, ahora| {
            t.que_siga()?;
            // Una cuenta que ya vuelve a dar, o un programa que pregunta algo: se cierra y se abre otra vez.
            let puede = matches!(
                t.fase,
                Fase::Parada { .. }
                    | Fase::Lista { .. }
                    | Fase::TeEspera {
                        que: Que::Cupo { .. }
                            | Que::Cuenta
                            | Que::Arranque { .. }
                            | Que::Empezar { .. }
                    }
            );
            if !puede {
                return Err(Fallo::nuevo("ahora_no"));
            }
            t.pulsada = true;
            t.topes.desde_s = pulso.trabajado_s(ahora);
            t.topes.desde_tokens = pulso.escritos;
            t.reintentos = Reintentos::default();
            t.repaso.vueltas = 0;
            t.pasar(
                Fase::EnEspera {
                    motivo: Motivo::Turno,
                },
                ahora,
            );
            Ok(())
        })
    }

    fn llevar(&self, id: &str, modo: Modo, esperada: Option<&str>) -> Hecho<Value> {
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        tarea.que_siga()?;
        if tarea.al_cerrar.is_some() {
            return Err(Fallo::nuevo("ahora_no"));
        }
        let mut hecho = self.taller()?.abrir(&tarea.copia)?.llevar(modo, esperada)?;
        let llevada = matches!(hecho["resultado"].as_str(), Some("llevada" | "nada"));
        if modo == Modo::Probar || !llevada {
            return Ok(hecho);
        }
        let incluidas = self.incluidas(&tarea);
        let mut abierto = Abierto::tomar(&self.rutas)?;
        abierto
            .libro
            .tarea_mut(id)?
            .pasar(Fase::EnCarpeta, self.ahora);
        for otra in &incluidas {
            let otra = abierto.libro.tarea_mut(otra)?;
            otra.pasar(Fase::EnCarpeta, self.ahora);
            otra.llevada_con = Some(id.to_owned());
        }
        abierto.guardar()?;
        let respuesta = self.contestar(&abierto.libro, id)?;
        for clave in ["tarea", "acciones"] {
            hecho[clave] = respuesta[clave].clone();
        }
        Ok(hecho)
    }

    fn deshacer(&self, id: &str) -> Hecho<Value> {
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        let mut hecho = self.taller()?.abrir(&tarea.copia)?.deshacer()?;
        if hecho["resultado"] == "deshecha" {
            let mut abierto = Abierto::tomar(&self.rutas)?;
            // Las que se llevaron con ella salen con ella.
            for t in &mut abierto.libro.tareas {
                if t.id == id || t.llevada_con.as_deref() == Some(id) {
                    t.pasar(Fase::Lista { confirmada: true }, self.ahora);
                    t.llevada_con = None;
                }
            }
            abierto.guardar()?;
            hecho["tarea"] = self.ficha(abierto.libro.tarea(id)?, &abierto.libro);
        }
        Ok(hecho)
    }

    /// Con su programa abierto, queda apuntado y se descarta al cerrarse. Antes se dice qué se perdería, y con él abierto se pregunta
    /// aunque no se pierda nada: se corta lo que esté haciendo.
    fn descartar(&self, id: &str, perdida: Perdida) -> Hecho<Value> {
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        if tarea.fase == Fase::Descartada {
            return self.contestar(&Libro::leer(&self.rutas)?, id);
        }
        tarea.que_no_este_en_la_carpeta()?;
        if self.vive(&tarea) {
            if perdida == Perdida::Preguntar {
                let mirada = self.taller()?.abrir(&tarea.copia)?.se_perderia();
                return mirada.map(|m| se_pregunta(&m)).or_else(sin_su_copia);
            }
            return self.cambiar(id, |t, _| {
                t.que_no_este_en_la_carpeta()?;
                t.por_descartar = true;
                t.cerrando_desde = None;
                Ok(())
            });
        }
        let hecho = match self.descartar_copia(&tarea, perdida) {
            // Se acaba de cerrar y aún queda algo dentro.
            Err(fallo) if fallo.codigo() == "en_uso" && perdida == Perdida::Aceptada => {
                return self.cambiar(id, |t, _| {
                    t.que_no_este_en_la_carpeta()?;
                    t.por_descartar = true;
                    t.cerrando_desde = None;
                    Ok(())
                });
            }
            Err(fallo) if perdida == Perdida::Preguntar => sin_su_copia(fallo)?,
            hecho => hecho?,
        };
        if hecho["resultado"] != "descartada" {
            return Ok(hecho);
        }
        let respuesta = self.cambiar(id, |t, ahora| {
            t.pasar(Fase::Descartada, ahora);
            Ok(())
        })?;
        self.quitar_si_se_descarto(id)?;
        Ok(respuesta)
    }

    fn recuperar(&self, id: &str) -> Hecho<Value> {
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        if tarea.fase != Fase::Descartada {
            return Err(Fallo::nuevo("ahora_no"));
        }
        // La que se descartó antes de empezar no llegó a tener copia: vuelve a la cola.
        let fase = if lugar(&self.rutas, &tarea.copia).is_ok() {
            self.taller()?.abrir(&tarea.copia)?.recuperar()?;
            Fase::Lista { confirmada: false }
        } else {
            Fase::EnEspera {
                motivo: Motivo::Turno,
            }
        };
        self.cambiar(id, |t, ahora| {
            t.pasar(fase, ahora);
            Ok(())
        })
    }

    /// Quita de la lista tareas acabadas. No borra nada: ni lo que llevaron a la carpeta, ni sus copias, ni sus guardados. Si
    /// alguna copia tiene algo sin llevar, no quita ninguna y dice cuáles.
    fn quitar(&self, ids: &[&str], perdida: Perdida) -> Hecho<Value> {
        // Mirar las copias puede tardar: mientras, las demás órdenes no esperan.
        let libro = Libro::leer(&self.rutas)?;
        let suyas = ids
            .iter()
            .map(|id| libro.tarea(id))
            .collect::<Hecho<Vec<_>>>()?;
        if suyas.iter().any(|t| !t.fase.acabada()) {
            return Err(Fallo::nuevo("ahora_no"));
        }
        if perdida == Perdida::Preguntar {
            let pendientes: Vec<Value> = suyas
                .iter()
                .filter_map(|tarea| match self.sin_llevar(tarea, &libro) {
                    Ok(archivos) if archivos.is_empty() => None,
                    Ok(archivos) => Some(json!({ "tarea": tarea.id, "archivos": archivos })),
                    // Que no se pueda saber no es que no haya nada.
                    Err(_) => Some(json!({ "tarea": tarea.id, "archivos": null })),
                })
                .collect();
            if !pendientes.is_empty() {
                return Ok(json!({ "resultado": "pregunta", "pendientes": pendientes }));
            }
        }
        let mut abierto = Abierto::tomar(&self.rutas)?;
        for id in ids {
            let tarea = abierto.libro.tarea_mut(id)?;
            if !tarea.fase.acabada() {
                return Err(Fallo::nuevo("ahora_no"));
            }
            tarea.quitada = Some(self.ahora);
        }
        abierto.guardar()?;
        Ok(json!({ "resultado": "quitadas" }))
    }

    /// Las devuelve a la lista como estaban. La que ya está en ella se queda igual.
    fn devolver(&self, ids: &[&str]) -> Hecho<Value> {
        let mut abierto = Abierto::tomar(&self.rutas)?;
        for id in ids {
            abierto.libro.tarea_mut(id)?.quitada = None;
        }
        abierto.guardar()?;
        Ok(json!({ "resultado": "devueltas" }))
    }

    /// Los archivos de su copia que no están en la carpeta de la persona.
    fn sin_llevar(&self, tarea: &Tarea, libro: &Libro) -> Hecho<Vec<String>> {
        // De una descartada ya se dijo qué se perdía al descartarla.
        if tarea.fase != Fase::EnCarpeta {
            return Ok(Vec::new());
        }
        let taller = self.taller()?;
        let copia = taller.abrir_sin_acabar(&tarea.copia)?;
        if tarea.llevada_con.is_none() {
            return copia.sin_llevar(None);
        }
        // Se llevó dentro de la que salió de ella, con lo que tenía entonces.
        let desde = libro
            .tareas
            .iter()
            .filter(|t| t.parte_de.as_ref() == Some(&tarea.id))
            .filter_map(|t| lugar(&self.rutas, &t.copia).ok())
            .filter_map(|l| Copia::leer(&l.registro()).ok()?.madre)
            .find(|madre| madre.copia == tarea.copia)
            .ok_or_else(|| Fallo::nuevo("no_hay_copia").con("id", tarea.copia.as_str()))?;
        copia.sin_llevar(Some(&desde.commit))
    }
}

impl Tarea {
    /// De la que ya se ha llevado, descartar quitaría «Deshacer» y dejaría sus cambios en la carpeta.
    fn que_no_este_en_la_carpeta(&self) -> Hecho<()> {
        if self.fase == Fase::EnCarpeta {
            Err(Fallo::nuevo("ahora_no"))
        } else {
            Ok(())
        }
    }

    /// En la cola o parada: no hay un programa suyo a medias.
    fn sin_programa_abierto(&self) -> bool {
        matches!(
            self.fase,
            Fase::EnEspera { .. }
                | Fase::Parada { .. }
                | Fase::TeEspera {
                    que: Que::Empezar { .. }
                }
        )
    }

    /// Ni ha acabado ni se está descartando: entre que se confirma y se cierra su programa, lo que se le pidiera se perdería con ella.
    pub(super) fn que_siga(&self) -> Hecho<()> {
        if self.fase.acabada() || self.por_descartar {
            Err(Fallo::nuevo("ahora_no"))
        } else {
            Ok(())
        }
    }
}

fn se_pregunta(se_perderia: &[String]) -> Value {
    json!({ "resultado": "pregunta", "se_perderia": se_perderia })
}

/// Si la carpeta de su copia ya no está, no hay nada que mirar y sus guardados siguen: se pregunta igual, que es como se sale de ahí.
fn sin_su_copia(fallo: Fallo) -> Hecho<Value> {
    if fallo.codigo() == "copia_cambiada" {
        Ok(se_pregunta(&[]))
    } else {
        Err(fallo)
    }
}

/// Las que esperan, en el orden en que se enseñan.
fn en_cola(libro: &Libro) -> Vec<String> {
    let mut esperan: Vec<&Tarea> = libro
        .tareas
        .iter()
        .filter(|t| matches!(t.fase, Fase::EnEspera { .. }))
        .collect();
    esperan.sort_by_key(|t| (t.turno.unwrap_or(i64::MAX), t.creada));
    esperan.into_iter().map(|t| t.id.clone()).collect()
}

/// Con el Mac justo de memoria, la tarea cuyos procesos ocupan más.
fn gasta_mas<'a>(libro: &'a Libro, visto: &Visto) -> Option<&'a str> {
    if visto.presion < 2 {
        return None;
    }
    libro
        .tareas
        .iter()
        .filter_map(|t| {
            let pulso = visto.pulso(t).filter(|p| p.vive())?;
            Some((t.id.as_str(), pulso.memoria_gib))
        })
        .max_by(|a, b| a.1.total_cmp(&b.1))
        .map(|(id, _)| id)
}

/// Las preguntas de su agente que esperan respuesta.
fn pendientes(tarea: &Tarea, sitio: &Lugar) -> Vec<Pregunta> {
    if tarea.fase.acabada() {
        return Vec::new();
    }
    let mut preguntas = Canal::leer(&sitio.copia).preguntas;
    preguntas.retain(|p| p.id > tarea.hablado.contestadas);
    preguntas
}

/// Las que empiezan cuando esta acabe o esté en la carpeta.
fn la_esperan<'a>(tarea: &Tarea, libro: &'a Libro) -> Vec<&'a str> {
    if tarea.fase.acabada() {
        return Vec::new();
    }
    libro
        .tareas
        .iter()
        .filter(|t| matches!(t.fase, Fase::EnEspera { .. }) && t.tras.contains(&tarea.id))
        .map(|t| t.id.as_str())
        .collect()
}

/// Cómo se llama una carpeta en las tareas.
pub(super) fn nombre_de(carpeta: &Carpeta) -> String {
    carpeta
        .raiz
        .join(&carpeta.subcarpeta)
        .to_string_lossy()
        .trim_end_matches('/')
        .to_owned()
}

/// Pone detrás de cuáles va una tarea. Un círculo no empezaría nunca: se rechaza al escribirlo.
pub(super) fn poner_tras(libro: &mut Libro, id: &str, otras: &[String]) -> Hecho<()> {
    let tras: Vec<String> = otras
        .iter()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .cloned()
        .collect();
    for otra in &tras {
        libro.tarea(otra)?;
        if otra == id || va_tras(libro, otra, id) {
            return Err(Fallo::nuevo("circulo"));
        }
    }
    let tarea = libro.tarea_mut(id)?;
    let espera = matches!(
        tarea.fase,
        Fase::EnEspera { .. }
            | Fase::TeEspera {
                que: Que::Descartada { .. }
            }
    );
    if !espera {
        return if tras.is_empty() {
            Ok(())
        } else {
            Err(Fallo::nuevo("ahora_no"))
        };
    }
    tarea.tras = tras;
    tarea.pulsada = true;
    tarea.fase = Fase::EnEspera {
        motivo: Motivo::Turno,
    };
    Ok(())
}

/// ¿Acaba `una` esperando a `otra`, directamente o por las de en medio?
fn va_tras(libro: &Libro, una: &str, otra: &str) -> bool {
    let mut por_ver = vec![una.to_owned()];
    let mut vistas = BTreeSet::new();
    while let Some(id) = por_ver.pop() {
        let Ok(tarea) = libro.tarea(&id) else {
            continue;
        };
        if tarea.tras.iter().any(|t| t == otra) {
            return true;
        }
        if vistas.insert(id) {
            por_ver.extend(tarea.tras.iter().cloned());
        }
    }
    false
}

fn que_sea_uuid(id: &str) -> Hecho<()> {
    let bien = id.len() == 36
        && id.bytes().enumerate().all(|(n, b)| match n {
            8 | 13 | 18 | 23 => b == b'-',
            _ => b.is_ascii_digit() || (b'a'..=b'f').contains(&b),
        });
    if bien { Ok(()) } else { Err(uso()) }
}

/// El modelo acaba en la configuración de OMP y en sus argumentos: solo letras de identificador.
pub(super) fn que_sea_modelo(modelo: &str) -> Hecho<()> {
    let bien = modelo.starts_with(|c: char| c.is_ascii_alphanumeric())
        && modelo.len() <= 200
        && modelo
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._:/-".contains(&b));
    if bien {
        Ok(())
    } else {
        Err(Fallo::nuevo("modelo").con("modelo", modelo))
    }
}

/// OMP necesita uno. Los que usan la cuenta de la persona trabajan con el que tengan puesto.
fn que_tenga_modelo(programa: Programa, modelo: &str) -> Hecho<()> {
    if programa.es_de_cuenta() {
        Ok(())
    } else {
        que_sea_modelo(modelo)
    }
}

/// Si la persona deja que un programa empiece y siga solo con su cuenta, y desde cuándo.
///
/// # Errors
///
/// Si no se entienden las tareas guardadas.
pub fn consentidas(rutas: &RutasBrida) -> Result<BTreeMap<Programa, u64>, Fallo> {
    let libro = Libro::leer(rutas)?;
    let suyos = Programa::DE_CUENTA.into_iter();
    Ok(suyos
        .filter_map(|p| Some((p, libro.consentido(p)?)))
        .collect())
}

/// La persona deja que ese programa empiece y siga solo con su cuenta.
///
/// # Errors
///
/// Si no se puede guardar.
pub fn permitir(rutas: &RutasBrida, programa: Programa) -> Result<(), Fallo> {
    consentir(rutas, programa, Some(ahora()))
}

/// Ya no le deja. Lo que esté en marcha acaba su turno.
///
/// # Errors
///
/// Si no se puede guardar.
pub fn retirar(rutas: &RutasBrida, programa: Programa) -> Result<(), Fallo> {
    consentir(rutas, programa, None)
}

fn consentir(rutas: &RutasBrida, programa: Programa, desde: Option<u64>) -> Hecho<()> {
    let mut abierto = Abierto::tomar(rutas)?;
    abierto.libro.consentir(programa, desde);
    abierto.guardar()
}

/// La mete en el libro con lo que valga para su carpeta y su programa.
pub(super) fn apuntar(libro: &mut Libro, mut tarea: Tarea) -> Hecho<()> {
    if libro.tarea(&tarea.id).is_ok() {
        return Err(Fallo::nuevo("tarea_repetida").con("id", tarea.id));
    }
    let del_proyecto = libro.carpetas.get(&tarea.carpeta);
    if let Some(quiere) = del_proyecto.and_then(|c| c.con_repaso)
        && !tarea.repaso_dicho
    {
        tarea.repaso.quiere = quiere;
    }
    tarea.consentida = libro.consentido(tarea.programa).is_some();
    libro.tareas.push(tarea);
    Ok(())
}

/// Lo que pide ahora un programa que no lo dice en su terminal. Ya parada, por qué fue.
fn lo_que_dice(tarea: &Tarea, sitio: Option<&Lugar>) -> Option<String> {
    let viene_a_cuento = matches!(
        tarea.fase,
        Fase::TeEspera { .. }
            | Fase::Parada {
                causa: Causa::Servicio { .. }
            }
    );
    let senales = sitio
        .filter(|_| viene_a_cuento && tarea.programa.es_de_cuenta())
        .and_then(|s| Senales::leer(&s.copia))?;
    senales.frase
}

/// Las cuentas que se han quedado sin cupo o piden que se entre, y en qué tarea se vio.
///
/// # Errors
///
/// Si no se entienden las tareas guardadas.
pub fn paradas(rutas: &RutasBrida) -> Result<BTreeMap<Programa, String>, Fallo> {
    let libro = Libro::leer(rutas)?;
    let parada = |t: &&Tarea| t.programa.es_de_cuenta() && t.fase.sin_cuenta();
    Ok(libro
        .tareas
        .iter()
        .filter(parada)
        .map(|t| (t.programa, t.id.clone()))
        .collect())
}

/// Un identificador al azar con la forma que usan las sesiones de Trabajar.
fn uuid() -> String {
    let letras: String = std::iter::repeat_with(nuevo_id).take(3).collect();
    format!(
        "{}-{}-4{}-8{}-{}",
        &letras[..8],
        &letras[8..12],
        &letras[12..15],
        &letras[15..18],
        &letras[18..30]
    )
}

/// La primera línea del encargo, si no se le pone título. Lo que parece una clave o una contraseña no sale: la persona tiene
/// que reconocer la tarea, y la Actividad guarda el título.
fn titulo_de(encargo: &str) -> String {
    let linea = sin_claves(&una_linea(encargo.lines().next().unwrap_or("")));
    if linea.chars().count() <= TITULO {
        return linea;
    }
    let principio: String = linea.chars().take(TITULO).collect();
    let entero = principio.rfind(' ').unwrap_or(principio.len());
    format!("{}…", &principio[..entero])
}

/// Lo que sustituye a una clave o una contraseña en el título: no dice nada en ningún idioma.
const OCULTO: &str = "[…]";

/// Lo que en un título o en un paso parece una clave o una contraseña no sale. Primero se tapa lo que ya tapa el registro de los
/// servidores y, además, «contraseña es…», «pwd=…», «passwd:…», «contrasena=…» y las cadenas largas opacas.
pub(super) fn sin_claves(texto: &str) -> String {
    let (naturales, campos, opacas) = patrones_de_claves();
    let tapado = logs::redactar(texto);
    let tapado = naturales.replace_all(&tapado, |c: &Captures<'_>| {
        format!("{}{}{OCULTO}", &c[1], &c[2])
    });
    let tapado = campos.replace_all(&tapado, |c: &Captures<'_>| {
        format!("{}{}{OCULTO}", &c[1], &c[2])
    });
    let tapado = opacas.replace_all(&tapado, OCULTO);
    tapado.replace(logs::MARCA_REDACCION, OCULTO)
}

fn patrones_de_claves() -> &'static (Regex, Regex, Regex) {
    static PATRONES: OnceLock<(Regex, Regex, Regex)> = OnceLock::new();
    PATRONES.get_or_init(|| {
        let fijo = |patron: &str| {
            Regex::new(patron).unwrap_or_else(|error| unreachable!("patrón fijo válido: {error}"))
        };
        (
            fijo(r#"(?i)\b(contraseña|contrasena|clave|password|passwd|pwd|token|secret)\b(\s+(?:es|is)\s+)("[^"]*"|'[^']*'|[^\s,.;:!?]+)"#),
            fijo(r#"(?i)\b(contrasena|passwd|pwd)\b(\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&"']+)"#),
            fijo(r"\b[A-Za-z0-9]{32,}\b")
        )
    })
}

fn entrada() -> Hecho<String> {
    let mut texto = String::new();
    std::io::stdin()
        .lock()
        .take(TOPE_ENTRADA)
        .read_to_string(&mut texto)
        .map_err(|_| Fallo::nuevo("entrada"))?;
    Ok(texto)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_titulo_sale_de_la_primera_linea_sin_lo_que_parece_una_clave() {
        assert_eq!(titulo_de("@haz esto\nlo demas"), "@haz esto");
        assert_eq!(titulo_de("  Arregla el login  "), "Arregla el login");
        assert_eq!(
            titulo_de("Arregla el login con la clave sk-abc1234567890"),
            "Arregla el login con la clave […]"
        );
        assert_eq!(
            titulo_de("Mi contraseña es hunter2 y no entra"),
            "Mi contraseña es […] y no entra"
        );
        assert_eq!(
            titulo_de("Pon password=hunter2 en el archivo"),
            "Pon password=[…] en el archivo"
        );
        assert_eq!(
            titulo_de("Usa pwd: hola123 y entra"),
            "Usa pwd: […] y entra"
        );
        assert_eq!(
            titulo_de("Usa la clave 8f3a9c2e7b1d4f6a8c0e2d4b6f8a0c2e"),
            "Usa la clave […]"
        );
        assert_eq!(
            titulo_de("Revisa las contraseñas del formulario"),
            "Revisa las contraseñas del formulario"
        );
    }

    #[test]
    fn el_titulo_largo_se_corta_por_palabra() {
        let titulo = titulo_de(
            "Una frase bastante más larga que sesenta caracteres para que se corte por la última palabra entera",
        );
        assert!(titulo.ends_with('…'), "{titulo}");
        assert!(titulo.chars().count() <= TITULO + 1, "{titulo}");
    }
}
