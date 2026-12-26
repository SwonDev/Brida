//! `_cancelar_prueba_de_motor()`: una prueba de humo de un actualizador (`motores_prueba`) cede ante
//! una carga de verdad, y `_liberar_para` la mira antes de medir la memoria para que nunca convivan.
//!
//! La marca `prueba-en-curso.json` dice qué grupo de procesos es la prueba y cuándo empezó su líder: el
//! motor sustituye al lanzador y cambia su línea de órdenes, pero no su inicio. [`buscar`] responde las
//! ramas sin señales: no hay marca o no se lee, la prueba es este mismo grupo, o la marca es vieja
//! (el grupo ya no es el de una prueba) y se borra. Borrarla no rompe una derivación posterior: el
//! original, al repetir, ya no la encuentra y acaba igual. Lo que haría lanzar al original deriva.
//!
//! Una prueba de verdad se cierra con [`Prueba::cancelar`] donde ya no puede derivar nada después
//! (`asegurar_backend`). `_liberar_para` mide la memoria tras la señal, así que allí sigue derivando
//! ([`prueba_de_motor`]).

use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use brida_nucleo::{RutasBrida, json_py, memoria_sistema};
use serde_json::Value;

use super::prever::Deriva;
use super::simulado::{Entero, int_py};
use crate::harness::proceso::{self, FalloHijo};

/// `tabla_procesos.PLAZO_S`: lo que puede tardar `ps`.
const PLAZO_PS: Duration = Duration::from_secs(20);

/// Lo que `_liberar_para` necesita: ninguna prueba ajena que cerrar. Si la hay, deriva antes de la
/// señal.
pub(super) fn prueba_de_motor(rutas: &RutasBrida) -> Result<(), Deriva> {
    match buscar(rutas)? {
        Some(_) => Err(Deriva),
        None => Ok(()),
    }
}

/// Una prueba de motor ajena, líder de su grupo, que hay que cerrar.
pub(super) struct Prueba {
    grupo: i32,
    /// `str(datos.get("motor"))`, para el registro.
    motor: String,
    marca: PathBuf,
}

impl Prueba {
    /// Retira la marca (así la prueba sabe que no salió por su cuenta), `os.killpg(grupo, SIGTERM)`, la
    /// línea del registro y hasta 30 s de espera a que el grupo desaparezca. Si la marca no se puede
    /// retirar o la señal falla (el grupo ya no existe), vuelve sin anotar nada.
    pub(super) fn cancelar(self, log: impl Fn(&str)) {
        if std::fs::remove_file(&self.marca).is_err() {
            return;
        }
        // SAFETY: `killpg` solo manda una señal al grupo leído de la marca, que se comprobó que es
        // una prueba y lidera su grupo; no toca memoria.
        if unsafe { libc::killpg(self.grupo, libc::SIGTERM) } == -1 {
            return;
        }
        log(&format!(
            "cancelo la prueba de humo de {} para cargar un modelo de verdad",
            self.motor
        ));
        for _ in 0..60 {
            // SAFETY: la señal 0 solo comprueba si el grupo existe.
            if unsafe { libc::killpg(self.grupo, 0) } == -1 {
                return;
            }
            std::thread::sleep(Duration::from_millis(500));
        }
    }
}

/// `_cancelar_prueba_de_motor()` hasta la señal: la prueba ajena que hay que cerrar, si la hay.
/// `Err` deriva antes de cualquier señal.
pub(super) fn buscar(rutas: &RutasBrida) -> Result<Option<Prueba>, Deriva> {
    let marca = rutas.estado("prueba-en-curso.json");
    let marca = Path::new(&marca);
    let Some(Marca {
        grupo,
        motor,
        inicio,
    }) = marca_de(marca)?
    else {
        return Ok(None);
    };
    // SAFETY: `getpgrp` no tiene precondiciones y no falla.
    if grupo == unsafe { libc::getpgrp() } {
        return Ok(None);
    }
    let es_la_prueba = if let Some(inicio) = inicio {
        memoria_sistema::inicio(grupo.into()).map_err(|_| Deriva)? == Some(inicio)
    } else {
        let Some(orden) = orden_de(grupo)? else {
            return Ok(None);
        };
        es_prueba(&orden)
    };
    if !es_la_prueba {
        let _ = std::fs::remove_file(marca);
        return Ok(None);
    }
    // SAFETY: `getpgid` solo consulta; con un PID que no existe devuelve -1.
    let lider = unsafe { libc::getpgid(grupo) };
    if lider == -1 {
        return Ok(None);
    }
    if lider != grupo {
        let _ = std::fs::remove_file(marca);
        return Ok(None);
    }
    // Un motor que es una lista o un objeto: solo el original escribe su `str()`.
    let motor = motor.ok_or(Deriva)?;
    Ok(Some(Prueba {
        grupo,
        motor,
        marca: marca.to_path_buf(),
    }))
}

/// Lo que se lee de la marca.
#[derive(Debug, PartialEq, Eq)]
struct Marca {
    grupo: i32,
    /// `str(datos.get("motor"))`, o `None` si es una lista o un objeto.
    motor: Option<String>,
    /// La marca de inicio del líder (`procesos.inicio`), si se pudo leer al empezar.
    inicio: Option<u64>,
}

/// `int(json.load(open(marca))["grupo"])` y el `motor` de la marca. `Ok(None)` donde el original vuelve sin hacer nada
/// (`OSError`, `ValueError` o `KeyError`); `Err` donde lanzaría otra cosa o leería distinto.
fn marca_de(marca: &Path) -> Result<Option<Marca>, Deriva> {
    let Ok(bytes) = std::fs::read(marca) else {
        return Ok(None);
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(None);
    };
    marca_en(&texto)
}

/// [`marca_de`] sobre el texto ya leído.
fn marca_en(texto: &str) -> Result<Option<Marca>, Deriva> {
    // `json` de Python admite lo que `serde_json` no (NaN, sustitutos sueltos, anidar hondo).
    let Value::Object(datos) = serde_json::from_str(texto).map_err(|_| Deriva)? else {
        return Err(Deriva);
    };
    let grupo = match datos.get("grupo") {
        None => return Ok(None),
        Some(Value::Number(n)) if n.is_i64() => n.as_i64().ok_or(Deriva)?,
        Some(Value::String(t)) => match int_py(t) {
            Entero::Valor(n) => n,
            Entero::Invalido => return Ok(None),
            Entero::Deriva => return Err(Deriva),
        },
        Some(_) => return Err(Deriva),
    };
    // Un grupo que no es un PID posible: `ps` y `getpgid` responderían cosas raras.
    let grupo = i32::try_from(grupo).ok().filter(|g| *g > 0).ok_or(Deriva)?;
    let motor = json_py::str_py(datos.get("motor"));
    let inicio = match datos.get("inicio") {
        None | Some(Value::Null) => None,
        Some(v) => Some(v.as_u64().ok_or(Deriva)?),
    };
    Ok(Some(Marca {
        grupo,
        motor,
        inicio,
    }))
}

/// `salida_ps_pid(grupo, "command=")`: `ps -o command= -p <grupo>` por el `PATH`, con la salida
/// decodificada con sustitución. `Ok(None)` si `ps` no arranca; si se agota el plazo, deriva.
fn orden_de(grupo: i32) -> Result<Option<String>, Deriva> {
    let mut orden = Command::new("ps");
    orden.args(["-o", "command=", "-p", &grupo.to_string()]);
    match proceso::corre(orden, PLAZO_PS) {
        Ok(terminado) => Ok(Some(terminado.stdout)),
        Err(FalloHijo::NoArranca(_)) => Ok(None),
        Err(FalloHijo::Tiempo) => Err(Deriva),
    }
}

/// Una prueba de motor (`--servir-modelo … --motor`) o de un modelo aún sin publicar
/// (`--probar-spec`).
fn es_prueba(orden: &str) -> bool {
    (orden.contains("--servir-modelo") && orden.contains("--motor"))
        || orden.contains("--probar-spec")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn el_grupo_se_lee_como_int_de_python() {
        assert!(matches!(
            marca_en(r#"{"grupo": 123, "motor": "x"}"#),
            Ok(Some(Marca { grupo: 123, motor: Some(ref m), inicio: None })) if m == "x"
        ));
        assert!(matches!(
            marca_en(r#"{"grupo": " 4_5 "}"#),
            Ok(Some(Marca { grupo: 45, motor: Some(ref m), inicio: None })) if m == "None"
        ));
        assert!(matches!(
            marca_en(r#"{"grupo": 1, "motor": ["x"]}"#),
            Ok(Some(Marca {
                grupo: 1,
                motor: None,
                inicio: None
            }))
        ));
        // `KeyError` y `ValueError`: el original vuelve sin tocar nada.
        assert!(matches!(marca_en(r#"{"motor": "x"}"#), Ok(None)));
        assert!(matches!(marca_en(r#"{"grupo": "abc"}"#), Ok(None)));
        assert!(matches!(marca_de(Path::new("/no/existe")), Ok(None)));
    }

    #[test]
    fn lo_que_haria_lanzar_o_leer_distinto_deriva() {
        for texto in [
            "[1]",
            r#""grupo""#,
            r#"{"grupo": null}"#,
            r#"{"grupo": 1.5}"#,
            r#"{"grupo": true}"#,
            r#"{"grupo": 0}"#,
            r#"{"grupo": -7}"#,
            r#"{"grupo": 99999999999}"#,
            r#"{"grupo": NaN}"#,
            r#"{"grupo": 7, "inicio": 1.5}"#,
            "{no es json",
        ] {
            assert!(marca_en(texto).is_err(), "{texto}");
        }
    }

    #[test]
    fn el_inicio_del_lider_se_lee_y_vale_nulo() {
        let inicio = |texto| marca_en(texto).ok().flatten().and_then(|m| m.inicio);
        assert_eq!(
            inicio(r#"{"grupo": 7, "inicio": 912345678901}"#),
            Some(912_345_678_901)
        );
        assert_eq!(inicio(r#"{"grupo": 7, "inicio": null}"#), None);
    }

    #[test]
    fn una_prueba_es_la_de_un_motor_o_la_de_una_spec() {
        assert!(es_prueba("mcode-servidor --servir-modelo m --motor mlx"));
        assert!(es_prueba(
            "python3 mcode-servidor --probar-spec /tmp/s.json"
        ));
        assert!(!es_prueba("mcode-servidor --servir-modelo m --puerto 1"));
        assert!(!es_prueba("/bin/sleep 600"));
    }
}
