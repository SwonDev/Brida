//! La memoria de una generación (`generar.necesidad_bytes`, por familias medidas en `componentes`)
//! y si cabe ahora (`generar.memoria_suficiente`): la presión, lo que `vm_stat` dice que macOS
//! puede entregar (como mucho el techo de la cableada), el margen del sistema y la reserva de los
//! chats cargados.
//!
//! **Frontera.** Con algún chat cargado, la reserva para que llegue a su contexto (`reserva_chats`,
//! con la KV en uso de `/slots`) es del original: se deriva.

use std::cell::OnceCell;
use std::fmt::Write as _;
use std::process::Command;
use std::sync::OnceLock;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, cantidades, json_py, memoria, memoria_sistema};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::enriquecer::{bytes_en_mps, entero};
use crate::app::calibrar::en_vivo;
use crate::app::capacidad::truncar;
use crate::app::recursos_locales::{Corte, Paso, ascii, base_de, texto_o_vacio};
use crate::app::reserva_chats::{Reserva, reserva_chats};
use crate::harness::proceso;
use crate::py;

/// Un GiB.
const GIB: i64 = 1 << 30;
/// Un GiB, en coma flotante.
const GIB_F: f64 = 1_073_741_824.0;
/// Plazo de `vm_stat` en `procesos.memoria_disponible`.
const PLAZO_VM_STAT: Duration = Duration::from_secs(10);

/// Una familia de memoria de `generar.FAMILIAS_MEMORIA`: lo que se lee de ella para los
/// requisitos.
pub(super) struct FamiliaMemoria {
    pub(super) clave: &'static str,
    pub(super) tipo: &'static str,
    pub(super) familias: &'static [&'static str],
    pub(super) nombres: &'static str,
    pub(super) base_gib: f64,
    pub(super) factor: f64,
    pub(super) trabajo_mpx: f64,
    /// `(ancho, alto, fotogramas)` medidos: la geometría de una receta sin parámetros.
    pub(super) ancla: (i64, i64, Option<i64>),
}

/// `generar.FAMILIAS_MEMORIA`, en su orden.
const FAMILIAS_MEMORIA: [FamiliaMemoria; 7] = [
    FamiliaMemoria {
        clave: "sd15",
        tipo: "imagen",
        familias: &["sd15"],
        nombres: r"dreamshaper|sd15|sd 1\.5|sd-1\.5",
        base_gib: 8.0,
        factor: 1.0,
        trabajo_mpx: 8.0,
        ancla: (512, 512, None),
    },
    FamiliaMemoria {
        clave: "h3-imagen",
        tipo: "imagen",
        familias: &["h3"],
        nombres: r"minimax_h3_",
        base_gib: 0.0,
        factor: 0.3727,
        trabajo_mpx: 6.0,
        ancla: (1024, 1024, None),
    },
    FamiliaMemoria {
        clave: "flux1-fp8",
        tipo: "imagen",
        familias: &[],
        nombres: r"flux1-(?:krea-dev|dev)[-_].*fp8",
        base_gib: 0.0,
        factor: 0.2956,
        trabajo_mpx: 6.0,
        ancla: (1024, 1024, None),
    },
    FamiliaMemoria {
        clave: "flux3-int8",
        tipo: "imagen",
        familias: &["flux3"],
        nombres: r"flux3-image-klein",
        base_gib: 0.0,
        factor: 0.9572,
        trabajo_mpx: 6.0,
        ancla: (1024, 1024, None),
    },
    FamiliaMemoria {
        clave: "wan-5b",
        tipo: "video",
        familias: &["wan22_5b"],
        nombres: r"wan2\.2_ti2v_5b",
        base_gib: 0.0,
        factor: 1.15,
        trabajo_mpx: 0.6534,
        ancla: (1280, 704, Some(49)),
    },
    FamiliaMemoria {
        clave: "wan-14b",
        tipo: "video",
        familias: &[
            "wan22_t2v",
            "wan22_t2v_alto",
            "wan22_t2v_bajo",
            "wan22_i2v",
            "wan22_i2v_alto",
            "wan22_i2v_bajo",
        ],
        nombres: r"wan2\.2_.*14b",
        base_gib: 0.0,
        factor: 1.15,
        trabajo_mpx: 0.6771,
        ancla: (640, 640, Some(81)),
    },
    FamiliaMemoria {
        clave: "h3-video",
        tipo: "video",
        familias: &[],
        nombres: r"minimax_h3_",
        base_gib: 0.0,
        factor: 1.15,
        trabajo_mpx: 0.53,
        ancla: (832, 480, Some(124)),
    },
];

/// `generar.SIN_MEDIR_COMFYUI`: la familia sin medida de cada tipo.
const SIN_MEDIR: [FamiliaMemoria; 2] = [
    FamiliaMemoria {
        clave: "sin-medir-imagen",
        tipo: "imagen",
        familias: &[],
        nombres: "",
        base_gib: 0.0,
        factor: 1.0,
        trabajo_mpx: 6.0,
        ancla: (1024, 1024, None),
    },
    FamiliaMemoria {
        clave: "sin-medir-video",
        tipo: "video",
        familias: &[],
        nombres: "",
        base_gib: 0.0,
        factor: 1.15,
        trabajo_mpx: 0.68,
        ancla: (640, 640, Some(81)),
    },
];

/// Las expresiones `nombres` de [`FAMILIAS_MEMORIA`], en su orden.
fn nombres_medidos() -> Paso<&'static [Regex]> {
    static RES: OnceLock<Option<Vec<Regex>>> = OnceLock::new();
    RES.get_or_init(|| {
        FAMILIAS_MEMORIA
            .iter()
            .map(|f| Regex::new(f.nombres).ok())
            .collect()
    })
    .as_deref()
    .ok_or(Corte::Derivar)
}

/// `generar._familia_memoria(receta)`: la familia de memoria de una receta de imagen o vídeo de
/// `ComfyUI` (por la familia del modelo o por los nombres de los pesos medidos); sin medida, la
/// conservadora de su tipo. Otros tipos y motores no tienen.
pub(super) fn familia_memoria(receta: &Receta<'_>) -> Paso<Option<&'static FamiliaMemoria>> {
    let Some(tipo) = receta.tipo.and_then(Value::as_str) else {
        return Ok(None);
    };
    if !matches!(tipo, "imagen" | "video") {
        return Ok(None);
    }
    let (motor, r, comp) = (receta.motor, receta.modelo, receta.componentes);
    let comfyui = motor == Some(&json!("comfyui"));
    if !(comfyui || motor.is_none_or(Value::is_null)) {
        return Ok(None);
    }
    let familia = r.get("familia").and_then(Value::as_str).unwrap_or_default();
    let ids = std::iter::once(r.get("id")).chain(comp.iter().map(|(_, c)| c.get("id")));
    let nombres = ids
        .map(|id| Ok(base_de(ascii(&texto_o_vacio(id))?).to_ascii_lowercase()))
        .collect::<Paso<Vec<_>>>()?
        .join(" ");
    for (f, re) in FAMILIAS_MEMORIA.iter().zip(nombres_medidos()?) {
        if f.tipo != tipo {
            continue;
        }
        if (comfyui && !familia.is_empty() && f.familias.contains(&familia))
            || re.is_match(&nombres)
        {
            return Ok(Some(f));
        }
    }
    Ok(comfyui
        .then(|| SIN_MEDIR.iter().find(|f| f.tipo == tipo))
        .flatten())
}

/// La receta de una generación tal como la arma quien pregunta por su memoria: el tipo y el motor
/// de la plantilla, el modelo (`{bytes, id, familia}`, vacío si no lo hay), los componentes por
/// rol y los parámetros. Sin `LoRA`.
pub(in crate::app) struct Receta<'a> {
    pub(in crate::app) tipo: Option<&'a Value>,
    pub(in crate::app) motor: Option<&'a Value>,
    pub(in crate::app) modelo: &'a Map<String, Value>,
    pub(in crate::app) componentes: &'a [(String, Map<String, Value>)],
    pub(in crate::app) parametros: &'a Map<String, Value>,
}

/// `generar.necesidad_bytes(receta)`: la memoria que pide la generación, en bytes. `stt` da los
/// bytes del STT instalado (`_stt_disponible`), que solo pide Seed-VC, y `magenta` los de los pesos
/// de Magenta `RealTime` en el registro de motores ([`pesos_magenta`]).
///
/// # Errors
///
/// [`Corte::Derivar`] con cifras que no se cuentan exactas aquí.
pub(in crate::app) fn necesidad_bytes(
    receta: &Receta<'_>,
    stt: impl FnOnce() -> Paso<Option<i64>>,
    magenta: impl FnOnce() -> Paso<i64>,
) -> Paso<i64> {
    let motor = receta.motor;
    let modelo = bytes_en_mps(receta.modelo, motor)?;
    let mut comp: Vec<(&str, i64)> = Vec::new();
    for (rol, c) in receta.componentes {
        comp.push((rol.as_str(), bytes_en_mps(c, motor)?));
    }
    let componentes = suma(comp.iter().map(|(_, b)| *b))?;
    let tipo = receta.tipo.and_then(Value::as_str);
    let motor_id = motor.and_then(Value::as_str);
    let f = |x: i64| memoria::exacto(x).ok_or(Corte::Derivar);
    let trunca = |x: f64| truncar(x).map_err(|_| Corte::Derivar);
    match tipo {
        // Sculta no carga pesos: la memoria es la del modelo que escribe, y la vigila quien lo enciende.
        _ if motor_id == Some("sculta") => Ok(GIB / 2),
        // El pico que publica esta versión de TRELLIS.2, con margen.
        Some("3d") if motor_id == Some("trellis-silicon") => {
            let detalle = receta.parametros.get("pipeline").and_then(Value::as_str) == Some("1024");
            Ok(if detalle { 24 } else { 20 } * GIB)
        }
        Some("3d") => {
            let gaussianos = gaussianos(receta.parametros)?;
            if motor_id == Some("comfyui") {
                // Los pesos ×1,5, 6 GiB y 4 GiB × gaussianos / 262 144 = 16 384 × gaussianos.
                let pesos = modelo.checked_add(componentes).ok_or(Corte::Derivar)?;
                return trunca(
                    f(pesos)? * 1.5 + f(6 * GIB)? + GIB_F * 4.0 * f(gaussianos)? / 262_144.0,
                );
            }
            // 36 GiB + 16 GiB × gaussianos / 262 144 = 36 GiB + 65 536 × gaussianos, exacto.
            Ok(36 * GIB + 65_536 * gaussianos)
        }
        Some("audio_voz") if motor_id == Some("seed-vc") => {
            let stt = stt()?.unwrap_or(0);
            Ok(trunca(f(stt)? * 1.5 + f(2 * GIB)?)?.max(6 * GIB))
        }
        Some("audio_voz") => trunca(f(modelo)? * 1.5 + f(2 * GIB)?),
        Some("musica") if motor_id == Some("comfyui") => {
            let pesos = modelo.checked_add(componentes).ok_or(Corte::Derivar)?;
            trunca(f(pesos)? * 1.5 + f(4 * GIB)?)
        }
        Some("musica") if motor_id == Some("magenta-rt") => {
            // Sin medida aún: los bytes de su lista cerrada de pesos, ×1,5 + 4 GiB.
            trunca(f(magenta()?)? * 1.5 + f(4 * GIB)?)
        }
        Some("musica") => trunca(f(modelo)? * 1.3 + f(4 * GIB)?),
        _ => {
            if let Some(familia) = familia_memoria(receta)? {
                let (ancho, alto, fotogramas) = geometria(receta.parametros, familia.ancla)?;
                let pixeles = i128::from(ancho) * i128::from(alto) * i128::from(fotogramas);
                let mpx = f(i64::try_from(pixeles).map_err(|_| Corte::Derivar)?)? / 1_000_000.0;
                let base = trunca(familia.base_gib * GIB_F)?;
                let pesos = modelo.checked_add(componentes).ok_or(Corte::Derivar)?;
                return trunca(
                    f(base)? + familia.factor * f(pesos)? + familia.trabajo_mpx * mpx * GIB_F,
                );
            }
            if tipo == Some("video") {
                // Sin familia: modelo, codificador y modelo de ruido bajo a la vez, ×1,5, más el
                // resto y 6 GiB de latentes.
                let rol = |nombre: &str| {
                    comp.iter()
                        .rev()
                        .find(|(r, _)| *r == nombre)
                        .map_or(0, |(_, b)| *b)
                };
                let pesados = suma([modelo, rol("modelo_bajo"), rol("codificador")].into_iter())?;
                let resto = suma(
                    comp.iter()
                        .filter(|(r, _)| !matches!(*r, "codificador" | "modelo_bajo"))
                        .map(|(_, b)| *b),
                )?;
                return trunca(f(pesados)? * 1.5 + f(resto)? + f(6 * GIB)?);
            }
            let pesos = modelo.checked_add(componentes).ok_or(Corte::Derivar)?;
            let mut trabajo = 4.0;
            if motor_id == Some("mflux") {
                // Lo que no son pesos crece con los píxeles; 4 GiB son los de 1024 × 1024.
                let (ancho, alto, _) = geometria(receta.parametros, (1024, 1024, None))?;
                let pixeles = i64::try_from(i128::from(ancho) * i128::from(alto))
                    .map_err(|_| Corte::Derivar)?;
                trabajo *= (f(pixeles)? / 1_048_576.0).min(1.0);
            }
            trunca(f(pesos)? * 1.6 + trabajo * GIB_F)
        }
    }
}

/// `int(parametros.get("gaussianos") or 262144)`; lo que no es un entero manejable lo cuenta el
/// original.
fn gaussianos(parametros: &Map<String, Value>) -> Paso<i64> {
    let gaussianos = match parametros.get("gaussianos") {
        Some(Value::Bool(true)) => 1,
        Some(Value::Number(n)) => match n.as_i64() {
            Some(0) => 262_144,
            Some(v) => v,
            None => return Err(Corte::Derivar),
        },
        Some(v) if json_py::verdadero(Some(v)) => return Err(Corte::Derivar),
        _ => 262_144,
    };
    if gaussianos.unsigned_abs() >= 1 << 36 {
        return Err(Corte::Derivar);
    }
    Ok(gaussianos)
}

/// Los bytes de los pesos de Magenta `RealTime`: `sum(int(a.get("bytes") or 0) for b in
/// (motores.registro().get("magenta-rt", {}).get("pesos") or []) for a in b.get("archivos") or [])`.
/// Lo que no es una lista de objetos con bytes enteros lo resuelve el original.
pub(in crate::app) fn pesos_magenta(rutas: &RutasBrida) -> Paso<i64> {
    let registro = brida_nucleo::motores::catalogo::registro(rutas).map_err(|_| Corte::Derivar)?;
    let Some(motor) = registro.get("magenta-rt") else {
        return Ok(0);
    };
    let lista = |v: Option<&Value>| match v {
        Some(Value::Array(l)) => Ok(l.clone()),
        v if !json_py::verdadero(v) => Ok(Vec::new()),
        _ => Err(Corte::Derivar),
    };
    let mut total = 0_i64;
    for bloque in lista(motor.as_object().ok_or(Corte::Derivar)?.get("pesos"))? {
        for archivo in lista(bloque.as_object().ok_or(Corte::Derivar)?.get("archivos"))? {
            let bytes = match archivo.as_object().ok_or(Corte::Derivar)?.get("bytes") {
                Some(Value::Number(n)) if !n.is_f64() => n.as_i64().ok_or(Corte::Derivar)?,
                b if !json_py::verdadero(b) => 0,
                _ => return Err(Corte::Derivar),
            };
            total = total.checked_add(bytes).ok_or(Corte::Derivar)?;
        }
    }
    Ok(total)
}

/// La suma exacta de unos bytes; si se desborda, el original.
fn suma(mut valores: impl Iterator<Item = i64>) -> Paso<i64> {
    valores
        .try_fold(0_i64, i64::checked_add)
        .ok_or(Corte::Derivar)
}

/// `generar.FAMILIAS_STT`: de mejor a peor en español y, al final, Cohere, que solo entiende 14 idiomas.
const FAMILIAS_STT: [&str; 4] = ["qwen3_asr", "voxtral_realtime", "whisper", "cohere_asr_v2"];

/// `generar._stt_disponible()`: los bytes del STT instalado, por el orden de `FAMILIAS_STT`, o
/// `None`.
pub(in crate::app) fn stt_disponible<'r>(
    lista: impl IntoIterator<Item = &'r Map<String, Value>>,
) -> Paso<Option<i64>> {
    let mut mejor: Option<(usize, &Map<String, Value>)> = None;
    for r in lista {
        // `r["motor"]` lanza sin motor: lo resuelve el original.
        if r.get("motor").ok_or(Corte::Derivar)? != "mlx-audio" {
            continue;
        }
        let puesto = r
            .get("familia")
            .and_then(Value::as_str)
            .and_then(|familia| FAMILIAS_STT.iter().position(|f| *f == familia));
        if let Some(puesto) = puesto
            && mejor.is_none_or(|(actual, _)| puesto < actual)
        {
            mejor = Some((puesto, r));
        }
    }
    mejor.map(|(_, r)| entero(r.get("bytes"))).transpose()
}

/// `generar._geometria_de_la_receta`: ancho, alto y fotogramas pedidos (enteros positivos); lo
/// que falte, el ancla medida.
fn geometria(
    parametros: &Map<String, Value>,
    ancla: (i64, i64, Option<i64>),
) -> Paso<(i64, i64, i64)> {
    let num = |clave: &str, defecto: i64| match parametros.get(clave) {
        Some(Value::Number(n)) if !n.is_f64() => match n.as_i64() {
            Some(v) => Ok(if v > 0 { v } else { defecto }),
            // Un entero que no cabe en 64 bits: lo cuenta el original.
            None => Err(Corte::Derivar),
        },
        _ => Ok(defecto),
    };
    let fotogramas = match ancla.2 {
        Some(f) => num("fotogramas", f)?,
        None => 1,
    };
    // Edición: la imagen de referencia ocupa tanto como la que se genera.
    if let Some(mpx) = parametros
        .get("megapixeles")
        .filter(|v| v.is_f64())
        .and_then(Value::as_f64)
        .filter(|v| *v > 0.0)
    {
        let pixeles = truncar(mpx * 2_097_152.0).map_err(|_| Corte::Derivar)?;
        return Ok((pixeles, 1, fotogramas));
    }
    Ok((num("ancho", ancla.0)?, num("alto", ancla.1)?, fotogramas))
}

/// Lo que la guardia puede dar a una generación (`memoria.disponible_para_generar`).
struct Disponible {
    /// `vm_stat`: libre, inactiva, especulativa y purgable.
    vm_stat: Option<f64>,
    /// El menor de lo de `vm_stat` y el techo de la cableada.
    bruto: Option<f64>,
    margen: f64,
    /// Lo que se deja a los chats cargados para que lleguen a su contexto.
    reserva: Reserva,
    libre: Option<f64>,
}

/// `memoria_suficiente` de cada cifra pedida en una misma consulta, con una sola lectura de la
/// memoria (el original la memoiza por cifra).
pub(super) struct Guardia<'a> {
    rutas: &'a RutasBrida,
    lectura: OnceCell<Paso<Option<Disponible>>>,
}

impl<'a> Guardia<'a> {
    /// Las rutas con que se lee la memoria y el registro de motores.
    pub(super) const fn rutas(&self) -> &'a RutasBrida {
        self.rutas
    }

    pub(super) const fn nueva(rutas: &'a RutasBrida) -> Self {
        Self {
            rutas,
            lectura: OnceCell::new(),
        }
    }

    /// `generar.memoria_suficiente(necesita_bytes)`: `(cabe, motivo)`. Sitio sin apagar a nadie:
    /// presión normal y memoria que macOS puede entregar para la generación, el margen del sistema
    /// y lo que aún pueden crecer los chats cargados.
    ///
    /// # Errors
    ///
    /// [`Corte::Derivar`] con algún chat cargado o con lo que solo el original lee.
    pub(super) fn cabe(&self, necesita_bytes: i64) -> Paso<(bool, String)> {
        let necesita = memoria::exacto(necesita_bytes).ok_or(Corte::Derivar)? / GIB_F;
        let presion = memoria_sistema::presion_memoria(self.rutas);
        if let Some(p) = presion.filter(|p| *p != 1) {
            return Ok((false, format!("presión de memoria {p}")));
        }
        let estado = match self
            .lectura
            .get_or_init(|| disponible_para_generar(self.rutas))
        {
            Ok(Some(estado)) => estado,
            Ok(None) => {
                return Ok((
                    false,
                    "no se puede medir la memoria disponible; no se genera por seguridad"
                        .to_owned(),
                ));
            }
            Err(_) => return Err(Corte::Derivar),
        };
        Ok(veredicto(estado, necesita))
    }
}

/// Lo que decide la guardia con la memoria ya leída: un prompt largo en lectura espera, sin medida
/// no se genera y, si lo libre no llega, se explica por qué.
fn veredicto(estado: &Disponible, necesita: f64) -> (bool, String) {
    if let Some(chat) = &estado.reserva.prefill_largo {
        return (
            false,
            format!("«{chat}» está leyendo un prompt largo: se espera a que termine"),
        );
    }
    if estado.vm_stat.is_none() {
        return (
            false,
            "no se puede medir la memoria disponible; no se genera por seguridad".to_owned(),
        );
    }
    let Some(libre) = estado.libre else {
        return (
            false,
            "no se puede medir la memoria del sistema; no se genera por seguridad".to_owned(),
        );
    };
    if libre < necesita {
        return (false, mensaje_falta_memoria(estado, necesita));
    }
    (true, String::new())
}

/// `memoria.disponible_para_generar()`. `Ok(None)` si el original lanza al leerla (lo atrapa
/// `memoria_suficiente`).
fn disponible_para_generar(rutas: &RutasBrida) -> Paso<Option<Disponible>> {
    let vivo = match en_vivo(rutas) {
        Ok(vivo) => vivo,
        Err(Fallo::Excepcion) => return Ok(None),
        Err(_) => return Err(Corte::Derivar),
    };
    let reserva = match reserva_chats(rutas, &vivo) {
        Ok(reserva) => reserva,
        Err(Fallo::Excepcion) => return Ok(None),
        Err(_) => return Err(Corte::Derivar),
    };
    let presion = memoria_sistema::presion_memoria(rutas);
    let medido = match memoria_disponible()? {
        VmStat::Lanza => return Ok(None),
        VmStat::Medida(medido) => medido,
    };
    let total = i64::try_from(memoria_sistema::ram_total_gib())
        .ok()
        .and_then(memoria::exacto)
        .ok_or(Corte::Derivar)?;
    let techo = vivo.wired_gib.map(|wired| total - wired);
    let bruto = match (medido, techo) {
        (Some(a), Some(b)) => Some(if b < a { b } else { a }),
        (a, b) => a.or(b),
    };
    let margen = memoria::margen_sistema_gib(rutas, presion).map_err(|_| Corte::Derivar)?;
    let libre = bruto.map(|b| json_py::redondear(b - margen - reserva.gib, 1));
    Ok(Some(Disponible {
        vm_stat: medido,
        bruto,
        margen,
        reserva,
        libre,
    }))
}

/// Lo que da `procesos.memoria_disponible()`.
pub(in crate::app) enum VmStat {
    /// El original lanza al decodificar la salida.
    Lanza,
    /// `disponible_gib`, o `None` si no arranca, vence o no da la medida.
    Medida(Option<f64>),
}

/// `procesos.memoria_disponible()["disponible_gib"]`: libres, inactivas, especulativas y
/// purgables de `vm_stat` (por el PATH, como el original), en GiB con un decimal.
pub(in crate::app) fn memoria_disponible() -> Paso<VmStat> {
    let Ok(salida) = proceso::corre(Command::new("vm_stat"), PLAZO_VM_STAT) else {
        return Ok(VmStat::Medida(None));
    };
    // `text=True`: un UTF-8 inválido lanza.
    if salida.stdout.contains('\u{fffd}') || salida.stderr.contains('\u{fffd}') {
        return Ok(VmStat::Lanza);
    }
    Ok(VmStat::Medida(leer_vm_stat(&salida.stdout)?))
}

/// La medida de una salida de `vm_stat`: el tamaño de página (`page size of N bytes`) y, por
/// línea, `Pages <clase>: N.`; si una clase se repite, cuenta la última. Fuera del ASCII
/// imprimible (con `\t` y `\n`) deriva: `\d`, `\s` y `splitlines` de Python casan más.
fn leer_vm_stat(texto: &str) -> Paso<Option<f64>> {
    static RES: OnceLock<Option<(Regex, Regex)>> = OnceLock::new();
    if !texto
        .bytes()
        .all(|b| matches!(b, b'\t' | b'\n' | 0x20..=0x7e))
    {
        return Err(Corte::Derivar);
    }
    let (tamano, linea) = RES
        .get_or_init(|| {
            Some((
                Regex::new(r"page size of ([0-9]+) bytes").ok()?,
                Regex::new(r"^Pages (free|inactive|speculative|purgeable):[ \t]+([0-9]+)\.")
                    .ok()?,
            ))
        })
        .as_ref()
        .ok_or(Corte::Derivar)?;
    let Some(pagina) = tamano.captures(texto).and_then(|c| c.get(1)) else {
        return Ok(None);
    };
    let pagina: i64 = pagina.as_str().parse().map_err(|_| Corte::Derivar)?;
    let mut paginas: Vec<(&str, i64)> = Vec::new();
    for l in texto.split('\n') {
        let Some(c) = linea.captures(l) else {
            continue;
        };
        let (Some(clase), Some(n)) = (c.get(1), c.get(2)) else {
            return Err(Corte::Derivar);
        };
        let n: i64 = n.as_str().parse().map_err(|_| Corte::Derivar)?;
        paginas.retain(|(otra, _)| *otra != clase.as_str());
        paginas.push((clase.as_str(), n));
    }
    if paginas.is_empty() {
        return Ok(None);
    }
    let total = paginas
        .iter()
        .try_fold(0_i64, |a, (_, n)| a.checked_add(*n))
        .and_then(|t| t.checked_mul(pagina))
        .and_then(memoria::exacto)
        .ok_or(Corte::Derivar)?;
    Ok(Some(json_py::redondear(total / GIB_F, 1)))
}

fn en_memoria(gib: f64) -> String {
    cantidades::memoria(gib, "es")
}

/// Lo que ocupa un chat cargado y lo que aún puede crecer, para el mensaje.
fn linea_de_chat(chat: &Map<String, Value>) -> String {
    let nombre = ["nombre", "id"]
        .into_iter()
        .filter_map(|clave| chat.get(clave))
        .find(|n| json_py::verdadero(Some(n)))
        .map_or_else(|| "un chat".to_owned(), |n| py::texto_de(Some(n)));
    let cifra = |clave: &str| chat.get(clave).and_then(Value::as_f64).unwrap_or(0.0);
    let ocupa = en_memoria(cifra("ocupa_gib"));
    let crece = cifra("crecimiento_gib");
    let mut linea = if crece >= 0.1 {
        format!(
            "«{nombre}» ocupa {ocupa} y puede crecer {} hasta su contexto",
            en_memoria(crece)
        )
    } else {
        format!("«{nombre}» ocupa {ocupa} y no necesita crecer")
    };
    if let Some(motivo) = chat.get("motivo").filter(|m| json_py::verdadero(Some(m))) {
        let _ = write!(linea, " ({})", py::texto_de(Some(motivo)));
    }
    linea
}

/// `memoria.mensaje_falta_memoria(estado, necesita)`: cuánto hace falta, cuánto hay, qué se
/// reserva y qué ocupa cada chat cargado, el margen del sistema y lo que queda.
fn mensaje_falta_memoria(estado: &Disponible, necesita: f64) -> String {
    let mut partes = vec![format!("hacen falta {}", en_memoria(necesita))];
    if let Some(bruto) = estado.bruto.or(estado.vm_stat) {
        let mut texto = format!("hay {} que el sistema puede entregar", en_memoria(bruto));
        if let Some(disponible) = estado.vm_stat
            && (disponible - bruto).abs() > 0.05
        {
            let _ = write!(
                texto,
                " (vm_stat mide {} libres o reutilizables)",
                cantidades::cifra(disponible, "es")
            );
        }
        partes.push(texto);
    }
    let detalle: Vec<String> = estado.reserva.detalle.iter().map(linea_de_chat).collect();
    if estado.reserva.gib > 0.0 {
        let mut texto = format!(
            "se reservan {} para que los chats cargados lleguen a su contexto",
            en_memoria(estado.reserva.gib)
        );
        if !detalle.is_empty() {
            let _ = write!(texto, " ({})", detalle.join("; "));
        }
        partes.push(texto);
    } else if !detalle.is_empty() {
        partes.push(format!(
            "los chats cargados no reservan más memoria ({})",
            detalle.join("; ")
        ));
    }
    partes.push(format!("se dejan {} al sistema", en_memoria(estado.margen)));
    // `max(float(libre or 0.0), 0.0)`: un cero (de cualquier signo) es falso y vale 0,0.
    let queda = estado.libre.filter(|x| *x != 0.0).unwrap_or(0.0);
    partes.push(format!(
        "quedan {} para generar",
        en_memoria(if 0.0 > queda { 0.0 } else { queda })
    ));
    partes.join(", ")
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn mapa(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(m) => m,
            _ => Map::new(),
        }
    }

    #[test]
    fn seed_vc_reserva_lo_del_stt_y_prefiere_el_de_menor_error() {
        let gib = |n: i64| n * GIB;
        let lista = [
            mapa(json!({"motor": "mlx-audio", "familia": "whisper", "bytes": gib(4)})),
            mapa(json!({"motor": "mlx-audio", "familia": "voxtral_realtime", "bytes": gib(8)})),
        ];
        assert_eq!(stt_disponible(&lista[..1]).ok(), Some(Some(gib(4))));
        assert_eq!(stt_disponible(&lista).ok(), Some(Some(gib(8))));
        let con_qwen = [
            lista[0].clone(),
            lista[1].clone(),
            mapa(json!({"motor": "mlx-audio", "familia": "qwen3_asr", "bytes": gib(2)})),
        ];
        assert_eq!(stt_disponible(&con_qwen).ok(), Some(Some(gib(2))));
        assert_eq!(stt_disponible(&[]).ok(), Some(None));
        let tipo = json!("audio_voz");
        let motor = json!("seed-vc");
        let receta = Receta {
            tipo: Some(&tipo),
            motor: Some(&motor),
            modelo: &Map::new(),
            componentes: &[],
            parametros: &Map::new(),
        };
        // 8 GiB × 1,5 + 2 GiB = 14 GiB; sin STT, los 6 GiB de Seed-VC.
        assert_eq!(
            necesidad_bytes(&receta, || stt_disponible(&lista), || Ok(0)).ok(),
            Some(gib(14))
        );
        assert_eq!(
            necesidad_bytes(&receta, || Ok(None), || Ok(0)).ok(),
            Some(gib(6))
        );
    }

    #[test]
    fn el_3d_de_comfyui_y_mflux_piden_lo_que_su_receta() {
        let de = |tipo: &str, motor: &str, bytes: i64, parametros: Value| {
            let (tipo, motor) = (json!(tipo), json!(motor));
            let receta = Receta {
                tipo: Some(&tipo),
                motor: Some(&motor),
                modelo: &mapa(json!({"bytes": bytes})),
                componentes: &[],
                parametros: &mapa(parametros),
            };
            necesidad_bytes(&receta, || Ok(None), || Ok(0)).ok()
        };
        assert_eq!(
            de("3d", "comfyui", 2 * GIB, json!({"gaussianos": 131_072})),
            Some(11 * GIB)
        );
        assert_eq!(de("3d", "comfyui", 2 * GIB, json!({})), Some(13 * GIB));
        assert_eq!(de("3d", "idol-sdk", 2 * GIB, json!({})), Some(52 * GIB));
        assert_eq!(de("3d", "sculta", 20 * GIB, json!({})), Some(GIB / 2));
        for (lado, gib) in [(512, 1), (1024, 4), (2048, 4)] {
            let parametros = json!({"ancho": lado, "alto": lado});
            assert_eq!(de("imagen", "mflux", 0, parametros), Some(gib * GIB));
        }
    }

    #[test]
    fn editar_una_imagen_cuenta_la_referencia_y_el_resultado() {
        let ancla = (1024, 1024, None);
        let de = |p: Value| geometria(&mapa(p), ancla).ok();
        assert_eq!(de(json!({"megapixeles": 2.25})), Some((4_718_592, 1, 1)));
        assert_eq!(de(json!({"ancho": 512})), Some((512, 1024, 1)));
        assert_eq!(de(json!({"megapixeles": 2})), Some((1024, 1024, 1)));
    }

    #[test]
    fn la_salida_de_vm_stat() {
        let texto = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
                     Pages free:        65536.\nPages inactive:  1000.\nPages free:  131072.\n\
                     Pages wired down: 5.\nPages  free: 9.\n";
        // La última de `free` (2 GiB) más las inactivas: 2,0 GiB con un decimal.
        assert_eq!(leer_vm_stat(texto).ok(), Some(Some(2.0)));
        assert_eq!(leer_vm_stat("Pages free: 5.\n").ok(), Some(None));
        assert_eq!(leer_vm_stat("page size of 4096 bytes\n").ok(), Some(None));
        assert!(leer_vm_stat("page size of 4096 bytes\nPages free: \u{663}.\n").is_err());
    }

    #[test]
    fn el_mensaje_de_lo_que_falta() {
        assert_eq!(en_memoria(10.0), "10 GB");
        assert_eq!(en_memoria(22.46), "22,5 GB");
        let estado = |libre: f64, reserva: Reserva| Disponible {
            vm_stat: Some(40.0),
            bruto: Some(30.0),
            margen: 8.0,
            reserva,
            libre: Some(libre),
        };
        let sin_chats = || Reserva {
            gib: 0.0,
            prefill_largo: None,
            detalle: Vec::new(),
        };
        assert_eq!(
            mensaje_falta_memoria(&estado(22.0, sin_chats()), 24.0),
            "hacen falta 24 GB, hay 30 GB que el sistema puede entregar (vm_stat mide 40 \
             libres o reutilizables), se dejan 8 GB al sistema, quedan 22 GB para generar"
        );
        let chats = |gib: f64, crece: f64| Reserva {
            gib,
            prefill_largo: None,
            detalle: vec![
                mapa(
                    json!({"id": "a", "nombre": "Alfa", "ocupa_gib": 5.0, "crecimiento_gib": crece,
                            "motivo": null}),
                ),
                mapa(
                    json!({"id": "b", "nombre": "", "ocupa_gib": 2.25, "crecimiento_gib": 0.0,
                            "motivo": "sin modelo"}),
                ),
            ],
        };
        assert_eq!(
            mensaje_falta_memoria(&estado(12.0, chats(10.0, 10.0)), 24.0),
            "hacen falta 24 GB, hay 30 GB que el sistema puede entregar (vm_stat mide 40 \
             libres o reutilizables), se reservan 10 GB para que los chats cargados lleguen a su \
             contexto («Alfa» ocupa 5 GB y puede crecer 10 GB hasta su contexto; «b» ocupa 2,2 \
             GB y no necesita crecer (sin modelo)), se dejan 8 GB al sistema, quedan 12 GB para \
             generar"
        );
        assert!(
            mensaje_falta_memoria(&estado(22.0, chats(0.0, 0.05)), 24.0).contains(
                "los chats cargados no reservan más memoria («Alfa» ocupa 5 GB y no necesita crecer"
            )
        );
        let leyendo = Reserva {
            prefill_largo: Some("alfa".to_owned()),
            ..sin_chats()
        };
        assert_eq!(
            veredicto(&estado(30.0, leyendo), 1.0),
            (
                false,
                "«alfa» está leyendo un prompt largo: se espera a que termine".to_owned()
            )
        );
        assert_eq!(
            veredicto(&estado(1.0, sin_chats()), 1.0),
            (true, String::new())
        );
        for libre in [-0.0, -3.0] {
            let sin_sitio = estado(libre, sin_chats());
            assert!(mensaje_falta_memoria(&sin_sitio, 24.0).ends_with("quedan 0 GB para generar"));
        }
    }
}
