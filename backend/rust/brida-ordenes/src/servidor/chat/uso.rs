//! `registrar_uso(ident, client_address)`: qué proceso pidió cada modelo. El reposo
//! (`modelos-control reposo`) no descarga un modelo mientras siga vivo un proceso que lo pidió.
//!
//! El cliente se identifica por su puerto de origen, que dice el núcleo sin lanzar nada
//! ([`libproc::cliente_de`]), y el resultado se guarda por puerto (`_pid_por_puerto`). El registro es `~/.config/modelos-locales/uso/<id>.json`, un objeto de PID
//! a `{"instancia", "ts"}` que se reescribe bajo el cerrojo del propio archivo. En la
//! instancia `studio` el cliente es el túnel: solo queda la fecha de la petición ([`usos::marcar`]).

use std::io::{Read as _, Seek as _, SeekFrom, Write as _};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::{Cerrojo, json_py, libproc, memoria_sistema};
use serde_json::{Value, json};

use crate::servidor::asegurar::error_py;
use crate::servidor::gestor::{Fallo, Gestor};
use crate::servidor::http::Respuesta;
use crate::servidor::{proxy, usos};

/// `marcar_uso(ident)`: deja en `ident` la hora de esta petición, que decide a quién se apaga para hacer sitio. Se marca
/// al empezar y al acabar: una respuesta larga que acaba ahora es un uso de ahora. Falso si no se pudo.
pub(in crate::servidor) fn marcar_uso(gestor: &Gestor, ident: &str) -> bool {
    let carpeta = usos::carpeta(gestor.home());
    let marcas = if gestor.instancia() == "studio" {
        usos::DE_OTRO_EQUIPO
    } else {
        usos::DE_AQUI
    };
    let hecho = if ident.split('/').any(|parte| parte == "..") {
        Err("su identificador se sale de la carpeta".to_owned())
    } else {
        std::fs::create_dir_all(&carpeta)
            .map_err(|e| error_py(&e, &carpeta.to_string_lossy()))
            .and_then(|()| usos::marcar(&carpeta, ident, marcas))
    };
    if let Err(motivo) = &hecho {
        no_registrado(gestor, ident, motivo);
    }
    hecho.is_ok()
}

fn no_registrado(gestor: &Gestor, ident: &str, motivo: &str) {
    gestor.log(&format!(
        "{ident}: no pude registrar qué sesión lo usa ({motivo})"
    ));
}

/// Marca el uso de `ident` y anota qué proceso, el cliente de `respuesta`, lo pidió. Lo que falla al escribir va al
/// registro de la instancia, como en el original; lo que esta versión no reproduce deriva.
pub(in crate::servidor) fn registrar_uso(
    gestor: &Gestor,
    ident: &str,
    respuesta: &Respuesta<'_>,
) -> Result<(), Fallo> {
    if ident.contains('\0') {
        return Err(Fallo::NoPortado("un registro de uso sin cerrojo"));
    }
    if !marcar_uso(gestor, ident) || gestor.instancia() == "studio" {
        return Ok(());
    }
    let puerto = respuesta
        .direccion()
        .ok_or(Fallo::NoPortado("un cliente sin dirección"))?
        .port();
    let pid = gestor.pid_de_puerto(puerto).unwrap_or_else(|| {
        let suyo = respuesta.cliente().local_addr().map(|gestor| gestor.port());
        let pid = suyo
            .ok()
            .and_then(|gestor| libproc::cliente_de(puerto, gestor))
            .unwrap_or(0);
        gestor.anotar_pid_de_puerto(puerto, pid);
        pid
    });
    if pid == 0 {
        return Ok(());
    }
    if let Err(motivo) = escribir(gestor, ident, pid)? {
        no_registrado(gestor, ident, &motivo);
    }
    Ok(())
}

/// `datos[str(pid)] = {"instancia": INSTANCIA, "ts": int(time.time()), "inicio": procesos.inicio(pid)}` en el registro de
/// `ident`. `Ok(Err(motivo))` con el texto de la excepción que el original anotaría.
fn escribir(gestor: &Gestor, ident: &str, pid: i64) -> Result<Result<(), String>, Fallo> {
    let carpeta = usos::carpeta(gestor.home());
    let ruta = format!("{}/{}.json", carpeta.display(), ident);
    let cerrojo = match Cerrojo::tomar(Path::new(&ruta)) {
        Ok(cerrojo) => cerrojo,
        // Un id con `/` cae en un archivo que no existe: el `open` de Python falla igual.
        Err(brida_nucleo::Error::Io { causa, .. }) if ident.contains('/') => {
            return Ok(Err(error_py(&causa, &ruta)));
        }
        Err(_) => return Err(Fallo::NoPortado("un registro de uso sin cerrojo")),
    };
    let Some(mut archivo) = cerrojo.archivo() else {
        return Err(Fallo::NoPortado("un registro de uso sin cerrojo"));
    };
    let mut bytes = Vec::new();
    if let Err(e) = archivo.read_to_end(&mut bytes) {
        return Ok(Err(proxy::errno_py(&e)));
    }
    let datos = if bytes.is_empty() {
        Value::Object(serde_json::Map::new())
    } else {
        proxy::json_de_texto(&bytes)?.unwrap_or_else(|| Value::Object(serde_json::Map::new()))
    };
    if !json_py::fiel(&datos) {
        return Err(Fallo::NoPortado("un registro de uso que solo Python lee"));
    }
    let Value::Object(mut datos) = datos else {
        return Ok(Err(sin_asignacion(&datos)));
    };
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let inicio = memoria_sistema::inicio(pid).ok().flatten();
    datos.insert(
        pid.to_string(),
        json!({"instancia": gestor.instancia(), "ts": ahora, "inicio": inicio}),
    );
    let texto = json_py::a_ascii(&json_py::volcar(&Value::Object(datos)));
    let escrito = archivo
        .seek(SeekFrom::Start(0))
        .and_then(|_| archivo.set_len(0))
        .and_then(|()| archivo.write_all(texto.as_bytes()));
    Ok(escrito.map_err(|e| proxy::errno_py(&e)))
}

/// El `TypeError` de `datos[clave] = …` cuando el registro no es un objeto.
fn sin_asignacion(datos: &Value) -> String {
    let tipo = match datos {
        Value::Array(_) => return "list indices must be integers or slices, not str".into(),
        Value::String(_) => "str",
        Value::Bool(_) => "bool",
        Value::Null => "NoneType",
        Value::Number(n) if n.is_f64() => "float",
        Value::Number(_) | Value::Object(_) => "int",
    };
    format!("'{tipo}' object does not support item assignment")
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn un_registro_que_no_es_un_objeto_da_el_type_error_de_python() {
        let casos = [
            ("[1]", "list indices must be integers or slices, not str"),
            ("\"x\"", "'str' object does not support item assignment"),
            ("3", "'int' object does not support item assignment"),
            ("3.5", "'float' object does not support item assignment"),
            ("true", "'bool' object does not support item assignment"),
            ("null", "'NoneType' object does not support item assignment"),
        ];
        for (texto, esperado) in casos {
            let valor: Value = serde_json::from_str(texto).unwrap();
            assert_eq!(sin_asignacion(&valor), esperado, "{texto}");
        }
    }
}
