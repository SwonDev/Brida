//! `modelos-control capacidad --json` y `capacidad --json-stdin` (`memoria.capacidad`): qué
//! modelos del catálogo caben, a qué contexto y con quién, bajo el techo de la guardia.
//!
//! Un modelo cargado cuenta con su huella y su KV en uso, y resta lo que ya ocupa de lo que queda
//! ahora; la reserva de los chats cargados es la de la guardia de generación (`reserva_chats`).
//! Las reservas de generación salen del contrato de `generar-recursos` (la receta más exigente
//! de cada modalidad con lo instalado). Si el contrato deriva, responde el original.

use std::cmp::Ordering;
use std::collections::BTreeSet;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::memoria::{self, AlEncender, CONTEXTO_DEFECTO, ESCALERA, Ficha, Medido};
use brida_nucleo::{RutasBrida, cantidades, convivencia, hardware, json_py, memoria_sistema, util};
use serde_json::{Map, Value, json};

use super::calibrar::{EnVivo, Kv, ModeloVivo, catalogo_memoria, en_vivo};
use super::recursos::memoria_generar::{Receta, necesidad_bytes, pesos_magenta, stt_disponible};
use super::recursos_locales::Paso;
use super::reserva_chats::reserva_chats;
use super::{MAX_ENTRADA_B7, Respuesta, arrancar, entrada_objeto, recursos, responder};
use crate::py;

/// `memoria.VERSION_CONTRATO`.
const VERSION_CONTRATO: i64 = 1;
/// `memoria.MODALIDADES`: los tipos de generación con reserva propia, en su orden.
const MODALIDADES: [&str; 5] = ["imagen", "video", "audio_voz", "musica", "3d"];
/// `memoria.RESERVA_SISTEMA_GIB`.
const RESERVA_SISTEMA_GIB: f64 = 8.0;
/// `memoria.MAX_COMBINACIONES`.
const MAX_COMBINACIONES: usize = 200;
/// Bytes en un GiB.
const GIB: i64 = 1 << 30;
/// `notas` de la salida.
const NOTAS: &str =
    "memoria(ctx) = base + ctx·KV/token + pico de generación; «medido» con dos puntos o más y pico";

/// Atiende `capacidad --json` y `capacidad --json-stdin`; cualquier otra forma, el original.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let con_entrada = match argumentos.get(1..)? {
        [forma] if forma == "--json" => false,
        [forma] if forma == "--json-stdin" => true,
        _ => return None,
    };
    let rutas = arrancar(argumentos)?;
    let respuesta = if con_entrada {
        match entrada_objeto(MAX_ENTRADA_B7) {
            Ok(datos) => match reserva_pedida(&datos) {
                Ok(pedida) => capacidad(&rutas, pedida),
                Err(()) => Ok(error_entrada()),
            },
            Err(respuesta) => respuesta,
        }
    } else {
        capacidad(&rutas, None)
    };
    responder(&rutas, respuesta)
}

/// `capacidad(datos)` con la reserva pedida, si la hay.
fn capacidad(rutas: &RutasBrida, pedida: Option<&'static str>) -> Respuesta {
    let vivo = en_vivo(rutas)?;
    let total = memoria_sistema::ram_total_gib();
    let presion = memoria_sistema::presion_memoria(rutas);
    let perfil = hardware::perfil(rutas).ok_or(Fallo::excepcion())?;
    let campo = |clave: &str| perfil.get(clave).cloned().unwrap_or(Value::Null);
    let (techo, techo_actual, reposo) = (
        campo("techo_wired_gib"),
        campo("techo_wired_actual_gib"),
        campo("wired_reposo_gib"),
    );
    let margen = memoria::margen_sistema_gib(rutas, presion)?;
    let para_modelos = json_py::redondear(memoria::presupuesto_gib(rutas, &perfil)?, 1);
    let techo_seguro = mayor_que_cero(flotante_o_cero(&techo)? - margen);
    let reservas = reservas_generacion(rutas)?;
    let catalogo = catalogo_memoria(rutas)?;
    // Lo que queda con la máquina en reposo; sin techo no se cuenta.
    let disponible_reposo = if json_py::verdadero(Some(&techo)) {
        let reposo = if json_py::verdadero(Some(&reposo)) {
            memoria::operando(Some(&reposo))?
        } else {
            0.0
        };
        Some(techo_seguro - reposo)
    } else {
        None
    };
    let ahora = Hueco {
        reservan: reservan(&vivo, &convivencia::en_memoria(rutas))?,
        vivo: &vivo,
        techo_seguro,
        de_apps: margen.min(memoria::margen_sistema_gib(rutas, Some(1))?),
        disponible_reposo,
    };
    // Lo que un modelo más puede ocupar ahora mismo.
    let quedan = ahora
        .disponible(None)?
        .map(|queda| json_py::redondear(queda, 1));
    let ram_gib = i64::try_from(total)
        .ok()
        .and_then(memoria::exacto)
        .ok_or(Fallo::Original)?;
    let filas = filas(rutas, &catalogo, &ahora, ram_gib)?;
    let combinaciones = combinaciones_con(
        &filas,
        disponible_reposo.unwrap_or(0.0),
        &reservas,
        pedida.unwrap_or("imagen"),
    )?;
    let generacion: Map<String, Value> = reservas
        .iter()
        .map(|(m, r)| ((*m).to_owned(), json!(r)))
        .collect();
    let libre = vivo
        .wired_gib
        .map(|wired| json_py::redondear(ram_gib - wired, 1));
    let mut salida = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(VERSION_CONTRATO)),
        (
            "capturado",
            json!(
                jiff::ZonedDateTime::now()
                    .strftime("%Y-%m-%dT%H:%M:%S%z")
                    .to_string()
            ),
        ),
        ("reserva_chats", reserva_chats(rutas, &vivo)?.a_json()),
        (
            "memoria",
            json!({"total_gib": total, "wired_gib": vivo.wired_gib, "libre_gib": libre,
                   "usada_gib": memoria_sistema::memoria_usada_gib(),
                   "presion": presion, "techo_gib": techo, "techo_actual_gib": techo_actual,
                   "wired_reposo_gib": reposo, "para_modelos_gib": para_modelos,
                   "quedan_para_modelos_gib": quedan,
                   "reservas": {"sistema_gib": margen, "sistema_base_gib": RESERVA_SISTEMA_GIB,
                                "generacion": generacion}}),
        ),
        (
            "margen_memoria",
            json!({"presion": presion, "sistema_gib": margen,
                   "techo_seguro_gib": json_py::redondear(techo_seguro, 1)}),
        ),
        (
            "modelos",
            Value::Array(
                filas
                    .iter()
                    .map(|f| Value::Object(f.salida.clone()))
                    .collect(),
            ),
        ),
        ("combinaciones", Value::Object(combinaciones)),
        ("notas", json!(NOTAS)),
        ("red", json!({"usa": false})),
        ("lee_llavero", json!(false)),
        ("error", Value::Null),
    ] {
        salida.insert(clave.to_owned(), valor);
    }
    Ok(salida)
}

/// `reserva` de la entrada: `Ok(None)` sin reserva, `Ok(Some(modalidad))` con una válida y
/// `Err` si la entrada no es la del contrato (`==` de Python: `true` y `1.0` valen por 1).
fn reserva_pedida(datos: &Map<String, Value>) -> Result<Option<&'static str>, ()> {
    let campos_bien = json_py::igual_a_uno(datos.get("version_contrato"))
        && datos
            .keys()
            .all(|k| k == "version_contrato" || k == "reserva");
    if !campos_bien {
        return Err(());
    }
    match datos.get("reserva") {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(r)) => MODALIDADES
            .iter()
            .find(|m| *m == r)
            .map(|m| Some(*m))
            .ok_or(()),
        Some(_) => Err(()),
    }
}

fn error_entrada() -> Map<String, Value> {
    let lista: Vec<String> = MODALIDADES.iter().map(|m| format!("'{m}'")).collect();
    let mensaje = format!("reserva: una de [{}]", lista.join(", "));
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    salida.insert(
        "error".to_owned(),
        json!({"codigo": "entrada", "mensaje": mensaje}),
    );
    salida
}

/// Una fila de `modelos`, con lo que las combinaciones necesitan de ella.
struct Fila {
    id: String,
    configurado: i64,
    medido: Option<Medido>,
    salida: Map<String, Value>,
}

/// La fila de un modelo apagado: lo que pide a su contexto y hasta dónde cabe ahora y en reposo.
fn fila(
    rutas: &RutasBrida,
    (ident, spec): (&str, &Map<String, Value>),
    ahora: &Hueco<'_>,
    ram_gib: f64,
    fijados: &BTreeSet<&'static str>,
) -> Result<Fila, Fallo> {
    // Si está cargado se sustituiría: lo suyo no cuenta.
    let (disponible_ahora, disponible_reposo) =
        (ahora.disponible(Some(ident))?, ahora.disponible_reposo);
    let ficha = memoria::ficha(rutas, ident, spec)?;
    let medido = ficha.medido;
    let tope = memoria::entero_o(
        &[spec.get("contexto_max"), spec.get("contexto")],
        CONTEXTO_DEFECTO,
    )?;
    let configurado = memoria::entero_o(&[spec.get("contexto")], CONTEXTO_DEFECTO)?;
    let gib = |contexto: i64| -> Result<Option<f64>, Fallo> {
        medido
            .map(|m| {
                memoria::exacto(contexto)
                    .map(|x| m.gib(x))
                    .ok_or(Fallo::Original)
            })
            .transpose()
    };
    let pide = memoria::al_encender_gib(rutas, ident, spec, &ficha, ram_gib, fijados)?;
    // Con todas sus peticiones puede ser más, y nunca más que el límite que se pone su motor.
    let limite = memoria::tope_propio_gib(spec, ram_gib)?.filter(|t| *t != 0.0);
    let necesita = gib(configurado)?
        .map(|n| pide.map_or(n, |p| if p.entero > n { p.entero } else { n }))
        .map(|n| limite.map_or(n, |t| n.min(t)));
    let cabe = pide
        .zip(disponible_ahora)
        .map(|(pide, queda)| ahora.entra(pide, queda, ident));
    let mut a_contexto = Map::new();
    for c in ESCALERA.into_iter().filter(|c| *c <= tope) {
        a_contexto.insert(c.to_string(), json!(gib(c)?));
    }
    let maximo = |disponible: Option<f64>| {
        let maximo = medido
            .zip(disponible)
            .and_then(|(m, d)| memoria::maximo_contexto(&m, tope, d));
        // El que ya tiene cabe, aunque al contestar pueda pasar un poco de lo que se deja a los modelos.
        if cabe == Some(true) {
            Some(maximo.unwrap_or(0).max(configurado))
        } else {
            maximo
        }
    };
    let motivo = match (cabe, necesita, disponible_ahora) {
        (Some(true), _, _) => Value::Null,
        (_, None, _) => json!("sin datos de memoria"),
        (_, Some(n), Some(d)) => json!(format!(
            "necesita {} y quedan {} bajo el techo",
            cantidades::memoria(n, "es"),
            cantidades::cifra(d, "es")
        )),
        (_, Some(_), None) => json!("no se puede leer la memoria cableada"),
    };
    let motor = match spec.get("motor_elegido") {
        elegido if json_py::verdadero(elegido) => elegido,
        _ => spec.get("motor"),
    };
    let kv_tipo = match spec.get("cache_type_k") {
        tipo if json_py::verdadero(tipo) => tipo.cloned(),
        _ => Some(json!("f16")),
    };
    let mut salida = Map::new();
    for (clave, valor) in [
        ("id", json!(ident)),
        ("motor", json!(motor)),
        ("cargado", json!(false)),
        ("huella_gib", Value::Null),
        ("kv_en_uso", Value::Null),
        ("modelo_memoria", modelo_memoria(&ficha, kv_tipo.as_ref())),
        ("contexto_configurado", json!(configurado)),
        ("contexto_maximo_modelo", json!(tope)),
        ("memoria_a_contexto", Value::Object(a_contexto)),
        ("necesita_gib", json!(necesita)),
        ("cabe_ahora", json!(cabe)),
        // Si cabría apagando otro responde el original (`hay_que_apagar`): aquí no hay ninguno que apagar.
        ("apagar", json!([])),
        ("contexto_max_ahora", json!(maximo(disponible_ahora))),
        ("contexto_max_absoluto", json!(maximo(disponible_reposo))),
        ("motivo", motivo),
    ] {
        salida.insert(clave.to_owned(), valor);
    }
    Ok(Fila {
        id: ident.to_owned(),
        configurado,
        medido,
        salida,
    })
}

/// `modelo_memoria`: de dónde sale el modelo de memoria y sus cifras.
fn modelo_memoria(ficha: &Ficha, kv_tipo: Option<&Value>) -> Value {
    let medido = ficha.medido;
    json!({
        "fuente": ficha.fuente.texto(),
        "base_gib": medido.map(|m| m.base_gib),
        "kv_kib_por_token": ficha.kv_kib_por_token,
        "pico_generacion_gib": medido.map(|m| m.pico_generacion_gib),
        "kv_tipo": kv_tipo,
        "puntos": ficha.puntos,
        "calibrado": ficha.calibrado,
    })
}

/// `_combinaciones(filas, disponible, reserva)`: los grupos de 2 y 3 modelos que caben a la vez
/// bajo `disponible − reserva`, bajando por la escalera el contexto del que más pide; primero los
/// de más contexto en total y, a igualdad, los que menos ocupan.
fn combinar(filas: &[Fila], disponible: f64, reserva: f64) -> Result<Vec<Value>, Fallo> {
    let candidatos: Vec<(&Fila, Medido)> = filas
        .iter()
        .filter_map(|f| f.medido.map(|m| (f, m)))
        .collect();
    let mut grupos = Vec::new();
    for k in [2, 3] {
        for indices in combinaciones(candidatos.len(), k) {
            let grupo: Vec<&(&Fila, Medido)> = indices.iter().map(|i| &candidatos[*i]).collect();
            if let Some(cabe) = cabe_el_grupo(&grupo, disponible - reserva)? {
                grupos.push(cabe);
            }
        }
    }
    grupos.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then(a.1.partial_cmp(&b.1).unwrap_or(Ordering::Equal))
    });
    Ok(grupos
        .into_iter()
        .take(MAX_COMBINACIONES)
        .map(|(_, _, grupo)| grupo)
        .collect())
}

/// El grupo con los contextos a los que cabe, con la suma de sus contextos y su total para
/// ordenarlo; `None` si ni bajando todo lo posible cabe.
fn cabe_el_grupo(
    grupo: &[&(&Fila, Medido)],
    limite: f64,
) -> Result<Option<(i128, f64, Value)>, Fallo> {
    let gib = |m: &Medido, contexto: i64| {
        memoria::exacto(contexto)
            .map(|x| m.gib(x))
            .ok_or(Fallo::Original)
    };
    let mut contextos: Vec<i64> = grupo.iter().map(|(f, _)| f.configurado).collect();
    loop {
        let memorias = grupo
            .iter()
            .zip(&contextos)
            .map(|((_, m), c)| gib(m, *c))
            .collect::<Result<Vec<f64>, Fallo>>()?;
        let total = memoria::suma(memorias.iter().copied());
        if total <= limite {
            let modelos: Vec<Value> = grupo
                .iter()
                .zip(&contextos)
                .zip(&memorias)
                .map(|(((f, _), c), g)| json!({"id": f.id, "contexto": c, "gib": g}))
                .collect();
            let total_gib = json_py::redondear(total, 1);
            let suma_contextos = contextos.iter().map(|c| i128::from(*c)).sum();
            return Ok(Some((
                suma_contextos,
                total_gib,
                json!({"modelos": modelos, "total_gib": total_gib}),
            )));
        }
        // `max()` se queda con el primero de los que más piden.
        let mut mayor = 0;
        for (i, g) in memorias.iter().enumerate() {
            if *g > memorias[mayor] {
                mayor = i;
            }
        }
        let Some(menor) = ESCALERA.into_iter().rev().find(|c| *c < contextos[mayor]) else {
            return Ok(None);
        };
        contextos[mayor] = menor;
    }
}

/// `itertools.combinations(range(n), k)`, en su orden.
fn combinaciones(n: usize, k: usize) -> Vec<Vec<usize>> {
    let mut todas = Vec::new();
    if k > n {
        return todas;
    }
    let mut indices: Vec<usize> = (0..k).collect();
    loop {
        todas.push(indices.clone());
        let Some(i) = (0..k).rev().find(|i| indices[*i] != i + n - k) else {
            return todas;
        };
        indices[i] += 1;
        for j in i + 1..k {
            indices[j] = indices[j - 1] + 1;
        }
    }
}

/// `reservas_generacion()`: por modalidad, la memoria en GiB que pide la receta más exigente de
/// sus plantillas, con el modelo instalado más grande que la admite y sus piezas más grandes (o
/// sin modelo, si la plantilla no lo pide), o `None`.
fn reservas_generacion(rutas: &RutasBrida) -> Result<Vec<(&'static str, Option<f64>)>, Fallo> {
    let contrato = recursos::contrato(rutas).map_err(|_| Fallo::Original)?;
    reservas_del_contrato(&contrato, &|| pesos_magenta(rutas))
}

/// [`reservas_generacion`] de un contrato de `generar-recursos` ya leído.
fn reservas_del_contrato(
    contrato: &Map<String, Value>,
    magenta: &dyn Fn() -> Paso<i64>,
) -> Result<Vec<(&'static str, Option<f64>)>, Fallo> {
    let recursos: &[Value] = match contrato.get("recursos") {
        Some(Value::Array(recursos)) => recursos,
        r if !json_py::verdadero(r) => &[],
        _ => return Err(Fallo::Original),
    };
    match contrato.get("plantillas") {
        Some(Value::Array(plantillas)) => reservas_de(plantillas, recursos, magenta),
        _ => Err(Fallo::Original),
    }
}

/// Las reservas por modalidad de unas plantillas publicadas con los recursos instalados.
fn reservas_de(
    plantillas: &[Value],
    recursos: &[Value],
    magenta: &dyn Fn() -> Paso<i64>,
) -> Result<Vec<(&'static str, Option<f64>)>, Fallo> {
    let mut salida: Vec<(&'static str, Option<f64>)> =
        MODALIDADES.iter().map(|m| (*m, None)).collect();
    let mut lista: Vec<&Map<String, Value>> = Vec::new();
    for r in recursos {
        // `r.get(…)` de algo que no es un objeto lanza fuera de cualquier `try`.
        lista.push(r.as_object().ok_or(Fallo::Original)?);
    }
    for p in plantillas.iter().filter_map(Value::as_object) {
        let tipo = match p.get("tipo") {
            Some(Value::String(tipo)) => tipo,
            // `tipo not in sal` con una lista o un objeto: no se puede buscar en el diccionario.
            Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
            _ => continue,
        };
        let Some(hueco) = salida.iter_mut().find(|(m, _)| *m == tipo.as_str()) else {
            continue;
        };
        let clave = format!(
            "{}@v{}",
            py::texto_de(p.get("id")),
            py::texto_de(p.get("version"))
        );
        let mut modelos = Vec::new();
        for r in &lista {
            let admite = match r.get("plantillas") {
                Some(Value::Array(claves)) => claves.iter().any(|k| k.as_str() == Some(&clave)),
                c if !json_py::verdadero(c) => false,
                _ => return Err(Fallo::Original),
            };
            if admite
                && r.get("carpeta") != Some(&json!("loras"))
                && let Some(b) = bytes_enteros(r)?
            {
                modelos.push((*r, b));
            }
        }
        if json_py::verdadero(Some(p.get("requiere_modelo").unwrap_or(&json!(true))))
            && modelos.is_empty()
        {
            continue;
        }
        let modelo = mayor(&modelos).map_or_else(Map::new, |(r, b)| ficha(r, b));
        let mut componentes: Vec<(String, Map<String, Value>)> = Vec::new();
        let roles: Vec<&String> = match p.get("componentes") {
            Some(Value::Object(c)) => c.keys().collect(),
            c if !json_py::verdadero(c) => Vec::new(),
            _ => return Err(Fallo::Original),
        };
        for rol in roles {
            let pieza = json!({"plantilla": clave, "componente": rol});
            let mut candidatos = Vec::new();
            for r in &lista {
                let es = match r.get("componente_de") {
                    Some(Value::Array(de)) => de.contains(&pieza),
                    c if !json_py::verdadero(c) => false,
                    _ => return Err(Fallo::Original),
                };
                if es && let Some(b) = bytes_enteros(r)? {
                    candidatos.push((*r, b));
                }
            }
            if let Some((r, b)) = mayor(&candidatos) {
                componentes.push((rol.clone(), ficha(r, b)));
            }
        }
        let parametros = defectos_enteros(p.get("parametros"))?;
        let receta = Receta {
            tipo: p.get("tipo"),
            motor: p.get("motor"),
            modelo: &modelo,
            componentes: &componentes,
            parametros: &parametros,
        };
        let bytes = necesidad_bytes(&receta, || stt_disponible(lista.iter().copied()), magenta)
            .map_err(|_| Fallo::Original)?;
        let n = json_py::redondear(
            memoria::exacto(bytes).ok_or(Fallo::Original)?
                / memoria::exacto(GIB).ok_or(Fallo::Original)?,
            1,
        );
        if hueco.1.is_none_or(|actual| n > actual) {
            hueco.1 = Some(n);
        }
    }
    Ok(salida)
}

/// `isinstance(r.get("bytes"), int)`: los bytes de un recurso si son un entero.
fn bytes_enteros(r: &Map<String, Value>) -> Result<Option<i64>, Fallo> {
    match r.get("bytes") {
        Some(Value::Number(n)) if !n.is_f64() => n.as_i64().map(Some).ok_or(Fallo::Original),
        // `True` también es un entero para Python.
        Some(Value::Bool(_)) => Err(Fallo::Original),
        _ => Ok(None),
    }
}

/// `max(…, key=bytes)`: el primero de los más grandes.
fn mayor<'r>(lista: &[(&'r Map<String, Value>, i64)]) -> Option<(&'r Map<String, Value>, i64)> {
    let mut elegido: Option<(&Map<String, Value>, i64)> = None;
    for (r, b) in lista {
        if elegido.is_none_or(|(_, mejor)| *b > mejor) {
            elegido = Some((r, *b));
        }
    }
    elegido
}

/// `{id, familia, bytes}` de un recurso para la receta.
fn ficha(r: &Map<String, Value>, bytes: i64) -> Map<String, Value> {
    let campo = |k: &str| r.get(k).cloned().unwrap_or(Value::Null);
    let mut m = Map::new();
    m.insert("id".to_owned(), campo("id"));
    m.insert("familia".to_owned(), campo("familia"));
    m.insert("bytes".to_owned(), Value::from(bytes));
    m
}

/// `{k: v["defecto"]}` de los parámetros cuyo valor por defecto es entero (un booleano también lo
/// es para Python).
///
/// # Errors
///
/// `Excepcion` si los parámetros no son un diccionario (`.items()` lanza).
fn defectos_enteros(parametros: Option<&Value>) -> Result<Map<String, Value>, Fallo> {
    let parametros = match parametros {
        Some(Value::Object(parametros)) => parametros,
        otro if !json_py::verdadero(otro) => return Ok(Map::new()),
        _ => return Err(Fallo::excepcion()),
    };
    Ok(parametros
        .iter()
        .filter_map(|(k, v)| match v.get("defecto") {
            Some(d @ (Value::Bool(_) | Value::Number(_))) if !d.is_f64() => {
                Some((k.clone(), d.clone()))
            }
            _ => None,
        })
        .collect())
}

/// `int(x)` de un flotante: trunca hacia cero; uno que no cabe lo deja al original.
pub(super) fn truncar(x: f64) -> Result<i64, Fallo> {
    if x.is_finite() && x.abs() < 9.0e15 {
        format!("{:.0}", x.trunc())
            .parse()
            .map_err(|_| Fallo::Original)
    } else {
        Err(Fallo::Original)
    }
}

/// `float(valor or 0)`: los falsos valen 0, `True` 1 y un número lo que vale; un texto lo convierte
/// el original y lo demás lanza.
fn flotante_o_cero(valor: &Value) -> Result<f64, Fallo> {
    match valor {
        v if !json_py::verdadero(Some(v)) => Ok(0.0),
        Value::Bool(_) => Ok(1.0),
        Value::Number(_) => memoria::operando(Some(valor)),
        Value::String(_) => Err(Fallo::Original),
        _ => Err(Fallo::excepcion()),
    }
}

/// `max(0.0, x)` de Python: `x` solo si es mayor que cero.
fn mayor_que_cero(x: f64) -> f64 {
    if x > 0.0 { x } else { 0.0 }
}

/// `combinaciones`: sin reserva y, si la modalidad (la pedida o imagen) reserva algo, con ella.
fn combinaciones_con(
    filas: &[Fila],
    disponible: f64,
    reservas: &[(&'static str, Option<f64>)],
    modalidad: &str,
) -> Result<Map<String, Value>, Fallo> {
    let mut combinaciones = Map::new();
    combinaciones.insert(
        "sin_reserva".to_owned(),
        Value::Array(combinar(filas, disponible, 0.0)?),
    );
    if let Some(reserva) = reservas
        .iter()
        .find(|(m, _)| *m == modalidad)
        .and_then(|(_, r)| *r)
        .filter(|r| *r != 0.0)
    {
        combinaciones.insert(
            format!("reserva_{modalidad}"),
            Value::Array(combinar(filas, disponible, reserva)?),
        );
    }
    Ok(combinaciones)
}

/// `memoria.Hueco`: lo que queda ahora para un modelo más, con la misma cuenta que lo enciende: lo que tienen reservado los
/// que cargó Brida, lo que ocupan los demás y los programas ajenos, y la memoria fijada de verdad.
struct Hueco<'v> {
    vivo: &'v EnVivo,
    /// Lo que cuenta de cada uno en el reparto: lo que reservó al cargarlo o, si no se apuntó, lo que ocupará al contestar.
    reservan: Vec<(String, f64)>,
    techo_seguro: f64,
    /// Lo que se deja a las apps. Sin otro modelo no hay reparto y decide la guardia, que no lo aparta.
    de_apps: f64,
    /// Lo que quedaría sin ningún modelo; sin techo no se cuenta.
    disponible_reposo: Option<f64>,
}

impl Hueco<'_> {
    /// El chat cargado `ident`, si lo está.
    fn chat(&self, ident: &str) -> Option<&ModeloVivo> {
        self.vivo.modelos.iter().find(|m| m.id == ident)
    }

    /// Si `fila` no cabe ahora y hay otro encendido. Si basta con apagarlo y cuál se apaga depende de los que la persona
    /// mantiene encendidos, de su último uso y de los puertos protegidos: lo decide el original (`memoria.que_apagar`).
    fn hay_que_apagar(&self, ident: &str, fila: &Fila) -> bool {
        fila.salida.get("cabe_ahora") == Some(&json!(false))
            && self
                .vivo
                .modelos
                .iter()
                .any(|m| m.id != ident && json_py::verdadero(Some(&m.ocupa)))
    }

    /// `queda([sin])`: lo que puede ocupar un modelo más si se quita `sin`, o `None` sin wired o sin techo. Nunca más que
    /// en reposo: con el modelo parado, lo ocupado puede ser solo suyo y el sistema también usa lo que usa.
    fn disponible(&self, sin: Option<&str>) -> Result<Option<f64>, Fallo> {
        let Some((wired, reposo)) = self.vivo.wired_gib.zip(self.disponible_reposo) else {
            return Ok(None);
        };
        let suyo = sin.and_then(|ident| self.chat(ident));
        let fijada = wired - suyo.map_or(Ok(0.0), ocupa)?;
        let repartida = self.vivo.ajenos_gib
            + memoria::suma(
                self.reservan
                    .iter()
                    .filter(|(id, _)| Some(id.as_str()) != sin)
                    .map(|(_, gib)| *gib),
            );
        Ok(Some(
            (self.techo_seguro - fijada)
                .min(reposo - repartida)
                .min(reposo),
        ))
    }

    /// `entra(pide, [ident])`: si Brida enciende ahora `ident`, que pide `pide`, con lo que `queda` sin él.
    fn entra(&self, pide: AlEncender, queda: f64, ident: &str) -> bool {
        let solo = self.vivo.ajenos_gib == 0.0 && self.reservan.iter().all(|(id, _)| id == ident);
        if solo {
            pide.entero <= queda + self.de_apps
        } else {
            pide.minimo <= queda
        }
    }
}

/// `ocupa_gib or 0` de un modelo encendido.
fn ocupa(modelo: &ModeloVivo) -> Result<f64, Fallo> {
    match &modelo.ocupa {
        o if json_py::verdadero(Some(o)) => memoria::operando(Some(o)),
        _ => Ok(0.0),
    }
}

/// Lo que cuenta de cada modelo en el reparto, en el orden del original: los encendidos y los que solo están apuntados.
fn reservan(vivo: &EnVivo, cargas: &Map<String, Value>) -> Result<Vec<(String, f64)>, Fallo> {
    let reserva = |id: &str| {
        cargas
            .get(id)
            .map(|carga| carga.get("gib").and_then(Value::as_f64).unwrap_or(0.0))
    };
    let mut lista = Vec::new();
    for modelo in &vivo.modelos {
        // Uno en reposo ha soltado sus pesos y los volverá a pedir: cuenta lo que ocupará, conste o no su carga.
        let gib = match reserva(&modelo.id) {
            Some(gib) => gib,
            None => ocupa(modelo)?.max(modelo.al_usar.as_f64().unwrap_or(0.0)),
        };
        lista.push((modelo.id.clone(), gib));
    }
    for id in cargas.keys() {
        if !vivo.modelos.iter().any(|m| m.id == *id) {
            lista.push((id.clone(), reserva(id).unwrap_or(0.0)));
        }
    }
    Ok(lista)
}

/// Las filas de los modelos del catálogo, por orden de identificador y sin los externos.
fn filas(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    ahora: &Hueco<'_>,
    ram_gib: f64,
) -> Result<Vec<Fila>, Fallo> {
    let overrides = util::leer_json(Path::new(rutas.overrides())).unwrap_or_default();
    let mut ordenado: Vec<(&String, &Value)> = catalogo.iter().collect();
    ordenado.sort_by_key(|(ident, _)| *ident);
    let mut filas = Vec::new();
    for (ident, spec) in ordenado {
        let Value::Object(spec) = spec else {
            continue;
        };
        if spec.get("motor") == Some(&json!("externo")) {
            continue;
        }
        let fijados = convivencia::fijados(ident, &overrides, &Map::new());
        let mut fila = fila(rutas, (ident, spec), ahora, ram_gib, &fijados)?;
        if ahora.hay_que_apagar(ident, &fila) {
            return Err(Fallo::Original);
        }
        if let Some(chat) = ahora.chat(ident) {
            fila.salida.insert("cargado".to_owned(), json!(true));
            fila.salida
                .insert("huella_gib".to_owned(), chat.huella.clone());
            fila.salida.insert(
                "kv_en_uso".to_owned(),
                chat.kv.map_or(Value::Null, Kv::a_json),
            );
        }
        filas.push(fila);
    }
    Ok(filas)
}

#[cfg(test)]
mod pruebas {
    use super::super::calibrar::ocupado;
    use super::*;

    #[test]
    fn lo_que_queda_ahora_resta_lo_que_ya_ocupa_el_cargado() {
        let vivo = EnVivo {
            modelos: vec![ModeloVivo {
                id: "a".to_owned(),
                nombre: json!("a"),
                huella: json!(1.0),
                ocupa: json!(2.5),
                al_usar: Value::Null,
                trabajando: false,
                kv: None,
            }],
            ajenos_gib: 0.0,
            wired_gib: Some(30.0),
        };
        let ahora = Hueco {
            vivo: &vivo,
            reservan: vec![("a".to_owned(), 2.5)],
            techo_seguro: 100.0,
            de_apps: 8.0,
            disponible_reposo: Some(96.0),
        };
        assert_eq!(ahora.disponible(Some("a")), Ok(Some(72.5)));
        assert_eq!(ahora.disponible(Some("b")), Ok(Some(70.0)));
        // Lo que reservó al cargarse cuenta aunque aún no lo ocupe, y lo de otros programas no se quita.
        let reservado = Hueco {
            reservan: vec![("a".to_owned(), 36.0)],
            vivo: &EnVivo {
                modelos: vivo.modelos.clone(),
                ajenos_gib: 20.0,
                wired_gib: Some(30.0),
            },
            ..ahora
        };
        assert_eq!(reservado.disponible(None), Ok(Some(40.0)));
        assert_eq!(reservado.disponible(Some("a")), Ok(Some(72.5)));
        let pide = |entero, minimo| AlEncender { entero, minimo };
        assert!(
            !reservado.entra(pide(75.0, 75.0), 72.5, "a"),
            "con otro programa hay reparto"
        );
        assert!(
            reservado.entra(pide(75.0, 60.0), 72.5, "a"),
            "y entra con menos peticiones"
        );
        let ahora = Hueco {
            vivo: &vivo,
            reservan: vec![("a".to_owned(), 2.5)],
            ..reservado
        };
        assert!(
            ahora.entra(pide(80.0, 80.0), 72.5, "a"),
            "solo, decide la guardia"
        );
        assert!(!ahora.entra(pide(80.6, 60.0), 72.5, "a"));
        assert!(!ahora.entra(pide(75.0, 75.0), 72.5, "b"));
        // Parado, lo ocupado es solo suyo: sin él queda lo que usa el sistema, no un Mac vacío.
        let solo_suyo = EnVivo {
            modelos: vivo.modelos.clone(),
            ajenos_gib: 0.0,
            wired_gib: Some(2.5),
        };
        let parado = Hueco {
            vivo: &solo_suyo,
            ..ahora
        };
        assert_eq!(parado.disponible(Some("a")), Ok(Some(96.0)));
        let sin_techo = Hueco {
            disponible_reposo: None,
            ..parado
        };
        assert_eq!(sin_techo.disponible(Some("a")), Ok(None));
    }

    #[test]
    fn un_modelo_parado_sigue_ocupando_los_pesos_que_macos_solto() {
        let parado = [ModeloVivo {
            id: "a".to_owned(),
            nombre: json!("a"),
            huella: json!(13.8),
            ocupa: json!(51.8),
            al_usar: Value::Null,
            trabajando: false,
            kv: None,
        }];
        let bits = |wired, ajenos| {
            ocupado(wired, &parado, ajenos, || Ok(3.2))
                .expect("reposo legible")
                .to_bits()
        };
        assert_eq!(bits(33.0, 0.0), 55.0_f64.to_bits());
        assert_eq!(
            bits(33.0, 35.2),
            90.2_f64.to_bits(),
            "los de otros programas también"
        );
        assert_eq!(bits(83.6, 0.0), 83.6_f64.to_bits());
        let sin_modelos = ocupado(4.0, &[], 0.0, || panic!("sin modelos no se lee el perfil"));
        assert_eq!(sin_modelos.map(f64::to_bits), Ok(4.0_f64.to_bits()));
    }

    #[test]
    fn uno_en_reposo_cuenta_con_lo_que_ocupara_al_contestar() {
        let en_reposo = |al_usar: Value| EnVivo {
            modelos: vec![ModeloVivo {
                id: "a".to_owned(),
                nombre: json!("a"),
                huella: json!(0.9),
                ocupa: json!(0.9),
                al_usar,
                trabajando: false,
                kv: None,
            }],
            ajenos_gib: 0.0,
            wired_gib: Some(4.0),
        };
        let gib = |vivo: &EnVivo, cargas: Value| {
            reservan(vivo, cargas.as_object().expect("objeto")).expect("lo que reserva")[0].1
        };
        let sin_apuntar = gib(&en_reposo(json!(36.0)), json!({}));
        assert_eq!(sin_apuntar.to_bits(), 36.0_f64.to_bits());
        let apuntado = gib(&en_reposo(json!(36.0)), json!({"a": {"gib": 30.0}}));
        assert_eq!(apuntado.to_bits(), 30.0_f64.to_bits());
        let sin_saber = gib(&en_reposo(Value::Null), json!({}));
        assert_eq!(sin_saber.to_bits(), 0.9_f64.to_bits());
    }

    #[test]
    fn a_quien_apagar_lo_decide_el_original() {
        let encendido = |id: &str, huella: Value| EnVivo {
            modelos: vec![ModeloVivo {
                id: id.to_owned(),
                nombre: json!(id),
                ocupa: huella.clone(),
                huella,
                al_usar: Value::Null,
                trabajando: false,
                kv: None,
            }],
            ajenos_gib: 0.0,
            wired_gib: Some(60.0),
        };
        let fila = |necesita: Value, cabe: bool| Fila {
            id: "grande".to_owned(),
            configurado: 8192,
            medido: None,
            salida: json!({"necesita_gib": necesita, "cabe_ahora": cabe})
                .as_object()
                .cloned()
                .unwrap_or_default(),
        };
        let hay = |vivo: &EnVivo, fila: &Fila| {
            Hueco {
                vivo,
                reservan: Vec::new(),
                techo_seguro: 96.0,
                de_apps: 8.0,
                disponible_reposo: Some(92.0),
            }
            .hay_que_apagar("grande", fila)
        };
        let otro = encendido("qwen", json!(55.0));
        assert!(hay(&otro, &fila(json!(70.0), false)));
        assert!(!hay(&otro, &fila(json!(20.0), true)));
        assert!(!hay(
            &encendido("grande", json!(55.0)),
            &fila(json!(70.0), false)
        ));
        assert!(!hay(
            &encendido("qwen", Value::Null),
            &fila(json!(70.0), false)
        ));
    }

    #[test]
    fn las_combinaciones_salen_en_el_orden_de_itertools() {
        assert_eq!(
            combinaciones(4, 2),
            [[0, 1], [0, 2], [0, 3], [1, 2], [1, 3], [2, 3]]
        );
        assert_eq!(combinaciones(3, 3), [[0, 1, 2]]);
        assert_eq!(combinaciones(2, 3), Vec::<Vec<usize>>::new());
    }

    #[test]
    fn la_reserva_pedida_compara_como_python() {
        let datos = |v: Value| v.as_object().cloned().unwrap_or_default();
        assert_eq!(
            reserva_pedida(&datos(json!({"version_contrato": 1}))),
            Ok(None)
        );
        assert_eq!(
            reserva_pedida(&datos(json!({"version_contrato": true, "reserva": "3d"}))),
            Ok(Some("3d"))
        );
        assert_eq!(
            reserva_pedida(&datos(json!({"version_contrato": 1, "reserva": "x"}))),
            Err(())
        );
        assert_eq!(
            reserva_pedida(&datos(json!({"version_contrato": 1, "otro": 1}))),
            Err(())
        );
        assert_eq!(reserva_pedida(&datos(json!({}))), Err(()));
    }

    #[test]
    fn lo_que_pide_cada_plantilla_sin_modelo() {
        let p = |v: Value| v.as_object().cloned().unwrap_or_default();
        let gib = |n: i64| n * GIB;
        let necesidad = |tipo: &str, motor: Option<&Value>, parametros: &Map<String, Value>| {
            let tipo = json!(tipo);
            let receta = Receta {
                tipo: Some(&tipo),
                motor,
                modelo: &Map::new(),
                componentes: &[],
                parametros,
            };
            necesidad_bytes(&receta, || Ok(None), || Ok(0)).map_err(|_| Fallo::Original)
        };
        assert_eq!(
            necesidad("3d", Some(&json!("idol-sdk")), &p(json!({}))),
            Ok(gib(52))
        );
        for (pipeline, pide) in [("512", 20), ("1024", 24)] {
            assert_eq!(
                necesidad(
                    "3d",
                    Some(&json!("trellis-silicon")),
                    &p(json!({"pipeline": pipeline}))
                ),
                Ok(gib(pide))
            );
        }
        assert_eq!(
            necesidad("3d", None, &p(json!({"gaussianos": true}))),
            Ok(gib(36) + 65_536)
        );
        assert_eq!(
            necesidad("audio_voz", Some(&json!("seed-vc")), &Map::new()),
            Ok(gib(6))
        );
        assert_eq!(
            necesidad("audio_voz", Some(&json!("mlx-audio")), &Map::new()),
            Ok(gib(2))
        );
        assert_eq!(
            necesidad("musica", Some(&json!("comfyui")), &Map::new()),
            Ok(gib(4))
        );
        // 6 GiB por megapíxel de 1024×1024: 6,29 GiB.
        assert_eq!(
            necesidad("imagen", Some(&json!("comfyui")), &Map::new()),
            Ok(6_755_399_441)
        );
        assert_eq!(
            necesidad("imagen", Some(&json!("mflux")), &Map::new()),
            Ok(gib(4))
        );
        // 81 fotogramas de 640×640 a 0,68 GiB por megapíxel.
        assert_eq!(
            necesidad("video", Some(&json!("comfyui")), &Map::new()),
            Ok(24_224_440_183)
        );
        assert_eq!(
            necesidad("video", Some(&json!("mflux")), &Map::new()),
            Ok(gib(6))
        );
        assert_eq!(
            necesidad("3d", None, &p(json!({"gaussianos": 1_i64 << 40}))),
            Err(Fallo::Original)
        );
    }

    #[test]
    fn solo_cuentan_los_defectos_enteros_y_gana_la_plantilla_que_mas_pide() {
        let parametros = json!({"a": {"defecto": 3}, "b": {"defecto": 2.0}, "c": {"defecto": true},
                                "d": {"defecto": "x"}, "e": 5});
        let enteros = defectos_enteros(Some(&parametros)).unwrap_or_default();
        assert_eq!(Value::Object(enteros), json!({"a": 3, "c": true}));
        assert_eq!(defectos_enteros(Some(&json!([1]))), Err(Fallo::Excepcion));
        let plantilla = |tipo: &str, motor: &str, requiere: bool| json!({"tipo": tipo, "motor": motor, "requiere_modelo": requiere, "parametros": {}});
        let reservas = reservas_de(
            &[
                plantilla("audio_voz", "mlx-audio", false),
                plantilla("audio_voz", "seed-vc", false),
                plantilla("audio_voz", "mlx-audio", false),
                plantilla("video", "comfyui", true),
                plantilla("otro", "comfyui", false),
            ],
            &[],
            &|| Ok(0),
        );
        assert_eq!(
            reservas,
            Ok(vec![
                ("imagen", None),
                ("video", None),
                ("audio_voz", Some(6.0)),
                ("musica", None),
                ("3d", None)
            ])
        );
    }

    #[test]
    fn con_recursos_cuenta_el_modelo_mas_grande_y_sus_piezas() {
        let contrato = |recursos: Value| {
            let Value::Object(m) = json!({"recursos": recursos, "plantillas": [
                {"id": "p", "version": 1, "tipo": "musica", "motor": "comfyui",
                 "requiere_modelo": true, "componentes": {"vae": {}}}]})
            else {
                return Err(Fallo::Excepcion);
            };
            reservas_del_contrato(&m, &|| Ok(0))
        };
        let musica = |r: Result<Vec<(&'static str, Option<f64>)>, Fallo>| {
            r.map(|v| {
                v.into_iter()
                    .find(|(m, _)| *m == "musica")
                    .and_then(|(_, n)| n)
            })
        };
        // Sin modelo que la admita, la plantilla no cuenta.
        assert_eq!(musica(contrato(json!([]))), Ok(None));
        // (2 GiB + 1 GiB) × 1,5 + 4 GiB = 8,5 GiB: gana el modelo más grande.
        let gib = |n: i64| n << 30;
        let r = json!([
            {"id": "a", "bytes": gib(1), "plantillas": ["p@v1"]},
            {"id": "b", "bytes": gib(2), "plantillas": ["p@v1"]},
            {"id": "l", "bytes": gib(9), "plantillas": ["p@v1"], "carpeta": "loras"},
            {"id": "v", "bytes": gib(1),
             "componente_de": [{"plantilla": "p@v1", "componente": "vae"}]},
        ]);
        assert_eq!(musica(contrato(r)), Ok(Some(8.5)));
        assert_eq!(contrato(json!([1])), Err(Fallo::Original));
    }

    #[test]
    fn una_reserva_de_cero_no_combina_aparte() {
        let con = |reserva: f64| {
            combinaciones_con(&[], 50.0, &[("imagen", Some(reserva))], "imagen")
                .map(|c| c.keys().cloned().collect::<Vec<_>>())
        };
        assert_eq!(con(0.0), Ok(vec!["sin_reserva".to_owned()]));
        assert_eq!(
            con(6.3),
            Ok(vec!["sin_reserva".to_owned(), "reserva_imagen".to_owned()])
        );
    }
}
