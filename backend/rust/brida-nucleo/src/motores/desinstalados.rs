//! Los motores que la persona ha desinstalado (`gestor_modelos/motores_desinstalados.py`).
//!
//! Mientras un motor esté aquí nada automático lo vuelve a instalar. [`super::registro`] lo publica
//! en su entrada como `desinstalado`, que es donde lo mira el resto. Con el archivo ilegible no se
//! sabe qué desinstaló, así que lo automático no instala ningún motor que falte.

use std::io::ErrorKind;
use std::path::Path;

use serde_json::{Map, Value};

use super::ErrorMotor;
use crate::json_py::verdadero;
use crate::{RutasBrida, idioma, posix};

/// Nombre del archivo de motores desinstalados.
pub const ARCHIVO_DESINSTALADOS: &str = "motores-desinstalados.json";
/// Lo pone quien lanza un actualizador porque la persona ha pedido instalar ese motor.
const VARIABLE_PEDIDO: &str = "BRIDA_MOTOR_PEDIDO";
/// La clave que lleva en el registro un motor desinstalado.
pub const CLAVE: &str = "desinstalado";
/// Los motores que instala su propio actualizador (`instalar_motor.MANTENEDORES`).
pub const CON_MANTENEDOR: [&str; 7] = [
    "llamacpp",
    "mlx-serve",
    "qwegn",
    "megakernel",
    "nanoattention",
    "magnitude",
    "splash",
];

/// Las entradas, o `None` si hay archivo y no se puede leer.
fn documento(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    match std::fs::read(rutas.estado(ARCHIVO_DESINSTALADOS)) {
        Ok(contenido) => match serde_json::from_slice(&contenido) {
            Ok(Value::Object(datos)) => Some(datos),
            _ => None,
        },
        Err(error) if error.kind() == ErrorKind::NotFound => Some(Map::new()),
        Err(_) => None,
    }
}

/// `ilegible()`.
pub fn ilegible(rutas: &RutasBrida) -> bool {
    documento(rutas).is_none()
}

/// `todos()`: la entrada de cada motor desinstalado.
pub fn todos(rutas: &RutasBrida) -> Map<String, Value> {
    let mut datos = documento(rutas).unwrap_or_default();
    datos.retain(|_, fila| fila.is_object());
    datos
}

/// Anota en el registro los que la persona desinstaló y les quita su `binario_legado`: una copia que
/// quede fuera de Brida no los da por instalados.
pub(super) fn anotar_en(rutas: &RutasBrida, registro: &mut Map<String, Value>) {
    for (ident, fila) in todos(rutas) {
        if let Some(Value::Object(m)) = registro.get_mut(&ident) {
            m.shift_remove("binario_legado");
            m.insert(CLAVE.to_owned(), fila);
        }
    }
}

/// ¿Lleva la entrada del registro la marca de desinstalado?
pub fn quitado(m: &Map<String, Value>) -> bool {
    verdadero(m.get(CLAVE))
}

/// `exigir_no_desinstalado(ident, m)`: lo automático no instala lo que la persona quitó ni, con su
/// lista ilegible, lo que podría haber quitado.
///
/// # Errors
///
/// `SinMotor` con lo que tiene que hacer la persona.
pub fn exigir_no_desinstalado(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<(), ErrorMotor> {
    let m = reg.get(ident).and_then(Value::as_object);
    if m.is_some_and(quitado) || (ilegible(rutas) && !super::instalado(rutas, reg, ident)) {
        let nombre = m
            .and_then(|m| m.get("nombre"))
            .and_then(Value::as_str)
            .filter(|n| !n.is_empty())
            .unwrap_or(ident);
        return Err(ErrorMotor::sin_motor(texto(
            rutas,
            "motor_desinstalado",
            nombre,
        )));
    }
    Ok(())
}

/// `pedido(ident)`: este proceso se lanzó porque la persona pidió instalar el motor.
pub fn pedido(rutas: &RutasBrida, ident: &str) -> bool {
    rutas.entorno().var(VARIABLE_PEDIDO) == Some(ident)
}

/// `frenado(ident, nombre)`: por qué un actualizador no debe instalar `ident`, si no debe.
pub fn frenado(rutas: &RutasBrida, ident: &str, nombre: &str) -> Option<String> {
    (!pedido(rutas, ident) && todos(rutas).contains_key(ident))
        .then(|| texto(rutas, "motor_desinstalado_no_vuelve", nombre))
}

/// `motivo_de_modelo(spec)`: por qué un modelo no puede arrancar si su motor está desinstalado;
/// `None` si puede, porque aún no se ha borrado o porque tiene un respaldo.
pub fn motivo_de_modelo(rutas: &RutasBrida, spec: &Map<String, Value>) -> Option<String> {
    let motor = spec
        .get("motor")
        .and_then(Value::as_str)
        .filter(|m| !m.is_empty())
        .unwrap_or("llamacpp");
    if !todos(rutas).contains_key(motor) {
        return None;
    }
    let hay_binario = |campos: &Map<String, Value>| {
        campos
            .get("binario")
            .and_then(Value::as_str)
            .filter(|b| !b.is_empty())
            .is_some_and(|b| posix::es_archivo(&rutas.entorno().expandir(b)))
    };
    let respaldo = spec.get("respaldo").and_then(Value::as_object);
    if hay_binario(spec) || respaldo.is_some_and(hay_binario) {
        return None;
    }
    let registro = super::registro(rutas).unwrap_or_default();
    let nombre = registro
        .get(motor)
        .and_then(|m| m.get("nombre"))
        .and_then(Value::as_str)
        .filter(|n| !n.is_empty())
        .unwrap_or(motor);
    Some(texto(rutas, "motor_desinstalado_modelo", nombre))
}

fn texto(rutas: &RutasBrida, clave: &str, nombre: &str) -> String {
    idioma::texto(
        clave,
        idioma::resolver(rutas.entorno()),
        &[("nombre", nombre)],
    )
}

/// `motivo_no_desinstalable(ident, m)`: por qué no se ofrece quitar un motor. Solo se quita lo que
/// Brida sabe volver a poner.
///
/// # Errors
///
/// Los de [`super::carpeta`] al buscar en qué motor vive el programa de un servicio.
pub fn motivo_no_desinstalable(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    m: &Map<String, Value>,
) -> Result<Option<String>, ErrorMotor> {
    let codigo = idioma::resolver(rutas.entorno());
    let dicho = |clave: &str| Ok(Some(idioma::texto(clave, codigo, &[])));
    let gestion = m.get("gestion").and_then(Value::as_str);
    if verdadero(m.get("requerido")) || verdadero(m.get("necesario")) {
        return dicho("motor_no_quitar_necesario");
    }
    if CON_MANTENEDOR.contains(&ident) {
        return Ok(None);
    }
    if gestion == Some("servicio") {
        return match dueno_del_programa(rutas, reg, ident, m)? {
            Some(motor) => Ok(Some(idioma::texto(
                "motor_no_quitar_comparte",
                codigo,
                &[("motor", &motor)],
            ))),
            None => dicho("motor_no_quitar_externo"),
        };
    }
    if verdadero(m.get("retirado")) {
        return dicho("motor_no_quitar_retirado");
    }
    let tipo = m
        .get("origen")
        .and_then(|o| o.get("tipo"))
        .and_then(Value::as_str);
    if gestion == Some("registro")
        && tipo.is_some_and(|t| super::versiones::TIPOS_ORIGEN.contains(&t))
    {
        return Ok(None);
    }
    dicho("motor_no_quitar_propio")
}

/// `_dueno_del_programa(ident, m)`: el motor en cuya carpeta vive el programa de este.
fn dueno_del_programa(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    m: &Map<String, Value>,
) -> Result<Option<String>, ErrorMotor> {
    let binario = m.get("binario").and_then(Value::as_str).unwrap_or_default();
    let binario = super::ruta_registro(rutas, binario);
    for (otro, valor) in reg {
        let Some(suyo) = valor.as_object() else {
            continue;
        };
        if otro != ident
            && suyo.get("gestion").and_then(Value::as_str) == Some("registro")
            && binario.starts_with(&format!("{}/", super::carpeta(rutas, reg, otro)?))
        {
            let nombre = suyo
                .get("nombre")
                .and_then(Value::as_str)
                .filter(|n| !n.is_empty());
            return Ok(Some(nombre.unwrap_or(otro).to_owned()));
        }
    }
    Ok(None)
}

/// ¿Existe en disco la carpeta o el archivo con los pesos de esa entrada del catálogo?
pub fn con_pesos(rutas: &RutasBrida, entrada: &Map<String, Value>) -> bool {
    ["pesos", "ruta"]
        .iter()
        .filter_map(|clave| entrada.get(*clave).and_then(Value::as_str))
        .find(|ruta| !ruta.is_empty())
        .is_some_and(|ruta| Path::new(&rutas.entorno().expandir(ruta)).exists())
}

#[cfg(test)]
mod tests {
    use serde_json::{Map, Value, json};

    use super::{
        ARCHIVO_DESINSTALADOS, anotar_en, exigir_no_desinstalado, frenado, ilegible,
        motivo_de_modelo, motivo_no_desinstalable, quitado,
    };
    use crate::RutasBrida;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn escribir(rutas: &RutasBrida, contenido: &str) {
        let ruta = rutas.estado(ARCHIVO_DESINSTALADOS);
        let carpeta = std::path::Path::new(&ruta)
            .parent()
            .expect("carpeta del estado");
        std::fs::create_dir_all(carpeta).expect("crear el estado");
        std::fs::write(&ruta, contenido).expect("escribir los desinstalados");
    }

    fn registro() -> Map<String, Value> {
        let Value::Object(reg) = json!({
            "uno": {"nombre": "Uno", "gestion": "registro", "binario": "bin/uno",
                    "binario_legado": "/no/existe/uno", "origen": {"tipo": "github-release"}},
            "dos": {"nombre": "Dos", "gestion": "registro", "binario": "bin/dos",
                    "origen": {"tipo": "github-release"}},
            "fijo": {"gestion": "registro", "requerido": true, "origen": {"tipo": "github-release"}},
            "ajeno": {"gestion": "servicio", "binario": "/no/existe/ajeno"},
        }) else {
            unreachable!("el registro es un objeto")
        };
        reg
    }

    #[test]
    fn el_registro_lleva_la_marca_y_pierde_la_copia_de_fuera() {
        let tmp = TempDir::nuevo("desinstalados");
        let rutas = rutas_prueba(&tmp.ruta);
        escribir(&rutas, r#"{"uno": {"estado": "desinstalado"}, "raro": 3}"#);
        let mut reg = registro();
        anotar_en(&rutas, &mut reg);
        let uno = reg["uno"].as_object().expect("uno");
        assert!(quitado(uno) && !uno.contains_key("binario_legado"));
        assert!(!quitado(reg["dos"].as_object().expect("dos")));
        assert!(exigir_no_desinstalado(&rutas, &reg, "uno").is_err());
        assert!(exigir_no_desinstalado(&rutas, &reg, "dos").is_ok());
        assert!(frenado(&rutas, "uno", "Uno").is_some_and(|m| m.contains("Uno")));
        assert!(frenado(&rutas, "dos", "Dos").is_none());
    }

    #[test]
    fn con_la_lista_ilegible_no_se_instala_lo_que_falta() {
        let tmp = TempDir::nuevo("desinstalados-ilegible");
        let rutas = rutas_prueba(&tmp.ruta);
        assert!(!ilegible(&rutas), "sin archivo no hay nada desinstalado");
        escribir(&rutas, "{");
        assert!(ilegible(&rutas));
        assert!(exigir_no_desinstalado(&rutas, &registro(), "dos").is_err());
    }

    #[test]
    fn un_modelo_sin_motor_dice_cual_instalar_y_uno_con_programa_arranca() {
        let tmp = TempDir::nuevo("desinstalados-modelo");
        let rutas = rutas_prueba(&tmp.ruta);
        escribir(&rutas, r#"{"uno": {"estado": "desinstalado"}}"#);
        let spec = |valor: Value| valor.as_object().cloned().expect("modelo");
        assert!(motivo_de_modelo(&rutas, &spec(json!({"motor": "uno"}))).is_some());
        assert!(motivo_de_modelo(&rutas, &spec(json!({"motor": "dos"}))).is_none());
        let programa = tmp.ruta.join("programa");
        std::fs::write(&programa, "").expect("escribir el programa");
        let con_respaldo = json!({"motor": "uno", "respaldo": {"binario": programa}});
        assert!(motivo_de_modelo(&rutas, &spec(con_respaldo)).is_none());
    }

    #[test]
    fn solo_se_quita_lo_que_brida_sabe_volver_a_poner() {
        let tmp = TempDir::nuevo("desinstalados-ofrecer");
        let rutas = rutas_prueba(&tmp.ruta);
        let reg = registro();
        let motivo = |ident: &str| {
            let m = reg[ident].as_object().expect("motor");
            motivo_no_desinstalable(&rutas, &reg, ident, m).expect("sin errores")
        };
        assert_eq!(motivo("uno"), None);
        assert!(motivo("fijo").is_some());
        assert!(motivo("ajeno").is_some());
    }
}
