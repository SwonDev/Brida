//! Los puertos de los gestores (`puertos_gestores.py`): el que ve cada programa conectado y el de su
//! motor. Manda `instancias.json`, donde cada gestor publica los suyos; [`FABRICA`] es el punto de
//! partida. Mudarse a otro puerto lo hace el original: un gestor de Rust con el suyo ocupado le cede
//! el arranque.

use std::collections::BTreeSet;
use std::ops::RangeInclusive;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value};

use crate::puertos::PUERTOS;
use crate::{Cerrojo, Error, util};

/// `FABRICA`: la instancia, el puerto de su gestor y el de su motor.
pub const FABRICA: [(&str, u16, u16); 6] = [
    ("mcode", 8790, 8791),
    ("omp", 8792, 8793),
    ("gentle-shell", 8794, 8795),
    ("programar", 8796, 8797),
    ("dsh", 8798, 8799),
    ("studio", 8800, 8801),
];

/// `DE_LA_API`: los de la API unificada y su puerta a la red local.
const DE_LA_API: RangeInclusive<u16> = 8920..=8929;
/// `BLOQUE`: adonde se mudan los gestores.
const BLOQUE: RangeInclusive<u16> = 8930..=8949;

/// `archivo()`: `instancias.json` bajo la carpeta personal `home`.
#[must_use]
pub fn archivo(home: &Path) -> PathBuf {
    home.join(".config/modelos-locales/instancias.json")
}

/// `leer()`: el registro tal como está ahora; vacío si falta o no se entiende.
#[must_use]
pub fn leer(home: &Path) -> Map<String, Value> {
    match util::leer_json(&archivo(home)) {
        Some(Value::Object(registro)) => registro,
        _ => Map::new(),
    }
}

/// `par(fila)`: los dos puertos de una fila, si son enteros entre 1024 y 65535.
#[must_use]
pub fn par(fila: Option<&Value>) -> Option<(u16, u16)> {
    let puerto = |clave| {
        fila?
            .get(clave)?
            .as_u64()
            .filter(|p| PUERTOS.contains(p))
            .and_then(|p| u16::try_from(p).ok())
    };
    Some((puerto("puerto")?, puerto("backend")?))
}

/// `vigentes()`: los de todos los gestores, estén o no en marcha, en el orden de [`FABRICA`].
#[must_use]
pub fn vigentes(home: &Path) -> Vec<(u16, u16)> {
    let registro = leer(home);
    FABRICA
        .iter()
        .map(|&(nombre, puerto, motor)| par(registro.get(nombre)).unwrap_or((puerto, motor)))
        .collect()
}

/// `vigentes()[instancia]`: los de `instancia`, esté o no en marcha; `None` si no es ninguna.
#[must_use]
pub fn de(home: &Path, instancia: &str) -> Option<(u16, u16)> {
    let &(_, puerto, motor) = FABRICA.iter().find(|fila| fila.0 == instancia)?;
    Some(par(leer(home).get(instancia)).unwrap_or((puerto, motor)))
}

/// `puerto(instancia)`: el del gestor. Con una instancia que no existe, el de mcode.
#[must_use]
pub fn puerto(home: &Path, instancia: &str) -> u16 {
    de(home, instancia).map_or(FABRICA[0].1, |los_dos| los_dos.0)
}

/// `url(instancia)`: la dirección que se escribe en la configuración de un programa.
#[must_use]
pub fn url(home: &Path, instancia: &str) -> String {
    format!("http://127.0.0.1:{}/v1", puerto(home, instancia))
}

/// `suyos(instancia)`: los que puede haber dejado escritos Brida en la configuración de un programa.
/// Con otro, la eligió la persona.
#[must_use]
pub fn suyos(home: &Path, instancia: &str) -> BTreeSet<u16> {
    let de_fabrica = FABRICA.iter().filter(|f| f.0 == instancia).map(|f| f.1);
    BLOQUE
        .chain(de_fabrica)
        .chain([puerto(home, instancia)])
        .collect()
}

/// `reservados()`: los puertos que nunca se dan a un modelo.
#[must_use]
pub fn reservados(home: &Path) -> BTreeSet<u64> {
    FABRICA
        .iter()
        .map(|&(_, puerto, motor)| (puerto, motor))
        .chain(vigentes(home))
        .flat_map(|(puerto, motor)| [puerto, motor])
        .chain(DE_LA_API)
        .chain(BLOQUE)
        .map(u64::from)
        .collect()
}

/// `CONFIGURACIONES`: el archivo que lleva el puerto en cada programa.
const CONFIGURACIONES: [(&str, &str); 5] = [
    ("mcode", ".minimax/config.yaml"),
    ("omp", ".omp/agent/models.yml"),
    ("gentle-shell", ".gentle-shell/agent/models.json"),
    ("programar", ".hermes/profiles/programar/config.yaml"),
    ("dsh", ".dsh/profiles/desktop/cordis.patch.yml"),
];

/// ¿Se usa en este Mac el programa de `instancia`? Sin su archivo no hay nada que poner al día.
#[must_use]
pub fn usa_el_programa(home: &Path, instancia: &str) -> bool {
    CONFIGURACIONES
        .iter()
        .any(|&(nombre, ruta)| nombre == instancia && home.join(ruta).is_file())
}

/// `turno_de_eleccion()`: el turno de todos los gestores, los de Python y los de Rust, desde que uno
/// mira sus puertos hasta que los publica. Sin él, dos que se mudan a la vez ven libre el mismo.
///
/// # Errors
///
/// `Io` si no se puede crear su archivo, y las de [`Cerrojo::tomar`].
pub fn turno_de_eleccion(home: &Path) -> Result<Cerrojo, Error> {
    tomar(home, "eleccion")
}

/// El cerrojo `sufijo` del registro, con su carpeta creada.
fn tomar(home: &Path, sufijo: &str) -> Result<Cerrojo, Error> {
    let destino = archivo(home);
    if let Some(carpeta) = destino.parent() {
        std::fs::create_dir_all(carpeta)
            .map_err(|causa| Error::io(format!("escribir {}", destino.display()), causa))?;
    }
    Cerrojo::tomar(Path::new(&format!("{}.{sufijo}", destino.display())))
}

/// `publicar(filas, propia)`: guarda la fila de `propia` y añade las que falten. Las demás no se
/// tocan: su gestor puede haberse mudado. `texto` da el archivo entero a partir de las filas.
///
/// # Errors
///
/// `Io` si no se puede tomar el turno o escribir.
pub fn publicar(
    home: &Path,
    filas: &Map<String, Value>,
    propia: &str,
    texto: impl FnOnce(&Value) -> String,
) -> Result<(), Error> {
    let _turno = tomar(home, "lock")?;
    let mut registro = leer(home);
    for (nombre, fila) in filas {
        if nombre == propia || par(registro.get(nombre)).is_none() {
            registro.insert(nombre.clone(), fila.clone());
        }
    }
    guardar(home, registro, texto)
}

/// Si el programa de un gestor lleva ya su puerto.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Programa {
    /// Lleva el puerto de ahora, o no se usa en este Mac.
    AlDia,
    /// Se usa en este Mac y sigue con el de antes.
    Pendiente,
}

/// `anotar_pendiente(instancia, pendiente)`: deja dicho en su fila si el programa de `instancia` sigue
/// con el puerto de antes.
///
/// # Errors
///
/// `Io` si no se puede tomar el turno o escribir.
pub fn anotar_pendiente(
    home: &Path,
    instancia: &str,
    programa: Programa,
    texto: impl FnOnce(&Value) -> String,
) -> Result<(), Error> {
    const CLAVE: &str = "programa_pendiente";
    let pendiente = programa == Programa::Pendiente;
    let _turno = tomar(home, "lock")?;
    let mut registro = leer(home);
    if par(registro.get(instancia)).is_none() {
        return Ok(());
    }
    let Some(Value::Object(fila)) = registro.get_mut(instancia) else {
        return Ok(());
    };
    if (fila.get(CLAVE) == Some(&Value::Bool(true))) == pendiente {
        return Ok(());
    }
    fila.shift_remove(CLAVE);
    if pendiente {
        fila.insert(CLAVE.to_owned(), Value::Bool(true));
    }
    guardar(home, registro, texto)
}

fn guardar(
    home: &Path,
    registro: Map<String, Value>,
    texto: impl FnOnce(&Value) -> String,
) -> Result<(), Error> {
    let destino = archivo(home);
    let fallo = |causa| Error::io(format!("escribir {}", destino.display()), causa);
    let temporal = PathBuf::from(format!("{}.{}", destino.display(), std::process::id()));
    std::fs::write(&temporal, texto(&Value::Object(registro))).map_err(fallo)?;
    std::fs::rename(&temporal, &destino).map_err(fallo)
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;
    use crate::apoyo_pruebas::TempDir;

    fn escrito(home: &Path, registro: &Value) {
        util::guardar_json(&archivo(home), registro, None).expect("registro");
    }

    #[test]
    fn manda_el_registro_y_lo_estropeado_queda_como_de_fabrica() {
        let tmp = TempDir::nuevo("puertos-gestores");
        assert_eq!(de(&tmp.ruta, "omp"), Some((8792, 8793)));
        escrito(
            &tmp.ruta,
            &json!({"omp": {"puerto": 8930, "backend": 8931}, "mcode": {"puerto": "x"}, "dsh": 3}),
        );
        assert_eq!(url(&tmp.ruta, "omp"), "http://127.0.0.1:8930/v1");
        assert_eq!(de(&tmp.ruta, "mcode"), Some((8790, 8791)));
        assert_eq!(de(&tmp.ruta, "dsh"), Some((8798, 8799)));
        assert_eq!(de(&tmp.ruta, "otra"), None);
        let reservados = reservados(&tmp.ruta);
        for puerto in [8790, 8792, 8801, 8920, 8930, 8949] {
            assert!(reservados.contains(&puerto), "{puerto}");
        }
        assert!(!reservados.contains(&8810));
    }

    #[test]
    fn el_programa_pendiente_se_anota_se_quita_y_no_cambia_lo_demas() {
        let tmp = TempDir::nuevo("puertos-gestores-pendiente");
        let antes = json!({"omp": {"puerto": 8930, "backend": 8793, "pid": "p"}, "otro": 1});
        escrito(&tmp.ruta, &antes);
        anotar_pendiente(&tmp.ruta, "omp", Programa::Pendiente, ToString::to_string)
            .expect("anotar");
        assert_eq!(leer(&tmp.ruta)["omp"]["programa_pendiente"], true);
        anotar_pendiente(&tmp.ruta, "omp", Programa::AlDia, ToString::to_string).expect("quitar");
        anotar_pendiente(&tmp.ruta, "dsh", Programa::Pendiente, ToString::to_string)
            .expect("sin fila");
        assert_eq!(Value::Object(leer(&tmp.ruta)), antes);
    }

    #[test]
    fn publicar_no_toca_la_fila_de_otro_gestor_y_anade_las_que_faltan() {
        let tmp = TempDir::nuevo("puertos-gestores-publica");
        escrito(
            &tmp.ruta,
            &json!({"mcode": {"puerto": 8930, "backend": 8791}}),
        );
        let filas = json!({"mcode": {"puerto": 8790, "backend": 8791}, "omp": {"puerto": 8792, "backend": 8793},
                           "dsh": {"puerto": 8798, "backend": 8799}});
        let filas = filas.as_object().expect("filas");
        publicar(&tmp.ruta, filas, "omp", ToString::to_string).expect("publicar");
        assert_eq!(puerto(&tmp.ruta, "mcode"), 8930);
        assert_eq!(leer(&tmp.ruta).len(), 3);
    }
}
