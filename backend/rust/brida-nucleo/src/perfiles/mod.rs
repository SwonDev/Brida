//! Perfil de inferencia por modelo, presets y validación de rangos por motor
//! (`gestor_modelos/perfiles.py`). Los perfiles son datos locales, sin prompts ni respuestas; el
//! archivo se escribe de forma atómica con permisos 0600 en el estado (`rutas.estado`).
//!
//! Un perfil guardado nunca confía en lo que viene de la interfaz: [`validar`] comprueba claves
//! conocidas, tipos, rangos del motor, longitud de texto y coherencia entre contexto y máximo de
//! tokens. Los valores conservan el tipo de Python (entero o flotante) para que el JSON sea el mismo.

mod archivo;
mod numeros;
mod tablas;

use serde_json::{Map, Value};

pub use archivo::{activar, guardar, leer, leer_documento, restablecer};
use numeros::{Numero, comparar, numero, texto_py};
use tablas::{CAMPOS, Cota, NUMERICOS, Rangos, cambios_preset, defectos_familia, rangos};
pub use tablas::{familia, limites, presets};

use crate::estado::Fallo;
use crate::json_py::verdadero;

/// Versión del contrato del archivo y de las respuestas.
pub const VERSION: i64 = 1;
/// Tope de perfiles guardados: un catálogo local tiene decenas de modelos.
pub const MAX_PERFILES: usize = 200;
/// Orígenes de plantilla admitidos.
const ORIGENES_PLANTILLA: [&str; 4] = ["motor", "tokenizer", "gguf", "usuario"];

/// Un error de validación con el campo que lo causa (`_error` del original).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    /// Código estable (`tipo`, `rango`, `forma`…).
    pub codigo: &'static str,
    /// El campo del perfil o de la entrada.
    pub campo: String,
    /// Mensaje para la persona.
    pub mensaje: String,
}

impl Error {
    fn nuevo(codigo: &'static str, campo: &str, mensaje: String) -> Self {
        Self {
            codigo,
            campo: campo.to_owned(),
            mensaje,
        }
    }

    /// `{"codigo", "campo", "mensaje"}`, el orden de `_error`.
    #[must_use]
    pub fn a_json(&self) -> Value {
        let mut m = Map::new();
        m.insert("codigo".to_owned(), Value::from(self.codigo));
        m.insert("campo".to_owned(), Value::from(self.campo.clone()));
        m.insert("mensaje".to_owned(), Value::from(self.mensaje.clone()));
        Value::Object(m)
    }
}

/// Lo que da una validación: el perfil normalizado o su error; [`Fallo`] si el original lanzaría.
pub type Validacion = Result<Result<Map<String, Value>, Error>, Fallo>;

/// `defectos(spec, motor)`: los valores recomendados por motor, con el contexto medido si el
/// catálogo lo publica. `motor` es el valor que recibe el original (`None` cuenta como ausente).
///
/// # Errors
///
/// [`Fallo::Excepcion`] si el motor no puede ser clave de un diccionario (una lista u objeto).
pub fn defectos(
    spec: &Map<String, Value>,
    motor: Option<&Value>,
) -> Result<Map<String, Value>, Fallo> {
    let motor = [motor, spec.get("motor")]
        .into_iter()
        .flatten()
        .find(|v| verdadero(Some(v)))
        .cloned()
        .unwrap_or_else(|| Value::from("omlx"));
    let fam = familia(Some(&motor))?;
    let lim = rangos(fam);
    let medido = spec.get("contexto_medido").and_then(entero_positivo);
    let contexto = medido
        .or_else(|| spec.get("contexto").and_then(entero_positivo))
        .unwrap_or(32_768);
    let (min_ctx, max_ctx) = lim.entero("contexto");
    let contexto = contexto.min(max_ctx).max(min_ctx);
    let (_, max_tok) = lim.entero("max_tokens");
    let max_tokens = max_tok.min((contexto / 2).max(1)).clamp(1, 4096);
    let mut valores = defectos_familia(fam);
    // Lo que publica su autor manda: es con lo que arranca el motor, así que la pantalla, el chat y
    // los programas coinciden.
    if let Value::Object(autor) = del_autor(spec) {
        valores.insert("repeticion".to_owned(), Value::from(1.0));
        valores.extend(autor);
    }
    valores.insert("contexto".to_owned(), Value::from(contexto));
    valores.insert("max_tokens".to_owned(), Value::from(max_tokens));
    valores.insert("sistema".to_owned(), Value::from(""));
    valores.insert("plantilla".to_owned(), Value::from(""));
    valores.insert("origen_plantilla".to_owned(), Value::from("motor"));
    valores.insert("origen".to_owned(), Value::from("recomendado"));
    let origen_contexto = if medido.is_some() {
        "medido"
    } else {
        "recomendado"
    };
    valores.insert("origen_contexto".to_owned(), Value::from(origen_contexto));
    valores.insert("motor".to_owned(), motor);
    valores.insert("contexto_modelo".to_owned(), Value::from(contexto));
    if !lim.admite_top_k {
        valores.insert("top_k".to_owned(), Value::from(0));
    }
    if !lim.admite_repeticion {
        valores.insert("repeticion".to_owned(), Value::from(1.0));
    }
    Ok(valores)
}

/// `isinstance(v, int) and v > 0` (un booleano cuenta como entero), acotado a `i64`.
fn entero_positivo(v: &Value) -> Option<i64> {
    match numero(v) {
        Some(Numero::Entero(n)) if n > 0 => Some(i64::try_from(n).unwrap_or(i64::MAX)),
        _ => None,
    }
}

/// `validar(perfil, motor, contexto_modelo)`: el perfil normalizado o el primer error.
///
/// # Errors
///
/// [`Fallo::Excepcion`] donde el original lanzaría (`TypeError` al comparar o al buscar en un
/// conjunto un valor que no admite `hash`).
pub fn validar(
    perfil: &Value,
    motor: Option<&Value>,
    contexto_modelo: Option<&Value>,
) -> Validacion {
    let Value::Object(perfil) = perfil else {
        return Ok(Err(Error::nuevo(
            "forma",
            "perfil",
            "El perfil no es un objeto.".to_owned(),
        )));
    };
    let mut desconocidos: Vec<&String> = perfil
        .keys()
        .filter(|k| !CAMPOS.contains(&k.as_str()))
        .collect();
    desconocidos.sort();
    if let Some(campo) = desconocidos.first() {
        let mensaje = format!("El campo «{campo}» no pertenece a un perfil de Brida.");
        return Ok(Err(Error::nuevo("campo_desconocido", campo, mensaje)));
    }
    let lim = rangos(familia(motor)?);
    let mut resultado = perfil.clone();
    if let Err(error) = validar_numeros(&mut resultado, &lim) {
        return Ok(Err(error));
    }
    if let Err(error) = validar_admitidos(&resultado, &lim) {
        return Ok(Err(error));
    }
    let tope = tope_contexto(&lim, contexto_modelo)?;
    let (tope_numero, tope_valor) = tope;
    if comparar(resultado.get("contexto"), tope_numero).is_gt() {
        let mensaje = format!(
            "El modelo admite como mucho {} tokens de contexto.",
            texto_py(&tope_valor)
        );
        return Ok(Err(Error::nuevo("rango", "contexto", mensaje)));
    }
    if comparar(
        resultado.get("max_tokens"),
        numero_de(resultado.get("contexto")),
    )
    .is_gt()
    {
        let mensaje = "El máximo de tokens no puede superar el contexto.".to_owned();
        return Ok(Err(Error::nuevo("rango", "max_tokens", mensaje)));
    }
    if let Err(error) = validar_textos(&resultado) {
        return Ok(Err(error));
    }
    if let Err(error) = validar_origenes(&resultado)? {
        return Ok(Err(error));
    }
    if !resultado.contains_key("origen_plantilla") {
        resultado.insert("origen_plantilla".to_owned(), Value::from("motor"));
    }
    if !resultado.contains_key("origen") {
        resultado.insert("origen".to_owned(), Value::from("manual"));
    }
    resultado.insert("motor".to_owned(), motor.cloned().unwrap_or(Value::Null));
    resultado.insert("contexto_modelo".to_owned(), tope_valor);
    Ok(Ok(resultado))
}

fn numero_de(v: Option<&Value>) -> Numero {
    v.and_then(numero).unwrap_or(Numero::Entero(0))
}

/// Tipos y rangos de los campos numéricos; los enteros quedan como `int(valor)`.
fn validar_numeros(resultado: &mut Map<String, Value>, lim: &Rangos) -> Result<(), Error> {
    for (campo, (minimo, maximo)) in NUMERICOS.iter().zip(lim.cotas) {
        let valor = resultado
            .get(*campo)
            .and_then(|v| if v.is_boolean() { None } else { numero(v) });
        let Some(valor) = valor else {
            return Err(Error::nuevo(
                "tipo",
                campo,
                format!("«{campo}» debe ser un número."),
            ));
        };
        if valor.lt(minimo) || valor.gt(maximo) {
            let mensaje = format!(
                "«{campo}» debe estar entre {} y {} para este motor.",
                minimo.texto(),
                maximo.texto()
            );
            return Err(Error::nuevo("rango", campo, mensaje));
        }
        if matches!(*campo, "top_k" | "semilla" | "contexto" | "max_tokens") {
            resultado.insert((*campo).to_owned(), valor.a_entero());
        }
    }
    Ok(())
}

/// Lo que el motor no admite debe quedar en su valor neutro.
fn validar_admitidos(resultado: &Map<String, Value>, lim: &Rangos) -> Result<(), Error> {
    let distinto =
        |campo: &str, neutro: f64| comparar(resultado.get(campo), Numero::Flotante(neutro)).is_ne();
    if !lim.admite_top_k && distinto("top_k", 0.0) {
        let mensaje = "Este motor no admite top-k; déjalo en 0.".to_owned();
        return Err(Error::nuevo("no_admitido", "top_k", mensaje));
    }
    if !lim.admite_repeticion && distinto("repeticion", 1.0) {
        let mensaje = "Este motor no admite penalización de repetición.".to_owned();
        return Err(Error::nuevo("no_admitido", "repeticion", mensaje));
    }
    for (campo, admitido, neutro) in [
        ("min_p", lim.admite_min_p, 0.0),
        ("semilla", lim.admite_semilla, -1.0),
        ("presencia", lim.admite_penalizaciones, 0.0),
        ("frecuencia", lim.admite_penalizaciones, 0.0),
    ] {
        if !admitido && distinto(campo, neutro) {
            return Err(Error::nuevo(
                "no_admitido",
                campo,
                format!("Este motor no admite «{campo}»."),
            ));
        }
    }
    Ok(())
}

/// `min(tope del motor, contexto_modelo or tope del motor)`: el número y el valor tal cual (un
/// `True` o un flotante del archivo se conservan, como en el original).
fn tope_contexto(lim: &Rangos, contexto_modelo: Option<&Value>) -> Result<(Numero, Value), Fallo> {
    let (_, maximo) = lim.entero("contexto");
    let defecto = (Numero::Entero(i128::from(maximo)), Value::from(maximo));
    if !verdadero(contexto_modelo) {
        return Ok(defecto);
    }
    let Some(valor) = contexto_modelo else {
        return Ok(defecto);
    };
    let Some(n) = numero(valor) else {
        return Err(Fallo::excepcion());
    };
    Ok(if n.lt(Cota::Entero(maximo)) {
        (n, valor.clone())
    } else {
        defecto
    })
}

/// `sistema` y `plantilla`: texto, longitud máxima en caracteres y sin caracteres de control.
fn validar_textos(resultado: &Map<String, Value>) -> Result<(), Error> {
    for (campo, maximo) in [("sistema", 8000), ("plantilla", 16_000)] {
        let texto = match resultado.get(campo) {
            None => "",
            Some(Value::String(t)) => t.as_str(),
            Some(_) => {
                return Err(Error::nuevo(
                    "tipo",
                    campo,
                    format!("«{campo}» debe ser texto."),
                ));
            }
        };
        if texto.chars().count() > maximo {
            return Err(Error::nuevo(
                "longitud",
                campo,
                format!("«{campo}» supera {maximo} caracteres."),
            ));
        }
        let control = |c: char| matches!(c, '\u{0}'..='\u{8}' | '\u{b}' | '\u{c}' | '\u{e}'..='\u{1f}' | '\u{7f}');
        if texto.chars().any(control) {
            let mensaje = format!("«{campo}» contiene caracteres de control.");
            return Err(Error::nuevo("caracter", campo, mensaje));
        }
    }
    Ok(())
}

/// Los tres orígenes. `origen` se busca en un conjunto: una lista u objeto lanzaría `TypeError`.
fn validar_origenes(resultado: &Map<String, Value>) -> Result<Result<(), Error>, Fallo> {
    let en = |campo: &str, defecto: &str, admitidos: &[&str]| match resultado.get(campo) {
        None => admitidos.contains(&defecto),
        Some(Value::String(t)) => admitidos.contains(&t.as_str()),
        Some(_) => false,
    };
    if !en("origen_plantilla", "motor", &ORIGENES_PLANTILLA) {
        let mensaje = "Origen de plantilla desconocido.".to_owned();
        return Ok(Err(Error::nuevo("forma", "origen_plantilla", mensaje)));
    }
    if matches!(
        resultado.get("origen"),
        Some(Value::Array(_) | Value::Object(_))
    ) {
        return Err(Fallo::excepcion());
    }
    let origen_valido = match resultado.get("origen") {
        None => true,
        Some(Value::String(t)) => tablas::origen_admitido(t),
        Some(_) => false,
    };
    if !origen_valido {
        return Ok(Err(Error::nuevo(
            "forma",
            "origen",
            "Origen del perfil desconocido.".to_owned(),
        )));
    }
    if !en("origen_contexto", "recomendado", &["medido", "recomendado"]) {
        let mensaje = "Origen del contexto desconocido.".to_owned();
        return Ok(Err(Error::nuevo("forma", "origen_contexto", mensaje)));
    }
    Ok(Ok(()))
}

/// Un preset que no está en la lista cerrada.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PresetDesconocido;

/// `aplicar_preset(perfil, nombre)`: el perfil con los cambios del preset y su origen.
///
/// # Errors
///
/// `Ok(Err(PresetDesconocido))` si el nombre no es un preset; [`Fallo::Excepcion`] si el nombre o
/// el motor no admiten `hash`.
pub fn aplicar_preset(
    perfil: &Map<String, Value>,
    nombre: Option<&Value>,
) -> Result<Result<Map<String, Value>, PresetDesconocido>, Fallo> {
    if matches!(nombre, Some(Value::Array(_) | Value::Object(_))) {
        return Err(Fallo::excepcion());
    }
    let Some(Value::String(nombre)) = nombre else {
        return Ok(Err(PresetDesconocido));
    };
    let Some(cambios) = cambios_preset(nombre) else {
        return Ok(Err(PresetDesconocido));
    };
    let mut resultado = perfil.clone();
    let admite_top_k = rangos(familia(perfil.get("motor"))?).admite_top_k;
    for (campo, valor) in cambios {
        if campo == "top_k" && !admite_top_k {
            continue;
        }
        resultado.insert(campo.to_owned(), valor);
    }
    resultado.insert("origen".to_owned(), Value::from(format!("preset:{nombre}")));
    Ok(Ok(resultado))
}

/// `{**base, **guardado}`: el perfil efectivo de un modelo.
fn efectivo(base: &Map<String, Value>, guardado: Option<&Value>) -> Map<String, Value> {
    let mut res = base.clone();
    if let Some(Value::Object(g)) = guardado {
        for (k, v) in g {
            res.insert(k.clone(), v.clone());
        }
    }
    res
}

/// `listado(modelos)`: perfiles efectivos de cada modelo del catálogo, presets y límites usados.
///
/// # Errors
///
/// [`Fallo`] donde el original lanzaría o donde solo él resuelve la forma del archivo.
pub fn listado(
    rutas: &crate::RutasBrida,
    modelos: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let estado = leer(rutas)?;
    let guardados = estado.get("perfiles").and_then(Value::as_object);
    let mut filas: Vec<(String, Value)> = Vec::new();
    let mut motores = Map::new();
    for (ident, spec) in modelos {
        let Value::Object(spec) = spec else { continue };
        let motor = motor_de(spec)?;
        let base = defectos(spec, Some(&motor))?;
        let guardado = guardados.and_then(|g| g.get(ident));
        let valido = match validar(
            &Value::Object(efectivo(&base, guardado)),
            Some(&motor),
            base.get("contexto_modelo"),
        )? {
            Ok(v) => Value::Object(v),
            Err(_) => validar(
                &Value::Object(base.clone()),
                Some(&motor),
                base.get("contexto_modelo"),
            )?
            .map_or(Value::Null, Value::Object),
        };
        let Value::String(nombre_motor) = &motor else {
            return Err(Fallo::Original);
        };
        motores.insert(nombre_motor.clone(), limites(Some(&motor))?);
        let nombre = o_valor(spec.get("nombre"), Value::from(ident.clone()));
        let Value::String(texto_nombre) = &nombre else {
            return Err(Fallo::excepcion());
        };
        let clave = texto_nombre.to_lowercase();
        let mut fila = Map::new();
        fila.insert("id".to_owned(), Value::from(ident.clone()));
        fila.insert("nombre".to_owned(), nombre.clone());
        fila.insert("motor".to_owned(), motor.clone());
        fila.insert(
            "modalidad".to_owned(),
            o_valor(spec.get("modalidad"), Value::from("texto")),
        );
        fila.insert("perfil".to_owned(), valido);
        fila.insert("autor".to_owned(), del_autor(spec));
        fila.insert(
            "autor_fuente".to_owned(),
            Value::from(del_autor_fuente(spec)),
        );
        fila.insert("personalizado".to_owned(), Value::Bool(guardado.is_some()));
        let activo = estado.get("activo").and_then(Value::as_str) == Some(ident.as_str());
        fila.insert("activo".to_owned(), Value::Bool(activo));
        filas.push((clave, Value::Object(fila)));
    }
    filas.sort_by(|a, b| a.0.cmp(&b.0));
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), Value::from(VERSION));
    respuesta.insert(
        "error".to_owned(),
        estado.get("error").cloned().unwrap_or(Value::Null),
    );
    respuesta.insert(
        "perfiles".to_owned(),
        Value::Array(filas.into_iter().map(|(_, f)| f).collect()),
    );
    respuesta.insert("presets".to_owned(), presets());
    respuesta.insert("limites".to_owned(), Value::Object(motores));
    if let Some(descartados) = estado.get("descartados") {
        respuesta.insert("descartados".to_owned(), descartados.clone());
    }
    let mut sin_modelo: Vec<(&String, &Value)> = guardados
        .into_iter()
        .flatten()
        .filter(|(ident, _)| !modelos.get(*ident).is_some_and(Value::is_object))
        .collect();
    sin_modelo.sort_by_key(|(ident, _)| *ident);
    if !sin_modelo.is_empty() {
        let filas = sin_modelo.into_iter().map(|(ident, perfil)| {
            let mut fila = Map::new();
            fila.insert("id".to_owned(), Value::from(ident.clone()));
            fila.insert("perfil".to_owned(), perfil.clone());
            Value::Object(fila)
        });
        respuesta.insert("sin_modelo".to_owned(), filas.collect());
    }
    Ok(respuesta)
}

/// Una ficha del catálogo.
type Ficha = Map<String, Value>;

/// La primera ficha, la del modelo o la de uno de sus motores, que guarda el muestreo del autor, y ese muestreo.
fn con_muestreo(spec: &Ficha) -> Option<(&Ficha, &Ficha)> {
    let motores = spec.get("motores").and_then(Value::as_object);
    std::iter::once(spec)
        .chain(
            motores
                .into_iter()
                .flat_map(Map::values)
                .filter_map(Value::as_object),
        )
        .filter_map(|ficha| Some((ficha, ficha.get("sampling")?.as_object()?)))
        .find(|(_, muestreo)| !muestreo.is_empty())
}

/// `del_autor_fuente()`: de dónde salió el muestreo del autor; `None` si no lo hay. Un catálogo anterior guardaba la
/// frase de la ficha o nada, que siempre era `generation_config.json`.
fn del_autor_fuente(spec: &Map<String, Value>) -> Option<&'static str> {
    const FUENTES: [&str; 3] = ["generation_config", "gguf", "ficha"];
    let (ficha, _) = con_muestreo(spec)?;
    let fuente = ficha.get("sampling_fuente").and_then(Value::as_str);
    let fuente = fuente.unwrap_or_default();
    let conocida = FUENTES.into_iter().find(|conocida| *conocida == fuente);
    Some(
        conocida.unwrap_or(if fuente.to_lowercase().contains("ficha") {
            "ficha"
        } else {
            "generation_config"
        }),
    )
}

/// `del_autor()`: el muestreo que publica el autor del modelo; `null` si no consta. Es del modelo, no
/// del motor: si solo lo guarda la ficha de otro de sus motores, vale igual.
fn del_autor(spec: &Map<String, Value>) -> Value {
    const CLAVES: [(&str, &str); 5] = [
        ("temperature", "temperatura"),
        ("top_p", "top_p"),
        ("top_k", "top_k"),
        ("min_p", "min_p"),
        ("repetition_penalty", "repeticion"),
    ];
    let Some((_, muestreo)) = con_muestreo(spec) else {
        return Value::Null;
    };
    let suyos: Map<String, Value> = CLAVES
        .iter()
        .filter_map(|(suyo, nuestro)| {
            let valor = muestreo.get(*suyo).filter(|v| v.is_number())?;
            Some(((*nuestro).to_owned(), valor.clone()))
        })
        .collect();
    if suyos.is_empty() {
        Value::Null
    } else {
        Value::Object(suyos)
    }
}

/// `spec.get("motor") or "omlx"`.
fn motor_de(spec: &Map<String, Value>) -> Result<Value, Fallo> {
    let motor = o_valor(spec.get("motor"), Value::from("omlx"));
    familia(Some(&motor))?;
    Ok(motor)
}

/// `a or b` de Python sobre un valor JSON opcional.
fn o_valor(a: Option<&Value>, b: Value) -> Value {
    if verdadero(a) {
        a.cloned().unwrap_or(b)
    } else {
        b
    }
}

/// `parametros_para(ident, spec)`: el perfil efectivo que consumen el chat y los harnesses.
///
/// # Errors
///
/// [`Fallo`] donde el original lanzaría o donde solo él resuelve la forma del archivo.
pub fn parametros_para(
    rutas: &crate::RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let estado = leer(rutas)?;
    let motor = motor_de(spec)?;
    let base = defectos(spec, Some(&motor))?;
    let guardado = estado
        .get("perfiles")
        .and_then(Value::as_object)
        .and_then(|g| g.get(ident));
    let valido = validar(
        &Value::Object(efectivo(&base, guardado)),
        Some(&motor),
        base.get("contexto_modelo"),
    )?
    .unwrap_or_else(|_| base.clone());
    let lim = rangos(familia(Some(&motor))?);
    let campo = |c: &str| valido.get(c).cloned().unwrap_or(Value::Null);
    let mut p = Map::new();
    p.insert("modelo".to_owned(), Value::from(ident));
    p.insert("motor".to_owned(), motor);
    for c in [
        "temperatura",
        "top_p",
        "contexto",
        "max_tokens",
        "sistema",
        "plantilla",
        "origen_plantilla",
        "origen",
    ] {
        p.insert(c.to_owned(), campo(c));
    }
    let activo = estado.get("activo").and_then(Value::as_str) == Some(ident);
    p.insert("activo".to_owned(), Value::Bool(activo));
    let opcionales = [
        ("top_k", lim.admite_top_k),
        ("repeticion", lim.admite_repeticion),
        ("min_p", lim.admite_min_p),
        ("semilla", lim.admite_semilla),
        ("presencia", lim.admite_penalizaciones),
        ("frecuencia", lim.admite_penalizaciones),
    ];
    for (c, admitido) in opcionales {
        if admitido {
            p.insert(c.to_owned(), campo(c));
        }
    }
    Ok(p)
}
