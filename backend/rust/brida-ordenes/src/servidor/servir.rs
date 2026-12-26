//! `mcode-servidor --servir-modelo <id> --puerto <p> [--motor m] [--binario b]`: el modo servidor
//! compartido que usan los `LaunchAgents` de cada modelo.
//!
//! Con `--motor` o `--binario` es la prueba de humo de los actualizadores: arranca el modelo con
//! otro de sus motores o con un binario nuevo, nunca apaga a nadie y, si no cabe tal cual o hay un
//! exclusivo encendido, sale con 75.
//!
//! Sin ellos es el arranque de siempre. Rust lo responde cuando el registro de puertos ya está al
//! día (`arranque.rs`) y `_liberar_para` (`liberar.rs`) no tiene que cancelar una prueba ni apagar
//! otros servicios para hacer sitio. Si no, deriva antes de nada.

use std::io::Write as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::convivencia::{self, Falta};
use brida_nucleo::registro_uso::Corte;
use brida_nucleo::{RutasBrida, json_py, puertos_gestores};
use serde_json::{Map, Value};

use super::asiento::Asiento;
use super::comando::{Motor, Spec};
use super::gestor::Hermana;
use super::liberar::{Cuenta, Decision, Liberado, OCIOSO_PARA_CAMBIAR, Registro};
use super::prever::{self, Deriva, Mundo};
use super::probar::{Lanzamiento, aviso, guardia};
use super::{arranque, importar, liberar, simulado};

/// La instancia que sirve: su nombre, su carpeta y el nombre base de sus archivos (`INSTANCIAS`).
pub(super) struct Instancia<'a> {
    pub(super) nombre: &'a str,
    pub(super) carpeta: &'a Path,
    pub(super) base: &'a str,
}

/// Responde `--servir-modelo` (o deriva con `None`).
pub(super) fn ejecutar(
    argumentos: &[String],
    rutas: &RutasBrida,
    instancia: &Instancia<'_>,
    ayuda: &str,
) -> Option<ExitCode> {
    let home = crate::casa::home()?;
    let carpeta = instancia.carpeta;
    importar::ajustes_validos(rutas, instancia.nombre)?;
    let catalogo = importar::catalogo_del_servidor(rutas, &home)?;
    let _ = std::fs::create_dir_all(carpeta);
    let Some(i) = argumentos.iter().position(|a| a == "--puerto") else {
        aviso("mcode-servidor: --servir-modelo necesita --puerto");
        let _ = writeln!(std::io::stdout().lock(), "{ayuda}");
        return Some(ExitCode::from(2));
    };
    let simulado::Entero::Valor(puerto) = simulado::int_py(argumentos.get(i + 1)?) else {
        return None;
    };
    let posicion = argumentos.iter().position(|a| a == "--servir-modelo")?;
    let ident = argumentos.get(posicion + 1)?;
    let motor = opcion(argumentos, "--motor").ok()?;
    let binario = opcion(argumentos, "--binario").ok()?;
    let normal = motor.is_none() && binario.is_none();
    let puerto = if normal {
        match arranque::preparar(rutas, ident, puerto).ok()? {
            Ok(puerto) => puerto,
            Err(mensaje) => {
                aviso(&mensaje);
                return Some(ExitCode::from(75));
            }
        }
    } else {
        puerto
    };
    let puerto = u16::try_from(puerto).ok()?;
    let mut spec = match catalogo.get(ident.as_str()) {
        Some(Value::Object(spec)) if !spec.is_empty() => spec.clone(),
        Some(Value::Object(_) | Value::Null) | None => {
            aviso(&format!("«{ident}» no está en el catálogo"));
            return Some(ExitCode::from(2));
        }
        Some(_) => return None,
    };
    spec.shift_remove("compartido");
    if let Some(motor) = motor
        && spec.get("motor").and_then(Value::as_str) != Some(motor)
    {
        spec = match con_motor(&spec, motor).ok()? {
            Ok(spec) => spec,
            Err(mensaje) => {
                aviso(&mensaje);
                return Some(ExitCode::FAILURE);
            }
        };
    }
    if let Some(binario) = binario {
        spec.insert("binario".into(), binario.as_str().into());
        spec.insert("binario_forzado".into(), binario.as_str().into());
    }
    let motor = Motor::de(&spec)?;
    if importar::hay_ajustes(rutas, instancia.nombre) {
        return None;
    }
    let mundo = Mundo {
        rutas,
        home: &home,
        catalogo: &catalogo,
        instancia: instancia.nombre,
    };
    if normal {
        return liberar_y_encender(
            &mundo,
            instancia,
            (ident, &spec),
            (motor, puerto),
            "sirviendo",
        );
    }
    spec.insert("en_prueba".into(), true.into());
    if let Some(motivo) = guardia(&mundo, (ident, &spec), "en la prueba").ok()? {
        aviso(&motivo);
        return Some(ExitCode::from(75));
    }
    let mut lanzamiento = Lanzamiento::preparar(&mundo, ident, &spec, (motor, puerto))?;
    if let Some(motivo) = lanzamiento.reservar().ok()? {
        mundo.log(&motivo);
    }
    if let Some(motivo) = lanzamiento.asiento().espera() {
        aviso(&motivo);
        return Some(ExitCode::from(75));
    }
    encender((ident, &spec), puerto, "prueba de", lanzamiento)
}

/// `mcode-servidor --servir-imagen <id> --puerto <p>`: el servicio de un modelo de imagen, que sale
/// del catálogo de imagen y no del de chat. Como el arranque normal de un modelo, solo si cabe sin
/// apagar a nadie (o deriva).
pub(super) fn imagen(
    argumentos: &[String],
    rutas: &RutasBrida,
    instancia: &Instancia<'_>,
    ayuda: &str,
) -> Option<ExitCode> {
    let home = crate::casa::home()?;
    let carpeta = instancia.carpeta;
    importar::ajustes_validos(rutas, instancia.nombre)?;
    let catalogo = importar::catalogo_del_servidor(rutas, &home)?;
    let _ = std::fs::create_dir_all(carpeta);
    let Some(i) = argumentos.iter().position(|a| a == "--puerto") else {
        aviso("mcode-servidor: --servir-imagen necesita --puerto");
        let _ = writeln!(std::io::stdout().lock(), "{ayuda}");
        return Some(ExitCode::from(2));
    };
    let posicion = argumentos.iter().position(|a| a == "--servir-imagen")?;
    let ident = argumentos.get(posicion + 1)?;
    let simulado::Entero::Valor(puerto) = simulado::int_py(argumentos.get(i + 1)?) else {
        return None;
    };
    let Some(mut spec) = spec_de_imagen(rutas, ident).ok()? else {
        aviso(&format!("«{ident}» no está en el catálogo de imagen"));
        return Some(ExitCode::from(2));
    };
    // `setdefault`: solo si faltan; un `null` se queda.
    for clave in ["contexto", "kv_kib_por_token"] {
        spec.entry(clave).or_insert(Value::from(0));
    }
    let puerto = u16::try_from(puerto).ok()?;
    let motor = Motor::de(&spec)?;
    if importar::hay_ajustes(rutas, instancia.nombre) {
        return None;
    }
    let mundo = Mundo {
        rutas,
        home: &home,
        catalogo: &catalogo,
        instancia: instancia.nombre,
    };
    liberar_y_encender(
        &mundo,
        instancia,
        (ident, &spec),
        (motor, puerto),
        "sirviendo la imagen",
    )
}

/// `_liberar_para` y el arranque. La orden y el perfil de hardware se preparan antes de evaluar
/// memoria, como en Python; motores cuya preparación no se resuelve aquí declinan antes de
/// escribir.
fn liberar_y_encender(
    mundo: &Mundo<'_>,
    instancia: &Instancia<'_>,
    (ident, spec): (&str, &Spec),
    (motor, puerto): (Motor, u16),
    que: &str,
) -> Option<ExitCode> {
    if !motor.prepara_sin_efectos() {
        return None;
    }
    let ttl = importar::gracia(mundo.rutas, instancia.nombre)?.ttl;
    let mut lanzamiento = Lanzamiento::preparar(mundo, ident, spec, (motor, puerto))?;
    let ajustado = lanzamiento.reservar().ok()?;
    if let Some(aplicados) = lanzamiento.ajustes() {
        super::ajustes::anotar_preparacion(
            mundo.rutas,
            mundo.home,
            instancia.nombre,
            ident,
            &ttl,
            aplicados,
        );
    }
    lanzamiento.avisar();
    json_py::str_py(Some(spec.get("motor").unwrap_or(&Value::Null)))?;
    lanzamiento.guardar_hardware();
    let rechazo = |asiento: &Asiento<'_>, motivo: &str, falta: Falta| {
        asiento.publicar_espera(motivo, falta);
        // Ni no poder medir la memoria ni que otro esté respondiendo dicen nada de su configuración.
        if motivo != liberar::SIN_MEDIDA && falta == Falta::Sitio {
            asiento.anotar_corte(Corte::CargaRechazada);
        }
        aviso(motivo);
        Some(ExitCode::from(75))
    };
    let decision = liberar::evaluar(mundo, (ident, spec), lanzamiento.asiento()).ok()?;
    if let Some(motivo) = ajustado {
        mundo.log(&motivo);
    }
    match decision {
        Decision::Libre => {}
        Decision::NoCabe(motivo) => return rechazo(lanzamiento.asiento(), &motivo, Falta::Sitio),
        Decision::Hacer(sitio) => {
            let registro = Registro {
                instancia: instancia.nombre,
                archivo: instancia.carpeta.join(format!("{}.log", instancia.base)),
                rutas: mundo.rutas,
            };
            let asiento = lanzamiento.asiento();
            // Lo pidió un gestor, que ya gastó parte del plazo, o la persona.
            let mut queda = convivencia::queda_para(mundo.rutas, ident, OCIOSO_PARA_CAMBIAR);
            let programas: Vec<Hermana> = super::INSTANCIAS
                .iter()
                .filter_map(|(nombre, _, _)| {
                    let (puerto, backend) = puertos_gestores::de(mundo.home, nombre)?;
                    Some(Hermana {
                        nombre: (*nombre).to_owned(),
                        puerto,
                        backend,
                    })
                })
                .collect();
            let cuenta = Cuenta {
                espera: &mut |sin, libera| asiento.espera_si_se_van((sin, libera)),
                saliente: 0.0,
                queda: &mut queda,
                programas: &programas,
                propias: None,
            };
            match sitio.hacer(&registro, cuenta) {
                Liberado::Listo => {}
                Liberado::NoCabe(motivo) => {
                    return rechazo(lanzamiento.asiento(), &motivo, Falta::Sitio);
                }
                Liberado::Ocupado(motivo) => {
                    return rechazo(lanzamiento.asiento(), &motivo, Falta::OtroResponde);
                }
                Liberado::Fallo(motivo) => {
                    aviso(&format!("mcode-servidor: {motivo}"));
                    return Some(ExitCode::FAILURE);
                }
            }
        }
    }
    if lanzamiento.repasar()
        && let Some(motivo) = lanzamiento.asiento().espera()
    {
        return rechazo(lanzamiento.asiento(), &motivo, Falta::Sitio);
    }
    encender((ident, spec), puerto, que, lanzamiento)
}

/// La spec de `ident` en el catálogo de imagen.
/// `Ok(None)` si no está o el catálogo no se puede leer; `Err` deriva donde el original lanzaría.
fn spec_de_imagen(rutas: &RutasBrida, ident: &str) -> Result<Option<Spec>, Deriva> {
    let Some(datos) = brida_nucleo::util::leer_json(&prever::catalogo_imagen(rutas)) else {
        return Ok(None);
    };
    let Value::Object(datos) = datos else {
        return Err(Deriva);
    };
    let modelos = match datos.get("modelos").filter(|m| json_py::verdadero(Some(m))) {
        None => return Ok(None),
        Some(Value::Object(m)) => m,
        Some(_) => return Err(Deriva),
    };
    match modelos.get(ident).filter(|e| json_py::verdadero(Some(e))) {
        None => Ok(None),
        Some(Value::Object(spec)) => Ok(Some(spec.clone())),
        Some(_) => Err(Deriva),
    }
}

/// La línea `[fecha] <que> <id> con <motor> en :<puerto>`
/// y `exec_backend`.
fn encender(
    (ident, spec): (&str, &Spec),
    puerto: u16,
    que: &str,
    lanzar: Lanzamiento<'_>,
) -> Option<ExitCode> {
    let etiqueta = json_py::str_py(Some(spec.get("motor").unwrap_or(&Value::Null)))?;
    let hora = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    let _ = writeln!(
        std::io::stdout().lock(),
        "[{hora}] {que} {ident} con {etiqueta} en :{puerto}"
    );
    let _ = std::io::stdout().flush();
    lanzar.exec()
}

/// `opcion(f)` de `main`: el valor que sigue a `f`, si está y no es vacío (Python lo trata como
/// ausente). `Err` deriva: `f` es el último argumento y el original lanzaría.
fn opcion<'a>(argumentos: &'a [String], bandera: &str) -> Result<Option<&'a String>, Deriva> {
    let Some(i) = argumentos.iter().position(|a| a == bandera) else {
        return Ok(None);
    };
    let valor = argumentos.get(i + 1).ok_or(Deriva)?;
    Ok(Some(valor).filter(|v| !v.is_empty()))
}

/// `spec_con_motor(spec, motor)`: la spec con otro de sus motores. `Ok(Err(texto))` es el
/// `SystemExit` del original cuando el modelo no tiene ese motor; `Err` deriva.
fn con_motor(spec: &Spec, motor: &str) -> Result<Result<Spec, String>, Deriva> {
    let motores = match spec.get("motores").filter(|m| json_py::verdadero(Some(m))) {
        None => &Map::new(),
        Some(Value::Object(m)) => m,
        Some(_) => return Err(Deriva),
    };
    let Some(pedido) = motores.get(motor) else {
        let mut nombres: Vec<&str> = motores.keys().map(String::as_str).collect();
        nombres.sort_unstable();
        let lista = if nombres.is_empty() {
            "uno solo".to_owned()
        } else {
            nombres.join(", ")
        };
        return Ok(Err(format!("no tiene el motor «{motor}» (tiene: {lista})")));
    };
    let Value::Object(pedido) = pedido else {
        return Err(Deriva);
    };
    let elegido = match spec.get("motor_elegido") {
        None | Some(Value::Null) => None,
        Some(Value::String(e)) => motores.get(e),
        Some(_) => return Err(Deriva),
    };
    let elegido = match elegido.filter(|e| json_py::verdadero(Some(e))) {
        None => &Map::new(),
        Some(Value::Object(e)) => e,
        Some(_) => return Err(Deriva),
    };
    let mut resultado: Spec = spec
        .iter()
        .filter(|(k, _)| !elegido.contains_key(*k) || pedido.contains_key(*k))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    for (k, v) in pedido {
        resultado.insert(k.clone(), v.clone());
    }
    Ok(Ok(resultado))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn spec(valor: &Value) -> Spec {
        valor.as_object().cloned().unwrap_or_default()
    }

    #[test]
    fn con_motor_cambia_los_campos_del_motor_elegido() {
        let s = spec(
            &json!({"motor": "llamacpp", "motor_elegido": "llamacpp", "pesos": "/p",
            "contexto": 4096, "motores": {"llamacpp": {"motor": "llamacpp", "pesos": "/p"},
            "mtplx": {"motor": "mtplx", "ruta": "/r"}}}),
        );
        let r = con_motor(&s, "mtplx")
            .ok()
            .and_then(Result::ok)
            .unwrap_or_default();
        assert_eq!(r.get("motor"), Some(&json!("mtplx")));
        assert_eq!(r.get("ruta"), Some(&json!("/r")));
        assert!(!r.contains_key("pesos"));
        assert_eq!(r.get("contexto"), Some(&json!(4096)));
    }

    #[test]
    fn con_motor_sin_ese_motor_es_el_system_exit_del_original() {
        let s = spec(&json!({"motores": {"b": {}, "a": {}}}));
        assert_eq!(
            con_motor(&s, "x").ok().and_then(Result::err).as_deref(),
            Some("no tiene el motor «x» (tiene: a, b)")
        );
        assert_eq!(
            con_motor(&spec(&json!({})), "x")
                .ok()
                .and_then(Result::err)
                .as_deref(),
            Some("no tiene el motor «x» (tiene: uno solo)")
        );
    }
}
