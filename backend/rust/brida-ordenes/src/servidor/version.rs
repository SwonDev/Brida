//! Las versiones de un runtime (`candidatos` y `vetar_version` del original). Si el binario está en
//! `…/<runtime>/actual/` y la `anterior` existe, es otro candidato justo después del suyo. Si la
//! `actual` no arranca y la `anterior` sí, `actual` vuelve a apuntar a la anterior y la nueva queda
//! vetada en `~/.minimax/runtimes-vetados.json` para que el actualizador no la reponga. La de un
//! motor sin frenos no se veta: se dice en su ficha y se intenta otra vez en la pasada siguiente.

use std::path::Path;

use brida_nucleo::motores::{procedencia, siempre_ultima, sin_frenos};
use brida_nucleo::{json_py, montajes, util};
use serde_json::{Map, Value};

use super::gestor::{Fallo, Gestor};
use crate::lectura::error_so;
use crate::py;

/// El registro de los vetos, bajo el HOME del gestor.
const VETOS: &str = ".minimax/runtimes-vetados.json";

/// `con_anterior`: la ruta en `/anterior/` de `binario` si el original la añade como candidato. Sin
/// respuesta de su almacenamiento no se busca (el arranque de la principal dirá el motivo).
pub(super) fn anterior(gestor: &Gestor, binario: &str) -> Option<String> {
    if !binario.contains("/actual/") {
        return None;
    }
    let alt = binario.replace("/actual/", "/anterior/");
    let entorno = gestor.rutas().entorno();
    let (home, cwd) = (entorno.home_para_expandir(), entorno.cwd());
    if montajes::inaccesible(&alt, home, cwd) || montajes::inaccesible(binario, home, cwd) {
        return None;
    }
    let archivo = std::fs::metadata(&alt).is_ok_and(|m| m.is_file());
    (archivo && util::realpath(&alt) != util::realpath(binario)).then_some(alt)
}

/// Lo que [`vetar`] no reproduce, mirado antes de arrancar nada: un registro de vetos que el
/// original lee pero esta versión no sabe reescribir igual, o una entrada del runtime que no
/// es una lista, un texto ni un objeto (el texto del error depende de la versión de Python).
pub(super) fn comprobar_vetos(home: &Path, binario: &str) -> Result<(), Fallo> {
    if sin_frenos(&runtime(binario)) {
        return Ok(());
    }
    let deriva = Fallo::NoPortado("un registro de vetos de runtimes que no se reescribe igual");
    let Some(Value::Object(vetos)) = leer(home)? else {
        return Ok(());
    };
    match vetos.get(&runtime(binario)) {
        None | Some(Value::Array(_) | Value::String(_) | Value::Object(_)) => Ok(()),
        Some(_) => Err(deriva),
    }
}

/// `vetar_version(binario)`: con cualquier fallo, a medias si llega tarde, solo queda en el registro.
pub(super) fn vetar(gestor: &Gestor, binario: &str) {
    let base = base_de(binario);
    if procedencia::es_suya(Path::new(&base), &[]) {
        gestor.log(&format!(
            "AVISO: la versión de {} que puso la persona no arranca; uso la anterior sin cambiarla",
            nombre(&base)
        ));
        return;
    }
    match revertir(gestor.home(), binario) {
        Ok((runtime, mala, buena)) if sin_frenos(&runtime) => {
            let anotada = siempre_ultima::anotar_vuelta(gestor.rutas(), &runtime, &mala, &buena);
            if let Err(error) = anotada {
                gestor.log(&format!("no pude anotar la vuelta de {runtime}: {error}"));
            }
            gestor.log(&format!(
                "AVISO: {runtime}/{mala} no arranca; vuelvo a {buena} y se reintentará"
            ));
        }
        Ok((runtime, mala, buena)) => gestor.log(&format!(
            "AVISO: {runtime}/{mala} no arranca; vuelvo a {buena} y la veto"
        )),
        Err(motivo) => gestor.log(&format!(
            "no pude revertir el runtime de {binario}: {motivo}"
        )),
    }
}

/// El enlace `actual` pasa a la versión de `anterior` (con `.actual.tmp` y `os.replace`) y la que
/// había se anota en los vetos. `(runtime, mala, buena)`, o el texto de la excepción del original.
fn revertir(home: &Path, binario: &str) -> Result<(String, String, String), String> {
    let base = base_de(binario);
    let actual = format!("{base}/actual");
    let mala = nombre(&leer_enlace(&actual)?).to_owned();
    // Tal cual: la anterior puede ser de la persona y estar en cualquier carpeta.
    let buena = leer_enlace(&format!("{base}/anterior"))?;
    let temporal = format!("{base}/.actual.tmp");
    if std::fs::symlink_metadata(&temporal).is_ok() {
        std::fs::remove_file(&temporal).map_err(|e| error_so(&e, Path::new(&temporal)))?;
    }
    std::os::unix::fs::symlink(&buena, &temporal).map_err(|e| error_dos(&e, &buena, &temporal))?;
    std::fs::rename(&temporal, &actual).map_err(|e| error_dos(&e, &temporal, &actual))?;
    let runtime = nombre(&base).to_owned();
    if sin_frenos(&runtime) {
        return Ok((runtime, mala, buena));
    }
    let mut vetos = match leer(home).ok().flatten() {
        Some(Value::Object(vetos)) => vetos,
        Some(otro) => {
            return Err(format!(
                "'{}' object has no attribute 'setdefault'",
                tipo(&otro)
            ));
        }
        None => Map::new(),
    };
    anotar(&mut vetos, &runtime, &mala)?;
    let ruta = home.join(VETOS);
    let texto = json_py::a_ascii(&json_py::volcar_con_sangria(&Value::Object(vetos), 2));
    std::fs::write(&ruta, texto).map_err(|e| error_so(&e, &ruta))?;
    Ok((runtime, mala, buena))
}

/// `vetos.setdefault(runtime, [])` y `if mala not in …: ….append(mala)`.
fn anotar(vetos: &mut Map<String, Value>, runtime: &str, mala: &str) -> Result<(), String> {
    let entrada = vetos
        .entry(runtime.to_owned())
        .or_insert_with(|| Value::Array(Vec::new()));
    let esta = match entrada {
        Value::Array(lista) => lista.iter().any(|v| v.as_str() == Some(mala)),
        Value::String(texto) => texto.contains(mala),
        Value::Object(claves) => claves.contains_key(mala),
        // `comprobar_vetos` deriva antes; solo llega aquí si el archivo cambió entre medias.
        _ => {
            return Err(format!(
                "argument of type '{}' is not iterable",
                tipo(entrada)
            ));
        }
    };
    match entrada {
        _ if esta => Ok(()),
        Value::Array(lista) => {
            lista.push(Value::String(mala.to_owned()));
            Ok(())
        }
        otro => Err(format!("'{}' object has no attribute 'append'", tipo(otro))),
    }
}

/// `json.load(open(vetos_f))`: `None` si no se lee (el original empieza con `{}`); deriva si solo lo
/// lee el original.
fn leer(home: &Path) -> Result<Option<Value>, Fallo> {
    let Ok(bytes) = std::fs::read(home.join(VETOS)) else {
        return Ok(None);
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(None);
    };
    json_py::cargar(&texto)
        .map_err(|_| Fallo::NoPortado("un registro de vetos de runtimes que solo lee el original"))
}

/// `os.readlink(ruta)`, con el texto del `OSError` del original.
fn leer_enlace(ruta: &str) -> Result<String, String> {
    std::fs::read_link(ruta)
        .map(|destino| destino.to_string_lossy().into_owned())
        .map_err(|e| error_so(&e, Path::new(ruta)))
}

/// El `OSError` de una llamada con dos rutas: `[Errno N] texto: 'origen' -> 'destino'`.
fn error_dos(error: &std::io::Error, origen: &str, destino: &str) -> String {
    let uno = error_so(error, Path::new(origen));
    if error.raw_os_error().is_some() {
        format!("{uno} -> {}", py::repr(destino))
    } else {
        uno
    }
}

/// La carpeta del runtime: lo que hay antes de `/actual/`. El binario puede estar más adentro.
fn base_de(binario: &str) -> String {
    binario
        .split_once("/actual/")
        .map_or(binario, |(base, _)| base)
        .to_owned()
}

/// El nombre del runtime.
fn runtime(binario: &str) -> String {
    nombre(&base_de(binario)).to_owned()
}

/// `os.path.basename`.
fn nombre(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// `type(valor).__name__` de lo que lee `json.load`.
fn tipo(valor: &Value) -> &'static str {
    match valor {
        Value::Null => "NoneType",
        Value::Bool(_) => "bool",
        Value::Number(n) if n.is_f64() => "float",
        Value::Number(_) => "int",
        Value::String(_) => "str",
        Value::Array(_) => "list",
        Value::Object(_) => "dict",
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn anota_la_mala_una_sola_vez_y_con_los_tipos_del_original() {
        let mut vetos = Map::new();
        anotar(&mut vetos, "rt", "v2").ok();
        anotar(&mut vetos, "rt", "v2").ok();
        assert_eq!(Value::Object(vetos.clone()), json!({"rt": ["v2"]}));
        vetos.insert("rt".into(), json!("xv2x"));
        assert_eq!(anotar(&mut vetos, "rt", "v2"), Ok(()));
        assert_eq!(
            anotar(&mut vetos, "rt", "v3").err().as_deref(),
            Some("'str' object has no attribute 'append'")
        );
        vetos.insert("rt".into(), json!({"v2": 1}));
        assert_eq!(anotar(&mut vetos, "rt", "v2"), Ok(()));
        assert_eq!(
            anotar(&mut vetos, "rt", "v3").err().as_deref(),
            Some("'dict' object has no attribute 'append'")
        );
    }

    #[test]
    fn revierte_el_enlace_y_veta_la_version_nueva() {
        let raiz = std::env::temp_dir().join(format!("brida-version-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&raiz);
        let base = raiz.join("rt");
        std::fs::create_dir_all(base.join("v1")).ok();
        std::fs::create_dir_all(base.join("v2")).ok();
        std::fs::create_dir_all(raiz.as_path().join(".minimax")).ok();
        std::os::unix::fs::symlink("v2", base.join("actual")).ok();
        std::os::unix::fs::symlink("v1", base.join("anterior")).ok();
        let binario = format!("{}/actual/llama-server", base.display());
        let hecho = revertir(raiz.as_path(), &binario);
        assert_eq!(hecho, Ok(("rt".into(), "v2".into(), "v1".into())));
        let destino = std::fs::read_link(base.join("actual")).ok();
        assert_eq!(destino, Some("v1".into()));
        let vetos = std::fs::read_to_string(raiz.as_path().join(VETOS)).ok();
        assert_eq!(vetos.as_deref(), Some("{\n  \"rt\": [\n    \"v2\"\n  ]\n}"));
        // Sin `anterior` falla el `readlink`, sin tocar nada.
        std::fs::remove_file(base.join("anterior")).ok();
        let fallo = revertir(raiz.as_path(), &binario).err().unwrap_or_default();
        assert!(
            fallo.starts_with("[Errno 2] No such file or directory: '"),
            "{fallo}"
        );
        let _ = std::fs::remove_dir_all(&raiz);
    }

    #[test]
    fn un_motor_sin_frenos_vuelve_atras_sin_vetar_la_nueva() {
        let raiz = std::env::temp_dir().join(format!("brida-sin-frenos-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&raiz);
        let base = raiz.join("splash");
        std::fs::create_dir_all(base.join("1.9.1")).ok();
        std::fs::create_dir_all(base.join("1.9.2")).ok();
        std::os::unix::fs::symlink("1.9.2", base.join("actual")).ok();
        std::os::unix::fs::symlink("1.9.1", base.join("anterior")).ok();
        let binario = format!("{}/actual/splash/python/bin/python3", base.display());
        let hecho = revertir(raiz.as_path(), &binario);
        assert_eq!(hecho, Ok(("splash".into(), "1.9.2".into(), "1.9.1".into())));
        let destino = std::fs::read_link(base.join("actual")).ok();
        assert_eq!(destino, Some("1.9.1".into()));
        assert!(!raiz.as_path().join(VETOS).exists());
        let _ = std::fs::remove_dir_all(&raiz);
    }

    #[test]
    fn el_runtime_es_la_carpeta_de_la_version() {
        assert_eq!(runtime("/r/llama/actual/llama-server"), "llama");
        assert_eq!(
            runtime("/r/splash/actual/splash/python/bin/python3"),
            "splash"
        );
        assert_eq!(nombre("v2/"), "");
    }
}
