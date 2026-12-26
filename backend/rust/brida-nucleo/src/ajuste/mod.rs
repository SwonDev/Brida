//! Estimador de qué modelos mueve este Mac (`gestor_modelos/ajuste.py`): memoria, KV, contexto que
//! cabe y tok/s, con la misma fórmula de memoria que la guardia de `mcode-servidor` y la velocidad
//! de llmfit (AlexsJones/llmfit @495ef55, MIT) calibrada con las medidas de este Mac.
//!
//! Unidades: los pesos y la memoria en GiB, el KV en KiB por token y el ancho de banda en GB/s.
//!
//! Solo está lo que usa el cálculo de recomendaciones: `cabe_ahora` y `bytes_por_parametro` siguen
//! en Python, con sus llamadores.

mod calibracion;
mod config;

pub use calibracion::calibracion;
pub(crate) use config::flotante;
pub use config::{
    Config, SIN_DATOS, contexto_del_config, contexto_mal_escrito, entero, kv_kib_por_token,
    parametros_activos, parametros_totales, texto, total_dado,
};

use serde_json::{Map, Value, json};

use crate::cantidades;
use crate::estado::Fallo;
use crate::hardware::WIRED_REPOSO_DEFECTO_GIB;
use crate::json_py;

/// `ESCALERA_CONTEXTO`.
pub const ESCALERA_CONTEXTO: [i64; 8] = [
    8192, 16384, 32768, 65536, 131_072, 262_144, 524_288, 1_048_576,
];
/// `EFICIENCIA_DEFECTO` (llmfit, fit.rs:27-30,74).
pub const EFICIENCIA_DEFECTO: f64 = 0.55;
/// `GB_POR_GIB`.
pub const GB_POR_GIB: f64 = 1.073_741_824;
/// `ANDAMIAJE_FIJO_GIB`: búferes de Metal/llama.cpp.
pub const ANDAMIAJE_FIJO_GIB: f64 = 1.5;
/// `ANDAMIAJE_RELATIVO`: el 5 % de los pesos.
pub const ANDAMIAJE_RELATIVO: f64 = 0.05;
/// `PROFUNDIDAD_REFERENCIA`.
pub const PROFUNDIDAD_REFERENCIA: i64 = 32768;
/// `OBJETIVO_TOK_S`.
pub const OBJETIVO_TOK_S: f64 = 10.0;
/// `NIVELES`, en el orden en que se recomiendan.
pub const NIVELES: [&str; 4] = ["objetivo", "usable", "lento", "sin_dato"];

/// Un número de una cuenta de Python: los booleanos valen 0 y 1; lo demás lanzaría `TypeError` y
/// un entero que no cabe exacto en un flotante lo resuelve el original.
fn numero(valor: &Value) -> Result<f64, Fallo> {
    match valor {
        Value::Bool(b) => Ok(if *b { 1.0 } else { 0.0 }),
        Value::Number(n) => match n.as_i64() {
            Some(entero) => flotante(entero),
            None if n.is_f64() => Ok(n.as_f64().unwrap_or_default()),
            None => Err(Fallo::Original),
        },
        _ => Err(Fallo::Original),
    }
}

/// Las claves del perfil de hardware que usa el estimador, con las lecturas del original.
#[derive(Debug, Clone, Copy)]
pub struct Perfil<'a> {
    mapa: &'a Map<String, Value>,
}

impl<'a> Perfil<'a> {
    /// El perfil de `hardware.perfil()` (con el techo ya descontado, si lo hace el llamante).
    #[must_use]
    pub fn new(mapa: &'a Map<String, Value>) -> Self {
        Self { mapa }
    }

    /// `perfil.get("wired_reposo_gib", WIRED_REPOSO_DEFECTO_GIB)`.
    fn wired_reposo(self) -> Result<f64, Fallo> {
        self.mapa
            .get("wired_reposo_gib")
            .map_or(Ok(WIRED_REPOSO_DEFECTO_GIB), numero)
    }

    /// `perfil.get("techo_wired_actual_gib", inf)`.
    fn techo_actual(self) -> Result<f64, Fallo> {
        self.mapa
            .get("techo_wired_actual_gib")
            .map_or(Ok(f64::INFINITY), numero)
    }

    /// `perfil["techo_wired_gib"]`.
    fn techo(self) -> Result<f64, Fallo> {
        self.mapa
            .get("techo_wired_gib")
            .ok_or(Fallo::Original)
            .and_then(numero)
    }

    /// `perfil.get("ancho_banda_gbs")` si es verdadero.
    fn ancho(self) -> Result<Option<f64>, Fallo> {
        let valor = self.mapa.get("ancho_banda_gbs");
        if !json_py::verdadero(valor) {
            return Ok(None);
        }
        valor.map(numero).transpose()
    }
}

/// `memoria_gib(pesos, kv, contexto)`: pesos + KV(contexto) + 1,5 + 5 % de los pesos.
#[must_use]
pub fn memoria_gib(pesos_gib: f64, kv_kib_por_token: f64, contexto: f64) -> f64 {
    let kv = contexto * kv_kib_por_token / 1_048_576.0;
    pesos_gib + kv + ANDAMIAJE_FIJO_GIB + pesos_gib * ANDAMIAJE_RELATIVO
}

/// `contexto_que_cabe(pesos, kv, contexto_modelo, perfil, wired_base)`: el mayor contexto de la
/// escalera (o el propio del modelo) con `wired_base + memoria ≤ techo`.
///
/// # Errors
///
/// [`Fallo::Original`] con un perfil que el original no puede comparar.
pub fn contexto_que_cabe(
    pesos_gib: f64,
    kv_kib: f64,
    contexto_modelo: i64,
    perfil: Perfil<'_>,
    wired_base: Option<f64>,
) -> Result<Option<i64>, Fallo> {
    if contexto_modelo <= 0 {
        return Ok(None);
    }
    let base = match wired_base {
        Some(b) => b,
        None => perfil.wired_reposo()?,
    };
    if base > perfil.techo_actual()? {
        return Ok(None);
    }
    let techo = perfil.techo()?;
    let mut opciones: Vec<i64> = ESCALERA_CONTEXTO
        .into_iter()
        .filter(|c| *c <= contexto_modelo)
        .collect();
    if opciones.is_empty() {
        opciones.push(contexto_modelo);
    }
    if contexto_modelo <= ESCALERA_CONTEXTO[7] && !opciones.contains(&contexto_modelo) {
        opciones.push(contexto_modelo);
    }
    opciones.sort_unstable_by(|a, b| b.cmp(a));
    for c in opciones {
        if base + memoria_gib(pesos_gib, kv_kib, flotante(c)?) <= techo {
            return Ok(Some(c));
        }
    }
    Ok(None)
}

/// `comodo(cuenta, contexto_modelo)`: si cabe con contexto de sobra para trabajar con archivos: 32K, o el del modelo si
/// es menor.
#[must_use]
pub fn comodo(cuenta: &Evaluacion, contexto_modelo: i64) -> bool {
    cuenta
        .contexto
        .is_some_and(|c| c >= PROFUNDIDAD_REFERENCIA.min(contexto_modelo))
}

/// `tok_s(bytes_activos, perfil, eficiencia)`: ancho de banda × eficiencia / bytes activos (GB).
///
/// # Errors
///
/// [`Fallo::Original`] con un ancho de banda que no es un número.
pub fn tok_s(
    bytes_activos_gib: f64,
    perfil: Perfil<'_>,
    eficiencia: f64,
) -> Result<Option<f64>, Fallo> {
    let Some(ancho) = perfil.ancho()? else {
        return Ok(None);
    };
    if ancho == 0.0 || bytes_activos_gib <= 0.0 {
        return Ok(None);
    }
    Ok(Some(ancho * eficiencia / (bytes_activos_gib * GB_POR_GIB)))
}

/// `tok_s_a_profundidad(bytes, kv, profundidad, perfil, eficiencia)`: cada token nuevo lee además
/// toda la KV ya guardada.
///
/// # Errors
///
/// Los de [`tok_s`].
pub fn tok_s_a_profundidad(
    bytes_activos_gib: f64,
    kv_kib: Option<f64>,
    profundidad: i64,
    perfil: Perfil<'_>,
    eficiencia: f64,
) -> Result<Option<f64>, Fallo> {
    let extra = match kv_kib {
        Some(kv) if kv > 0.0 && profundidad > 0 => flotante(profundidad)? * kv / 1_048_576.0,
        _ => 0.0,
    };
    tok_s(bytes_activos_gib + extra, perfil, eficiencia)
}

/// `nivel(tok_s_ref)`: objetivo, usable, lento o sin dato.
#[must_use]
pub fn nivel(tok_s_ref: Option<f64>) -> &'static str {
    match tok_s_ref {
        None => "sin_dato",
        Some(v) if v >= OBJETIVO_TOK_S => "objetivo",
        Some(v) if v >= 1.0 => "usable",
        Some(_) => "lento",
    }
}

/// Lo que devuelve `evaluar`, con sus claves en el orden del original.
#[derive(Debug, Clone, PartialEq)]
pub struct Evaluacion {
    /// `memoria_gib`, redondeada a dos decimales.
    pub memoria_gib: f64,
    /// El contexto que cabe, o `None`.
    pub contexto: Option<i64>,
    /// `tok_s`, con un decimal.
    pub tok_s: Option<f64>,
    /// `tok_s_ref`, con un decimal.
    pub tok_s_ref: Option<f64>,
    /// `profundidad_ref`.
    pub profundidad_ref: i64,
    /// `kv_kib`.
    pub kv_kib: f64,
    /// `kv_fuente`.
    pub kv_fuente: String,
    /// `activos`.
    pub activos: Option<i64>,
    /// `eficiencia`, tal como sale de la calibración.
    pub eficiencia: Value,
    /// `motivo`.
    pub motivo: String,
    /// `falta`: las cifras del descarte si no cabe ni con el contexto mínimo.
    pub falta: Option<Value>,
}

impl Evaluacion {
    /// `ev["cabe"]`.
    #[must_use]
    pub fn cabe(&self) -> bool {
        self.contexto.is_some()
    }

    /// El diccionario del original.
    #[must_use]
    pub fn valor(&self) -> Value {
        let mut m = Map::new();
        m.insert("memoria_gib".into(), Value::from(self.memoria_gib));
        m.insert(
            "contexto".into(),
            self.contexto.map_or(Value::Null, Value::from),
        );
        m.insert("cabe".into(), Value::Bool(self.cabe()));
        m.insert("tok_s".into(), self.tok_s.map_or(Value::Null, Value::from));
        m.insert(
            "tok_s_ref".into(),
            self.tok_s_ref.map_or(Value::Null, Value::from),
        );
        m.insert("profundidad_ref".into(), Value::from(self.profundidad_ref));
        m.insert("kv_kib".into(), Value::from(self.kv_kib));
        m.insert("kv_fuente".into(), Value::from(self.kv_fuente.clone()));
        m.insert(
            "activos".into(),
            self.activos.map_or(Value::Null, Value::from),
        );
        m.insert("eficiencia".into(), self.eficiencia.clone());
        m.insert("motivo".into(), Value::from(self.motivo.clone()));
        m.insert("falta".into(), self.falta.clone().unwrap_or(Value::Null));
        Value::Object(m)
    }
}

/// Los datos de un modelo que recibe [`evaluar`].
#[derive(Debug, Clone, Copy)]
pub struct Modelo<'a> {
    /// El config.json (`None` o vacío si no hay).
    pub config: Option<&'a Config>,
    /// Los pesos en GiB.
    pub pesos_gib: f64,
    /// El contexto máximo del modelo.
    pub contexto_modelo: i64,
    /// El motor que lo serviría.
    pub motor: &'a str,
    /// `total_params` (el `safetensors.total` del Hub), como lo da el llamante.
    pub total_params: Option<&'a Value>,
    /// `kv_kib`: el KiB/token medido o declarado, que manda sobre el del config.
    pub kv_kib: Option<f64>,
}

/// `evaluar(config, pesos_gib, contexto_modelo, motor, perfil, calibra, total_params, kv_kib)`:
/// memoria, contexto que cabe, tok/s y KV de un modelo en este Mac.
///
/// # Errors
///
/// [`Fallo::Original`] con datos que solo el original reproduce igual.
pub fn evaluar(
    modelo: &Modelo<'_>,
    perfil: Perfil<'_>,
    calibra: Option<&Map<String, Value>>,
) -> Result<Evaluacion, Fallo> {
    let vacio = Map::new();
    let config = modelo.config.filter(|c| !c.is_empty());
    let (kv_kib, fuente_kv) = match modelo.kv_kib {
        Some(kv) => (kv, "catálogo (medido o declarado)".to_owned()),
        None => kv_kib_por_token(config.unwrap_or(&vacio), None)?,
    };
    let conocido = !fuente_kv.starts_with(SIN_DATOS);
    let ctx = modelo.contexto_modelo;
    let contexto = if conocido {
        contexto_que_cabe(modelo.pesos_gib, kv_kib, ctx, perfil, None)?
    } else {
        None
    };
    let minimo = if ctx >= ESCALERA_CONTEXTO[0] {
        ESCALERA_CONTEXTO[0]
    } else {
        ctx
    };
    let memoria = memoria_gib(
        modelo.pesos_gib,
        kv_kib,
        flotante(contexto.unwrap_or(minimo))?,
    );
    let base = perfil.wired_reposo()?;
    let (activos, fraccion) = match config {
        Some(config) => {
            let activos = parametros_activos(config, total_dado(modelo.total_params)?)?;
            let base_total = parametros_totales(config)?;
            let base_activos = parametros_activos(config, None)?;
            let fraccion = match (base_activos, base_total) {
                (Some(a), Some(t)) if a != 0 && t != 0 => (flotante(a)? / flotante(t)?).min(1.0),
                _ => 1.0,
            };
            (activos, fraccion)
        }
        None => (None, 1.0),
    };
    let eficiencia_valor = calibra
        .and_then(|c| c.get(modelo.motor))
        .cloned()
        .unwrap_or(Value::from(EFICIENCIA_DEFECTO));
    let eficiencia = numero(&eficiencia_valor)?;
    let velocidad = tok_s(modelo.pesos_gib * fraccion, perfil, eficiencia)?;
    let profundidad = PROFUNDIDAD_REFERENCIA.min(contexto.unwrap_or(minimo));
    let velocidad_ref = tok_s_a_profundidad(
        modelo.pesos_gib * fraccion,
        conocido.then_some(kv_kib),
        profundidad,
        perfil,
        eficiencia,
    )?;
    let falta = if conocido && contexto.is_none() {
        Some(json!({
            "contexto": minimo,
            "necesita_gib": json_py::redondear(memoria, 2),
            // Sin lo que ya usa el sistema.
            "tope_gib": json_py::redondear((perfil.techo()? - base).max(0.0), 1),
        }))
    } else {
        None
    };
    let mut motivo = if !conocido {
        format!("no se puede calcular el KV: {fuente_kv}")
    } else if let Some(c) = contexto {
        format!(
            "cabe con {c} tokens: {} + wired base {} ≤ techo {}",
            cantidades::memoria(memoria, "es"),
            cantidades::cifra(base, "es"),
            cantidades::memoria(perfil.techo()?, "es")
        )
    } else {
        format!(
            "no cabe ni con {minimo} tokens: {} + wired base {} > techo {}",
            cantidades::memoria(memoria, "es"),
            cantidades::cifra(base, "es"),
            cantidades::memoria(perfil.techo()?, "es")
        )
    };
    if config.is_none() {
        motivo.push_str(" (sin config.json: velocidad calculada suponiendo un modelo denso)");
    }
    Ok(Evaluacion {
        memoria_gib: json_py::redondear(memoria, 2),
        contexto,
        tok_s: velocidad.map(|v| json_py::redondear(v, 1)),
        tok_s_ref: velocidad_ref.map(|v| json_py::redondear(v, 1)),
        profundidad_ref: profundidad,
        kv_kib,
        kv_fuente: fuente_kv,
        activos,
        eficiencia: eficiencia_valor,
        motivo,
        falta,
    })
}
