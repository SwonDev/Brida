//! Puerto por modelo y rango automático (`modelos-control puerto` y `registro_puertos.py`):
//! `puerto <modelo> <puerto|auto>` fija o libera el pin del usuario en `servicios.json`;
//! con `--json` responde un objeto que, si no puede, dice quién ocupa el puerto (`orden_json`);
//! `puerto rango <inicio> <fin>` cambia el rango automático en el ajuste `puertos_rango`.
//! Después sincroniza el catálogo y el servicio con `modelos-servicios`.
//!
//! `fijar` rechaza mover un servicio activo (`launchctl` y `lsof` lo confirman) y un puerto que
//! ocupa otro proceso; `configurar_rango` revalida el rango y lo guarda en el JSON de ajustes.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::libproc::{self, Ilegible};
use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::puertos::{PREFIJO, ident_valido};
use brida_nucleo::tabla_procesos::{self, OpcionesPs};
use brida_nucleo::{
    Entorno, RutasBrida, frases, identidad, idioma, puertos, puertos_gestores, util,
};
use serde_json::{Map, Value, json};

use super::estado::nombre_harness;
use super::servidores::{Instancia, instancias};
use super::{linea, preparar, retencion::entero};
use crate::lectura::error_so;

/// `FIN_MAXIMO`: varios adaptadores usan además el puerto 20.000 más arriba para su motor.
const FIN_MAXIMO: u64 = 65535 - 20000;

/// Si `servicio` es la etiqueta que tuvo el modelo antes del relevo (`rutas.etiqueta_heredada("modelo.<ident>")`).
pub(crate) fn es_heredado(rutas: &RutasBrida, servicio: &str, ident: &str) -> bool {
    identidad::etiqueta_heredada(rutas.entorno(), &format!("modelo.{ident}")).as_deref()
        == Some(servicio)
}

/// Responde `puerto …` o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let a: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    if let ["puerto", ident, valor, "--json"] = a.as_slice()
        && *ident != "rango"
    {
        let respuesta = orden_json(&rutas, ident, valor)?;
        linea(
            &mut std::io::stdout().lock(),
            &frases::volcar(rutas.entorno(), respuesta),
        );
        rutas.limpiar_scratch_aislado();
        return Some(ExitCode::SUCCESS);
    }
    let mensaje = if a.len() == 4 && a[1] == "rango" {
        let (inicio, fin) = match par_entero(a[2], a[3])? {
            Ok(par) => par,
            Err(mensaje) => return Some(rechazo(&mensaje, 2)),
        };
        match configurar_rango(&rutas, inicio, fin)? {
            Ok((i, f)) => format!("Rango automático: {i}–{f}"),
            Err(code) => return Some(code),
        }
    } else if a.len() == 3 && a[1] != "rango" {
        let puerto = if a[2] == "auto" {
            None
        } else {
            match entero(a[2])? {
                Ok(n) => Some(n),
                Err(mensaje) => return Some(rechazo(&mensaje, 2)),
            }
        };
        match fijar(&rutas, a[1], puerto) {
            Ok(nuevo) => {
                let estado = if nuevo.puerto_fijo {
                    "fijado"
                } else {
                    "automático"
                };
                format!("«{}» usa :{} ({estado})", a[1], nuevo.puerto)
            }
            Err(code) => return Some(code),
        }
    } else {
        linea(
            &mut std::io::stderr().lock(),
            "uso: puerto <modelo> <puerto|auto> [--json] | puerto rango <inicio> <fin>",
        );
        return Some(ExitCode::from(2));
    };
    match sincronizar(&rutas) {
        Ok(()) => {
            linea(
                &mut std::io::stdout().lock(),
                &frases::dicho(rutas.entorno(), &mensaje),
            );
            Some(ExitCode::SUCCESS)
        }
        Err(rechazo) => Some(rechazo.responder()),
    }
}

/// `int(texto)` para los dos extremos de `puerto rango`: el par o el `ValueError` con su mensaje.
fn par_entero(inicio: &str, fin: &str) -> Option<Result<(u64, u64), String>> {
    match (entero(inicio)?, entero(fin)?) {
        (Ok(i), Ok(f)) => Some(Ok((i, f))),
        (Err(mensaje), _) | (_, Err(mensaje)) => Some(Err(mensaje)),
    }
}

/// `orden_json`: fija o suelta el puerto y, si no puede, dice quién lo ocupa. `None` si el número
/// lo lee solo el original.
fn orden_json(rutas: &RutasBrida, ident: &str, valor: &str) -> Option<Value> {
    let puerto = if valor == "auto" {
        Ok(None)
    } else {
        entero(valor)?.map(Some).map_err(Rechazo::Valor)
    };
    let hecho = puerto
        .and_then(|puerto| fijar_con(rutas, ident, puerto, &puerto_ocupado, &puerto_propietario));
    let (nuevo, rechazo) = match hecho {
        Ok(nuevo) => (Some(nuevo), sincronizar(rutas).err()),
        Err(rechazo) => (None, Some(rechazo)),
    };
    // El original solo da el puerto si el ajuste quedó guardado y lanzó como mucho la sincronización.
    let nuevo = nuevo.filter(|_| !matches!(rechazo, Some(Rechazo::Ejecucion(_))));
    Some(json!({
        "version_contrato": 1,
        "error": rechazo.as_ref().map(|r| json!({"codigo": r.codigo(), "mensaje": r.mensaje()})),
        "modelo": ident,
        "puerto": nuevo.as_ref().map(|n| n.puerto),
        "puerto_fijo": nuevo.as_ref().map(|n| n.puerto_fijo),
        "ocupado_por": match &rechazo {
            Some(Rechazo::Ocupado(_, quien)) => quien.clone(),
            _ => Value::Null,
        },
    }))
}

/// Por qué no se cambia el puerto, con el mensaje de la excepción del original.
#[derive(Debug)]
enum Rechazo {
    /// `PuertoFijoOcupado`, con quién lo usa o `null`.
    Ocupado(String, Value),
    /// `ServicioActivo`.
    Activo(String),
    /// `ValueError`.
    Valor(String),
    /// `OSError` o un plazo agotado.
    Ejecucion(String),
    /// El ajuste quedó guardado, pero `modelos-servicios` falló.
    Sincronizar,
}

impl Rechazo {
    fn codigo(&self) -> &'static str {
        match self {
            Self::Ocupado(..) => "puerto-ocupado",
            Self::Activo(_) => "servicio-activo",
            Self::Valor(_) => "valor",
            Self::Ejecucion(_) => "ejecucion",
            Self::Sincronizar => "sincronizar",
        }
    }

    fn mensaje(&self) -> &str {
        match self {
            Self::Ocupado(m, _) | Self::Activo(m) | Self::Valor(m) | Self::Ejecucion(m) => m,
            Self::Sincronizar => {
                "se guardó el ajuste, pero no se pudo sincronizar el catálogo y el servicio"
            }
        }
    }

    /// La respuesta de la orden de texto: el mensaje en stderr y su código de salida.
    fn responder(&self) -> ExitCode {
        rechazo(
            self.mensaje(),
            if matches!(self, Self::Sincronizar) {
                1
            } else {
                2
            },
        )
    }

    /// No se sabe quién tiene el puerto: no se cambia nada.
    fn sin_comprobar(rutas: &RutasBrida, puerto: u64) -> Self {
        let codigo = idioma::resolver(rutas.entorno());
        let puerto = puerto.to_string();
        Self::Ejecucion(idioma::texto(
            "puerto_sin_comprobar",
            codigo,
            &[("puerto", &puerto)],
        ))
    }

    /// `_ocupado(puerto, quien)`.
    fn ocupado(puerto: u64, quien: Value) -> Self {
        let texto = match (quien["nombre"].as_str(), quien["tipo"].as_str()) {
            (None, _) => format!("el puerto {puerto} está ocupado por otro proceso"),
            (Some(nombre), Some("proceso")) => {
                format!(
                    "el puerto {puerto} lo usa {nombre} (proceso {})",
                    quien["pid"]
                )
            }
            (Some(nombre), _) => format!("el puerto {puerto} es de «{nombre}»"),
        };
        Self::Ocupado(texto, quien)
    }
}

/// `reservado_por`: otro modelo o un programa que ya tiene ese puerto en Brida, aunque esté apagado.
fn reservado_por(
    registro: &Map<String, Value>,
    programas: &[Instancia],
    ident: &str,
    puerto: u64,
) -> Option<Value> {
    let mut otros: Vec<&String> = registro
        .iter()
        .filter(|(otro, datos)| {
            *otro != ident && datos.get("puerto").and_then(Value::as_u64) == Some(puerto)
        })
        .map(|(otro, _)| otro)
        .collect();
    otros.sort();
    if let Some(otro) = otros.first() {
        return Some(json!({"tipo": "modelo", "id": otro, "nombre": otro, "pid": null}));
    }
    let puerto = i64::try_from(puerto).ok()?;
    programas
        .iter()
        .filter(|i| i.puerto == puerto || i.backend == puerto)
        .min_by(|a, b| a.nombre.cmp(&b.nombre))
        .map(|i| json!({"tipo": "programa", "id": i.nombre, "nombre": nombre_harness(&i.nombre), "pid": null}))
}

/// `quien_escucha`: el proceso que escucha en ese puerto, por su nombre, o `null`.
fn quien_escucha(puerto: u64) -> Value {
    let opciones = OpcionesPs {
        plazo: std::time::Duration::from_secs(10),
        ..OpcionesPs::default()
    };
    let oyentes = u16::try_from(puerto).map_or_else(|_| Ok(Vec::new()), libproc::oyentes);
    let Some(pid) = oyentes
        .ok()
        .and_then(|pids| u32::try_from(*pids.first()?).ok())
    else {
        return Value::Null;
    };
    let orden = tabla_procesos::programa_de(pid, "ps", &opciones);
    let nombre = orden.trim().rsplit('/').next().filter(|n| !n.is_empty());
    json!({"tipo": "proceso", "id": null, "nombre": nombre, "pid": pid})
}

/// `quien_impide(ident)`: el puerto que la persona fijó para `ident` y el nombre del programa que lo
/// usa, si se sabe; `None` si puede arrancar. Un puerto sin fijar no impide nada: al arrancar se cambia.
pub(crate) fn quien_impide(rutas: &RutasBrida, ident: &str) -> Option<(u64, Option<String>)> {
    let registro = puertos::leer(rutas);
    let entrada = registro.get(ident)?;
    let puerto = puertos::de_entrada(Some(entrada))?;
    if entrada.get("puerto_fijo") != Some(&Value::Bool(true))
        || !puerto_ocupado(puerto)
        // Si no se sabe de quién es, no se dice que lo tenga otro programa.
        || puerto_propietario(ident, puerto) != Ok(false)
    {
        return None;
    }
    match quien_escucha(puerto) {
        Value::Object(quien) => {
            let nombre = quien.get("nombre").and_then(Value::as_str);
            Some((puerto, nombre.map(str::to_owned)))
        }
        _ => None,
    }
}

/// El valor nuevo de `servicios.json` que imprime la orden.
#[derive(Debug)]
struct Nuevo {
    puerto: u64,
    puerto_fijo: bool,
}

/// `fijar`: fija o libera el pin del usuario en `servicios.json` (`fijar_con` con los dobles reales).
fn fijar(rutas: &RutasBrida, ident: &str, puerto: Option<u64>) -> Result<Nuevo, ExitCode> {
    match fijar_con(rutas, ident, puerto, &puerto_ocupado, &puerto_propietario) {
        Ok(nuevo) => Ok(nuevo),
        Err(rechazo) => Err(rechazo.responder()),
    }
}

/// `fijar`: valida, comprueba el puerto libre o propio y reescribe `servicios.json`.
fn fijar_con(
    rutas: &RutasBrida,
    ident: &str,
    puerto: Option<u64>,
    ocupado: &(dyn Fn(u64) -> bool + Sync),
    propietario: &(dyn Fn(&str, u64) -> Result<bool, Ilegible> + Sync),
) -> Result<Nuevo, Rechazo> {
    if !ident_valido(ident) {
        return Err(Rechazo::Valor(
            "el identificador del modelo no es válido".to_owned(),
        ));
    }
    if puerto.is_some_and(|p| validar_puerto(&Value::from(p)).is_none()) {
        return Err(Rechazo::Valor(
            "el puerto debe estar entre 1024 y 65535".to_owned(),
        ));
    }
    // El turno se mantiene hasta guardar: un arranque que cambie su puerto a la vez no se pisa.
    let _turno = puertos::turno(rutas).map_err(|e| {
        Rechazo::Ejecucion(error_so(
            e.causa().unwrap_or(&std::io::Error::from_raw_os_error(13)),
            std::path::Path::new(&rutas.servicios()),
        ))
    })?;
    let mut datos = match util::leer_json(std::path::Path::new(&rutas.servicios())) {
        Some(Value::Object(mapa)) => mapa,
        // `util.leer_json(archivo, {})`: lo que no se lee o no es JSON es un registro vacío.
        None => Map::new(),
        Some(_) => {
            return Err(Rechazo::Valor(
                "el registro de puertos no tiene un formato válido".to_owned(),
            ));
        }
    };
    let anterior = datos
        .get(ident)
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    if anterior.is_empty() && puerto.is_none() {
        return Err(Rechazo::Valor(format!(
            "«{ident}» todavía no tiene un puerto registrado"
        )));
    }
    if anterior.is_empty()
        && modelos_del_catalogo(rutas).is_none_or(|modelos| !modelos.contains_key(ident))
    {
        return Err(Rechazo::Valor(format!(
            "«{ident}» no está en el catálogo de modelos"
        )));
    }
    // `actual = anterior.get("puerto")`: `null` no cuenta como puerto registrado.
    let previo = anterior.get("puerto").filter(|v| !v.is_null());
    let mut actual = previo.and_then(validar_puerto);
    if previo.is_some() && actual.is_none() {
        return Err(Rechazo::Valor(
            "el puerto debe estar entre 1024 y 65535".to_owned(),
        ));
    }
    if let Some(puerto) = puerto {
        let suyo = |puerto: u64| {
            propietario(ident, puerto).map_err(|Ilegible| Rechazo::sin_comprobar(rutas, puerto))
        };
        if let Some(actual) = actual.filter(|a| puerto != *a && ocupado(*a))
            && suyo(actual)?
        {
            return Err(Rechazo::Activo(format!(
                "«{ident}» sigue activo en el puerto {actual}; detén el servicio antes de moverlo"
            )));
        }
        let programas = instancias(rutas).unwrap_or_default();
        if let Some(quien) = reservado_por(&datos, &programas, ident, puerto) {
            return Err(Rechazo::ocupado(puerto, quien));
        }
        if ocupado(puerto) && !suyo(puerto)? {
            return Err(Rechazo::ocupado(puerto, quien_escucha(puerto)));
        }
        actual = Some(puerto);
    } else if actual.is_none() {
        return Err(Rechazo::Valor(format!(
            "«{ident}» todavía no tiene un puerto registrado"
        )));
    }
    // `actual` siempre vale aquí: el original lanza antes si faltaba.
    let nuevo = json!({
        "puerto": actual.unwrap_or_default(),
        "servicio": servicio_previo(&|s, i| es_heredado(rutas, s, i), &anterior, ident),
        "puerto_fijo": puerto.is_some(),
    });
    datos.insert(ident.to_owned(), nuevo.clone());
    if let Err(e) = util::guardar_json(
        std::path::Path::new(&rutas.servicios()),
        &Value::Object(datos),
        None,
    ) {
        return Err(Rechazo::Ejecucion(error_so(
            e.causa().unwrap_or(&std::io::Error::from_raw_os_error(13)),
            std::path::Path::new(&rutas.servicios()),
        )));
    }
    Ok(Nuevo {
        puerto: nuevo["puerto"].as_u64().unwrap_or_default(),
        puerto_fijo: puerto.is_some(),
    })
}

/// `configurar_rango`: revalida el rango y lo guarda en el ajuste `puertos_rango`; devuelve sus
/// valores para el mensaje de la orden.
fn configurar_rango(
    rutas: &RutasBrida,
    inicio: u64,
    fin: u64,
) -> Option<Result<(u64, u64), ExitCode>> {
    let (i, f) = validar_rango(inicio, fin)?;
    if f > FIN_MAXIMO {
        let mensaje = idioma::texto(
            "puertos_fin_maximo",
            idioma::resolver(rutas.entorno()),
            &[("maximo", &FIN_MAXIMO.to_string())],
        );
        return Some(Err(rechazo(&mensaje, 2)));
    }
    let reservados = puertos_gestores::reservados(Path::new(rutas.home()));
    if (i..=f).all(|p| reservados.contains(&p)) {
        return Some(Err(rechazo(&agotado(i, f), 2)));
    }
    let modelos = modelos_del_catalogo(rutas)?;
    let servicios = puertos::leer(rutas);
    let sondas = Sondas {
        ocupado: &puerto_ocupado,
        propietario: &puerto_propietario,
        heredado: &|servicio, ident| es_heredado(rutas, servicio, ident),
        reservados,
    };
    match planificar(&modelos, &servicios, (i, f), &sondas)? {
        Ok(_) => {}
        Err(mensaje) => return Some(Err(rechazo(&mensaje, 2))),
    }
    match guardar_rango(rutas, i, f) {
        Ok(()) => Some(Ok((i, f))),
        Err(e) => Some(Err(rechazo(
            &error_so(
                e.causa().unwrap_or(&std::io::Error::from_raw_os_error(13)),
                std::path::Path::new(rutas.ajustes()),
            ),
            2,
        ))),
    }
}

/// `rutas.guardar_ajuste("puertos_rango", …)`: preserva los demás ajustes del JSON.
fn guardar_rango(rutas: &RutasBrida, inicio: u64, fin: u64) -> Result<(), brida_nucleo::Error> {
    let mut actuales = brida_nucleo::ajustes_defecto();
    let obj = std::fs::read(rutas.ajustes())
        .ok()
        .and_then(|texto| serde_json::from_slice::<Value>(&texto).ok())
        .and_then(|v| v.as_object().cloned());
    if let Some(obj) = obj {
        for (k, v) in obj {
            if actuales.contains_key(&k) {
                actuales.insert(k, v);
            }
        }
    }
    actuales.insert("puertos_rango".to_owned(), json!([inicio, fin]));
    util::guardar_json(
        std::path::Path::new(rutas.ajustes()),
        &Value::Object(actuales),
        None,
    )
}

/// Lo que `planificar` pregunta al sistema: si un puerto está ocupado y si lo ocupa el servicio de un
/// modelo.
struct Sondas<'a> {
    ocupado: &'a dyn Fn(u64) -> bool,
    propietario: &'a dyn Fn(&str, u64) -> Result<bool, Ilegible>,
    /// [`es_heredado`]: `(servicio, ident)`.
    heredado: &'a dyn Fn(&str, &str) -> bool,
    /// Los puertos de los gestores y de la API de Brida, que no se dan a un modelo.
    reservados: BTreeSet<u64>,
}

/// El mensaje de `RangoAgotado`.
fn agotado(inicio: u64, fin: u64) -> String {
    format!("no quedan puertos libres en el rango {inicio}–{fin}")
}

/// `planificar`: un puerto distinto para cada modelo. Quien ya tiene uno lo conserva, sin mirar quién
/// lo ocupa ahora: eso se comprueba al arrancarlo. Solo se asigna otro, que nadie tenga guardado, a
/// quien no lo tiene, a quien comparte el suyo y a quien quedó fuera del rango y no lo está usando.
/// `None` si el original leería el puerto de otra forma.
fn planificar(
    catalogo: &Map<String, Value>,
    anteriores: &Map<String, Value>,
    (inicio, fin): (u64, u64),
    sondas: &Sondas<'_>,
) -> Option<Result<Value, String>> {
    if catalogo.keys().any(|ident| !ident_valido(ident)) {
        return Some(Err(
            "el identificador del modelo no es válido para un servicio".to_owned(),
        ));
    }
    let previo = |ident: &str| {
        anteriores
            .get(ident)
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default()
    };
    let fijado =
        |previo: &Map<String, Value>| previo.get("puerto_fijo") == Some(&Value::Bool(true));
    let mut ids: Vec<&String> = catalogo.keys().collect();
    let actual = |ident: &str| previo(ident).get("puerto").and_then(validar_puerto);
    let mut veces: BTreeMap<u64, u32> = BTreeMap::new();
    for puerto in ids.iter().filter_map(|ident| actual(ident)) {
        *veces.entry(puerto).or_default() += 1;
    }
    // Si dos comparten puerto, lo conserva el fijado y, si no lo hay, el que lo está usando.
    let sirve = |ident: &str| {
        actual(ident).is_some_and(|p| {
            veces.get(&p).is_some_and(|n| *n > 1)
                && (sondas.ocupado)(p)
                && (sondas.propietario)(ident, p) == Ok(true)
        })
    };
    ids.sort_by_cached_key(|ident| {
        let fijo = fijado(&previo(ident));
        (!fijo, fijo || !sirve(ident), *ident)
    });
    let disponibles = inicio..=fin;
    let mut guardados = puertos::guardados(anteriores, None);
    guardados.extend(&sondas.reservados);
    let mut usados = BTreeSet::new();
    let mut resultado = BTreeMap::new();
    for ident in ids {
        let previo = previo(ident);
        let fijo = fijado(&previo);
        let actual = actual(ident);
        let puerto = if fijo {
            let puerto = actual?;
            if usados.contains(&puerto) {
                return Some(Err(format!(
                    "el puerto fijo {puerto} de «{ident}» está ocupado"
                )));
            }
            puerto
        } else {
            let suyo = actual.filter(|p| {
                !usados.contains(p)
                    && (disponibles.contains(p)
                        // Sin saber si lo está usando, se queda con el que tiene.
                        || ((sondas.ocupado)(*p) && (sondas.propietario)(ident, *p) != Ok(false)))
            });
            let libre = || {
                disponibles.clone().find(|p| {
                    !guardados.contains(p) && !usados.contains(p) && !(sondas.ocupado)(*p)
                })
            };
            let Some(puerto) = suyo.or_else(libre) else {
                return Some(Err(agotado(inicio, fin)));
            };
            puerto
        };
        usados.insert(puerto);
        resultado.insert(
            ident.clone(),
            json!({"puerto": puerto, "servicio": servicio_previo(sondas.heredado, &previo, ident), "puerto_fijo": fijo}),
        );
    }
    Some(Ok(Value::Object(resultado.into_iter().collect())))
}

/// El `servicio` del plan: el que ya tenía el modelo o el de siempre. La etiqueta heredada se
/// cambia por la vigente, que es la que conoce launchd.
fn servicio_previo(
    heredado: &dyn Fn(&str, &str) -> bool,
    previo: &Map<String, Value>,
    ident: &str,
) -> String {
    previo
        .get("servicio")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty() && !heredado(s, ident))
        .map_or_else(|| format!("{PREFIJO}{ident}"), str::to_owned)
}

/// Sincroniza el catálogo y el servicio con `modelos-servicios`, como el `main` de la orden.
fn sincronizar(rutas: &RutasBrida) -> Result<(), Rechazo> {
    let programa = orden_propia(rutas, "modelos-servicios");
    let mut orden = std::process::Command::new(&programa);
    let resultado = brida_nucleo::con_plazo(&mut orden, std::time::Duration::from_secs(300));
    match resultado {
        Ok(Some(terminado)) if terminado.codigo != 0 => Err(Rechazo::Sincronizar),
        Ok(Some(_)) => Ok(()),
        Ok(None) => Err(Rechazo::Ejecucion(format!(
            "Command ['{programa}'] timed out after 300 seconds"
        ))),
        Err(brida_nucleo::Plazo::Lanzar(e)) => Err(Rechazo::Ejecucion(error_so(
            &e,
            std::path::Path::new(&programa),
        ))),
        Err(_) => Err(Rechazo::Ejecucion(error_so(
            &std::io::Error::from_raw_os_error(2),
            std::path::Path::new(&programa),
        ))),
    }
}

/// `validar_puerto`: un entero (no un flotante ni un booleano) entre 1024 y 65535.
fn validar_puerto(valor: &Value) -> Option<u64> {
    let n = valor.as_u64()?;
    (1024..=65535).contains(&n).then_some(n)
}

/// `validar_rango`: los dos extremos válidos y el inicio menor o igual que el fin.
fn validar_rango(inicio: u64, fin: u64) -> Option<(u64, u64)> {
    let i = validar_puerto(&Value::from(inicio))?;
    let f = validar_puerto(&Value::from(fin))?;
    (i <= f).then_some((i, f))
}

/// `registro_puertos.puerto_propietario`, con un puerto que no cabe en 16 bits como de nadie.
fn puerto_propietario(ident: &str, puerto: u64) -> Result<bool, Ilegible> {
    u16::try_from(puerto).map_or(Ok(false), |puerto| puertos::propietario(ident, puerto))
}

/// `registro_puertos.puerto_ocupado`, con un puerto que no cabe en 16 bits como ocupado.
fn puerto_ocupado(puerto: u64) -> bool {
    u16::try_from(puerto).map_or(true, puertos::ocupado)
}

/// Los modelos del catálogo que pueden tener puerto: ni ambiguos ni de un programa ajeno (`_del_catalogo`).
fn modelos_del_catalogo(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let datos = util::leer_json(std::path::Path::new(rutas.catalogo()))?;
    let Value::Object(raiz) = datos else {
        return None;
    };
    let modelos = match raiz.get("modelos") {
        Some(Value::Object(modelos)) => modelos.clone(),
        Some(_) => return None,
        None => raiz.clone(),
    };
    let mut res = Map::new();
    for (ident, spec) in modelos {
        if !spec.is_object()
            || brida_nucleo::json_py::verdadero(spec.get("ambiguo"))
            || spec.get("motor").and_then(Value::as_str) == Some("externo")
        {
            continue;
        }
        res.insert(ident, spec);
    }
    Some(res)
}

/// Un error que la orden responde con su mensaje en stderr, en el idioma de la persona, y el código dado.
fn rechazo(mensaje: &str, codigo: u8) -> ExitCode {
    let dicho = Entorno::del_proceso().map_or_else(
        |_| mensaje.to_owned(),
        |entorno| frases::dicho(&entorno, mensaje),
    );
    linea(&mut std::io::stderr().lock(), &dicho);
    ExitCode::from(codigo)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn el_id_acepta_lo_que_el_original_acepta() {
        assert!(ident_valido("a"));
        assert!(ident_valido("modelo-2_x.y"));
        assert!(!ident_valido(""));
        assert!(!ident_valido("-modelo"));
        assert!(!ident_valido("x".repeat(81).as_str()));
    }

    #[test]
    fn validar_puerto_y_rango() {
        assert_eq!(validar_puerto(&Value::from(8820)), Some(8820));
        assert_eq!(validar_puerto(&Value::from(8810)), Some(8810));
        assert_eq!(validar_puerto(&Value::from(1023)), None);
        assert_eq!(validar_puerto(&Value::from(65536)), None);
        assert_eq!(validar_rango(8810, 8820), Some((8810, 8820)));
        assert_eq!(validar_rango(8820, 8810), None);
    }

    #[test]
    fn el_patron_del_id_es_el_del_original() {
        assert!(ident_valido("a"));
        assert!(ident_valido("modelo-2_x.y"));
        assert!(!ident_valido(""));
    }

    #[test]
    fn el_null_del_registro_no_cuenta_como_puerto() {
        let anterior = json!({"puerto": serde_json::Value::Null, "puerto_fijo": false});
        let previo = anterior.get("puerto").filter(|v| !v.is_null());
        assert!(previo.is_none());
    }

    /// El plan de `modelos` con el registro `anteriores`, en el rango 8810–8814: `ident → puerto`.
    fn plan(
        modelos: &[&str],
        anteriores: &Value,
        ocupados: &[u64],
        activo: &str,
    ) -> BTreeMap<String, u64> {
        let catalogo = modelos
            .iter()
            .map(|m| ((*m).to_owned(), json!({})))
            .collect();
        let sondas = Sondas {
            ocupado: &|p| ocupados.contains(&p),
            propietario: &|ident, _p| Ok(ident == activo),
            heredado: &|servicio, ident| servicio == format!("org.ejemplo.modelo.{ident}"),
            reservados: BTreeSet::new(),
        };
        let plan = planificar(
            &catalogo,
            anteriores.as_object().unwrap(),
            (8810, 8814),
            &sondas,
        );
        let Some(Ok(Value::Object(plan))) = plan else {
            panic!("sin plan: {plan:?}");
        };
        plan.iter()
            .map(|(ident, e)| (ident.clone(), e["puerto"].as_u64().unwrap()))
            .collect()
    }

    fn puertos_de(esperado: &[(&str, u64)]) -> BTreeMap<String, u64> {
        esperado
            .iter()
            .map(|(ident, p)| ((*ident).to_owned(), *p))
            .collect()
    }

    #[test]
    fn un_puerto_nuevo_nunca_es_el_guardado_de_otro_aunque_este_libre() {
        let registro = json!({"b": {"puerto": 8810}, "retirado": {"puerto": 8811}});
        assert_eq!(
            plan(&["a", "b"], &registro, &[], ""),
            puertos_de(&[("a", 8812), ("b", 8810)])
        );
    }

    #[test]
    fn el_plan_conserva_un_puerto_ocupado_y_mueve_los_que_quedaron_fuera_del_rango() {
        // Dos modelos cambian de puerto y ninguno de los demás pierde el suyo por eso.
        let registro = json!({"a": {"puerto": 8810}, "b": {"puerto": 8900}, "c": {"puerto": 8901},
                              "d": {"puerto": 8902}, "e": {"puerto": 8811}});
        assert_eq!(
            plan(&["a", "b", "c", "d", "e"], &registro, &[8810, 8901], "c"),
            puertos_de(&[
                ("a", 8810),
                ("b", 8812),
                ("c", 8901),
                ("d", 8813),
                ("e", 8811)
            ])
        );
    }

    #[test]
    fn si_dos_comparten_puerto_sin_fijar_lo_conserva_el_que_lo_usa() {
        let registro = json!({"a": {"puerto": 8810}, "b": {"puerto": 8810}});
        assert_eq!(
            plan(&["a", "b"], &registro, &[8810], "b"),
            puertos_de(&[("a", 8811), ("b", 8810)])
        );
    }

    #[test]
    fn si_dos_comparten_puerto_cede_el_que_no_esta_fijado() {
        let registro = json!({"a": {"puerto": 8810}, "b": {"puerto": 8810, "puerto_fijo": true}});
        assert_eq!(
            plan(&["a", "b"], &registro, &[], ""),
            puertos_de(&[("a", 8811), ("b", 8810)])
        );
    }

    #[test]
    fn no_se_mueve_un_pin_activo_de_otro_modelo() {
        let rutas = rutas_de_prueba("exclusion");
        std::fs::write(rutas.servicios(), "{\"modelo-a\": {\"puerto\": 8810}}").unwrap();
        let ocupado = |p: u64| p == 8810;
        let propietario = |_id: &str, p: u64| Ok(p == 8810);
        let err = fijar_con(&rutas, "modelo-a", Some(8811), &ocupado, &propietario)
            .unwrap_err()
            .mensaje()
            .to_owned();
        assert!(
            err.contains("sigue activo en el puerto 8810"),
            "error: {err}"
        );
        let guardado = std::fs::read_to_string(rutas.servicios()).unwrap();
        assert!(
            guardado.contains("8810"),
            "el registro no se movió: {guardado}"
        );
        std::fs::remove_dir_all(std::env::temp_dir().join(format!(
            "brida-prueba-fijar-{}-exclusion",
            std::process::id()
        )))
        .unwrap();
    }

    #[test]
    fn un_nombre_que_no_es_de_ningun_modelo_no_se_apunta() {
        let rutas = rutas_de_prueba("desconocido");
        let servicios = rutas.servicios();
        std::fs::create_dir_all(std::path::Path::new(&servicios).parent().unwrap()).unwrap();
        std::fs::write(&servicios, "{}").unwrap();
        let catalogo = std::path::Path::new(rutas.catalogo());
        std::fs::create_dir_all(catalogo.parent().unwrap()).unwrap();
        std::fs::write(catalogo, r#"{"modelos": {"modelo-a": {"motor": "mlx"}}}"#).unwrap();
        let fija = |ident| fijar_con(&rutas, ident, Some(8820), &|_p| false, &|_i, _p| Ok(false));
        assert_eq!(
            fija("model-a").unwrap_err().mensaje(),
            "«model-a» no está en el catálogo de modelos"
        );
        assert_eq!(std::fs::read_to_string(&servicios).unwrap(), "{}");
        assert_eq!(fija("modelo-a").unwrap().puerto, 8820);
        std::fs::remove_dir_all(std::env::temp_dir().join(format!(
            "brida-prueba-fijar-{}-desconocido",
            std::process::id()
        )))
        .unwrap();
    }

    #[test]
    fn el_error_de_escritura_nombra_el_destino() {
        let rutas = rutas_de_prueba("escritura");
        std::fs::create_dir_all(std::path::Path::new(&rutas.servicios()).parent().unwrap())
            .unwrap();
        std::fs::write(rutas.servicios(), r#"{"modelo-a": {"puerto": 8810}}"#).unwrap();
        let carpeta = std::path::Path::new(&rutas.servicios())
            .parent()
            .unwrap()
            .to_path_buf();
        std::fs::set_permissions(&carpeta, std::fs::Permissions::from_mode(0o555)).unwrap();
        let err = fijar_con(&rutas, "modelo-a", Some(8820), &|_p| false, &|_i, _p| {
            Ok(false)
        })
        .unwrap_err()
        .mensaje()
        .to_owned();
        std::fs::set_permissions(&carpeta, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(
            err.contains(&rutas.servicios()),
            "el error nombra el destino: {err}"
        );
        std::fs::remove_dir_all(std::env::temp_dir().join(format!(
            "brida-prueba-fijar-{}-escritura",
            std::process::id()
        )))
        .unwrap();
    }

    /// Un `RutasBrida` aislado bajo el temporal, sin tocar el HOME real.
    fn rutas_de_prueba(nombre: &str) -> RutasBrida {
        let base = std::env::temp_dir().join(format!(
            "brida-prueba-fijar-{}-{}",
            std::process::id(),
            nombre
        ));
        if base.exists() {
            let _ = std::fs::set_permissions(&base, std::fs::Permissions::from_mode(0o755));
            std::fs::remove_dir_all(&base).ok();
        }
        let tmp = base.to_str().unwrap().to_owned();
        let prueba = format!("{tmp}/btmp/pruebas-gestor/p");
        std::fs::create_dir_all(format!("{prueba}/datos")).unwrap();
        std::fs::create_dir_all(format!("{tmp}/home")).unwrap();
        let vars = std::collections::BTreeMap::from([
            ("HOME".to_owned(), format!("{tmp}/home")),
            ("BRIDA_TMP".to_owned(), format!("{tmp}/btmp")),
            ("GESTOR_PRUEBA".to_owned(), prueba.clone()),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos")),
        ]);
        brida_nucleo::RutasBrida::resolver(&brida_nucleo::Entorno::nuevo(
            vars,
            format!("{tmp}/home"),
        ))
        .unwrap()
    }
}
