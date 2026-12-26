//! `modelos-control playground --json-stdin` (`sondas.playground`): una petición desechable al
//! modelo que ya está cargado. Nunca carga nada: va directa al puerto del backend que lo sirve, no
//! al proxy del gestor. No guarda nada; lo que guarde el motor se declara en `persistencia`.

use std::io::{BufRead as _, BufReader};
use std::process::ExitCode;
use std::time::{Duration, Instant};

use brida_nucleo::estado::Fallo;
use brida_nucleo::tabla_procesos::{OpcionesPs, ruta_lsof, salida_ps, salida_ps_pid};
use brida_nucleo::{RutasBrida, json_py, memoria};
use serde_json::{Map, Value};

use super::sondas::{self, Cargado, cargado};
use super::{Respuesta, arrancar, cabecera, error, responder};
use crate::http_local::{self, Peticion};
use crate::modelos_control::servidores;

/// Mensajes de una conversación, como mucho.
const MAX_MENSAJES: usize = 64;
/// Tokens de salida, como mucho.
const MAX_TOKENS: i64 = 4096;
/// La misma estimación por lo alto que `mcode-servidor` (`PresupuestoKV`).
const CARACTERES_POR_TOKEN: usize = 3;
/// Niveles de razonamiento que se aceptan.
const NIVELES: &[&str] = &[
    "off", "none", "minimal", "low", "medium", "high", "xhigh", "max",
];
/// Plazo de la petición al motor.
const PLAZO_MOTOR: Duration = Duration::from_mins(15);
/// Lo que cada motor guarda del contenido con los flags del gestor (`PERSISTENCIA_MOTOR`).
const PERSISTENCIA_MOTOR: &[(&str, &str)] = &[
    (
        "mtplx",
        "ninguna: las vistas previas (text_preview) se redactan en origen y no se copian las respuestas cortadas",
    ),
    (
        "mlx-serve",
        "ninguna: sin fichero propio y con su salida filtrada (los prompts quedan en «[redactado]»)",
    ),
    (
        "llamacpp",
        "ninguna con la configuración actual (sin --verbose)",
    ),
    ("atomic", "ninguna: el registro propio del motor va apagado"),
    ("ollama", "ninguna (solo progreso y estadísticas)"),
    ("omlx", "ninguna (solo métricas y avisos)"),
    ("megakernel", "ninguna (solo el estado del servidor)"),
];
/// Lo que guarda un proceso de esos motores arrancado sin la redacción (`PERSISTENCIA_ANTIGUA`).
const PERSISTENCIA_ANTIGUA: &[(&str, &str)] = &[
    (
        "mtplx",
        "este proceso de MTPLX arrancó sin la redacción: guarda en su registro los primeros 120 caracteres de cada respuesta y, si una se corta, la respuesta entera, hasta que se vuelva a cargar",
    ),
    (
        "mlx-serve",
        "este proceso de mlx-serve arrancó sin la redacción: guarda el inicio de cada prompt hasta que se vuelva a cargar",
    ),
];

/// Responde `playground --json-stdin` o declina (`None`). Otra forma la rechaza el despacho del
/// original con su error genérico; se le deja a él.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json-stdin".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = playground(&rutas);
    responder(&rutas, respuesta)
}

/// Lo que se pide, ya validado.
struct Pedido {
    ident: String,
    mensajes: Vec<(String, String)>,
    max_tokens: i64,
    /// `max_tokens` tal como llegó (un `true` vale 1 y se envía como `true`).
    max_tokens_valor: Value,
    temperatura: Option<Value>,
    nivel: Option<Value>,
}

fn playground(rutas: &RutasBrida) -> Respuesta {
    let entrada = match sondas::leer_entrada() {
        Ok(entrada) => entrada,
        Err(respuesta) => return respuesta,
    };
    let pedido = match validar(&entrada) {
        Ok(pedido) => pedido,
        Err(mensaje) => return Ok(error("entrada", &mensaje, None)),
    };
    let catalogo = servidores::catalogo(rutas).ok_or(Fallo::Original)?;
    let Some(spec) = catalogo.get(&pedido.ident).and_then(Value::as_object) else {
        let mensaje = format!("«{}» no está en el catálogo", pedido.ident);
        return Ok(error("modelo", &mensaje, None));
    };
    let ya = cargado(rutas, &pedido.ident)?;
    let persistencia = persistencia(rutas, spec.get("motor"), ya.as_ref().map(|c| c.puerto))?;
    let Some(ya) = ya else {
        return Ok(aviso(
            "no_cargado",
            &pedido.ident,
            "no está cargado; el playground nunca lo carga",
            persistencia,
        ));
    };
    if sondas::trabajando(rutas, &pedido.ident)? != Some(false) {
        // Va directo al backend, sin el PresupuestoKV del gestor: con alguien respondiendo, una
        // petición de más podría hacer que llama-server cortara también la suya.
        return Ok(aviso(
            "ocupado",
            &pedido.ident,
            "el modelo está respondiendo a alguien; prueba cuando quede libre",
            persistencia,
        ));
    }
    let caracteres: usize = pedido.mensajes.iter().map(|(_, c)| c.chars().count()).sum();
    let estimados = i64::try_from(caracteres / CARACTERES_POR_TOKEN)
        .map_err(|_| Fallo::Original)?
        + pedido.max_tokens;
    let tope = memoria::entero_o(&[spec.get("contexto")], 32_768)?.div_euclid(4);
    if estimados > tope {
        let mensaje = format!(
            "~{estimados} tokens con la salida: el playground admite hasta {tope} (un cuarto del contexto del modelo, para no apretar la caché de nadie)"
        );
        return Ok(error("demasiado_largo", &mensaje, None));
    }
    if cargado(rutas, &pedido.ident)?.as_ref() != Some(&ya) {
        return Ok(aviso(
            "no_cargado",
            &pedido.ident,
            "el modelo dejó de estar cargado",
            persistencia,
        ));
    }
    let cuerpo = cuerpo(&pedido, &ya, spec)?;
    let (texto, razonamiento, metricas) = match conversar(ya.puerto, &cuerpo)? {
        Ok(resultado) => resultado,
        Err(respuesta) => return Ok(respuesta),
    };
    let mut respuesta = cabecera("ok", Value::Null);
    respuesta.insert("modelo".to_owned(), Value::from(pedido.ident));
    respuesta.insert(
        "motor".to_owned(),
        spec.get("motor").cloned().unwrap_or(Value::Null),
    );
    respuesta.insert("texto".to_owned(), Value::from(texto));
    respuesta.insert(
        "razonamiento".to_owned(),
        Some(razonamiento)
            .filter(|r| !r.is_empty())
            .map_or(Value::Null, Value::from),
    );
    respuesta.insert("persistencia".to_owned(), persistencia);
    respuesta.insert("metricas".to_owned(), Value::Object(metricas));
    Ok(respuesta)
}

/// `_respuesta(estado, None, modelo=…, motivo=…, persistencia=…)`.
fn aviso(estado: &str, ident: &str, motivo: &str, persistencia: Value) -> Map<String, Value> {
    let mut m = cabecera(estado, Value::Null);
    m.insert("modelo".to_owned(), Value::from(ident));
    m.insert("motivo".to_owned(), Value::from(motivo));
    m.insert("persistencia".to_owned(), persistencia);
    m
}

/// `_ident`, `_mensajes` y las comprobaciones de `max_tokens`, `temperatura` y `razonamiento`, en
/// ese orden.
fn validar(entrada: &Map<String, Value>) -> Result<Pedido, String> {
    let ident = sondas::ident(entrada)?;
    let mensajes = mensajes(entrada)?;
    let max_tokens_valor = entrada
        .get("max_tokens")
        .cloned()
        .unwrap_or_else(|| Value::from(512));
    let max_tokens = entero(&max_tokens_valor)
        .filter(|n| (1..=MAX_TOKENS).contains(n))
        .ok_or_else(|| format!("«max_tokens» debe estar entre 1 y {MAX_TOKENS}"))?;
    let temperatura = match entrada.get("temperatura") {
        None | Some(Value::Null) => None,
        Some(valor) => {
            let numero = match valor {
                Value::Bool(b) => Some(f64::from(u8::from(*b))),
                Value::Number(n) => n.as_f64(),
                _ => None,
            };
            if !numero.is_some_and(|t| (0.0..=2.0).contains(&t)) {
                return Err("«temperatura» debe estar entre 0 y 2".to_owned());
            }
            Some(valor.clone())
        }
    };
    let nivel = match entrada.get("razonamiento") {
        None | Some(Value::Null) => None,
        Some(Value::String(s)) if NIVELES.contains(&s.as_str()) => Some(Value::from(s.as_str())),
        Some(_) => {
            return Err(format!(
                "«razonamiento» debe ser uno de {}",
                NIVELES.join(", ")
            ));
        }
    };
    Ok(Pedido {
        ident,
        mensajes,
        max_tokens,
        max_tokens_valor,
        temperatura,
        nivel,
    })
}

/// Un entero de Python: los booleanos cuentan como 0 y 1.
fn entero(valor: &Value) -> Option<i64> {
    match valor {
        Value::Bool(b) => Some(i64::from(*b)),
        Value::Number(n) => n.as_i64(),
        _ => None,
    }
}

/// `_mensajes(entrada)`: `prompt` como un mensaje de usuario, o `mensajes` con su forma.
fn mensajes(entrada: &Map<String, Value>) -> Result<Vec<(String, String)>, String> {
    let lista = match entrada.get("prompt") {
        Some(Value::String(prompt)) if !entrada.contains_key("mensajes") => {
            return Ok(vec![("user".to_owned(), prompt.clone())]);
        }
        _ => entrada.get("mensajes").and_then(Value::as_array),
    };
    let lista = lista
        .filter(|l| !l.is_empty() && l.len() <= MAX_MENSAJES)
        .ok_or_else(|| {
            format!("«mensajes» debe tener de 1 a {MAX_MENSAJES} mensajes (o usa «prompt»)")
        })?;
    let mut limpios = Vec::with_capacity(lista.len());
    for m in lista {
        let rol = m.get("role").and_then(Value::as_str);
        let contenido = m.get("content").and_then(Value::as_str);
        match (rol, contenido) {
            (Some(rol @ ("system" | "user" | "assistant")), Some(contenido)) => {
                limpios.push((rol.to_owned(), contenido.to_owned()));
            }
            _ => {
                return Err(
                    "cada mensaje necesita «role» (system, user o assistant) y «content» de texto"
                        .to_owned(),
                );
            }
        }
    }
    if limpios.last().is_some_and(|(rol, _)| rol != "user") {
        return Err("el último mensaje debe ser de «user»".to_owned());
    }
    Ok(limpios)
}

/// `persistencia(motor, puerto)`: lo que queda guardado de una petición. Nada en `modelos-control`;
/// en el motor, según el proceso vivo.
fn persistencia(
    rutas: &RutasBrida,
    motor: Option<&Value>,
    puerto: Option<i64>,
) -> Result<Value, Fallo> {
    let clave = match motor {
        _ if !json_py::verdadero(motor) => Some(""),
        Some(Value::String(s)) => Some(s.as_str()),
        // Una lista o un objeto no se pueden buscar en un dict.
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        _ => None,
    };
    let buscar = |tabla: &[(&str, &'static str)]| -> Option<&'static str> {
        clave.and_then(|c| tabla.iter().find(|(m, _)| *m == c).map(|(_, t)| *t))
    };
    let (texto, guarda) = match (buscar(PERSISTENCIA_MOTOR), buscar(PERSISTENCIA_ANTIGUA)) {
        (None, _) => ("no comprobado para este motor".to_owned(), Value::Null),
        (Some(texto), Some(antigua)) if puerto.is_some_and(|p| p != 0) => {
            let motor = clave.unwrap_or_default();
            let opciones = OpcionesPs {
                plazo: Duration::from_secs(10),
                ..OpcionesPs::default()
            };
            match puerto.and_then(|p| con_privacidad(motor, p, &ruta_lsof(rutas), &opciones)) {
                Some(true) => (texto.to_owned(), Value::Bool(false)),
                Some(false) => (antigua.to_owned(), Value::Bool(true)),
                None => (
                    format!("{texto} (no se pudo comprobar el proceso cargado)"),
                    Value::Null,
                ),
            }
        }
        (Some(texto), _) => (texto.to_owned(), Value::Bool(false)),
    };
    let mut m = Map::new();
    m.insert("modelos_control".to_owned(), Value::from("ninguna"));
    m.insert("motor".to_owned(), Value::from(texto));
    m.insert("guarda_contenido".to_owned(), guarda);
    Ok(Value::Object(m))
}

/// `_arranco_con_privacidad(motor, puerto)`: si el proceso que escucha en `puerto` arrancó con la
/// redacción de `mcode-servidor`; `None` si no se puede ver.
fn con_privacidad(
    motor: &str,
    puerto: i64,
    ejecutable: &str,
    opciones: &OpcionesPs<'_>,
) -> Option<bool> {
    // `lsof` llega por ruta absoluta (vive en /usr/sbin, que no siempre está en el PATH); la
    // costura permite simularlo en pruebas.
    let filtro = format!("-iTCP:{puerto}");
    let orden = [ejecutable, "-nP", filtro.as_str(), "-sTCP:LISTEN", "-t"];
    let salida = salida_ps(&orden, opciones).ok()?;
    let pid: u32 = salida.split_whitespace().next()?.parse().ok()?;
    let consulta = salida_ps_pid(&[pid], &["command="], "ps", &["-E", "-ww"], opciones).ok()?;
    if consulta.trim().is_empty() {
        return None;
    }
    Some(if motor == "mtplx" {
        consulta.contains("MTPLX_FLIGHT_TEXT=off") && consulta.contains("privacidad_mtplx")
    } else {
        consulta.contains("--log-file off")
    })
}

/// El cuerpo de la petición, con el razonamiento traducido como en `mcode-servidor`.
fn cuerpo(pedido: &Pedido, ya: &Cargado, spec: &Map<String, Value>) -> Result<Value, Fallo> {
    let mut cuerpo = Map::new();
    cuerpo.insert("model".to_owned(), ya.modelo_servido.clone());
    let mensajes = pedido
        .mensajes
        .iter()
        .map(|(rol, contenido)| {
            let mut m = Map::new();
            m.insert("role".to_owned(), Value::from(rol.as_str()));
            m.insert("content".to_owned(), Value::from(contenido.as_str()));
            Value::Object(m)
        })
        .collect();
    cuerpo.insert("messages".to_owned(), Value::Array(mensajes));
    cuerpo.insert("max_tokens".to_owned(), pedido.max_tokens_valor.clone());
    cuerpo.insert("stream".to_owned(), Value::Bool(true));
    let mut opciones = Map::new();
    opciones.insert("include_usage".to_owned(), Value::Bool(true));
    cuerpo.insert("stream_options".to_owned(), Value::Object(opciones));
    if let Some(temperatura) = &pedido.temperatura {
        cuerpo.insert("temperature".to_owned(), temperatura.clone());
    }
    sondas::con_razonamiento(&mut cuerpo, spec, pedido.nivel.clone())?;
    Ok(Value::Object(cuerpo))
}

/// Lo que devuelve una conversación: el texto, el razonamiento y las métricas.
type Conversacion = (String, String, Map<String, Value>);

/// La petición en streaming al backend: `Ok(Err(respuesta))` si el motor no responde bien.
fn conversar(
    puerto: i64,
    cuerpo: &Value,
) -> Result<Result<Conversacion, Map<String, Value>>, Fallo> {
    let no_responde = || Ok(Err(error("motor", "el motor no respondió", None)));
    let datos = json_py::a_ascii(&json_py::volcar(cuerpo));
    let Ok(puerto) = u16::try_from(puerto) else {
        return no_responde();
    };
    let peticion = Peticion {
        metodo: "POST",
        ruta: "/v1/chat/completions",
        plazo: PLAZO_MOTOR,
        cabeceras: &[("Content-Type", "application/json")],
        cuerpo: datos.as_bytes(),
    };
    let inicio = Instant::now();
    let Some((codigo, flujo)) = http_local::abrir(puerto, &peticion) else {
        return no_responde();
    };
    if !(200..300).contains(&codigo) {
        // Se lee el cuerpo antes de cerrar, para no cortarle la respuesta al servidor.
        let _ = std::io::copy(&mut BufReader::new(flujo), &mut std::io::sink());
        let mensaje = format!("el motor respondió HTTP {codigo}");
        return Ok(Err(error("motor", &mensaje, None)));
    }
    let mut lectura = Lectura::default();
    for linea in BufReader::new(flujo).split(b'\n') {
        let Ok(linea) = linea else {
            return no_responde();
        };
        if lectura.linea(&linea, inicio).is_err() {
            return no_responde();
        }
    }
    let total = inicio.elapsed().as_secs_f64();
    lectura.resultado(total)
}

/// Lo leído del stream hasta ahora.
#[derive(Default)]
struct Lectura {
    primero: Option<f64>,
    texto: Vec<Value>,
    razon: Vec<Value>,
    /// `d.get("usage") or uso`: el último `usage` verdadero, sea lo que sea.
    uso: Value,
    fin: Value,
}

impl Lectura {
    /// Una línea del stream. `Err` si el original lanzaría dentro del `try` (el motor no respondió).
    fn linea(&mut self, bruta: &[u8], inicio: Instant) -> Result<(), ()> {
        let linea = String::from_utf8_lossy(bruta);
        let linea =
            linea.trim_matches(|c: char| c.is_whitespace() || ('\x1c'..='\x1f').contains(&c));
        if !linea.starts_with("data:") || linea == "data: [DONE]" {
            return Ok(());
        }
        let resto: String = linea.chars().skip(5).collect();
        let Ok(Some(Value::Object(d))) = json_py::cargar(&resto) else {
            return Err(());
        };
        if let Some(uso) = d.get("usage").filter(|u| json_py::verdadero(Some(u))) {
            self.uso = uso.clone();
        }
        let opciones = match d.get("choices") {
            valor if !json_py::verdadero(valor) => return Ok(()),
            Some(Value::Array(lista)) => lista,
            _ => return Err(()),
        };
        for c in opciones {
            let Value::Object(c) = c else {
                return Err(());
            };
            let delta = match c.get("delta") {
                valor if !json_py::verdadero(valor) => Map::new(),
                Some(Value::Object(delta)) => delta.clone(),
                _ => return Err(()),
            };
            let o_vacio = |v: Option<&Value>| {
                v.filter(|v| json_py::verdadero(Some(v)))
                    .cloned()
                    .unwrap_or_else(|| Value::from(""))
            };
            let t = o_vacio(delta.get("content"));
            let rz = o_vacio(
                delta
                    .get("reasoning_content")
                    .filter(|v| json_py::verdadero(Some(v)))
                    .or_else(|| delta.get("reasoning")),
            );
            if (json_py::verdadero(Some(&t)) || json_py::verdadero(Some(&rz)))
                && self.primero.is_none()
            {
                self.primero = Some(inicio.elapsed().as_secs_f64());
            }
            self.texto.push(t);
            self.razon.push(rz);
            if let Some(fin) = c
                .get("finish_reason")
                .filter(|f| json_py::verdadero(Some(f)))
            {
                self.fin = fin.clone();
            }
        }
        Ok(())
    }

    /// El texto, el razonamiento y las métricas; `Ok(Err(respuesta))` con el `ValueError` de un
    /// `completion_tokens` que `int()` no lee, y `Err` con lo que lanzaría fuera del `try`.
    fn resultado(self, total: f64) -> Result<Result<Conversacion, Map<String, Value>>, Fallo> {
        let unir = |trozos: Vec<Value>| -> Result<String, Fallo> {
            trozos
                .into_iter()
                .map(|t| match t {
                    Value::String(s) => Ok(s),
                    // `"".join` de algo que no es texto lanza.
                    _ => Err(Fallo::excepcion()),
                })
                .collect()
        };
        let texto = unir(self.texto)?;
        let razon = unir(self.razon)?;
        let uso = match self.uso {
            Value::Null => Map::new(),
            Value::Object(uso) => uso,
            // `uso.get` de algo que no es un dict lanza.
            _ => return Err(Fallo::excepcion()),
        };
        let Some(n) = completados(uso.get("completion_tokens"))? else {
            return Ok(Err(error(
                "entrada",
                "la entrada no es un JSON válido",
                None,
            )));
        };
        let mut metricas = Map::new();
        let ttft = match self.primero {
            Some(p) if p != 0.0 => Value::from(json_py::redondear(p, 3)),
            Some(p) => Value::from(p),
            None => Value::Null,
        };
        metricas.insert("ttft_s".to_owned(), ttft);
        metricas.insert(
            "total_s".to_owned(),
            Value::from(json_py::redondear(total, 3)),
        );
        metricas.insert(
            "prompt_tokens".to_owned(),
            uso.get("prompt_tokens").cloned().unwrap_or(Value::Null),
        );
        metricas.insert(
            "completion_tokens".to_owned(),
            if n == 0 { Value::Null } else { Value::from(n) },
        );
        let tok_s = match self.primero {
            Some(p) if n != 0 && p != 0.0 && total > p => memoria::exacto(n)
                .map(|n| Value::from(json_py::redondear(n / (total - p), 1)))
                .ok_or(Fallo::excepcion())?,
            _ => Value::Null,
        };
        metricas.insert("tok_s".to_owned(), tok_s);
        metricas.insert("finish_reason".to_owned(), self.fin);
        Ok(Ok((texto, razon, metricas)))
    }
}

/// `int(uso.get("completion_tokens") or 0)`, ya después de la petición: no se puede derivar sin
/// repetirla. `Ok(None)` es el `ValueError` de un texto que no es un número, que el despacho da
/// como entrada no válida.
fn completados(valor: Option<&Value>) -> Result<Option<i64>, Fallo> {
    match valor {
        valor if !json_py::verdadero(valor) => Ok(Some(0)),
        Some(Value::Bool(b)) => Ok(Some(i64::from(*b))),
        Some(Value::Number(n)) => match (n.as_i64(), n.as_f64()) {
            (Some(i), _) => Ok(Some(i)),
            (None, Some(x)) if x.is_finite() && x.abs() < 9.0e15 => format!("{:.0}", x.trunc())
                .parse()
                .map(Some)
                .map_err(|_| Fallo::excepcion()),
            _ => Err(Fallo::excepcion()),
        },
        Some(Value::String(s)) => {
            let limpio = s.trim_matches(|c: char| c.is_ascii_whitespace());
            let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
            if !cifras.is_empty() && cifras.bytes().all(|b| b.is_ascii_digit()) {
                limpio.parse().map(Some).map_err(|_| Fallo::excepcion())
            } else {
                Ok(None)
            }
        }
        _ => Err(Fallo::excepcion()),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::pruebas_falsos::Falsos;

    #[test]
    fn el_lsof_con_bytes_no_utf8_sigue_al_pid() {
        // El original sustituye los bytes no UTF-8; antes devolvía None por la guarda.
        let f = Falsos::nuevo();
        let lsof = f.script("lsof-falso", b"#!/bin/sh\nprintf '4242\\n\\341bx\\n'\n");
        f.script("ps", b"#!/bin/sh\nprintf 'mlx-serve --log-file off\\n'\n");
        let opciones = f.opciones(Duration::from_secs(5));
        let resultado = con_privacidad(
            "mlx-serve",
            8812,
            lsof.to_str().expect("ruta UTF-8"),
            &opciones,
        );
        assert_eq!(resultado, Some(true));
    }

    #[test]
    fn el_lsof_que_no_acaba_devuelve_none() {
        let f = Falsos::nuevo();
        let lsof = f.script("lsof-falso", b"#!/bin/sh\nexec /bin/sleep 10\n");
        let opciones = f.opciones(Duration::from_millis(300));
        let resultado = con_privacidad(
            "mlx-serve",
            8812,
            lsof.to_str().expect("ruta UTF-8"),
            &opciones,
        );
        assert_eq!(resultado, None);
    }
}
