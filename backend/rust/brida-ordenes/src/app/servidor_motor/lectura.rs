//! Lo que `servidor-motor` responde sin mover nada, en una prueba aislada con el motor de prueba
//! parado: `estado`, `preparar`, `ficha` (y `ajustes`), `conmutar` (la preparación) y `vigilar`
//! cuando no hay nada que relanzar.
//!
//! El motor de prueba se da por parado si su archivo de PID no nombra un proceso con
//! `--motor-simulado` (lo que comprueba `ps`). Si lo nombra, o si el puerto que se sondea acepta
//! conexiones, la respuesta depende de su `/health` y la resuelve el original.

use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::paquete::sha256_hex;
use brida_nucleo::tabla_procesos::{OpcionesPs, orden_de};
use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value};

use super::ajustes::{self, Limites, Problema};
use super::puerto::{Entero, espacio_ascii, int_py};
use super::{SIMULADA, cabecera, error};

type Campos = Map<String, Value>;
type Respuesta = Result<Campos, Fallo>;

/// `NOMBRES_FIJOS[INSTANCIA_SIMULADA]`.
const NOMBRE_SIMULADA: &str = "Motor de prueba";
/// `TIMEOUT_SALUD_S`: lo que espera la conexión a `/health`.
const PLAZO_SALUD: Duration = Duration::from_secs(1);
/// El plazo de `ps` en `_linea_de_proceso`.
const PLAZO_PS: Duration = Duration::from_secs(5);
/// La marca del motor de prueba en su línea de órdenes.
const MARCA: &str = "--motor-simulado";

/// La instancia simulada de una prueba aislada: su puerto y el bloque de la suite.
#[derive(Clone, Copy)]
pub(super) struct Datos {
    pub(super) puerto: i64,
    pub(super) bloque: (i64, i64),
}

impl Datos {
    pub(super) fn limites(self) -> Limites {
        Limites::simulada(self.bloque)
    }
}

/// `estado()` con la instancia simulada.
pub(super) fn estado(rutas: &RutasBrida, datos: Datos) -> Respuesta {
    let datos = match con_ajustes(rutas, datos) {
        Ok(datos) => datos,
        Err(Problema::Estado(mensaje)) => return Ok(error("estado", &mensaje, None)),
        Err(otro) => return Err(otro.into()),
    };
    let fila = resumen(rutas, datos)?;
    Ok(salida([(
        "instancias",
        Value::Array(vec![Value::Object(fila)]),
    )]))
}

/// `preparar(accion, "simulado")`: el resumen y su huella. No captura `EstadoAjustesInvalido`.
pub(super) fn preparar(rutas: &RutasBrida, datos: Datos, accion: &str) -> Respuesta {
    let datos = con_ajustes(rutas, datos).map_err(Fallo::from)?;
    let mut preparacion = resumen(rutas, datos)?;
    let huella = huella_accion(accion, datos.puerto);
    preparacion.insert("accion".to_owned(), Value::from(accion));
    preparacion.insert("huella".to_owned(), Value::from(huella));
    Ok(salida([("preparacion", Value::Object(preparacion))]))
}

/// `ficha("simulado")`, que también responde `ajustes <instancia> --json`.
pub(super) fn ficha(rutas: &RutasBrida, datos: Datos) -> Respuesta {
    let datos = match con_ajustes(rutas, datos) {
        Ok(datos) => datos,
        Err(Problema::Estado(mensaje)) => return Ok(error("estado", &mensaje, None)),
        Err(otro) => return Err(otro.into()),
    };
    match ficha_de(rutas, datos) {
        Ok(ficha) => Ok(salida([("ficha", Value::Object(ficha))])),
        Err(Problema::Invalidos(mensaje)) => Ok(error("ajustes", &mensaje, None)),
        Err(otro) => Err(otro.into()),
    }
}

/// `preparar_conmutar("simulado", destino)`.
pub(super) fn conmutar(rutas: &RutasBrida, datos: Datos, destino: &str) -> Respuesta {
    let datos = match con_ajustes(rutas, datos) {
        Ok(datos) => datos,
        Err(Problema::Estado(mensaje)) => return Ok(error("estado", &mensaje, None)),
        Err(otro) => return Err(otro.into()),
    };
    resumen(rutas, datos)?;
    // Las versiones del motor de prueba nunca lanzan `AjustesInvalidos`.
    let versiones = ajustes::versiones_simulada(rutas, SIMULADA).map_err(Fallo::from)?;
    let instalada = versiones
        .get("versiones")
        .and_then(Value::as_array)
        .is_some_and(|lista| {
            lista
                .iter()
                .any(|v| v.get("id").and_then(Value::as_str) == Some(destino))
        });
    if !instalada {
        return Ok(error(
            "version",
            "la versión elegida no está instalada en esta instancia",
            None,
        ));
    }
    let huella = huella_conmutar(destino);
    let preparacion = campos([
        ("instancia", Value::from(SIMULADA)),
        ("nombre", Value::from(NOMBRE_SIMULADA)),
        ("activa", Value::from(false)),
        ("en_vuelo", Value::from(0)),
        (
            "version_actual",
            versiones
                .get("version_activa")
                .cloned()
                .unwrap_or(Value::Null),
        ),
        ("destino", Value::from(destino)),
        ("huella", Value::from(huella)),
    ]);
    Ok(salida([("preparacion", Value::Object(preparacion))]))
}

/// `vigilar()` con la instancia simulada parada y sin autoarranque: no hay nada que relanzar. Si
/// el autoarranque está activo, el arranque lo hace el original.
pub(super) fn vigilar(rutas: &RutasBrida, datos: Datos) -> Respuesta {
    // Ni `_datos_con_ajustes` ni `auto_de` capturan `EstadoAjustesInvalido` aquí.
    let datos = con_ajustes(rutas, datos).map_err(Fallo::from)?;
    if responde(datos.puerto)? {
        return Err(Fallo::Original);
    }
    let auto = ajustes::auto_simulada(rutas, SIMULADA).map_err(Fallo::from)?;
    if json_py::verdadero(auto.get("arranque")) {
        return Err(Fallo::Original);
    }
    // `activa` vuelve a preguntar: lo que empezó a escuchar entretanto lo resuelve el original.
    if responde(datos.puerto)? {
        return Err(Fallo::Original);
    }
    let fila = campos([
        ("instancia", Value::from(SIMULADA)),
        ("estaba", Value::from(false)),
        ("activa", Value::from(false)),
        ("reiniciado", Value::from(false)),
        ("motivo", Value::Null),
        ("auto", Value::Object(auto)),
    ]);
    Ok(salida([(
        "instancias",
        Value::Array(vec![Value::Object(fila)]),
    )]))
}

/// `_datos_con_ajustes(nombre, datos)`: el puerto guardado manda si el anterior ya no responde.
/// Unos ajustes guardados que no valen dejan el puerto como está.
pub(super) fn con_ajustes(rutas: &RutasBrida, datos: Datos) -> Result<Datos, Problema> {
    let guardados = match ajustes::ajustes_de(rutas, SIMULADA, datos.puerto, datos.limites()) {
        Ok(guardados) => guardados,
        Err(Problema::Invalidos(_)) => return Ok(datos),
        Err(otro) => return Err(otro),
    };
    let elegido = guardados
        .get("puerto")
        .and_then(Value::as_i64)
        .unwrap_or(datos.puerto);
    if elegido != datos.puerto && !responde(datos.puerto)? {
        return Ok(Datos {
            puerto: elegido,
            ..datos
        });
    }
    Ok(datos)
}

/// `_resumen(nombre, datos)` del motor de prueba parado; si su PID sigue vivo, deriva.
pub(super) fn resumen(rutas: &RutasBrida, datos: Datos) -> Result<Campos, Fallo> {
    if pid_vivo(rutas)? {
        return Err(Fallo::Original);
    }
    Ok(campos([
        ("instancia", Value::from(SIMULADA)),
        ("nombre", Value::from(NOMBRE_SIMULADA)),
        ("puerto", Value::from(datos.puerto)),
        ("servicio", Value::Null),
        ("simulada", Value::from(true)),
        ("activa", Value::from(false)),
        ("motor", Value::Null),
        ("salud_mtplx", Value::Null),
        ("en_vuelo", Value::from(0)),
        ("version", Value::Null),
        ("efectivo", Value::Null),
    ]))
}

/// `_ficha_de(nombre, datos)` del motor de prueba parado.
pub(super) fn ficha_de(rutas: &RutasBrida, datos: Datos) -> Result<Campos, Problema> {
    let mut ficha = resumen(rutas, datos)?;
    // La ficha no lleva `version` ni `efectivo` en el sitio del resumen.
    ficha.shift_remove("version");
    ficha.shift_remove("efectivo");
    let versiones = ajustes::versiones_simulada(rutas, SIMULADA)?;
    let ajustes_guardados = ajustes::ajustes_de(rutas, SIMULADA, datos.puerto, datos.limites())?;
    let auto = ajustes::auto_simulada(rutas, SIMULADA)?;
    for clave in ["version_activa", "versiones", "conmutable"] {
        ficha.insert(
            clave.to_owned(),
            versiones.get(clave).cloned().unwrap_or(Value::Null),
        );
    }
    ficha.insert("ajustes".to_owned(), Value::Object(ajustes_guardados));
    ficha.insert(
        "limites".to_owned(),
        Value::Object(datos.limites().campos()),
    );
    ficha.insert("auto".to_owned(), Value::Object(auto));
    ficha.insert("efectivo".to_owned(), Value::Null);
    ficha.insert(
        "log".to_owned(),
        Value::from(rutas.estado("servidor-simulado.log")),
    );
    Ok(ficha)
}

/// `_pid_simulado() is not None`: el archivo de PID nombra un proceso vivo que es el motor de
/// prueba. Lo que no se lee, no es un entero o no es positivo cuenta como parado.
fn pid_vivo(rutas: &RutasBrida) -> Result<bool, Fallo> {
    let Ok(bytes) = std::fs::read(rutas.estado("servidor-simulado.pid")) else {
        return Ok(false);
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Ok(false);
    };
    // `strip()` e `int()` con espacios o cifras que no son ASCII: el original.
    if !texto.is_ascii() {
        return Err(Fallo::Original);
    }
    let pid = match int_py(texto.trim_matches(espacio_ascii)) {
        Entero::Valor(pid) => pid,
        Entero::Invalido => return Ok(false),
        Entero::Deriva => return Err(Fallo::Original),
    };
    if pid <= 0 {
        return Ok(false);
    }
    // Un PID que no es posible en este sistema: `ps` respondería a su manera.
    let pid = u32::try_from(pid)
        .ok()
        .filter(|p| i32::try_from(*p).is_ok())
        .ok_or(Fallo::Original)?;
    let opciones = OpcionesPs {
        plazo: PLAZO_PS,
        ..OpcionesPs::default()
    };
    // `_linea_de_proceso`: si `ps` no contesta, la dice el núcleo.
    Ok(orden_de(pid, "ps", &opciones).contains(MARCA))
}

/// Si algo acepta conexiones en `127.0.0.1:<puerto>`. Solo una conexión rechazada asegura que
/// `_salud(puerto)` es `None`; cualquier otra cosa depende de la respuesta y deriva.
fn responde(puerto: i64) -> Result<bool, Fallo> {
    let puerto = u16::try_from(puerto).map_err(|_| Fallo::Original)?;
    let direccion = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
    match TcpStream::connect_timeout(&direccion, PLAZO_SALUD) {
        Err(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => Ok(false),
        Ok(_) | Err(_) => Err(Fallo::Original),
    }
}

/// `_huella(accion, "simulado", resumen)` del motor de prueba parado.
pub(super) fn huella_accion(accion: &str, puerto: i64) -> String {
    huella(&[
        ("accion", Value::from(accion)),
        ("instancia", Value::from(SIMULADA)),
        ("activa", Value::from(false)),
        ("en_vuelo", Value::from(0)),
        ("puerto", Value::from(puerto)),
    ])
}

/// `_huella_conmutar("simulado", destino, resumen)` del motor de prueba parado.
pub(super) fn huella_conmutar(destino: &str) -> String {
    huella(&[
        ("accion", Value::from("conmutar")),
        ("instancia", Value::from(SIMULADA)),
        ("destino", Value::from(destino)),
        ("activa", Value::from(false)),
        ("en_vuelo", Value::from(0)),
        ("version", Value::Null),
    ])
}

/// `sha256(json.dumps(base, sort_keys=True))`: claves ordenadas y `ensure_ascii`.
fn huella(base: &[(&str, Value)]) -> String {
    let base: Campos = base
        .iter()
        .map(|(clave, valor)| ((*clave).to_owned(), valor.clone()))
        .collect();
    let texto = json_py::a_ascii(&json_py::volcar(&json_py::ordenar_claves(&Value::Object(
        base,
    ))));
    sha256_hex(texto.as_bytes())
}

/// `_salida("ok", **campos)`.
pub(super) fn salida<const N: usize>(pares: [(&str, Value); N]) -> Campos {
    let mut mapa = cabecera("ok", Value::Null);
    for (clave, valor) in pares {
        mapa.insert(clave.to_owned(), valor);
    }
    mapa
}

/// Un diccionario con estas claves, en este orden.
fn campos<const N: usize>(pares: [(&str, Value); N]) -> Campos {
    pares
        .into_iter()
        .map(|(clave, valor)| (clave.to_owned(), valor))
        .collect()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_huella_es_la_del_json_ordenado_de_python() {
        // `hashlib.sha256(json.dumps({...}, sort_keys=True).encode()).hexdigest()` en Python 3.12.
        let texto = r#"{"accion": "parar", "activa": false, "en_vuelo": 0, "instancia": "simulado", "puerto": 8899}"#;
        let esperada = sha256_hex(texto.as_bytes());
        assert_eq!(
            huella(&[
                ("accion", Value::from("parar")),
                ("instancia", Value::from("simulado")),
                ("activa", Value::from(false)),
                ("en_vuelo", Value::from(0)),
                ("puerto", Value::from(8899)),
            ]),
            esperada
        );
        let ascii = huella(&[("destino", Value::from("ñ"))]);
        let esperada: String =
            sha256_hex(concat!(r#"{"destino": ""#, "\\", r#"u00f1"}"#).as_bytes());
        assert_eq!(ascii, esperada, "ensure_ascii por defecto");
    }

    #[test]
    fn un_puerto_sin_nadie_no_responde() {
        // El puerto 9 de loopback no tiene servicio en macOS: la conexión se rechaza.
        assert!(matches!(responde(9), Ok(false)));
        assert!(matches!(responde(70_000), Err(Fallo::Original)));
    }
}
