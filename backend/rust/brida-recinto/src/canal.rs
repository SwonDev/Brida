//! El servidor de herramientas que Brida le da a cada tarea (MCP por HTTP), en el mismo puerto que su paso a internet.
//!
//! A esa puerta solo se entra con la clave de esa tarea ([`crate::secreto`]), así que quién habla lo dice la puerta: ningún mensaje trae
//! un identificador que se pueda falsear. Las dos herramientas apuntan algo y vuelven al momento; una que esperase a la persona la cortaría OMP a los diez
//! minutos, y puede contestar por la mañana.
//!
//! Las dos acaban el turno, y eso no se deja en manos del modelo: alguno contesta «Apuntado, acaba tu turno» llamando otra vez, sin
//! fin. La petición siguiente de esa conversación la contesta Brida con lo que él acaba de decir ([`Puerta::cerrar_turno`]).

use std::path::PathBuf;
use std::sync::Mutex;

use brida_agentes::canal::{Canal, TOPE_MENSAJES};
use brida_agentes::tareas::Buzon;
use serde_json::{Value, json};

use crate::cuenta::ahora;
use crate::{recados, textos};

/// Dónde se atiende.
pub(crate) const RUTA: &str = "/brida/mcp";
/// Lo más que ocupa un mensaje.
pub(crate) const TOPE: u64 = 256 * 1024;
/// Las versiones del protocolo que se entienden. Lo que se usa de él es igual en todas.
const VERSIONES: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

/// Cómo acaban los nombres con los que las ve el modelo: OMP les pone delante el del servidor.
const HERRAMIENTAS: [&str; 2] = ["brida_terminado", "brida_preguntar"];

/// Un mensaje que no es una petición: `code` de JSON-RPC.
const NO_SE_ENTIENDE: i64 = -32_700;
const NO_ES_UNA_PETICION: i64 = -32_600;
const NO_EXISTE: i64 = -32_601;

/// La puerta de una tarea.
#[derive(Debug)]
pub(crate) struct Puerta {
    /// La carpeta de su copia, donde se apunta. Con su turno: OMP puede llamar dos veces a la vez.
    copia: Mutex<PathBuf>,
    /// Con qué se cierra el turno, si acaba de usar una de las dos.
    cierre: Mutex<Option<String>>,
    idioma: &'static str,
}

impl Puerta {
    pub(crate) fn nueva(copia: PathBuf, idioma: &'static str) -> Self {
        Self {
            copia: Mutex::new(copia),
            cierre: Mutex::default(),
            idioma,
        }
    }

    /// ¿Está el turno por cerrar? Solo entonces hay que leer la petición entera.
    pub(crate) fn por_cerrar(&self) -> bool {
        self.pendiente().is_some()
    }

    /// Lo que se contesta a una petición al modelo en lugar de él, si es la que sigue a una de las dos herramientas: acaba en su
    /// resultado, y lo último que dijo el agente en esa conversación fue llamarla. Por la misma puerta pasan otras, como la que pone
    /// el título, y el turno puede haberse cortado antes de llegar aquí.
    pub(crate) fn cerrar_turno(&self, cuerpo: &[u8]) -> Option<(&'static str, String)> {
        let peticion: Value = serde_json::from_slice(cuerpo).ok()?;
        let mensajes = peticion["messages"].as_array()?;
        if mensajes.last()?["role"] != "tool" {
            return None;
        }
        let dijo = mensajes.iter().rfind(|m| m["role"] == "assistant")?;
        let llamadas = dijo["tool_calls"].as_array()?;
        let suya = |llamada: &Value| {
            let nombre = llamada["function"]["name"].as_str().unwrap_or("");
            HERRAMIENTAS.iter().any(|h| nombre.ends_with(h))
        };
        if !llamadas.iter().any(suya) {
            return None;
        }
        let dicho = self.pendiente().take()?;
        let modelo = &peticion["model"];
        let trozo = |delta: Value, fin: Value| {
            json!({ "id": "brida", "object": "chat.completion.chunk", "created": ahora(), "model": modelo,
                "choices": [{ "index": 0, "delta": delta, "finish_reason": fin }] })
        };
        Some(if peticion["stream"] == true {
            let texto = trozo(
                json!({ "role": "assistant", "content": dicho }),
                Value::Null,
            );
            let fin = trozo(json!({}), json!("stop"));
            (
                "text/event-stream",
                format!("data: {texto}\n\ndata: {fin}\n\ndata: [DONE]\n\n"),
            )
        } else {
            let entera = json!({ "id": "brida", "object": "chat.completion", "created": ahora(), "model": modelo,
                "choices": [{ "index": 0, "message": { "role": "assistant", "content": dicho }, "finish_reason": "stop" }] });
            ("application/json", entera.to_string())
        })
    }

    fn pendiente(&self) -> std::sync::MutexGuard<'_, Option<String>> {
        self.cierre
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Contesta a un mensaje. `None` si es un aviso, que no lleva respuesta.
    pub(crate) fn atender(&self, cuerpo: &[u8]) -> Option<Value> {
        let Ok(mensaje) = serde_json::from_slice::<Value>(cuerpo) else {
            return Some(fallo(&Value::Null, NO_SE_ENTIENDE, "parse error"));
        };
        let Some(metodo) = mensaje["method"].as_str() else {
            return Some(fallo(&Value::Null, NO_ES_UNA_PETICION, "invalid request"));
        };
        let id = mensaje.get("id").filter(|id| !id.is_null())?;
        let datos = &mensaje["params"];
        let resultado = match metodo {
            "initialize" => {
                let pedida = datos["protocolVersion"].as_str().unwrap_or("");
                let version = VERSIONES
                    .iter()
                    .find(|v| **v == pedida)
                    .unwrap_or(&VERSIONES[0]);
                json!({
                    "protocolVersion": version,
                    "capabilities": { "tools": {} },
                    "serverInfo": { "name": "brida", "version": env!("CARGO_PKG_VERSION") },
                })
            }
            "ping" => json!({}),
            "tools/list" => json!({ "tools": self.herramientas() }),
            "tools/call" => self.llamar(datos),
            _ => return Some(fallo(id, NO_EXISTE, "method not found")),
        };
        Some(json!({ "jsonrpc": "2.0", "id": id, "result": resultado }))
    }

    fn herramientas(&self) -> Value {
        let en = |frase: textos::Frase| frase.en(self.idioma, &[]);
        let texto = |frase| json!({ "type": "string", "description": en(frase) });
        let mut todas = json!([
            {
                "name": "terminado",
                "description": en(textos::TERMINADO),
                "inputSchema": {
                    "type": "object",
                    "properties": { "resumen": texto(textos::TERMINADO_RESUMEN), "falta": texto(textos::TERMINADO_FALTA) },
                    "required": ["resumen"],
                },
            },
            {
                "name": "preguntar",
                "description": en(textos::PREGUNTAR),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "pregunta": texto(textos::PREGUNTAR_PREGUNTA),
                        "opciones": { "type": "array", "items": { "type": "string" }, "maxItems": 6,
                            "description": en(textos::PREGUNTAR_OPCIONES) },
                    },
                    "required": ["pregunta"],
                },
            },
        ]);
        // Las de escribirse solo cuando hay con quién: a un modelo pequeño, cada una de más le distrae.
        let buzon = self.buzon();
        if (!buzon.otras.is_empty() || !buzon.mensajes.is_empty())
            && let Some(todas) = todas.as_array_mut()
        {
            todas.push(json!({
                "name": "mensaje",
                "description": en(textos::MENSAJE_MANDAR),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "para": { "type": "string", "enum": buzon.otras, "description": en(textos::MENSAJE_PARA) },
                        "texto": texto(textos::MENSAJE_TEXTO),
                    },
                    "required": ["para", "texto"],
                },
            }));
            todas.push(json!({
                "name": "leer_mensajes",
                "description": en(textos::MENSAJE_LEER),
                "inputSchema": { "type": "object", "properties": {} },
            }));
        }
        todas
    }

    fn buzon(&self) -> Buzon {
        let copia = self.copia.lock();
        Buzon::leer(&copia.unwrap_or_else(std::sync::PoisonError::into_inner))
    }

    /// Deja un mensaje para otra tarea. Lo reparte Brida, así que aquí solo se mira que haya a quién.
    fn mandar(&self, para: &str, texto: &str) -> Result<String, brida_nucleo::Error> {
        let otras = self.buzon().otras;
        if !otras.iter().any(|o| o == para) {
            let otras = otras.join(", ");
            return Ok(textos::MENSAJE_NO_HAY.en(self.idioma, &[("tareas", &otras)]));
        }
        let mut cabe = false;
        self.apuntar(|canal| cabe = canal.enviar(para, texto))?;
        let tope = TOPE_MENSAJES.to_string();
        Ok(if cabe {
            textos::MENSAJE_HECHO.en(self.idioma, &[("tarea", para)])
        } else {
            textos::MENSAJE_TOPE.en(self.idioma, &[("tope", &tope)])
        })
    }

    /// Los que aún no ha leído.
    fn por_leer(&self) -> Result<String, brida_nucleo::Error> {
        let mensajes = self.buzon().mensajes;
        let mut ya = 0;
        self.apuntar(|canal| {
            ya = canal.leidos;
            canal.leidos = mensajes.last().map_or(ya, |m| m.n.max(ya));
        })?;
        let nuevos = mensajes.iter().filter(|m| m.n > ya);
        let dichos: Vec<String> = nuevos
            .map(|m| recados::mensaje(&m.de, &m.texto, self.idioma))
            .collect();
        Ok(if dichos.is_empty() {
            textos::MENSAJE_NINGUNO.en(self.idioma, &[])
        } else {
            dichos.join("\n\n")
        })
    }

    /// Lo que está mal se le dice al agente en el resultado, que lo lee y lo corrige.
    fn llamar(&self, datos: &Value) -> Value {
        let argumento = |nombre: &str| {
            datos["arguments"][nombre]
                .as_str()
                .map(str::trim)
                .filter(|t| !t.is_empty())
        };
        let en = |frase: textos::Frase| frase.en(self.idioma, &[]);
        let hecho: Option<Result<String, brida_nucleo::Error>> = match datos["name"].as_str() {
            Some("terminado") => argumento("resumen").map(|resumen| {
                let falta = argumento("falta");
                self.apuntar(|canal| canal.terminar(resumen, falta, ahora()))?;
                let dicho = [Some(resumen), falta];
                let dicho: Vec<&str> = dicho.into_iter().flatten().collect();
                *self.pendiente() = Some(dicho.join("\n\n"));
                Ok(en(textos::TERMINADO_HECHO))
            }),
            Some("preguntar") => argumento("pregunta").map(|pregunta| {
                let opciones = datos["arguments"]["opciones"].as_array();
                let opciones = opciones.into_iter().flatten().filter_map(Value::as_str);
                self.apuntar(|canal| canal.preguntar(pregunta, opciones))?;
                *self.pendiente() = Some(pregunta.to_owned());
                Ok(en(textos::PREGUNTAR_HECHO))
            }),
            Some("mensaje") => argumento("para")
                .zip(argumento("texto"))
                .map(|(para, texto)| self.mandar(para, texto)),
            Some("leer_mensajes") => Some(self.por_leer()),
            _ => None,
        };
        let (frase, mal) = match hecho {
            Some(Ok(frase)) => (frase, false),
            Some(Err(_)) => (en(textos::CANAL_SIN_APUNTAR), true),
            None => (en(textos::CANAL_MAL), true),
        };
        json!({ "content": [{ "type": "text", "text": frase }], "isError": mal })
    }

    fn apuntar(&self, que: impl FnOnce(&mut Canal)) -> Result<(), brida_nucleo::Error> {
        let copia = self
            .copia
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let mut canal = Canal::leer(&copia);
        que(&mut canal);
        canal.escribir(&copia)
    }
}

fn fallo(id: &Value, codigo: i64, mensaje: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": codigo, "message": mensaje } })
}
