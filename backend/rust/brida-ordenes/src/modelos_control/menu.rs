//! `estado.estado_menu()`: el estado de los modelos para el menú de la barra sin lanzar procesos
//! en la pasada normal. Solo pregunta a los puertos que escuchan (`procesos.escucha` y
//! `procesos.http_json`, un cliente HTTP mínimo sobre el socket) y saca los PID de una caché que
//! valida con la marca de inicio de cada proceso (`menu-pids.json`); `lsof` solo corre para los
//! puertos que faltan en ella.
//!
//! De cada modelo se da hoy lo que leen sus consumidores (la calibración de memoria): si está
//! activo. El resto de la ficha se recorre hasta donde el original lanzaría al construirla, y lo
//! que solo él resuelve igual se le deriva.

use std::io::{Read as _, Write as _};
use std::net::{SocketAddr, TcpStream};
use std::path::Path;
use std::time::Duration;

use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::motores::ruta_salud;
use brida_nucleo::tabla_procesos::{self, OpcionesPs};
use brida_nucleo::{
    RutasBrida, catalogo_magnitude, convivencia, json_py, memoria, memoria_sistema, registro_uso,
};
use serde_json::{Map, Value, json};

use super::estado::{TAMANOS, igual_py, motores_bloqueados, niveles_razonamiento, nombre_harness};
use super::servidores::{self, Instancia, nombre_bonito};
use super::{carpeta_paquete, medidas};
use crate::app::reserva_chats::pesos_fuera_de_la_huella;
use crate::py;
use crate::servidor::dedicado::Identidad;

/// Plazo de `escucha`: un connect rechazado tarda microsegundos.
const ESPERA_ESCUCHA: Duration = Duration::from_millis(50);
/// Plazo de cada operación de `http_json` (conectar, enviar y cada lectura) en el menú.
pub(crate) const ESPERA_HTTP: Duration = Duration::from_secs(2);
/// Lo más que `http_json` lee: un `/health` nunca es tan grande.
const TOPE_HTTP: usize = 4 * 1024 * 1024;
/// Plazo de `lsof` en `pids_en_escucha`.
const ESPERA_LSOF: Duration = Duration::from_secs(10);

/// Un modelo del catálogo en `estado_menu()["modelos"]`: su identificador, si está activo y su
/// ficha entera, en el orden de claves del original.
pub(crate) struct ModeloMenu {
    pub id: String,
    pub activo: bool,
    pub ficha: Map<String, Value>,
}

/// `estado_menu()` sin la memoria del sistema, que lee quien la usa.
pub(crate) struct Menu {
    pub modelos: Vec<ModeloMenu>,
    pub sueltos: Vec<Value>,
}

/// `estado_menu()`, con los modelos en el orden de sus identificadores.
///
/// # Errors
///
/// `Excepcion` donde el original lanza; `Original` donde solo él da el mismo resultado.
pub(crate) fn estado_menu(rutas: &RutasBrida) -> Result<Menu, Fallo> {
    let catalogo = catalogo(rutas)?;
    let instancias = servidores::instancias(rutas).ok_or(Fallo::Original)?;
    let propios = puertos_propios(&catalogo)?;
    let mut candidatos: Vec<i64> = instancias
        .iter()
        .flat_map(|i| [i.puerto, i.backend])
        .chain(propios.iter().map(|(_, p)| *p))
        .collect();
    candidatos.sort_unstable();
    candidatos.dedup();
    let mut vivos = Vec::new();
    for puerto in candidatos {
        if let Some(puerto) = escucha(puerto)? {
            vivos.push(puerto);
        }
    }
    let vivo = |puerto: i64| u16::try_from(puerto).ok().filter(|p| vivos.contains(p));
    // `salud`: por instancia viva, en el orden del registro.
    let mut salud: Vec<(&Instancia, Option<Value>)> = Vec::new();
    for instancia in &instancias {
        if let Some(puerto) = vivo(instancia.puerto) {
            salud.push((instancia, http_json(puerto, "/health", ESPERA_HTTP)?));
        }
    }
    // Por puerto: el último servicio que lo comparte da la respuesta, como la clave de un dict.
    let mut activos_propios: Vec<(i64, bool)> = Vec::new();
    for (ident, puerto) in &propios {
        if let Some(p) = vivo(*puerto) {
            let ok = http_json(p, salud_de(&catalogo, ident)?, ESPERA_HTTP)?.is_some();
            poner(&mut activos_propios, *puerto, ok);
        }
    }
    // `h and h.get("modelo")`: una respuesta verdadera que no es un objeto lanza.
    let mut sirve: Vec<(&Instancia, &Map<String, Value>)> = Vec::new();
    for (instancia, h) in &salud {
        match h {
            Some(Value::Object(h)) => sirve.push((instancia, h)),
            otra if json_py::verdadero(otra.as_ref()) => return Err(Fallo::excepcion()),
            _ => {}
        }
    }
    let mut necesarios: Vec<i64> = activos_propios
        .iter()
        .filter(|(_, ok)| *ok)
        .map(|(p, _)| *p)
        .chain(
            sirve
                .iter()
                .filter(|(i, h)| json_py::verdadero(h.get("modelo")) && vivo(i.backend).is_some())
                .map(|(i, _)| i.backend),
        )
        .collect();
    let pids = if necesarios.is_empty() {
        Vec::new()
    } else {
        necesarios.sort_unstable();
        necesarios.dedup();
        pids_de(rutas, &necesarios)?
    };
    let en_su_servidor = en_su_servidor(rutas, &catalogo, &propios, &activos_propios)?;
    let medidas =
        medidas::representativas(&rutas.estado("medidas.jsonl"), medidas::Modo::Estricto)?;
    let bloqueados = motores_bloqueados(rutas).ok_or(Fallo::Original)?;
    let mut idents: Vec<&String> = catalogo.keys().collect();
    idents.sort();
    let mut magnitude = None;
    let cargas = convivencia::vivas(rutas);
    let mut modelos = Vec::new();
    for ident in idents {
        let spec = catalogo
            .get(ident)
            .and_then(Value::as_object)
            .ok_or(Fallo::Original)?;
        let vivo = en_vivo(
            ident,
            spec,
            &propios,
            &en_su_servidor,
            &sirve,
            &salud,
            &pids,
        )?;
        let ficha = ficha(
            rutas,
            ident,
            spec,
            &vivo,
            &mut Contexto {
                bloqueados: &bloqueados,
                medidas: &medidas,
                cargas: &cargas,
                magnitude: &mut magnitude,
            },
        )?;
        modelos.push(ModeloMenu {
            id: ident.clone(),
            activo: vivo.activo,
            ficha,
        });
    }
    let sueltos = sueltos(rutas)?;
    Ok(Menu { modelos, sueltos })
}

/// Lo que se sabe en vivo de un modelo.
struct Vivo {
    activo: bool,
    trabajando: bool,
    ram: Option<f64>,
    usuarios: Vec<String>,
}

/// `int(s["puerto"])` de los modelos del catálogo que tienen servidor propio.
fn puertos_propios(catalogo: &Map<String, Value>) -> Result<Vec<(&String, i64)>, Fallo> {
    let mut propios = Vec::new();
    for (ident, spec) in catalogo {
        let spec = spec.as_object().ok_or(Fallo::Original)?;
        if json_py::verdadero(spec.get("propio")) {
            let puerto = spec
                .get("puerto")
                .and_then(Value::as_i64)
                .ok_or(Fallo::Original)?;
            propios.push((ident, puerto));
        }
    }
    Ok(propios)
}

/// La ruta de salud del motor de `ident`. Una lista o un objeto con algo dentro no valen como clave de
/// un dict: el original lanza.
fn salud_de(catalogo: &Map<String, Value>, ident: &str) -> Result<&'static str, Fallo> {
    let motor = catalogo.get(ident).and_then(|spec| spec.get("motor"));
    if matches!(motor, Some(Value::Array(_) | Value::Object(_))) && json_py::verdadero(motor) {
        return Err(Fallo::excepcion());
    }
    Ok(ruta_salud(motor.and_then(Value::as_str)))
}

/// Lo que se sabe en vivo de un modelo: si está activo, si trabaja, su memoria y quién lo usa.
fn en_vivo(
    ident: &str,
    spec: &Map<String, Value>,
    propios: &[(&String, i64)],
    en_su_servidor: &[&String],
    sirve: &[(&Instancia, &Map<String, Value>)],
    salud: &[(&Instancia, Option<Value>)],
    pids: &[(i64, i64)],
) -> Result<Vivo, Fallo> {
    let pid_de = |puerto: i64| pids.iter().find(|(p, _)| *p == puerto).map(|(_, pid)| *pid);
    let suyas: Vec<&(&Instancia, &Map<String, Value>)> = sirve
        .iter()
        .filter(|(_, h)| h.get("modelo").and_then(Value::as_str) == Some(ident))
        .collect();
    let usuarios: Vec<String> = suyas
        .iter()
        .map(|(i, _)| nombre_harness(&i.nombre))
        .collect();
    let en_vuelo = suyas
        .iter()
        .any(|(_, h)| json_py::verdadero(h.get("en_vuelo")));
    // Chats a su servidor dedicado, que no cambian el modelo de ninguna instancia.
    let dedicado = salud
        .iter()
        .any(|(_, h)| servidores::en_vuelo_dedicado(h.as_ref(), ident) > 0);
    let motor = spec.get("motor").and_then(Value::as_str);
    let (activo, trabajando, ram) =
        if let Some((_, puerto)) = propios.iter().find(|(i, _)| *i == ident) {
            let activo = en_su_servidor.iter().any(|i| *i == ident);
            let pid = if activo { pid_de(*puerto) } else { None };
            let ram = match pid {
                Some(pid) if pid != 0 => memoria_sistema::huella_motor_gib(pid, motor)?,
                _ => None,
            };
            let ocupado = if activo {
                let puerto = u16::try_from(*puerto).map_err(|_| Fallo::excepcion())?;
                matches!(http_json(puerto, "/slots", ESPERA_HTTP)?, Some(Value::Array(slots))
                    if slots.iter().any(|s| s.as_object()
                        .is_some_and(|s| json_py::verdadero(s.get("is_processing")))))
            } else {
                false
            };
            (activo, activo && (ocupado || dedicado || en_vuelo), ram)
        } else {
            // Una instancia sin medir deja el modelo sin dato: como 0 daría menos memoria de la real.
            let mut ram = Some(0.0);
            for (instancia, _) in &suyas {
                let medida = match pid_de(instancia.backend).filter(|pid| *pid != 0) {
                    Some(pid) => memoria_sistema::huella_motor_gib(pid, motor)?,
                    None => None,
                };
                ram = ram.zip(medida).map(|(suma, una)| suma + una);
            }
            (!usuarios.is_empty(), en_vuelo || dedicado, ram)
        };
    Ok(Vivo {
        activo,
        trabajando,
        ram,
        usuarios,
    })
}

/// Lo que se lee una vez para todas las fichas.
struct Contexto<'c> {
    bloqueados: &'c Map<String, Value>,
    medidas: &'c Map<String, Value>,
    /// `convivencia.vivas()`.
    cargas: &'c Map<String, Value>,
    /// `catalogo_magnitude._leer()`: se lee con la primera ficha que llega a sus aceleradores.
    magnitude: &'c mut Option<Vec<Value>>,
}

/// La ficha del menú de un modelo, con las claves del original y en su orden. Un motor que no es
/// texto, unos motores que no son un objeto o unos niveles de razonamiento raros se derivan.
fn ficha(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    vivo: &Vivo,
    contexto: &mut Contexto<'_>,
) -> Result<Map<String, Value>, Fallo> {
    let texto_o_nada =
        |clave: &str| matches!(spec.get(clave), None | Some(Value::Null | Value::String(_)));
    // `spec.get("motores") or {}`: las claves de un objeto o los textos de una lista, que se ordenan
    // y en los que se busca igual. Otra cosa la resuelve el original.
    let mut nombres: Vec<String> = match spec.get("motores") {
        Some(Value::Object(motores)) => motores.keys().cloned().collect(),
        Some(Value::Array(motores)) => motores
            .iter()
            .map(|m| m.as_str().map(str::to_owned).ok_or(Fallo::Original))
            .collect::<Result<_, _>>()?,
        valor if !json_py::verdadero(valor) => Vec::new(),
        // `sorted()` de un número lanza `TypeError`.
        Some(Value::Number(_) | Value::Bool(_)) => return Err(Fallo::excepcion()),
        _ => return Err(Fallo::Original),
    };
    nombres.sort();
    if !(texto_o_nada("motor") && texto_o_nada("motor_elegido")) {
        return Err(Fallo::Original);
    }
    let campo = |clave: &str| spec.get(clave).cloned().unwrap_or(Value::Null);
    // `spec.get("motor_elegido") or spec.get("motor")`: los dos son texto o nada.
    let elegido = [spec.get("motor_elegido"), spec.get("motor")]
        .into_iter()
        .find(|v| json_py::verdadero(*v))
        .flatten()
        .and_then(Value::as_str);
    let mut con_id = spec.clone();
    con_id.insert("id".to_owned(), Value::from(ident));
    let opciones = memoria::opciones_contexto(rutas, &con_id, TAMANOS)?;
    let niveles = niveles_razonamiento(spec).ok_or(Fallo::Original)?;
    let suyos: Map<String, Value> = contexto
        .bloqueados
        .iter()
        .filter(|(motor, _)| nombres.contains(*motor))
        .map(|(motor, motivo)| (motor.clone(), motivo.clone()))
        .collect();
    let aceleradores = aceleradores(contexto.magnitude, ident, elegido)?;
    let razonamiento = match spec.get("razonamiento_defecto") {
        valor if json_py::verdadero(valor) => campo("razonamiento_defecto"),
        _ => json!("auto"),
    };
    let flash_attn = match spec.get("flash_attn") {
        Some(Value::String(f)) if ["on", "off", "auto"].contains(&f.as_str()) => json!(f),
        _ => Value::Null,
    };
    let capas = match spec.get("n_gpu_layers") {
        Some(Value::Number(n)) if n.is_i64() || n.is_u64() => json!(n),
        _ => Value::Null,
    };
    let mut ficha = Map::new();
    let mut poner = |clave: &str, valor: Value| {
        ficha.insert(clave.to_owned(), valor);
    };
    poner("id", json!(ident));
    poner("nombre", json!(nombre_bonito(rutas, ident)));
    poner("motor", campo("motor"));
    poner("puerto", campo("puerto"));
    poner(
        "puerto_fijo",
        json!(spec.get("puerto_fijo") == Some(&Value::Bool(true))),
    );
    poner("servidor_propio", campo("propio"));
    poner("activo", json!(vivo.activo));
    poner("trabajando", json!(vivo.trabajando));
    // La huella de sus procesos más los pesos que llama.cpp mapea sin que la huella los cuente.
    let huella = vivo.ram.filter(|ram| *ram != 0.0);
    let ocupa = huella
        .map(|huella| {
            pesos_fuera_de_la_huella(spec).map(|pesos| json_py::redondear(huella + pesos, 1))
        })
        .transpose()?;
    poner("ram_gib", json!(ocupa));
    poner("huella_gib", json!(huella));
    let (reposa, al_usar) = al_contestar(rutas, ident, spec, vivo, ocupa, contexto)?;
    poner("en_reposo", json!(reposa));
    poner("al_usar_gib", json!(al_usar));
    poner("usuarios", json!(vivo.usuarios));
    poner("contexto", campo("contexto"));
    poner("vision", json!(json_py::verdadero(spec.get("vision"))));
    poner("contexto_max", entero_positivo(spec.get("contexto_max")));
    let carga = contexto.cargas.get(ident).filter(|_| vivo.activo);
    for (clave, valor) in en_marcha(rutas, carga) {
        poner(clave, valor);
    }
    poner("flash_attn", flash_attn);
    poner("n_gpu_layers", capas);
    poner(
        "carga_ajustable",
        json!(spec.get("motor") == Some(&json!("llamacpp"))),
    );
    poner("opciones_contexto", json!(opciones));
    poner("razonamiento", razonamiento);
    poner(
        "razonamiento_forzar",
        json!(json_py::verdadero(spec.get("razonamiento_forzar"))),
    );
    poner("niveles_razonamiento", json!(niveles));
    poner("motores", json!(nombres));
    poner("motor_elegido", campo("motor_elegido"));
    poner("aceleradores", Value::Array(aceleradores));
    poner("motores_bloqueados", Value::Object(suyos));
    poner("tok_s", tok_s(contexto.medidas, ident, elegido, spec)?);
    Ok(ficha)
}

/// Si ha soltado sus pesos hasta que se use, y lo que puede llegar a ocupar al contestar.
fn al_contestar(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    vivo: &Vivo,
    ocupa: Option<f64>,
    contexto: &Contexto<'_>,
) -> Result<(bool, Option<f64>), Fallo> {
    let reposa = vivo.activo && !vivo.trabajando && memoria::solto_sus_pesos(spec, ocupa)?;
    let Some(ocupa) = ocupa else {
        return Ok((reposa, None));
    };
    let ram = i64::try_from(memoria_sistema::ram_total_gib())
        .ok()
        .and_then(memoria::exacto)
        .ok_or(Fallo::Original)?;
    let carga = contexto.cargas.get(ident);
    let reservado = carga.and_then(|c| c.get("gib")).and_then(Value::as_f64);
    memoria::al_usar_gib(rutas, ident, spec, reservado, ocupa, ram).map(|gib| (reposa, gib))
}

/// `_en_marcha(carga, activo)`: con qué contexto arrancó el modelo y desde cuándo, según su carga, y con qué versión de su motor.
fn en_marcha(rutas: &RutasBrida, carga: Option<&Value>) -> [(&'static str, Value); 3] {
    let arranque = carga.and_then(|c| c.get("configuracion"));
    let contexto = entero_positivo(arranque.and_then(|c| c.get("contexto")));
    let desde = entero_positivo(carga.and_then(|c| c.get("desde")));
    let pid = carga.and_then(|c| c.get("pid")).and_then(Value::as_u64);
    let version = pid
        .and_then(|p| u32::try_from(p).ok())
        .and_then(|p| registro_uso::version_en_marcha(rutas, p));
    [
        ("contexto_cargado", contexto),
        ("cargado_desde", desde),
        ("version_motor", json!(version)),
    ]
}

/// `_entero(valor)`: el entero si es positivo; cualquier otra cosa, nulo.
fn entero_positivo(valor: Option<&Value>) -> Value {
    valor
        .filter(|v| v.as_i64().is_some_and(|n| n > 0))
        .cloned()
        .unwrap_or(Value::Null)
}

/// `catalogo_magnitude.aceleradores(ident, motor)`: los del modelo, del motor si lo hay.
fn aceleradores(
    magnitude_leido: &mut Option<Vec<Value>>,
    ident: &str,
    elegido: Option<&str>,
) -> Result<Vec<Value>, Fallo> {
    if magnitude_leido.is_none() {
        // Lanza si no vale, después de que `opciones_contexto` haya guardado el perfil.
        let carpeta = carpeta_paquete().ok_or(Fallo::Original)?;
        *magnitude_leido = Some(catalogo_magnitude::leer(&format!(
            "{carpeta}/catalogo_magnitude.json"
        ))?);
    }
    let magnitude = magnitude_leido.as_deref().unwrap_or_default();
    Ok(match catalogo_magnitude::modelo(magnitude, ident) {
        None => Vec::new(),
        Some(m) => {
            let todos = match m.get("aceleradores") {
                Some(Value::Array(a)) => a.as_slice(),
                valor if !json_py::verdadero(valor) => &[],
                _ => return Err(Fallo::Original),
            };
            let mut suyos = Vec::new();
            for a in todos {
                let a = a.as_object().ok_or(Fallo::Original)?;
                if elegido.is_none() || a.get("motor").and_then(Value::as_str) == elegido {
                    suyos.push(Value::Object(a.clone()));
                }
            }
            suyos
        }
    })
}

/// `(((medidas.get(ident) or {}).get(motor) or {}).get("benchmark") or {}).get("tok_s_mediana")
/// or spec.get("tok_s_medido")`. Un nivel verdadero que no es un objeto lanza.
fn tok_s(
    medidas: &Map<String, Value>,
    ident: &str,
    motor: Option<&str>,
    spec: &Map<String, Value>,
) -> Result<Value, Fallo> {
    let nivel = |valor: Option<&Value>, clave: Option<&str>| -> Result<Option<Value>, Fallo> {
        match valor {
            Some(Value::Object(o)) => Ok(clave.and_then(|c| o.get(c)).cloned()),
            v if !json_py::verdadero(v) => Ok(None),
            _ => Err(Fallo::excepcion()),
        }
    };
    let modelo = medidas.get(ident).cloned();
    let por_motor = nivel(modelo.as_ref(), motor)?;
    let benchmark = nivel(por_motor.as_ref(), Some("benchmark"))?;
    let mediana = nivel(benchmark.as_ref(), Some("tok_s_mediana"))?;
    Ok(match mediana {
        valor if json_py::verdadero(valor.as_ref()) => valor.unwrap_or(Value::Null),
        _ => spec.get("tok_s_medido").cloned().unwrap_or(Value::Null),
    })
}

/// `sueltos` de `vigilante.json`: los procesos que siguen siendo los mismos (su marca de inicio
/// es la que anotó el vigilante). Lo que no tiene la forma que el vigilante escribe (un objeto con
/// una lista de objetos con PID y sus campos) se deriva.
fn sueltos(rutas: &RutasBrida) -> Result<Vec<Value>, Fallo> {
    let Some(vigilante) = py::leer_json(&rutas.estado("vigilante.json"))? else {
        return Ok(Vec::new());
    };
    let Value::Object(vigilante) = vigilante else {
        return Err(Fallo::Original);
    };
    let lista = match vigilante.get("sueltos") {
        Some(Value::Array(sueltos)) => sueltos.as_slice(),
        valor if !json_py::verdadero(valor) => &[],
        _ => return Err(Fallo::Original),
    };
    let mut sueltos = Vec::new();
    for s in lista {
        let s = s.as_object().ok_or(Fallo::Original)?;
        let pid = s
            .get("pid")
            .and_then(Value::as_i64)
            .filter(|pid| i32::try_from(*pid).is_ok())
            .ok_or(Fallo::Original)?;
        let Some(marca) = memoria_sistema::inicio(pid)? else {
            continue;
        };
        let anotada = s.get("inicio").cloned().unwrap_or(Value::Null);
        if igual_py(&Value::from(marca), &anotada).ok_or(Fallo::Original)? {
            let mut suelto = Map::new();
            for clave in ["pid", "ram_gib", "orden", "puertos"] {
                // `s[k]` sin la clave lanza `KeyError`.
                let valor = s.get(clave).ok_or(Fallo::excepcion())?;
                suelto.insert(clave.to_owned(), valor.clone());
            }
            sueltos.push(Value::Object(suelto));
        }
    }
    Ok(sueltos)
}

/// `d[clave] = valor` sobre una lista de pares: conserva el sitio de la primera vez.
fn poner<V>(pares: &mut Vec<(i64, V)>, clave: i64, valor: V) {
    match pares.iter_mut().find(|(k, _)| *k == clave) {
        Some(par) => par.1 = valor,
        None => pares.push((clave, valor)),
    }
}

/// `escucha(puerto)`: el puerto si algo escucha en 127.0.0.1. Un puerto fuera de rango lanza
/// `OverflowError` en el original.
fn escucha(puerto: i64) -> Result<Option<u16>, Fallo> {
    let puerto = u16::try_from(puerto).map_err(|_| Fallo::excepcion())?;
    let direccion = SocketAddr::from(([127, 0, 0, 1], puerto));
    Ok(TcpStream::connect_timeout(&direccion, ESPERA_ESCUCHA)
        .is_ok()
        .then_some(puerto))
}

/// `http_json(puerto, ruta)`: `GET` en HTTP/1.1 con `Connection: close`, sin cabecera de
/// autorización ni redirecciones, y el JSON de una respuesta 2xx; `None` si no responde, responde
/// otra cosa, pasa de 4 MiB o no es JSON (`null` tampoco cuenta como respuesta).
pub(crate) fn http_json(puerto: u16, ruta: &str, espera: Duration) -> Result<Option<Value>, Fallo> {
    let Some(crudo) = pedir_crudo(puerto, ruta, espera) else {
        return Ok(None);
    };
    json_de_respuesta(&crudo)
}

/// El JSON de una respuesta HTTP cruda (la de `http_json` o la de `_http_plazo`): el cuerpo de una
/// respuesta 2xx, juntando los trozos si viene troceada; `None` si no es 2xx o no es JSON.
pub(crate) fn json_de_respuesta(crudo: &[u8]) -> Result<Option<Value>, Fallo> {
    let (cabecera, cuerpo) = particion(crudo, b"\r\n\r\n");
    let lineas = trozos(cabecera, b"\r\n");
    let estado = lineas.first().copied().unwrap_or_default();
    let Some(codigo) = estado
        .split(u8::is_ascii_whitespace)
        .filter(|t| !t.is_empty())
        .nth(1)
    else {
        return Ok(None);
    };
    match entero_py(codigo, 10)? {
        Some(codigo) if (200..300).contains(&codigo) => {}
        _ => return Ok(None),
    }
    let troceado = lineas.iter().skip(1).any(|l| {
        let l = l.to_ascii_lowercase();
        l.starts_with(b"transfer-encoding:") && l.windows(7).any(|w| w == b"chunked")
    });
    let datos = if troceado {
        match juntar_trozos(cuerpo)? {
            Some(datos) => datos,
            None => return Ok(None),
        }
    } else {
        cuerpo.to_vec()
    };
    Ok(json_py::cargar(&String::from_utf8_lossy(&datos))?.filter(|v| !v.is_null()))
}

/// La respuesta entera, leída hasta que el servidor cierra; `None` si falla o pasa del tope.
pub(crate) fn pedir_crudo(puerto: u16, ruta: &str, espera: Duration) -> Option<Vec<u8>> {
    pedir_crudo_detalle(puerto, ruta, espera).ok()
}

/// Por qué no llegó una respuesta entera.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum FallaHttp {
    /// Nadie escucha en el puerto (`ECONNREFUSED`).
    Rechazada,
    /// La conexión no se abrió por otra causa (el plazo, sobre todo).
    AlConectar,
    /// Falló el envío de la petición.
    AlEnviar,
    /// Falló la lectura antes de recibir nada: el plazo o la conexión cerrada por el otro lado
    /// (`ConnectionReset`).
    AlRecibir(std::io::ErrorKind),
    /// El servidor cerró sin responder nada.
    Vacia,
    /// Falló la lectura a medias, o la respuesta pasa del tope.
    AMedias,
}

/// Como [`pedir_crudo`], con la causa del fallo.
pub(crate) fn pedir_crudo_detalle(
    puerto: u16,
    ruta: &str,
    espera: Duration,
) -> Result<Vec<u8>, FallaHttp> {
    let direccion = SocketAddr::from(([127, 0, 0, 1], puerto));
    let mut conexion = TcpStream::connect_timeout(&direccion, espera).map_err(|e| {
        if e.kind() == std::io::ErrorKind::ConnectionRefused {
            FallaHttp::Rechazada
        } else {
            FallaHttp::AlConectar
        }
    })?;
    conexion
        .set_read_timeout(Some(espera))
        .and_then(|()| conexion.set_write_timeout(Some(espera)))
        .map_err(|_| FallaHttp::AlConectar)?;
    let peticion = format!(
        "GET {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nAccept: application/json\r\n\
         {}Connection: close\r\n\r\n",
        crate::claves_motor::cabecera(puerto)
    );
    conexion
        .write_all(peticion.as_bytes())
        .map_err(|_| FallaHttp::AlEnviar)?;
    let mut crudo = Vec::new();
    let mut bloque = vec![0; 65_536];
    loop {
        match conexion.read(&mut bloque) {
            Ok(0) if crudo.is_empty() => return Err(FallaHttp::Vacia),
            Ok(0) => return Ok(crudo),
            Ok(n) => crudo.extend_from_slice(&bloque[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) if crudo.is_empty() => return Err(FallaHttp::AlRecibir(e.kind())),
            Err(_) => return Err(FallaHttp::AMedias),
        }
        if crudo.len() > TOPE_HTTP {
            return Err(FallaHttp::AMedias);
        }
    }
}

/// El cuerpo de una respuesta `chunked` decodificado como el original: `None` si un tamaño no es
/// hexadecimal.
pub(crate) fn juntar_trozos(cuerpo: &[u8]) -> Result<Option<Vec<u8>>, Fallo> {
    let mut datos = Vec::new();
    let mut resto = cuerpo;
    while !resto.is_empty() {
        let (tam, despues) = particion(resto, b"\r\n");
        let tam = tam.split(|b| *b == b';').next().unwrap_or_default();
        let n = match entero_py(tam, 16)? {
            Some(0) => break,
            Some(n) => usize::try_from(n).map_err(|_| Fallo::Original)?,
            None => return Ok(None),
        };
        datos.extend_from_slice(&despues[..n.min(despues.len())]);
        resto = despues.get(n.saturating_add(2)..).unwrap_or_default();
    }
    Ok(Some(datos))
}

/// `bytes.partition(sep)`: lo de antes y lo de después del primer separador (o todo y nada).
pub(crate) fn particion<'a>(texto: &'a [u8], sep: &[u8]) -> (&'a [u8], &'a [u8]) {
    match texto.windows(sep.len()).position(|w| w == sep) {
        Some(i) => (&texto[..i], &texto[i + sep.len()..]),
        None => (texto, &[]),
    }
}

/// `bytes.split(sep)`.
pub(crate) fn trozos<'a>(texto: &'a [u8], sep: &[u8]) -> Vec<&'a [u8]> {
    let mut salida = Vec::new();
    let mut resto = texto;
    loop {
        let (antes, despues) = particion(resto, sep);
        salida.push(antes);
        if antes.len() == resto.len() {
            return salida;
        }
        resto = despues;
    }
}

/// `int(texto, base)` de unos bytes: `Some` si lo lee y `None` si lanza `ValueError`. Lo que solo
/// Python lee igual (signo, `_`, el prefijo `0x`, espacios raros o letras de fuera de ASCII) se
/// deriva.
pub(crate) fn entero_py(texto: &[u8], base: u32) -> Result<Option<i64>, Fallo> {
    let limpio = texto.trim_ascii();
    let digito = |b: &u8| char::from(*b).is_digit(base);
    if !limpio.is_empty() && limpio.iter().all(digito) {
        let cifras = std::str::from_utf8(limpio).map_err(|_| Fallo::Original)?;
        return i64::from_str_radix(cifras, base)
            .map(Some)
            .map_err(|_| Fallo::Original);
    }
    let dudoso = |b: &u8| !b.is_ascii() || b"+-_xX\x0b".contains(b);
    if limpio.iter().any(dudoso) {
        return Err(Fallo::Original);
    }
    Ok(None)
}

/// `_pids_de(puertos)`: el PID que escucha en cada puerto. La caché vale mientras la marca de
/// inicio del proceso no cambie; los puertos que faltan se buscan con `lsof` y la caché se
/// reescribe si cambia.
fn pids_de(rutas: &RutasBrida, puertos: &[i64]) -> Result<Vec<(i64, i64)>, Fallo> {
    let ruta = rutas.estado("menu-pids.json");
    let cache = py::leer_json(&ruta)?.unwrap_or_else(|| Value::Object(Map::new()));
    // `cache.get(…)` lanza si la caché no es un objeto.
    let Value::Object(guardados) = &cache else {
        return Err(Fallo::excepcion());
    };
    let mut pids = Vec::new();
    let mut faltan = Vec::new();
    for &puerto in puertos {
        let guardado = guardados.get(&puerto.to_string());
        if !json_py::verdadero(guardado) {
            faltan.push(puerto);
            continue;
        }
        let Some(Value::Array(par)) = guardado else {
            return Err(Fallo::Original);
        };
        let pid = par.first().and_then(Value::as_i64).ok_or(Fallo::Original)?;
        let marca = marca_de(pid)?;
        // Con un solo elemento, `c[1]` lanza `IndexError`.
        let otra = par.get(1).ok_or(Fallo::excepcion())?;
        if igual_py(&marca, otra).ok_or(Fallo::Original)? {
            pids.push((puerto, pid));
        } else {
            faltan.push(puerto);
        }
    }
    if !faltan.is_empty() {
        let opciones = OpcionesPs {
            plazo: ESPERA_LSOF,
            ..OpcionesPs::default()
        };
        for (puerto, pid) in pids_en_escucha(&faltan, &tabla_procesos::ruta_lsof(rutas), &opciones)?
        {
            poner(&mut pids, puerto, pid);
        }
        let mut nuevo = Map::new();
        for &(puerto, pid) in &pids {
            let marca = vec![Value::from(pid), marca_de(pid)?];
            let guardado = guardados.get(&puerto.to_string());
            let vale = guardado
                .and_then(Value::as_array)
                .filter(|g| g.starts_with(&marca));
            nuevo.insert(
                puerto.to_string(),
                Value::Array(vale.cloned().unwrap_or(marca)),
            );
        }
        let nuevo = Value::Object(nuevo);
        if !igual_py(&nuevo, &cache).ok_or(Fallo::Original)? {
            guardar_cache(&ruta, &nuevo);
        }
    }
    Ok(pids)
}

/// `_en_su_servidor(contestan)`: los modelos a los que atiende su propio servidor. Que en su puerto conteste
/// algo no basta: puede ser otro programa que lo ha ocupado. A cada proceso se le pregunta una vez: detrás de
/// su PID y de su marca de inicio quedan los modelos que ya se sabe que son suyos.
fn en_su_servidor<'c>(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    propios: &[(&'c String, i64)],
    activos_propios: &[(i64, bool)],
) -> Result<Vec<&'c String>, Fallo> {
    let ruta = rutas.estado("menu-pids.json");
    let mut cache = match brida_nucleo::util::leer_json(Path::new(&ruta)) {
        Some(Value::Object(cache)) => cache,
        _ => Map::new(),
    };
    let (mut suyos, mut nuevos) = (Vec::new(), false);
    for &(ident, puerto) in propios {
        if !activos_propios.contains(&(puerto, true)) {
            continue;
        }
        let spec = catalogo
            .get(ident)
            .and_then(Value::as_object)
            .ok_or(Fallo::Original)?;
        let guardado = cache
            .get_mut(&puerto.to_string())
            .and_then(Value::as_array_mut)
            .filter(|g| !g.is_empty());
        if guardado
            .as_ref()
            .is_some_and(|g| g.iter().skip(2).any(|i| i.as_str() == Some(ident)))
        {
            suyos.push(ident);
            continue;
        }
        let sin_servicio = json_py::verdadero(spec.get("modalidad")).then_some(true);
        let puerto = u16::try_from(puerto).map_err(|_| Fallo::Excepcion)?;
        if Identidad::de(ident, spec).atiende_en(puerto, sin_servicio) {
            suyos.push(ident);
            if let Some(guardado) = guardado {
                guardado.push(json!(ident));
                nuevos = true;
            }
        }
    }
    if nuevos {
        guardar_cache(&ruta, &Value::Object(cache));
    }
    Ok(suyos)
}

/// `_proc.inicio(pid)` como valor JSON (`null` si el proceso no existe).
fn marca_de(pid: i64) -> Result<Value, Fallo> {
    Ok(memoria_sistema::inicio(pid)?.map_or(Value::Null, Value::from))
}

/// Escribe la caché por un temporal y lo renombra; si no se puede, la próxima vez se busca otra vez.
fn guardar_cache(ruta: &str, cache: &Value) {
    let temporal = format!("{ruta}.tmp");
    let escrita = Path::new(ruta)
        .parent()
        .is_none_or(|carpeta| std::fs::create_dir_all(carpeta).is_ok())
        && std::fs::write(&temporal, json_py::a_ascii(&json_py::volcar(cache))).is_ok();
    if escrita {
        let _ = std::fs::rename(&temporal, ruta);
    }
}

/// `pids_en_escucha(puertos)`: puerto → PID que escucha, según `lsof -Fpn`. Sin `lsof` o si no
/// termina a tiempo, ninguno.
pub(super) fn pids_en_escucha(
    puertos: &[i64],
    ejecutable: &str,
    opciones: &OpcionesPs<'_>,
) -> Result<Vec<(i64, i64)>, Fallo> {
    // Por su ruta absoluta, como el original: un `lsof` del PATH no responde por el sistema; la
    // costura permite simularlo en pruebas.
    let filtros: Vec<String> = puertos.iter().map(|p| format!("-iTCP:{p}")).collect();
    let mut orden: Vec<&str> = vec![ejecutable, "-nP", "-sTCP:LISTEN", "-Fpn"];
    orden.extend(filtros.iter().map(String::as_str));
    let Ok(salida) = tabla_procesos::salida_ps(&orden, opciones) else {
        return Ok(Vec::new());
    };
    leer_pids(&salida)
}

/// Lo que da una salida de `lsof -Fpn`: un `p<pid>` por proceso y un `n<dirección>` por puerto,
/// el primero que escucha en cada puerto.
fn leer_pids(salida: &str) -> Result<Vec<(i64, i64)>, Fallo> {
    let mut pids = Vec::new();
    let mut pid = 0;
    for linea in py::lineas(salida) {
        if let Some(numero) = linea.strip_prefix('p') {
            pid = entero_py(numero.as_bytes(), 10)?.ok_or(Fallo::excepcion())?;
        } else if let Some(nombre) = linea.strip_prefix('n')
            && pid != 0
        {
            // Sin «:», `rsplit(":", 1)[1]` lanza `IndexError`; un puerto que no es entero se salta.
            let (_, puerto) = nombre.rsplit_once(':').ok_or(Fallo::excepcion())?;
            if let Some(puerto) = entero_py(puerto.as_bytes(), 10)?
                && !pids.iter().any(|(p, _)| *p == puerto)
            {
                pids.push((puerto, pid));
            }
        }
    }
    Ok(pids)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::pruebas_falsos::Falsos;

    #[test]
    fn la_salida_de_lsof_como_el_original() {
        // Un PID que no es un número lanza (`int()`); con signo, lo resuelve el original.
        assert_eq!(leer_pids("pabc\n"), Err(Fallo::Excepcion));
        assert_eq!(leer_pids("p+5\n"), Err(Fallo::Original));
        // Una dirección sin «:» lanza (`IndexError`).
        assert_eq!(leer_pids("p12\nnsin\n"), Err(Fallo::Excepcion));
        // Un puerto «*» se salta, IPv6 cuenta, el primero de cada puerto manda y tras un PID 0 nada cuenta.
        assert_eq!(
            leer_pids("p12\nf5\nn127.0.0.1:*\nn[::1]:80\nn127.0.0.1:80\np0\nn127.0.0.1:81\n"),
            Ok(vec![(80, 12)])
        );
        assert_eq!(leer_pids(""), Ok(Vec::new()));
    }

    #[test]
    fn int_de_bytes_como_python() {
        assert_eq!(entero_py(b" 200 ", 10), Ok(Some(200)));
        assert_eq!(entero_py(b"1A", 16), Ok(Some(26)));
        assert_eq!(entero_py(b"", 16), Ok(None));
        assert_eq!(entero_py(b"zz", 16), Ok(None));
        assert_eq!(entero_py(b"*", 10), Ok(None));
        assert_eq!(entero_py(b"+5", 10), Err(Fallo::Original));
        assert_eq!(entero_py(b"0x1a", 16), Err(Fallo::Original));
        assert_eq!(entero_py(b"1_0", 10), Err(Fallo::Original));
    }

    #[test]
    fn particion_y_trozos_como_bytes() {
        assert_eq!(
            particion(b"a\r\n\r\nb", b"\r\n\r\n"),
            (&b"a"[..], &b"b"[..])
        );
        assert_eq!(particion(b"ab", b"\r\n"), (&b"ab"[..], &b""[..]));
        assert_eq!(trozos(b"a\r\nb\r\n", b"\r\n"), vec![&b"a"[..], b"b", b""]);
        assert_eq!(trozos(b"", b"\r\n"), vec![&b""[..]]);
    }

    #[test]
    fn trozos_de_una_respuesta_chunked() {
        assert_eq!(
            juntar_trozos(b"3\r\nabc\r\n2;x\r\nde\r\n0\r\n\r\n"),
            Ok(Some(b"abcde".to_vec()))
        );
        assert_eq!(juntar_trozos(b"3\r\nab"), Ok(Some(b"ab".to_vec())));
        assert_eq!(juntar_trozos(b"zz\r\nabc"), Ok(None));
    }

    #[test]
    fn el_lsof_con_bytes_no_utf8_da_los_pids() {
        // El original sustituye los bytes no UTF-8; esta versión no debe fallar por
        // ellos.
        let f = Falsos::nuevo();
        let ruta = f.script(
            "lsof-falso",
            b"#!/bin/sh\nprintf 'p4242\\nn127.0.0.1:8790\\n\\341bx\\n'\n",
        );
        let opciones = f.opciones(Duration::from_secs(5));
        let pids = pids_en_escucha(&[8790], ruta.to_str().expect("ruta UTF-8"), &opciones).ok();
        assert_eq!(
            pids,
            Some(vec![(8790, 4242)]),
            "un lsof con bytes no UTF-8 no debe fallar"
        );
    }

    #[test]
    fn el_lsof_que_no_acaba_no_deja_pids() {
        let f = Falsos::nuevo();
        let ruta = f.script("lsof-falso", b"#!/bin/sh\nexec /bin/sleep 10\n");
        let opciones = f.opciones(Duration::from_millis(300));
        let pids = pids_en_escucha(&[8790], ruta.to_str().expect("ruta UTF-8"), &opciones).ok();
        assert_eq!(
            pids,
            Some(Vec::new()),
            "un lsof que no acaba no deja puertos"
        );
    }
}
