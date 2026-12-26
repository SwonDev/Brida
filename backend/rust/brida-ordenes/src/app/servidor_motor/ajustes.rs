//! `ajustes_motores.py` en lo que leen las órdenes de `servidor-motor`: el estado duradero
//! `ajustes-motores.json` bajo su cerrojo, las versiones del motor de prueba, los límites, la
//! validación de los ajustes guardados y el autoarranque.
//!
//! Aquí solo se lee; lo que escriben `ajustes-guardar` y `auto-guardar` está en
//! [`mod@super::guardar`]. Conmutar sigue en el original.

use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Cerrojo, RutasBrida, json_py};
use serde_json::{Map, Value};

use super::puerto::espacio_ascii;
use crate::servidor::es_modo_mtplx;

type Campos = Map<String, Value>;

/// `ruta_estado()`: `rutas.estado("ajustes-motores.json")`.
pub(super) const ARCHIVO: &str = "ajustes-motores.json";
/// `CONTEXTO_MIN` y `CONTEXTO_MAX_PREDETERMINADO`.
const CONTEXTO_MIN: i64 = 1024;
const CONTEXTO_MAX: i64 = 262_144;
/// `PARALELISMO_MAX`, `TTL_MIN_S` y `TTL_MAX_S`.
const PARALELISMO_MAX: i64 = 8;
const TTL_MIN_S: i64 = 30;
const TTL_MAX_S: i64 = 86_400;
/// `PREDETERMINADOS` de contexto, paralelismo y TTL.
const CONTEXTO_DEFECTO: i64 = 0;
const PARALELISMO_DEFECTO: i64 = 1;
const TTL_DEFECTO: i64 = 300;
/// La versión del motor de prueba cuando `GESTOR_SIMULADO_VERSIONES` no da ninguna válida.
const VERSION_DEFECTO: &str = "1.0.0";
/// El mensaje de `EstadoAjustesInvalido` con un archivo que no se lee.
const DANADO: &str = "El archivo de ajustes de los motores está dañado o no se puede leer. Reinicia \
                      Brida y vuelve a guardar los límites; si el aviso sigue, borra \
                      «ajustes-motores.json» de la carpeta de estado.";
/// `PREDETERMINADOS["mtplx_s_mode"]`.
pub(super) const MTPLX_DEFECTO: &str = "off";
/// El mensaje de `_modo_mtplx` con un valor que no es un modo válido.
const MTPLX_INVALIDO: &str = "mtplx_s_mode no válido: elige Desactivado (off), Estándar (standard) o \
                              Extremo (extreme)";

/// Lo que sale mal al leer o validar los ajustes.
#[derive(Debug)]
pub(super) enum Problema {
    /// `EstadoAjustesInvalido`, con su mensaje: el archivo no se lee o no es un objeto.
    Estado(String),
    /// `AjustesInvalidos`, con su mensaje: un valor guardado no cumple el contrato.
    Invalidos(String),
    /// Lo que el original resuelve: un JSON que solo lee él, o un cerrojo que no se toma.
    Fallo(Fallo),
}

impl From<Fallo> for Problema {
    fn from(fallo: Fallo) -> Self {
        Self::Fallo(fallo)
    }
}

/// Lo que no es `AjustesInvalidos` ni un `EstadoAjustesInvalido` capturado: el
/// `EstadoAjustesInvalido` que nadie captura es una excepción del despachador.
impl From<Problema> for Fallo {
    fn from(problema: Problema) -> Self {
        match problema {
            Problema::Fallo(fallo) => fallo,
            Problema::Estado(_) | Problema::Invalidos(_) => Self::Excepcion,
        }
    }
}

/// `_entrada(leer(), instancia)`: lo guardado para una instancia, con lo que no es un objeto
/// tratado como vacío.
pub(super) struct Entrada {
    /// `version_activa` tal cual (`None` si falta).
    version_activa: Value,
    /// `ajustes`.
    ajustes: Campos,
    /// `auto`.
    auto: Campos,
}

/// `leer()` y `_entrada(datos, instancia)`: lee el estado bajo su cerrojo.
pub(super) fn entrada(rutas: &RutasBrida, instancia: &str) -> Result<Entrada, Problema> {
    let datos = leer(rutas)?;
    let guardada = datos
        .get("instancias")
        .and_then(Value::as_object)
        .and_then(|instancias| instancias.get(instancia))
        .and_then(Value::as_object);
    let objeto = |campo| {
        guardada
            .and_then(|e| e.get(campo))
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default()
    };
    Ok(Entrada {
        version_activa: guardada
            .and_then(|e| e.get("version_activa"))
            .cloned()
            .unwrap_or(Value::Null),
        ajustes: objeto("ajustes"),
        auto: objeto("auto"),
    })
}

/// `leer()`: el `_Cerrojo` de `<archivo>.lock` (que crea la carpeta y el cerrojo, como en el
/// original) y `_leer_sin_cerrojo()`.
fn leer(rutas: &RutasBrida) -> Result<Campos, Problema> {
    let ruta = rutas.estado(ARCHIVO);
    // Un cerrojo que no se puede tomar es una excepción que el original no captura con su texto.
    let _cerrojo =
        Cerrojo::tomar(Path::new(&format!("{ruta}.lock"))).map_err(|_| Fallo::Original)?;
    leer_sin_cerrojo(Path::new(&ruta))
}

/// `_leer_sin_cerrojo()`: el archivo que falta es un estado vacío; el que no se lee, no es JSON o
/// no es un objeto, `EstadoAjustesInvalido`.
fn leer_sin_cerrojo(ruta: &Path) -> Result<Campos, Problema> {
    Ok(leer_archivo(ruta)?.unwrap_or_default())
}

/// [`leer_sin_cerrojo`] distinguiendo el archivo que falta (`None`), que el original sustituye por
/// un estado vacío sin `motores`.
pub(super) fn leer_archivo(ruta: &Path) -> Result<Option<Campos>, Problema> {
    let bytes = match std::fs::read(ruta) {
        Ok(bytes) => bytes,
        // Solo `FileNotFoundError`: un `ENOTDIR` o un permiso negado son el archivo dañado.
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(Problema::Estado(DANADO.to_owned())),
    };
    let texto = std::str::from_utf8(&bytes).map_err(|_| Problema::Estado(DANADO.to_owned()))?;
    match json_py::cargar(texto)? {
        Some(Value::Object(datos)) => Ok(Some(datos)),
        Some(_) => Err(Problema::Estado(
            "el estado de ajustes no es un objeto".to_owned(),
        )),
        None => Err(Problema::Estado(DANADO.to_owned())),
    }
}

/// `versiones_simuladas()`: las de `GESTOR_SIMULADO_VERSIONES` separadas por comas que casan con
/// `_VERSION`, o `1.0.0`.
pub(super) fn versiones_simuladas() -> Result<Vec<String>, Fallo> {
    let crudo = match std::env::var("GESTOR_SIMULADO_VERSIONES") {
        Ok(valor) => valor,
        Err(std::env::VarError::NotPresent) => String::new(),
        Err(std::env::VarError::NotUnicode(_)) => return Err(Fallo::Original),
    };
    // `str.strip()` quita espacios Unicode que aquí no se distinguen igual: los lee el original.
    if !crudo.is_ascii() {
        return Err(Fallo::Original);
    }
    let validas: Vec<String> = crudo
        .split(',')
        .map(|v| v.trim_matches(espacio_ascii))
        .filter(|v| es_version(v))
        .map(str::to_owned)
        .collect();
    Ok(if validas.is_empty() {
        vec![VERSION_DEFECTO.to_owned()]
    } else {
        validas
    })
}

/// `_VERSION.fullmatch(v)`: `[A-Za-z0-9][A-Za-z0-9._+-]{0,63}`.
pub(super) fn es_version(texto: &str) -> bool {
    let mut letras = texto.bytes();
    letras.next().is_some_and(|b| b.is_ascii_alphanumeric())
        && texto.len() <= 64
        && letras.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'+' | b'-'))
}

/// `versiones(instancia, simulada=True, motor=None)`: las versiones del motor de prueba y la activa.
pub(super) fn versiones_simulada(rutas: &RutasBrida, instancia: &str) -> Result<Campos, Problema> {
    let guardada = entrada(rutas, instancia)?.version_activa;
    let disponibles = versiones_simuladas()?;
    let activa = match &guardada {
        Value::String(v) if disponibles.contains(v) => v.clone(),
        // INFALLIBLE: `versiones_simuladas` nunca devuelve una lista vacía.
        _ => disponibles.last().cloned().unwrap_or_default(),
    };
    let lista: Vec<Value> = disponibles
        .iter()
        .map(|v| {
            Value::Object(campos([
                ("id", Value::from(v.as_str())),
                ("etiqueta", Value::from(v.as_str())),
                ("activa", Value::from(*v == activa)),
                ("detalle", Value::from("Motor de prueba")),
            ]))
        })
        .collect();
    let conmutable = lista.len() > 1;
    Ok(campos([
        ("instancia", Value::from(instancia)),
        ("version_activa", Value::from(activa)),
        ("versiones", Value::Array(lista)),
        ("conmutable", Value::from(conmutable)),
    ]))
}

/// `limites(simulada=…, motor=None, puerto_actual=…)`: sin motor no hay registro que declare un
/// contexto propio.
#[derive(Clone, Copy)]
pub(super) struct Limites {
    /// `puerto_min` y `puerto_max`.
    puerto: (i64, i64),
    /// `puerto_editable`: solo el motor de prueba elige su puerto.
    editable: bool,
}

impl Limites {
    /// Los del motor de prueba: su puerto, dentro del bloque `[desde, hasta)` de la suite.
    pub(super) const fn simulada((desde, hasta): (i64, i64)) -> Self {
        Self {
            puerto: (desde, hasta - 1),
            editable: true,
        }
    }

    /// El diccionario de `limites()`.
    pub(super) fn campos(self) -> Campos {
        let motivo = if self.editable {
            Value::Null
        } else {
            Value::from(
                "Lo fija el servicio de este Mac: los harnesses y su LaunchAgent usan este puerto.",
            )
        };
        campos([
            ("contexto_min", Value::from(CONTEXTO_MIN)),
            ("contexto_max", Value::from(CONTEXTO_MAX)),
            ("contexto_fuente", Value::from("techo del gestor")),
            ("paralelismo_min", Value::from(1)),
            ("paralelismo_max", Value::from(PARALELISMO_MAX)),
            ("ttl_min_s", Value::from(TTL_MIN_S)),
            ("ttl_max_s", Value::from(TTL_MAX_S)),
            ("puerto_min", Value::from(self.puerto.0)),
            ("puerto_max", Value::from(self.puerto.1)),
            ("puerto_editable", Value::from(self.editable)),
            ("motivo_puerto", motivo),
        ])
    }
}

/// `ajustes_de(instancia, puerto_actual=…, limites_motor=…)`: lo guardado, completado con los
/// valores por defecto y validado.
pub(super) fn ajustes_de(
    rutas: &RutasBrida,
    instancia: &str,
    puerto_actual: i64,
    limites: Limites,
) -> Result<Campos, Problema> {
    let guardados = entrada(rutas, instancia)?.ajustes;
    let guardado = |campo: &str, defecto: Value| guardados.get(campo).cloned().unwrap_or(defecto);
    let puerto = if limites.editable {
        guardado("puerto", Value::from(puerto_actual))
    } else {
        Value::from(puerto_actual)
    };
    let completos = campos([
        (
            "contexto",
            guardado("contexto", Value::from(CONTEXTO_DEFECTO)),
        ),
        (
            "paralelismo",
            guardado("paralelismo", Value::from(PARALELISMO_DEFECTO)),
        ),
        ("ttl_s", guardado("ttl_s", Value::from(TTL_DEFECTO))),
        (
            "razonamiento_profundo",
            guardado("razonamiento_profundo", Value::Bool(false)),
        ),
        ("ssd_offload", guardado("ssd_offload", Value::Bool(false))),
        (
            "mtplx_s_mode",
            guardado("mtplx_s_mode", Value::from(MTPLX_DEFECTO)),
        ),
        ("puerto", puerto),
    ]);
    normalizar(&completos, limites, puerto_actual)
}

/// `normalizar(ajustes, limites_motor=…, puerto_actual=…)` de un diccionario con solo los campos
/// conocidos: valida en el orden del original y devuelve los siete campos.
pub(super) fn normalizar(
    ajustes: &Campos,
    limites: Limites,
    puerto_actual: i64,
) -> Result<Campos, Problema> {
    let o = |campo: &str, defecto: i64| ajustes.get(campo).cloned().unwrap_or(Value::from(defecto));
    let contexto = entero(&o("contexto", CONTEXTO_DEFECTO), "contexto")?;
    if contexto != 0 && !(i128::from(CONTEXTO_MIN)..=i128::from(CONTEXTO_MAX)).contains(&contexto) {
        return Err(invalido(&format!(
            "contexto: usa 0 (automático) o entre {} y {} tokens",
            miles(CONTEXTO_MIN),
            miles(CONTEXTO_MAX)
        )));
    }
    let paralelismo = entero(&o("paralelismo", PARALELISMO_DEFECTO), "paralelismo")?;
    if !(1..=i128::from(PARALELISMO_MAX)).contains(&paralelismo) {
        return Err(invalido(&format!(
            "paralelismo: entre 1 y {PARALELISMO_MAX}"
        )));
    }
    let ttl = entero(&o("ttl_s", TTL_DEFECTO), "ttl_s")?;
    if !(i128::from(TTL_MIN_S)..=i128::from(TTL_MAX_S)).contains(&ttl) {
        return Err(invalido(&format!(
            "TTL: entre {TTL_MIN_S} s y {TTL_MAX_S} s (más de un día no aporta nada)"
        )));
    }
    let (minimo, maximo) = limites.puerto;
    let puerto = if limites.editable {
        let puerto = entero(&o("puerto", puerto_actual), "puerto")?;
        if !(i128::from(minimo)..=i128::from(maximo)).contains(&puerto) {
            return Err(invalido(&format!(
                "puerto: entre {minimo} y {maximo} para el motor de prueba"
            )));
        }
        puerto
    } else {
        // `isinstance(pedido, int)` acepta los booleanos: `True` vale 1.
        let pedido = match ajustes.get("puerto") {
            Some(Value::Bool(b)) => Some(i128::from(*b)),
            Some(Value::Number(n)) => entero_json(n),
            _ => None,
        };
        if pedido.is_some_and(|p| p != i128::from(puerto_actual)) {
            return Err(invalido(
                "puerto: lo fija el servicio de este Mac y no se puede cambiar desde esta ficha",
            ));
        }
        i128::from(puerto_actual)
    };
    let razonamiento = booleano(
        ajustes.get("razonamiento_profundo"),
        "razonamiento profundo",
    )?;
    let ssd = booleano(ajustes.get("ssd_offload"), "descarga por SSD")?;
    let s_mode = modo_mtplx(ajustes.get("mtplx_s_mode"))?;
    // Todo lo validado cabe en 64 bits: está dentro de sus límites.
    let numero = |n: i128| Value::from(i64::try_from(n).unwrap_or_default());
    Ok(campos([
        ("contexto", numero(contexto)),
        ("paralelismo", numero(paralelismo)),
        ("puerto", numero(puerto)),
        ("ttl_s", numero(ttl)),
        ("razonamiento_profundo", Value::Bool(razonamiento)),
        ("ssd_offload", Value::Bool(ssd)),
        ("mtplx_s_mode", Value::String(s_mode)),
    ]))
}

/// `_modo_mtplx(valor)`: un modo de `_MODOS_MTPLX`; si falta, `off`.
fn modo_mtplx(valor: Option<&Value>) -> Result<String, Problema> {
    match valor {
        None => Ok(MTPLX_DEFECTO.to_owned()),
        Some(Value::String(modo)) if es_modo_mtplx(modo) => Ok(modo.clone()),
        Some(_) => Err(invalido(MTPLX_INVALIDO)),
    }
}

/// `_entero(valor, nombre)`: un entero de JSON que no es un booleano.
fn entero(valor: &Value, nombre: &str) -> Result<i128, Problema> {
    match valor {
        Value::Number(n) => entero_json(n),
        _ => None,
    }
    .ok_or_else(|| invalido(&format!("{nombre}: escribe un número entero")))
}

/// El entero de un número JSON (`None` si es un flotante).
fn entero_json(numero: &serde_json::Number) -> Option<i128> {
    numero
        .as_i64()
        .map(i128::from)
        .or_else(|| numero.as_u64().map(i128::from))
}

/// `_booleano(valor, nombre)`; lo que falta vale `False`.
fn booleano(valor: Option<&Value>, nombre: &str) -> Result<bool, Problema> {
    match valor {
        None => Ok(false),
        Some(Value::Bool(b)) => Ok(*b),
        Some(_) => Err(invalido(&format!("{nombre}: activado o desactivado"))),
    }
}

/// `f"{n:,}".replace(",", ".")`.
fn miles(numero: i64) -> String {
    let cifras = numero.unsigned_abs().to_string();
    let mut grupos: Vec<&str> = Vec::new();
    let mut fin = cifras.len();
    while fin > 3 {
        grupos.push(&cifras[fin - 3..fin]);
        fin -= 3;
    }
    grupos.push(&cifras[..fin]);
    grupos.reverse();
    let signo = if numero < 0 { "-" } else { "" };
    format!("{signo}{}", grupos.join("."))
}

pub(super) fn invalido(mensaje: &str) -> Problema {
    Problema::Invalidos(mensaje.to_owned())
}

/// `auto_de(instancia, simulada=True, …)`: el autoarranque del motor de prueba, que también decide
/// su reinicio.
pub(super) fn auto_simulada(rutas: &RutasBrida, instancia: &str) -> Result<Campos, Problema> {
    let arranque = json_py::verdadero(entrada(rutas, instancia)?.auto.get("arranque"));
    Ok(campos([
        ("arranque", Value::from(arranque)),
        ("reinicio", Value::from(arranque)),
        ("origen_reinicio", Value::from("Brida")),
        ("reinicio_editable", Value::from(false)),
        (
            "motivo_reinicio",
            Value::from("Se relanza mientras el autoarranque esté activo."),
        ),
    ]))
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

    fn de(texto: &str) -> Campos {
        match serde_json::from_str::<Value>(texto) {
            Ok(Value::Object(m)) => m,
            _ => Campos::new(),
        }
    }

    fn mensaje(r: Result<Campos, Problema>) -> String {
        match r {
            Ok(m) => json_py::volcar(&Value::Object(m)),
            Err(Problema::Invalidos(m) | Problema::Estado(m)) => m,
            Err(Problema::Fallo(_)) => "fallo".to_owned(),
        }
    }

    #[test]
    fn los_miles_van_con_punto() {
        assert_eq!(miles(1024), "1.024");
        assert_eq!(miles(262_144), "262.144");
        assert_eq!(miles(999), "999");
        assert_eq!(miles(1_000_000), "1.000.000");
        assert_eq!(miles(0), "0");
    }

    #[test]
    fn la_version_casa_entera() {
        assert!(es_version("1.0.0"));
        assert!(es_version("v2+rc_1-b"));
        assert!(!es_version(""));
        assert!(!es_version(".1"));
        assert!(!es_version("1 0"));
        assert!(es_version(&"a".repeat(64)));
        assert!(!es_version(&"a".repeat(65)));
    }

    #[test]
    fn normalizar_valida_en_orden() {
        let limites = Limites::simulada((8890, 8900));
        let n = |t: &str| mensaje(normalizar(&de(t), limites, 8899));
        assert_eq!(
            n("{}"),
            r#"{"contexto": 0, "paralelismo": 1, "puerto": 8899, "ttl_s": 300, "razonamiento_profundo": false, "ssd_offload": false, "mtplx_s_mode": "off"}"#
        );
        assert_eq!(
            n(r#"{"contexto": 1023}"#),
            "contexto: usa 0 (automático) o entre 1.024 y 262.144 tokens"
        );
        assert_eq!(
            n(r#"{"contexto": true}"#),
            "contexto: escribe un número entero"
        );
        assert_eq!(
            n(r#"{"contexto": 2048.0}"#),
            "contexto: escribe un número entero"
        );
        assert_eq!(
            n(r#"{"contexto": 18446744073709551615}"#),
            "contexto: usa 0 (automático) o entre 1.024 y 262.144 tokens"
        );
        assert_eq!(
            n(r#"{"paralelismo": 9, "ttl_s": 1}"#),
            "paralelismo: entre 1 y 8"
        );
        assert_eq!(
            n(r#"{"ttl_s": 86401}"#),
            "TTL: entre 30 s y 86400 s (más de un día no aporta nada)"
        );
        assert_eq!(
            n(r#"{"puerto": 8900}"#),
            "puerto: entre 8890 y 8899 para el motor de prueba"
        );
        assert_eq!(
            n(r#"{"ssd_offload": 1, "razonamiento_profundo": 0}"#),
            "razonamiento profundo: activado o desactivado"
        );
        assert_eq!(
            n(r#"{"ssd_offload": null}"#),
            "descarga por SSD: activado o desactivado"
        );
        assert_eq!(
            n(r#"{"mtplx_s_mode": "standard"}"#),
            r#"{"contexto": 0, "paralelismo": 1, "puerto": 8899, "ttl_s": 300, "razonamiento_profundo": false, "ssd_offload": false, "mtplx_s_mode": "standard"}"#
        );
        assert_eq!(
            n(r#"{"mtplx_s_mode": "extreme"}"#),
            r#"{"contexto": 0, "paralelismo": 1, "puerto": 8899, "ttl_s": 300, "razonamiento_profundo": false, "ssd_offload": false, "mtplx_s_mode": "extreme"}"#
        );
        for valor in [
            r#""alto""#,
            r#""Standard""#,
            r#""""#,
            "1",
            "true",
            "null",
            r#"["standard"]"#,
            r#"{"modo": "standard"}"#,
        ] {
            assert_eq!(
                n(&format!(r#"{{"mtplx_s_mode": {valor}}}"#)),
                "mtplx_s_mode no válido: elige Desactivado (off), Estándar (standard) o Extremo (extreme)",
                "{valor}"
            );
        }
        // El orden de comprobación: lo que va antes que `mtplx_s_mode` manda, y lo que va después no.
        assert_eq!(
            n(r#"{"mtplx_s_mode": "alto", "ssd_offload": 1}"#),
            "descarga por SSD: activado o desactivado"
        );
        assert_eq!(
            n(r#"{"mtplx_s_mode": "alto", "ttl_s": 5}"#),
            "TTL: entre 30 s y 86400 s (más de un día no aporta nada)"
        );
        assert_eq!(
            n(r#"{"mtplx_s_mode": "alto", "ttl_s": 30}"#),
            "mtplx_s_mode no válido: elige Desactivado (off), Estándar (standard) o Extremo (extreme)"
        );
    }

    #[test]
    fn el_puerto_fijo_admite_el_actual_y_los_booleanos_cuentan() {
        let limites = Limites {
            puerto: (1, 1),
            editable: false,
        };
        let n = |t: &str| mensaje(normalizar(&de(t), limites, 1));
        assert!(n(r#"{"puerto": 1}"#).starts_with('{'));
        assert!(n(r#"{"puerto": true}"#).starts_with('{'));
        assert!(n(r#"{"puerto": "9"}"#).starts_with('{'));
        assert_eq!(
            n(r#"{"puerto": false}"#),
            "puerto: lo fija el servicio de este Mac y no se puede cambiar desde esta ficha"
        );
    }
}
