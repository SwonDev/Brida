//! `registro_puertos.preparar_arranque` sin escribir: revalida el puerto de un servicio justo antes de
//! arrancarlo.
//!
//! El original solo mira y solo cambia el puerto del modelo que arranca: si no puede usar el suyo le da
//! otro que nadie tenga guardado, lo escribe en `servicios.json` y relanza `mcode-catalogo`. Rust solo
//! responde cuando no hay nada que reescribir: el registro ya tiene al modelo con su puerto, tal cual,
//! y el catálogo lo refleja. Los errores del original (`ValueError` y sus subclases), que salen antes de
//! escribir nada, también se responden aquí. Cualquier otro caso deriva antes de cualquier efecto, salvo
//! el archivo del turno, que el original también crea.

use std::collections::BTreeSet;
use std::ops::RangeInclusive;
use std::path::Path;

use brida_nucleo::libproc::Ilegible;
use brida_nucleo::{RutasBrida, idioma, puertos, puertos_gestores};
use serde_json::{Map, Value};

use super::prever::Deriva;
use crate::modelos_control::puerto::es_heredado;

/// `RANGO_DEFECTO`.
const RANGO_DEFECTO: RangeInclusive<i64> = 8810..=8889;

/// `PUERTO_MINIMO` y `PUERTO_MAXIMO`.
const PUERTOS: RangeInclusive<i64> = 1024..=65535;

/// El mensaje de `validar_puerto`.
const PUERTO_FUERA: &str = "el puerto debe estar entre 1024 y 65535";

/// Una entrada del registro tal cual: `{"puerto": int, "servicio": str, "puerto_fijo": bool}`.
struct Entrada<'a> {
    puerto: i64,
    servicio: &'a str,
    fijo: bool,
}

/// `preparar_arranque(ident, solicitado)`: `Ok(Ok(puerto))` si no hay nada que escribir,
/// `Ok(Err(mensaje))` si el original lanzaría un `ValueError` (sale con 75) y `Err` deriva.
pub(super) fn preparar(
    rutas: &RutasBrida,
    ident: &str,
    solicitado: i64,
) -> Result<Result<i64, String>, Deriva> {
    if !PUERTOS.contains(&solicitado) {
        return Ok(Err(PUERTO_FUERA.to_owned()));
    }
    let datos = brida_nucleo::util::leer_json(Path::new(rutas.catalogo())).unwrap_or(Value::Null);
    let Some(spec) = modelo(&datos, ident) else {
        return Ok(Err(format!("«{ident}» no está en el catálogo de modelos")));
    };
    if !puertos::ident_valido(ident) {
        return Ok(Err(
            "el identificador del modelo no es válido para un servicio".to_owned(),
        ));
    }
    if spec
        .get("motor")
        .and_then(Value::as_str)
        .is_some_and(|motor| puertos::NO_REABREN.contains(&motor))
    {
        // El original espera a que el sistema suelte el puerto y puede cambiarlo.
        return Err(Deriva);
    }
    // El turno se suelta al volver, antes de arrancar el motor.
    let _turno = puertos::turno(rutas).map_err(|_| Deriva)?;
    let registro = puertos::leer(rutas);
    // Sin entrada, o con otra forma, el original la escribiría.
    let entrada = entrada(registro.get(ident)).ok_or(Deriva)?;
    if es_heredado(rutas, entrada.servicio, ident) {
        // `_servicio`: el original la cambia por la vigente y escribe.
        return Err(Deriva);
    }
    if entrada.fijo {
        if !PUERTOS.contains(&entrada.puerto) {
            return Ok(Err(PUERTO_FUERA.to_owned()));
        }
        if ocupado(entrada.puerto)? {
            match propietario(ident, entrada.puerto) {
                Ok(true) => {}
                Ok(false) => {
                    return Ok(Err(format!(
                        "el puerto fijo {} de «{ident}» está ocupado",
                        entrada.puerto
                    )));
                }
                Err(Ilegible) => return Ok(Err(sin_comprobar(rutas, entrada.puerto))),
            }
        }
    } else {
        let ajenos = puertos::guardados(&registro, Some(ident));
        let disponibles = rango_configurado(rutas);
        let conserva = se_conserva((ident, entrada.puerto), &ajenos, &disponibles)?;
        // Sin saber de quién es no se le cambia: quien lo espera lo buscaría en el de siempre.
        let Ok(conserva) = conserva else {
            return Ok(Err(sin_comprobar(rutas, entrada.puerto)));
        };
        if !conserva {
            // El original buscaría otro puerto y lo escribiría; si no queda ninguno, `RangoAgotado`.
            let mut no_se_dan = ajenos;
            no_se_dan.extend(puertos_gestores::reservados(Path::new(rutas.home())));
            return agotado(&disponibles, &no_se_dan);
        }
    }
    if refleja(spec, &entrada) {
        Ok(Ok(entrada.puerto))
    } else {
        Err(Deriva)
    }
}

/// La spec de `ident` en el catálogo, si no es ambiguo ni externo.
fn modelo<'a>(datos: &'a Value, ident: &str) -> Option<&'a Map<String, Value>> {
    let datos = datos.as_object()?;
    let modelos = match datos.get("modelos") {
        Some(modelos) => modelos.as_object()?,
        None => datos,
    };
    modelos.get(ident)?.as_object().filter(|spec| {
        !brida_nucleo::json_py::verdadero(spec.get("ambiguo"))
            && spec.get("motor").and_then(Value::as_str) != Some("externo")
    })
}

/// Una entrada exactamente con la forma que escribe `preparar_arranque`. Cualquier otra (o ninguna)
/// cambiaría el plan, o lo compararía con la igualdad laxa de Python: deriva.
fn entrada(valor: Option<&Value>) -> Option<Entrada<'_>> {
    let Some(Value::Object(e)) = valor else {
        return None;
    };
    if e.len() != 3 {
        return None;
    }
    Some(Entrada {
        puerto: e.get("puerto").and_then(Value::as_i64)?,
        servicio: e.get("servicio").and_then(Value::as_str)?,
        fijo: e.get("puerto_fijo").and_then(Value::as_bool)?,
    })
}

/// `compartido` del catálogo coincide con la entrada, con los mismos tipos (`desactualizado`).
fn refleja(spec: &Map<String, Value>, entrada: &Entrada<'_>) -> bool {
    let Some(Value::Object(compartido)) = spec.get("compartido") else {
        return false;
    };
    compartido.get("puerto").and_then(Value::as_i64) == Some(entrada.puerto)
        && compartido.get("puerto").is_some_and(Value::is_i64)
        && compartido.get("servicio").and_then(Value::as_str) == Some(entrada.servicio)
        && compartido.get("puerto_fijo").and_then(Value::as_bool) == Some(entrada.fijo)
}

/// `rango_configurado()`: el rango de `gestor.json` si es válido; si no, el de por defecto.
fn rango_configurado(rutas: &RutasBrida) -> RangeInclusive<i64> {
    let valor = rutas.ajuste("puertos_rango").valor;
    let Some(Value::Array(par)) = valor else {
        return RANGO_DEFECTO;
    };
    let extremos: Option<Vec<i64>> = par
        .iter()
        .map(|v| v.as_i64().filter(|p| PUERTOS.contains(p)))
        .collect();
    match extremos.as_deref() {
        Some(&[inicio, fin]) if inicio <= fin => inicio..=fin,
        _ => RANGO_DEFECTO,
    }
}

/// El original conserva el puerto no fijo de `ident`: libre dentro del rango o de su propio servicio, y
/// que ningún otro modelo tenga guardado.
fn se_conserva(
    (ident, puerto): (&str, i64),
    ajenos: &BTreeSet<u64>,
    disponibles: &RangeInclusive<i64>,
) -> Result<Result<bool, Ilegible>, Deriva> {
    if !PUERTOS.contains(&puerto) || es_ajeno(puerto, ajenos) {
        return Ok(Ok(false));
    }
    Ok(if ocupado(puerto)? {
        propietario(ident, puerto)
    } else {
        Ok(disponibles.contains(&puerto))
    })
}

/// El motivo de no arrancar sin saber quién tiene el puerto.
fn sin_comprobar(rutas: &RutasBrida, puerto: i64) -> String {
    let codigo = idioma::resolver(rutas.entorno());
    let puerto = puerto.to_string();
    idioma::texto("puerto_sin_comprobar", codigo, &[("puerto", &puerto)])
}

/// Si otro modelo tiene guardado `puerto`.
fn es_ajeno(puerto: i64, ajenos: &BTreeSet<u64>) -> bool {
    u64::try_from(puerto).is_ok_and(|p| ajenos.contains(&p))
}

/// La entrada cambiaría: si queda algún puerto libre, el original escribiría (deriva); si no, lanza
/// `RangoAgotado`.
fn agotado(
    disponibles: &RangeInclusive<i64>,
    ajenos: &BTreeSet<u64>,
) -> Result<Result<i64, String>, Deriva> {
    for p in disponibles.clone() {
        if !es_ajeno(p, ajenos) && !ocupado(p)? {
            return Err(Deriva);
        }
    }
    Ok(Err(format!(
        "no quedan puertos libres en el rango {}–{}",
        disponibles.start(),
        disponibles.end()
    )))
}

/// `puerto_ocupado(puerto)`. `Err` deriva si no cabe en 16 bits: Python lanzaría `OverflowError`.
fn ocupado(puerto: i64) -> Result<bool, Deriva> {
    u16::try_from(puerto)
        .map(puertos::ocupado)
        .map_err(|_| Deriva)
}

/// `puerto_propietario(ident, puerto)`.
fn propietario(ident: &str, puerto: i64) -> Result<bool, Ilegible> {
    u16::try_from(puerto).map_or(Ok(false), |puerto| puertos::propietario(ident, puerto))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn solo_vale_la_entrada_con_la_forma_exacta_del_plan() {
        let buena = serde_json::json!({"puerto": 8811, "servicio": "s", "puerto_fijo": false});
        assert!(entrada(Some(&buena)).is_some());
        for mala in [
            serde_json::json!({"puerto": 8811.0, "servicio": "s", "puerto_fijo": false}),
            serde_json::json!({"puerto": 8811, "servicio": "s", "puerto_fijo": 0}),
            serde_json::json!({"puerto": 8811, "servicio": "s", "puerto_fijo": false, "x": 1}),
            serde_json::json!({"puerto": 8811, "servicio": "s"}),
        ] {
            assert!(entrada(Some(&mala)).is_none(), "{mala}");
        }
    }

    #[test]
    fn un_puerto_escuchando_esta_ocupado_y_uno_libre_no() {
        let oyente = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let puerto = i64::from(oyente.local_addr().expect("dirección").port());
        assert!(matches!(ocupado(puerto), Ok(true)));
        drop(oyente);
        assert!(ocupado(70_000).is_err());
    }

    /// Un puerto recién soltado está libre, salvo que otro proceso lo tome justo entonces (con la
    /// máquina cargada, otras pruebas piden puertos efímeros todo el rato). Nadie puede reservar
    /// un puerto libre sin ocuparlo, así que se prueba con puertos nuevos hasta ver uno libre: un
    /// `ocupado` que siempre dijera que sí fallaría en todos.
    #[test]
    fn un_puerto_que_nadie_usa_esta_libre() {
        let libre = (0..50).any(|_| {
            let oyente = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
            let puerto = i64::from(oyente.local_addr().expect("dirección").port());
            drop(oyente);
            matches!(ocupado(puerto), Ok(false))
        });
        assert!(libre, "ningún puerto recién soltado salió libre");
    }
}
