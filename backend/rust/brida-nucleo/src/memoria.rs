//! `capacidad` (`gestor_modelos/memoria.py`), la parte medida: la recta de la huella del servidor
//! frente al contexto y el pico de generación, ajustados con las cargas reales de
//! `memoria-modelos.json`. Es lo que la guardia de `mcode-servidor` prevé con `para_la_guardia`.
//! Si no hay medidas suficientes, la estimación por pesos (`estimado`, subida con lo que ya se
//! midió), con la que el menú calcula qué contextos caben (`opciones_contexto`), con su
//! procedencia (`ficha`, la de `capacidad`). La lectura en vivo y la reserva de los chats siguen
//! en el original.
//!
//! La aritmética es la de `CPython`: `sum()` de flotantes con la compensación de Neumaier (3.12+),
//! `max()` que conserva el primero ante empates y `round()` sobre el valor binario exacto.

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::LazyLock;

use serde_json::{Map, Value};

use crate::estado::Fallo;
use crate::memoria_sistema::{presion_memoria, ram_total_gib};
use crate::{RutasBrida, hardware, json_py};

/// `ARCHIVO`: las medidas por modelo y motor, en la carpeta de estado.
pub const ARCHIVO: &str = "memoria-modelos.json";

/// KiB en un GiB: la KV va en KiB por token y la memoria en GiB.
const KIB_POR_GIB: f64 = 1_048_576.0;

/// `ANDAMIAJE_FIJO_GIB` y `ANDAMIAJE_PESOS`: lo que el servidor ocupa además de los pesos.
const ANDAMIAJE_FIJO_GIB: f64 = 1.5;
const ANDAMIAJE_PESOS: f64 = 0.05;
/// `PICO_MIN_GIB` y `PICO_PESOS`: el pico de generación estimado.
const PICO_MIN_GIB: f64 = 0.5;
const PICO_PESOS: f64 = 0.03;
/// KV por token cuando el catálogo no la da.
const KV_DEFECTO: f64 = 32.0;
/// Contexto que se supone si el catálogo no lo da.
pub const CONTEXTO_DEFECTO: i64 = 32_768;
/// `ESCALERA`: los contextos que se miden y se ofrecen, de menor a mayor.
pub const ESCALERA: [i64; 9] = [
    4_096, 8_192, 16_384, 32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576,
];
/// `SPLASH_DEFECTO`: el límite que recibe Splash si la spec no dice nada.
const SPLASH_DEFECTO_GIB: f64 = 40.0;
/// `perfil_rendimiento.RESERVA_EXTRA_GIB`: cuánto más, o menos, que la reserva normal dejan a las apps Económico y Máximo.
const EXTRA_ECONOMICO_GIB: f64 = 8.0;
const EXTRA_MAXIMO_GIB: f64 = -4.0;

/// El modelo medido de un modelo con su motor (`ajustar`): base, KV por token y pico de
/// generación, ya redondeados como el original.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Medido {
    /// GiB de la huella sin contexto.
    pub base_gib: f64,
    /// KiB de KV por token de contexto.
    pub kv_kib_por_token: f64,
    /// GiB que crece al generar por encima de lo que explica la recta.
    pub pico_generacion_gib: f64,
}

impl Medido {
    /// `gib(m, contexto)`: lo previsto a ese contexto, con dos decimales.
    #[must_use]
    pub fn gib(&self, contexto: f64) -> f64 {
        json_py::redondear(
            self.base_gib
                + contexto * self.kv_kib_por_token / KIB_POR_GIB
                + self.pico_generacion_gib,
            2,
        )
    }
}

/// `para_la_guardia(ident, spec, contexto)`: lo previsto con el modelo medido (dos contextos o
/// más y un pico), o `None` para que la guardia use su cálculo de siempre. Como el original, todo
/// lo que lanzaría al leer las medidas acaba en `None`.
///
/// # Errors
///
/// [`Fallo::Original`] si las medidas son un JSON que solo Python lee, o un motor o un número que
/// solo el original convierte igual: responde el original.
pub fn para_la_guardia(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    contexto: f64,
) -> Result<Option<f64>, Fallo> {
    let motor = match spec.get("motor_elegido") {
        Some(elegido) if json_py::verdadero(Some(elegido)) => Some(elegido),
        _ => spec.get("motor"),
    };
    let motor = json_py::str_py(motor).ok_or(Fallo::Original)?;
    let datos = leer(Path::new(&rutas.estado(ARCHIVO)))?;
    match puntos_de(&datos, ident, &motor).and_then(|(puntos, _)| ajustar(puntos)) {
        Ok(Some(m)) => Ok(Some(m.gib(contexto))),
        Ok(None) | Err(Fallo::Excepcion) => Ok(None),
        Err(fallo) => Err(fallo),
    }
}

/// `opciones_contexto(spec, tamanos)`: los tamaños que el modelo admite y que caben con su modelo
/// de memoria bajo el techo de la guardia, sobre la máquina en reposo y con el margen del
/// sistema. Como el original, todo lo que lanzaría da la lista vacía.
///
/// # Errors
///
/// [`Fallo::Original`] con datos que solo el original lee o convierte igual.
pub fn opciones_contexto(
    rutas: &RutasBrida,
    spec: &Map<String, Value>,
    tamanos: &[i64],
) -> Result<Vec<i64>, Fallo> {
    match opciones(rutas, spec, tamanos) {
        Err(Fallo::Excepcion) => Ok(Vec::new()),
        otro => otro,
    }
}

fn opciones(
    rutas: &RutasBrida,
    spec: &Map<String, Value>,
    tamanos: &[i64],
) -> Result<Vec<i64>, Fallo> {
    let perfil = hardware::perfil(rutas).ok_or(Fallo::excepcion())?;
    let techo = operando(perfil.get("techo_wired_gib"))?;
    let reposo = match perfil.get("wired_reposo_gib") {
        valor if json_py::verdadero(valor) => operando(valor)?,
        _ => 0.0,
    };
    let disponible = techo - reposo - margen_sistema_gib(rutas, presion_memoria(rutas))?;
    let ident = match spec.get("id") {
        Some(Value::String(id)) => id.as_str(),
        valor if !json_py::verdadero(valor) => "",
        _ => return Err(Fallo::Original),
    };
    let modelo = modelo(rutas, ident, spec)?;
    let maximo = entero_o(&[spec.get("contexto_max"), spec.get("contexto")], 0)?;
    let Some(modelo) = modelo else {
        return Ok(Vec::new());
    };
    let mut caben = Vec::new();
    for &tamano in tamanos {
        if tamano <= maximo && modelo.gib(exacto(tamano).ok_or(Fallo::Original)?) <= disponible {
            caben.push(tamano);
        }
    }
    Ok(caben)
}

/// `RAM_CON_RESERVA_ENTERA_GIB`: por debajo, el margen es la misma proporción de la memoria.
const RAM_CON_RESERVA_ENTERA_GIB: u32 = 40;

/// `margen_sistema_gib(presion)`: lo que se deja sin modelos para las apps. 8 GiB en normal, 12 en aviso y 20 en crítica
/// desde 40 GB de memoria, y su parte proporcional en un Mac más pequeño. El perfil de rendimiento activo deja más o menos.
///
/// # Errors
///
/// [`Fallo::Original`] si el estado del perfil es un JSON que solo Python lee.
pub fn margen_sistema_gib(rutas: &RutasBrida, presion: Option<u64>) -> Result<f64, Fallo> {
    Ok(margen(ram_total_gib(), presion, extra_del_perfil(rutas)?))
}

fn margen(ram_gib: u64, presion: Option<u64>, extra: f64) -> f64 {
    let base = match presion {
        None | Some(1) => 8.0,
        Some(4) => 20.0,
        Some(_) => 12.0,
    };
    (base + extra) * proporcion_de_reserva(ram_gib)
}

fn extra_del_perfil(rutas: &RutasBrida) -> Result<f64, Fallo> {
    let estado = leer_py(Path::new(&rutas.estado("perfil-rendimiento.json")))?;
    let perfil = estado.as_ref().and_then(|e| e.get("perfil"));
    Ok(match perfil.and_then(Value::as_str) {
        Some("economico") => EXTRA_ECONOMICO_GIB,
        Some("maximo") => EXTRA_MAXIMO_GIB,
        _ => 0.0,
    })
}

/// `presupuesto_gib()`: lo que caben los modelos de este Mac entre todos. Es la única cuenta: la usan lo que se enseña, el
/// reparto entre los que conviven y el contexto automático. `hw` es el perfil del hardware.
///
/// Sale del techo de la memoria fijada ([`hardware::techos`]), menos lo que el sistema ya tiene fijado sin modelos y lo que
/// se deja a las apps. No depende de lo que haya abierto: lo que ocupan los cargados se le resta aparte.
///
/// # Errors
///
/// [`Fallo::Original`] si el estado del perfil de rendimiento o el del hardware solo los lee Python.
pub fn presupuesto_gib(rutas: &RutasBrida, hw: &Map<String, Value>) -> Result<f64, Fallo> {
    let numero = |clave: &str| match hw.get(clave) {
        valor if json_py::verdadero(valor) => operando(valor),
        _ => Ok(0.0),
    };
    let (ram, reposo) = (numero("ram_gib")?, numero("wired_reposo_gib")?);
    let techo = hardware::techos(ram, hardware::tope_gpu_gib(hw), reposo).lleno;
    let margen = (8.0 + extra_del_perfil(rutas)?) * proporcion_de_ram(ram);
    Ok((techo - reposo - margen).max(0.0))
}

fn proporcion_de_reserva(ram_gib: u64) -> f64 {
    match u32::try_from(ram_gib) {
        Ok(ram @ 1..) => proporcion_de_ram(f64::from(ram)),
        _ => 1.0,
    }
}

fn proporcion_de_ram(ram_gib: f64) -> f64 {
    (ram_gib / f64::from(RAM_CON_RESERVA_ENTERA_GIB)).min(1.0)
}

/// El campo de la spec con el que un motor limita su propia memoria (`CAMPO_TOPE`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum CampoTope {
    /// `max_memoria` de Splash.
    MaxMemoria,
    /// `guardia_gb` de oMLX.
    GuardiaGb,
}

impl CampoTope {
    /// El nombre del campo.
    #[must_use]
    pub const fn nombre(self) -> &'static str {
        match self {
            Self::MaxMemoria => "max_memoria",
            Self::GuardiaGb => "guardia_gb",
        }
    }
}

/// `CAMPO_TOPE.get(motor)`.
#[must_use]
pub fn campo_tope(spec: &Map<String, Value>) -> Option<CampoTope> {
    match spec.get("motor").and_then(Value::as_str) {
        Some("splash") => Some(CampoTope::MaxMemoria),
        Some("omlx") => Some(CampoTope::GuardiaGb),
        _ => None,
    }
}

/// `tamano_gib(valor)`: los GiB de un tamaño como lo lee Splash («64G», «2.5g», «900M»).
fn tamano_gib(texto: &str) -> Option<f64> {
    let texto = texto.trim().to_uppercase();
    let cifras = texto
        .find(|c: char| !c.is_ascii_digit() && c != '.')
        .unwrap_or(texto.len());
    let (numero, unidad) = texto.split_at(cifras);
    let partes: Vec<&str> = numero.split('.').collect();
    if partes.len() > 2 || partes.iter().any(|p| p.is_empty()) {
        return None;
    }
    let por_unidad = match unidad {
        "K" | "KB" | "KIB" => 1.0 / KIB_POR_GIB,
        "M" | "MB" | "MIB" => 1.0 / 1024.0,
        "G" | "GB" | "GIB" => 1.0,
        _ => return None,
    };
    numero.parse::<f64>().ok().map(|n| n * por_unidad)
}

/// `tope_propio_gib(spec, ram)`: el límite de memoria que el motor de `spec` se pone a sí mismo, o
/// `None` si no tiene o es automático.
///
/// # Errors
///
/// [`Fallo::Original`] con un valor que solo el original convierte igual.
pub fn tope_propio_gib(spec: &Map<String, Value>, ram_gib: f64) -> Result<Option<f64>, Fallo> {
    let dado = |clave: &str| spec.get(clave).filter(|v| json_py::verdadero(Some(v)));
    match campo_tope(spec) {
        None => Ok(None),
        Some(CampoTope::MaxMemoria) => match dado("max_memoria") {
            None => Ok(Some(SPLASH_DEFECTO_GIB)),
            valor => Ok(tamano_gib(&json_py::str_py(valor).ok_or(Fallo::Original)?)),
        },
        Some(CampoTope::GuardiaGb) => {
            if let Some(guardia) = dado("guardia_gb") {
                return guardia
                    .as_i64()
                    .and_then(exacto)
                    .map(Some)
                    .ok_or(Fallo::Original);
            }
            let pesos = match dado("pesos_gib") {
                None => 16.0,
                Some(valor) => valor.as_f64().ok_or(Fallo::Original)?,
            };
            Ok(Some(
                (ram_gib * 0.75).min(pesos * 1.5 + 76.0).max(16.0).trunc(),
            ))
        }
    }
}

/// `max(1, int(spec.get("parallel_slots") or 1))`.
///
/// # Errors
///
/// [`Fallo::Original`] si no es un entero.
pub fn peticiones(spec: &Map<String, Value>) -> Result<i64, Fallo> {
    Ok(entero_o(&[spec.get("parallel_slots")], 1)?.max(1))
}

/// Si el contexto de la spec es el de cada petición y no el que comparten todas.
#[must_use]
pub fn por_peticion(spec: &Map<String, Value>) -> bool {
    json_py::verdadero(spec.get("perfil_aplicado"))
        || json_py::verdadero(spec.get("contexto_por_peticion"))
}

/// `TOPE_SIN_COMPARTIR`: si cada petición ocupa su contexto dentro del tope del motor. En Splash lo
/// comparten.
#[must_use]
pub fn tope_sin_compartir(spec: &Map<String, Value>) -> bool {
    campo_tope(spec) == Some(CampoTope::GuardiaGb)
}

/// `spec_total(spec)`: la spec con el contexto de todas sus peticiones, que es el que ocupa la caché
/// KV del modelo cargado. En oMLX cada petición ocupa siempre el suyo.
///
/// # Errors
///
/// [`Fallo::Original`] si el contexto o las peticiones no son enteros.
pub fn spec_total(spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    let mut contexto = entero_o(&[spec.get("contexto")], 0)?;
    if por_peticion(spec) || tope_sin_compartir(spec) {
        contexto = contexto
            .checked_mul(peticiones(spec)?)
            .ok_or(Fallo::Original)?;
    }
    let mut total = spec.clone();
    total.insert("contexto".into(), contexto.into());
    for clave in ["perfil_aplicado", "contexto_por_peticion"] {
        total.insert(clave.into(), false.into());
    }
    Ok(total)
}

/// `dentro_del_tope(spec)`: la spec con el contexto que tiene que caber dentro del tope propio de su
/// motor: en oMLX, el de todas sus peticiones; en Splash basta con el de una.
///
/// # Errors
///
/// Los de [`spec_total`].
pub fn dentro_del_tope(spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    if tope_sin_compartir(spec) {
        spec_total(spec)
    } else {
        Ok(spec.clone())
    }
}

/// De dónde sale el modelo de memoria de un modelo (`fuente`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Fuente {
    /// Dos contextos medidos o más y un pico: la recta ajustada.
    Medido,
    /// Un solo contexto medido: la KV estimada, la base y el pico subidos hasta lo medido.
    MedidoEnUnContexto,
    /// Por pesos.
    Estimado,
    /// Por pesos, con la base subida hasta lo que la guardia midió al cargarlo.
    EstimadoConMedidaPrevia,
    /// Sin pesos ni medidas.
    Desconocido,
}

impl Fuente {
    /// El texto que publica el original.
    #[must_use]
    pub fn texto(self) -> &'static str {
        match self {
            Self::Medido => "medido",
            Self::MedidoEnUnContexto => "medido en un contexto",
            Self::Estimado => "estimado",
            Self::EstimadoConMedidaPrevia => "estimado con una medida previa",
            Self::Desconocido => "desconocido",
        }
    }
}

/// `modelo(ident, spec)` entero: lo previsto (`None` si se desconoce) y de dónde sale.
#[derive(Debug, Clone, PartialEq)]
pub struct Ficha {
    /// De dónde sale.
    pub fuente: Fuente,
    /// Base, KV y pico; `None` sin pesos ni medidas.
    pub medido: Option<Medido>,
    /// KiB de KV por token (la estimada también cuando se desconoce el resto).
    pub kv_kib_por_token: f64,
    /// Cuántos puntos hay en las medidas del modelo con su motor, válidos o no.
    pub puntos: usize,
    /// `actualizado` del registro de medidas cuando se usan, tal cual; si no, nulo.
    pub calibrado: Value,
}

/// `modelo(ident, spec)`: el medido si hay dos contextos y un pico; si no, el estimado por pesos,
/// subido con la medida previa de la guardia y con los puntos de un solo contexto. `None` si no
/// hay pesos con los que estimar.
///
/// # Errors
///
/// `Excepcion` donde el original lanzaría al leer las medidas; `Original` con datos que solo él
/// lee o convierte igual.
pub fn modelo(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
) -> Result<Option<Medido>, Fallo> {
    ficha(rutas, ident, spec).map(|f| f.medido)
}

/// [`modelo`] con su procedencia: la fuente, los puntos medidos y la fecha de la calibración.
///
/// # Errors
///
/// Los de [`modelo`].
pub fn ficha(rutas: &RutasBrida, ident: &str, spec: &Map<String, Value>) -> Result<Ficha, Fallo> {
    let motor = motor_de(spec)?;
    let datos = leer(Path::new(&rutas.estado(ARCHIVO)))?;
    let (puntos, actualizado) = puntos_de(&datos, ident, &motor)?;
    let calibrado = actualizado.cloned().unwrap_or(Value::Null);
    if let Some(medido) = ajustar(puntos)? {
        return Ok(Ficha {
            fuente: Fuente::Medido,
            medido: Some(medido),
            kv_kib_por_token: medido.kv_kib_por_token,
            puntos: puntos.len(),
            calibrado,
        });
    }
    let previa = medida_previa(rutas, ident, spec)?;
    let kv = kv_estimada(spec)?;
    let Some((estimado, con_previa)) = estimado(spec, kv, previa)? else {
        return Ok(Ficha {
            fuente: Fuente::Desconocido,
            medido: None,
            kv_kib_por_token: kv,
            puntos: puntos.len(),
            calibrado: Value::Null,
        });
    };
    let validos = validos(puntos)?;
    if validos.is_empty() {
        return Ok(Ficha {
            fuente: if con_previa {
                Fuente::EstimadoConMedidaPrevia
            } else {
                Fuente::Estimado
            },
            medido: Some(estimado),
            kv_kib_por_token: kv,
            puntos: puntos.len(),
            calibrado: Value::Null,
        });
    }
    let base = maximo(
        estimado.base_gib,
        mayor(validos.iter().map(|p| p.huella - p.x * kv / KIB_POR_GIB)),
    );
    let exceso = mayor(
        validos
            .iter()
            .map(|p| (p.huella + p.pico.unwrap_or(0.0)) - (base + p.x * kv / KIB_POR_GIB)),
    );
    Ok(Ficha {
        fuente: Fuente::MedidoEnUnContexto,
        medido: Some(Medido {
            base_gib: json_py::redondear(base, 3),
            kv_kib_por_token: kv,
            pico_generacion_gib: json_py::redondear(
                maximo(estimado.pico_generacion_gib, maximo(0.0, exceso)),
                3,
            ),
        }),
        kv_kib_por_token: kv,
        puntos: puntos.len(),
        calibrado,
    })
}

/// Lo que la guardia midió al cargarlo (`wired-medido.json`), si su ficha deja usarlo.
fn medida_previa(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
) -> Result<Option<f64>, Fallo> {
    let previas = leer_py(&ruta_compartida(rutas, "wired-medido.json"))?
        .filter(|p| json_py::verdadero(Some(p)))
        .unwrap_or_else(|| Value::Object(Map::new()));
    if json_py::verdadero(spec.get("medir").or(Some(&Value::Bool(true)))) {
        numero(previas.as_object().ok_or(Fallo::excepcion())?.get(ident))
    } else {
        Ok(None)
    }
}

/// `al_usar_gib(ident, spec, reservado, ocupa)`: lo que puede llegar a ocupar al contestar un modelo encendido: lo que se le
/// reservó al cargarlo o, si no consta, el límite de su motor o lo previsto con su contexto. Nunca menos de lo que ocupa ya.
///
/// # Errors
///
/// Los de [`tope_propio_gib`] y [`ficha`].
pub fn al_usar_gib(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    reservado: Option<f64>,
    ocupa: f64,
    ram_gib: f64,
) -> Result<Option<f64>, Fallo> {
    let con_algo = |gib: Option<f64>| gib.filter(|g| *g != 0.0);
    let tope = || tope_propio_gib(spec, ram_gib).map(con_algo);
    let previsto = if let Some(gib) = con_algo(reservado).map_or_else(tope, |gib| Ok(Some(gib)))? {
        Some(gib)
    } else {
        let contexto = entero_o(&[spec.get("contexto")], CONTEXTO_DEFECTO)?;
        let contexto = exacto(contexto).ok_or(Fallo::Original)?;
        con_algo(ficha(rutas, ident, spec)?.medido.map(|m| m.gib(contexto)))
    };
    Ok(previsto.map(|gib| json_py::redondear(maximo(gib, ocupa), 1)))
}

/// `en_reposo(spec, ocupa, trabajando)` de un modelo que no trabaja: si ha soltado sus pesos hasta que alguien lo use, que es
/// ocupar menos de la mitad de lo que pesan.
///
/// # Errors
///
/// `Original` con unos pesos que no caben exactos.
pub fn solto_sus_pesos(spec: &Map<String, Value>, ocupa: Option<f64>) -> Result<bool, Fallo> {
    let pesos = numero(spec.get("pesos_gib"))?.filter(|p| *p != 0.0);
    Ok(ocupa
        .zip(pesos)
        .is_some_and(|(ocupa, pesos)| ocupa < pesos / 2.0))
}

/// Con cuánto enciende Brida un modelo con su contexto ([`al_encender_gib`]).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AlEncender {
    /// Con todas sus peticiones.
    pub entero: f64,
    /// Lo menos con lo que lo deja entrar junto a otros: con una, si se pueden bajar.
    pub minimo: f64,
}

/// `al_encender_gib(ident, spec, m, …)`: lo que prevé la guardia, sin el pico al contestar, o el límite de memoria de su
/// motor si está fijado; uno sin fijar baja hasta lo que tiene que caber dentro. `ficha` es la de [`ficha`].
///
/// # Errors
///
/// Los de [`ficha`] y los de leer la spec.
pub fn al_encender_gib(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    ficha: &Ficha,
    ram_gib: f64,
    fijados: &BTreeSet<&'static str>,
) -> Result<Option<AlEncender>, Fallo> {
    let tope = tope_propio_gib(spec, ram_gib)?;
    if let Some(tope) = tope
        && campo_tope(spec).is_some_and(|campo| fijados.contains(campo.nombre()))
    {
        return Ok(Some(AlEncender {
            entero: tope,
            minimo: tope,
        }));
    }
    let Some(entero) = previsto_gib(rutas, ident, spec, ficha, tope)? else {
        return Ok(None);
    };
    // El reparto no toca las peticiones fijadas, salvo dentro del límite de un motor que lo tiene.
    let minimo = if tope.is_none() && fijados.contains("parallel_slots") {
        entero
    } else {
        let mut una = spec.clone();
        una.insert("parallel_slots".into(), 1.into());
        previsto_gib(rutas, ident, &una, ficha, tope)?
            .filter(|gib| *gib != 0.0)
            .unwrap_or(entero)
    };
    Ok(Some(AlEncender { entero, minimo }))
}

fn previsto_gib(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    ficha: &Ficha,
    tope: Option<f64>,
) -> Result<Option<f64>, Fallo> {
    let Some(medido) = ficha.medido else {
        return Ok(None);
    };
    let entera = if tope.is_none() {
        spec_total(spec)?
    } else {
        dentro_del_tope(spec)?
    };
    let contexto = entero_o(&[entera.get("contexto")], CONTEXTO_DEFECTO)?;
    let contexto = exacto(contexto).ok_or(Fallo::Original)?;
    let previa = medida_previa(rutas, ident, spec)?.filter(|p| *p != 0.0);
    let pide = if ficha.fuente == Fuente::Medido {
        medido.gib(contexto)
    } else if let Some(previa) = previa {
        previa
    } else {
        let Some((estimado, _)) = estimado(&entera, kv_estimada(&entera)?, None)? else {
            return Ok(None);
        };
        estimado.base_gib + contexto * estimado.kv_kib_por_token / KIB_POR_GIB
    };
    Ok(Some(json_py::redondear(
        tope.map_or(pide, |tope| pide.min(tope)),
        2,
    )))
}

/// `_f(spec["kv_kib_por_token"]) or 32.0`: la KV por token del catálogo, o la de omisión.
fn kv_estimada(spec: &Map<String, Value>) -> Result<f64, Fallo> {
    Ok(numero(spec.get("kv_kib_por_token"))?
        .filter(|kv| *kv != 0.0)
        .unwrap_or(KV_DEFECTO))
}

/// `estimado(spec, medida_previa_gib)`: pesos más andamiaje, la KV del catálogo y el pico; si la
/// guardia ya midió más a su contexto, la base sube hasta lo medido (y lo dice). `None` sin pesos.
fn estimado(
    spec: &Map<String, Value>,
    kv: f64,
    previa: Option<f64>,
) -> Result<Option<(Medido, bool)>, Fallo> {
    let Some(pesos) = numero(spec.get("pesos_gib"))? else {
        return Ok(None);
    };
    let mut base = pesos + ANDAMIAJE_FIJO_GIB + ANDAMIAJE_PESOS * pesos;
    let pico = maximo(PICO_MIN_GIB, PICO_PESOS * pesos);
    let contexto = entero_o(&[spec.get("contexto")], CONTEXTO_DEFECTO)?;
    let kv_al_contexto = exacto(contexto).ok_or(Fallo::Original)? * kv / KIB_POR_GIB;
    let con_previa = previa.is_some_and(|p| p != 0.0 && p > base + kv_al_contexto);
    if let Some(previa) = previa.filter(|_| con_previa) {
        base = previa - kv_al_contexto;
    }
    Ok(Some((
        Medido {
            base_gib: json_py::redondear(base, 3),
            kv_kib_por_token: kv,
            pico_generacion_gib: json_py::redondear(pico, 3),
        },
        con_previa,
    )))
}

/// `motor_elegido or motor` como texto (`str()`); una lista o un objeto solo los escribe Python.
fn motor_de(spec: &Map<String, Value>) -> Result<String, Fallo> {
    let motor = match spec.get("motor_elegido") {
        Some(elegido) if json_py::verdadero(Some(elegido)) => Some(elegido),
        _ => spec.get("motor"),
    };
    json_py::str_py(motor).ok_or(Fallo::Original)
}

/// `rutas.ruta_compartida(nombre)`: la copia propia si existe; si no, la heredada.
fn ruta_compartida(rutas: &RutasBrida, nombre: &str) -> std::path::PathBuf {
    let propia = Path::new(rutas.home())
        .join(".gestor-modelos-app")
        .join(nombre);
    if propia.exists() {
        propia
    } else {
        Path::new(rutas.home()).join(".minimax").join(nombre)
    }
}

/// `util.leer_json(ruta)`: el valor, o `None` si falta, no es UTF-8 o no es JSON.
fn leer_py(ruta: &Path) -> Result<Option<Value>, Fallo> {
    match std::fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => json_py::cargar(&texto),
        _ => Ok(None),
    }
}

/// `_maximo(m, tope_ctx, disponible)`: el mayor contexto de la escalera, hasta `tope`, cuya
/// memoria prevista cabe en `disponible`.
#[must_use]
pub fn maximo_contexto(modelo: &Medido, tope: i64, disponible: f64) -> Option<i64> {
    ESCALERA
        .into_iter()
        .take_while(|c| *c <= tope)
        .filter(|c| exacto(*c).is_some_and(|x| modelo.gib(x) <= disponible))
        .last()
}

/// Un número de una cuenta de Python (`techo - reposo`): los booleanos cuentan como 0 y 1; lo
/// demás lanza `TypeError`.
///
/// # Errors
///
/// `Excepcion` con lo que no es un número; `Original` con un entero que no cabe exacto.
pub fn operando(valor: Option<&Value>) -> Result<f64, Fallo> {
    match valor {
        Some(Value::Bool(b)) => Ok(f64::from(u8::from(*b))),
        Some(Value::Number(_)) => numero(valor)?.ok_or(Fallo::Original),
        _ => Err(Fallo::excepcion()),
    }
}

/// `int(a or b or … or defecto)`: el primer valor verdadero convertido con `int()`.
///
/// # Errors
///
/// `Fallo::Excepcion` donde `int()` lanza y `Fallo::Original` con lo que solo Python lee igual.
pub fn entero_o(valores: &[Option<&Value>], defecto: i64) -> Result<i64, Fallo> {
    let Some(valor) = valores
        .iter()
        .copied()
        .find(|v| json_py::verdadero(*v))
        .flatten()
    else {
        return Ok(defecto);
    };
    match valor {
        Value::Bool(b) => Ok(i64::from(*b)),
        Value::Number(n) => match (n.as_i64(), n.as_f64()) {
            (Some(i), _) => Ok(i),
            // `int()` de un flotante trunca; uno enorme o no finito lo deja al original.
            (None, Some(x)) if x.is_finite() && x.abs() < 9.0e15 => format!("{:.0}", x.trunc())
                .parse()
                .map_err(|_| Fallo::Original),
            _ => Err(Fallo::Original),
        },
        Value::String(texto) => {
            let limpio = texto.trim_matches([' ', '\t', '\n', '\r']);
            let digitos = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
            if !digitos.is_empty() && digitos.bytes().all(|b| b.is_ascii_digit()) {
                limpio.parse().map_err(|_| Fallo::Original)
            } else {
                // `int()` admite `_`, espacios Unicode y dígitos de otras escrituras.
                Err(Fallo::Original)
            }
        }
        Value::Null | Value::Array(_) | Value::Object(_) => Err(Fallo::excepcion()),
    }
}

/// `_leer()`: las medidas, o un objeto vacío si faltan, no se leen o no son un objeto.
fn leer(ruta: &Path) -> Result<Value, Fallo> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Ok(Value::Object(Map::new()));
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(Value::Object(Map::new()));
    };
    let datos: Value = serde_json::from_str(&texto).map_err(|_| Fallo::Original)?;
    if !json_py::fiel(&datos) {
        return Err(Fallo::Original);
    }
    Ok(if datos.is_object() {
        datos
    } else {
        Value::Object(Map::new())
    })
}

/// `registro.get("puntos") or []` del modelo y el motor, y su `actualizado`; `Excepcion` donde el
/// original lanzaría (una entrada o un registro que no son objetos, unos puntos que no son una
/// lista).
fn puntos_de<'d>(
    datos: &'d Value,
    ident: &str,
    motor: &str,
) -> Result<(&'d [Value], Option<&'d Value>), Fallo> {
    static VACIO: LazyLock<Value> = LazyLock::new(|| Value::Object(Map::new()));
    let entrada = verdadero_o(datos.get(ident), &VACIO);
    let registro = verdadero_o(
        entrada.as_object().ok_or(Fallo::excepcion())?.get(motor),
        &VACIO,
    );
    let registro = registro.as_object().ok_or(Fallo::excepcion())?;
    let puntos: &[Value] = match registro.get("puntos") {
        Some(Value::Array(puntos)) => puntos,
        puntos if json_py::verdadero(puntos) => return Err(Fallo::excepcion()),
        _ => &[],
    };
    Ok((puntos, registro.get("actualizado")))
}

/// `valor or defecto`.
fn verdadero_o<'a>(valor: Option<&'a Value>, defecto: &'a Value) -> &'a Value {
    valor
        .filter(|v| json_py::verdadero(Some(v)))
        .unwrap_or(defecto)
}

/// Un punto válido: su contexto (entero, `True` cuenta como 1) también como flotante, su huella y
/// su pico.
struct Punto {
    contexto: i64,
    x: f64,
    huella: f64,
    pico: Option<f64>,
}

/// Los puntos con contexto entero y huella numérica.
///
/// # Errors
///
/// `Excepcion` si un punto no es un objeto; `Original` con números que no caben exactos.
fn validos(puntos: &[Value]) -> Result<Vec<Punto>, Fallo> {
    let mut validos = Vec::new();
    for punto in puntos {
        let punto = punto.as_object().ok_or(Fallo::excepcion())?;
        if let (Some(contexto), Some(huella)) = (
            entero(punto.get("contexto"))?,
            numero(punto.get("huella_gib"))?,
        ) {
            validos.push(Punto {
                contexto,
                x: exacto(contexto).ok_or(Fallo::Original)?,
                huella,
                pico: numero(punto.get("pico_gib"))?,
            });
        }
    }
    Ok(validos)
}

/// `ajustar(puntos)`: la recta por mínimos cuadrados de la huella tras cargar frente al contexto,
/// subida hasta el punto más alto, y el pico que la recta no explica. `None` sin dos contextos
/// distintos o sin ningún pico.
///
/// # Errors
///
/// `Excepcion` si un punto no es un objeto; `Original` con números que no caben exactos.
pub fn ajustar(puntos: &[Value]) -> Result<Option<Medido>, Fallo> {
    let validos = validos(puntos)?;
    let mut hay_pico = false;
    for punto in puntos.iter().filter_map(Value::as_object) {
        hay_pico |= numero(punto.get("pico_gib"))?.is_some();
    }
    let mut distintos: Vec<i64> = validos.iter().map(|p| p.contexto).collect();
    distintos.sort_unstable();
    distintos.dedup();
    if distintos.len() < 2 || !hay_pico {
        return Ok(None);
    }
    let xs: Vec<f64> = validos.iter().map(|p| p.x).collect();
    let suma_x: i64 = validos.iter().map(|p| p.contexto).sum();
    let n = exacto(i64::try_from(validos.len()).map_err(|_| Fallo::Original)?)
        .ok_or(Fallo::Original)?;
    let mx = exacto(suma_x).ok_or(Fallo::Original)? / n;
    let my = suma(validos.iter().map(|p| p.huella)) / n;
    let sxx = suma(xs.iter().map(|x| (x - mx).powi(2)));
    let pendiente = if sxx == 0.0 {
        0.0
    } else {
        suma(
            xs.iter()
                .zip(&validos)
                .map(|(x, p)| (x - mx) * (p.huella - my)),
        ) / sxx
    };
    let pendiente = maximo(pendiente, 0.0);
    let mut base = my - pendiente * mx;
    let bajo_la_recta = mayor(
        xs.iter()
            .zip(&validos)
            .map(|(x, p)| p.huella - (base + pendiente * x)),
    );
    base += maximo(0.0, bajo_la_recta);
    let exceso = mayor(
        xs.iter()
            .zip(&validos)
            .map(|(x, p)| (p.huella + p.pico.unwrap_or(0.0)) - (base + pendiente * x)),
    );
    Ok(Some(Medido {
        base_gib: json_py::redondear(base, 3),
        kv_kib_por_token: json_py::redondear(pendiente * KIB_POR_GIB, 2),
        pico_generacion_gib: json_py::redondear(maximo(0.0, exceso), 3),
    }))
}

/// `isinstance(v, int)` y su valor (`True` es 1); `None` si no es entero.
fn entero(valor: Option<&Value>) -> Result<Option<i64>, Fallo> {
    match valor {
        Some(Value::Bool(b)) => Ok(Some(i64::from(*b))),
        Some(Value::Number(n)) if n.is_i64() => Ok(n.as_i64()),
        Some(Value::Number(n)) if n.is_u64() => Err(Fallo::Original),
        _ => Ok(None),
    }
}

/// `_f(v)`: el número como flotante si es entero o flotante (nunca un booleano).
fn numero(valor: Option<&Value>) -> Result<Option<f64>, Fallo> {
    match valor {
        Some(Value::Number(n)) if n.is_f64() => Ok(n.as_f64()),
        Some(Value::Number(n)) => n.as_i64().and_then(exacto).map(Some).ok_or(Fallo::Original),
        _ => Ok(None),
    }
}

/// El entero como flotante si la conversión es exacta (menos de 2^53 en valor absoluto).
#[must_use]
pub fn exacto(n: i64) -> Option<f64> {
    /// 2^26: la mitad de los 52 bits de mantisa, para partir el entero en dos `i32`.
    const MITAD: i64 = 1 << 26;
    if n.unsigned_abs() >= 1 << 53 {
        return None;
    }
    let alto = i32::try_from(n.div_euclid(MITAD)).ok()?;
    let bajo = i32::try_from(n.rem_euclid(MITAD)).ok()?;
    Some(f64::from(alto) * 67_108_864.0 + f64::from(bajo))
}

/// `sum()` de flotantes de `CPython` 3.12+: el primero tal cual (sumado al 0 inicial) y el resto
/// con la compensación de Neumaier, que se añade al final si es finita y no nula.
#[must_use]
pub fn suma(valores: impl Iterator<Item = f64>) -> f64 {
    let mut valores = valores;
    let Some(primero) = valores.next() else {
        return 0.0;
    };
    let mut total = 0.0 + primero;
    let mut compensacion = 0.0;
    for x in valores {
        let t = total + x;
        if total.abs() >= x.abs() {
            compensacion += (total - t) + x;
        } else {
            compensacion += (x - t) + total;
        }
        total = t;
    }
    if compensacion != 0.0 && compensacion.is_finite() {
        total += compensacion;
    }
    total
}

/// `max(a, b)` de Python: `b` solo si es mayor que `a`.
fn maximo(a: f64, b: f64) -> f64 {
    if b > a { b } else { a }
}

/// `max(iterable)` de Python sobre una secuencia no vacía: se queda con el primero de los mayores.
fn mayor(valores: impl Iterator<Item = f64>) -> f64 {
    valores.reduce(maximo).unwrap_or(f64::NEG_INFINITY)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn ajuste(puntos: &Value) -> Option<Medido> {
        ajustar(puntos.as_array().map_or(&[][..], Vec::as_slice))
            .ok()
            .flatten()
    }

    #[test]
    fn un_modelo_que_solto_sus_pesos_esta_en_reposo() {
        let spec = |pesos: Value| {
            json!({ "pesos_gib": pesos })
                .as_object()
                .cloned()
                .unwrap_or_default()
        };
        let casos = [
            (json!(17.0), Some(0.9), true),
            (json!(17.0), Some(19.1), false),
            (json!(17.0), Some(8.5), false),
            (json!(17.0), None, false),
            (Value::Null, Some(0.9), false),
            (json!(0), Some(0.0), false),
        ];
        for (pesos, ocupa, reposa) in casos {
            assert_eq!(solto_sus_pesos(&spec(pesos), ocupa), Ok(reposa));
        }
    }

    #[test]
    fn un_mac_pequeno_reserva_la_misma_proporcion() {
        assert!((proporcion_de_reserva(16) - 0.4).abs() < f64::EPSILON);
        for ram in [0, 40, 128] {
            assert!((proporcion_de_reserva(ram) - 1.0).abs() < f64::EPSILON);
        }
    }

    #[test]
    fn la_memoria_para_modelos_sale_del_techo_y_del_perfil_activo() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("presupuesto");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let hw = |ram: f64, tope: f64, reposo: f64| json!({"ram_gib": ram, "tope_gpu_gib": tope, "wired_reposo_gib": reposo});
        let presupuesto = |hw: &Value| {
            let hw = hw.as_object().expect("un objeto");
            json_py::redondear(presupuesto_gib(&rutas, hw).expect("se puede calcular"), 1)
        };
        // Los mismos Mac que `test_presupuesto_modelos.py`.
        let de_128 = hw(128.0, 107.5, 3.2);
        assert_eq!(presupuesto(&de_128), 92.8);
        assert_eq!(presupuesto(&hw(64.0, 53.8, 3.2)), 40.8);
        assert_eq!(presupuesto(&hw(16.0, 11.8, 3.0)), 6.8);
        assert_eq!(presupuesto(&hw(128.0, 60.0, 3.2)), 52.0);
        for (perfil, esperado) in [("economico", 84.8), ("maximo", 96.8), ("equilibrado", 92.8)] {
            let ruta = rutas.estado("perfil-rendimiento.json");
            crate::util::guardar_json(Path::new(&ruta), &json!({"perfil": perfil}), None)
                .expect("semilla");
            assert_eq!(presupuesto(&de_128), esperado, "{perfil}");
        }
    }

    #[test]
    fn lo_que_pide_al_encenderse() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("al-encender");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let base = json!({"motor": "splash", "pesos_gib": 20.0, "kv_kib_por_token": 16, "contexto": 524_288,
                          "parallel_slots": 8, "contexto_por_peticion": true, "max_memoria": "36G"});
        let con = |cambios: Value| {
            let mut spec = base.as_object().expect("un objeto").clone();
            spec.extend(cambios.as_object().expect("un objeto").clone());
            spec
        };
        let pide = |spec: &Map<String, Value>, fijados: &[&'static str]| {
            let ficha = ficha(&rutas, "x", spec).expect("una ficha");
            let fijados = fijados.iter().copied().collect();
            al_encender_gib(&rutas, "x", spec, &ficha, 128.0, &fijados)
                .expect("se puede calcular")
                .map(|p| (p.entero, p.minimo))
        };
        // Las mismas cifras que `test_lo_que_pide_al_encenderse` en Python.
        let splash = con(json!({}));
        assert_eq!(pide(&splash, &[]), Some((30.5, 30.5)));
        assert_eq!(pide(&splash, &["max_memoria"]), Some((36.0, 36.0)));
        let llamacpp = json!({"motor": "llamacpp", "contexto": 65_536, "parallel_slots": 2});
        let suyo = con(llamacpp.clone());
        assert_eq!(pide(&suyo, &[]), Some((24.5, 23.5)));
        assert_eq!(pide(&suyo, &["parallel_slots"]), Some((24.5, 24.5)));
        let mut omlx = con(llamacpp);
        omlx.extend([
            ("motor".to_owned(), json!("omlx")),
            ("guardia_gb".to_owned(), json!(60)),
        ]);
        assert_eq!(pide(&omlx, &["parallel_slots"]), Some((24.5, 23.5)));
        let sin_pesos = json!({"motor": "llamacpp", "contexto": 8192});
        assert_eq!(pide(sin_pesos.as_object().expect("un objeto"), &[]), None);
        let previa = ruta_compartida(&rutas, "wired-medido.json");
        std::fs::create_dir_all(previa.parent().expect("una carpeta")).expect("carpeta");
        std::fs::write(&previa, r#"{"x": 23.0}"#).expect("semilla");
        assert_eq!(pide(&suyo, &[]), Some((23.0, 23.0)));
    }

    #[test]
    fn sin_dos_contextos_o_sin_pico_no_hay_modelo_medido() {
        let un_contexto = json!([{"contexto": 4096, "huella_gib": 5.0, "pico_gib": 1.0},
                                 {"contexto": 4096, "huella_gib": 5.5, "pico_gib": null}]);
        assert_eq!(ajuste(&un_contexto), None);
        let sin_pico =
            json!([{"contexto": 4096, "huella_gib": 5.0}, {"contexto": 8192, "huella_gib": 6.0}]);
        assert_eq!(ajuste(&sin_pico), None);
    }

    #[test]
    fn la_recta_pasa_por_dos_puntos_y_el_pico_es_lo_que_no_explica() {
        // 1 GiB más cada 4096 tokens: 256 KiB por token; el pico sobra 0,5 GiB en la carga de 8K.
        let puntos = json!([{"contexto": 4096, "huella_gib": 5.0, "pico_gib": null},
                            {"contexto": 8192, "huella_gib": 6.0, "pico_gib": 0.5}]);
        let m = ajuste(&puntos).unwrap_or(Medido {
            base_gib: 0.0,
            kv_kib_por_token: 0.0,
            pico_generacion_gib: 0.0,
        });
        assert_eq!(m.base_gib, 4.0);
        assert_eq!(m.kv_kib_por_token, 256.0);
        assert_eq!(m.pico_generacion_gib, 0.5);
        assert_eq!(m.gib(32768.0), 12.5);
    }

    #[test]
    fn cuatro_puntos_dan_lo_mismo_que_el_original() {
        // Valores de `memoria.ajustar` y `memoria.gib` con Python 3.12.
        let puntos = json!([{"contexto": 4096, "huella_gib": 5.13, "pico_gib": 0.37},
                            {"contexto": 32768, "huella_gib": 9.71},
                            {"contexto": 131_072, "huella_gib": 21.3, "pico_gib": 1.1},
                            {"contexto": 8192, "huella_gib": 5.9}]);
        let m = ajuste(&puntos);
        assert_eq!(
            m,
            Some(Medido {
                base_gib: 5.597,
                kv_kib_por_token: 131.61,
                pico_generacion_gib: 0.351
            })
        );
        assert_eq!(
            m.map(|m| (m.gib(65536.0), m.gib(4096.0))),
            Some((14.17, 6.46))
        );
    }

    #[test]
    fn un_punto_que_no_es_objeto_lanza_y_un_booleano_cuenta_como_contexto_uno() {
        assert_eq!(ajustar(&[json!(3)]), Err(Fallo::Excepcion));
        let puntos = json!([{"contexto": true, "huella_gib": 1.0, "pico_gib": 0.0},
                            {"contexto": 2, "huella_gib": 2.0}]);
        assert!(ajuste(&puntos).is_some());
    }

    #[test]
    fn la_suma_compensa_como_cpython() {
        // Sin compensar daría 0.0: es el caso que motivó el cambio de `sum()` en 3.12.
        assert_eq!(suma([1e100, 1.0, -1e100].into_iter()), 1.0);
        assert_eq!(suma([0.1, 0.2, 0.3].into_iter()), 0.6);
    }

    #[test]
    fn la_conversion_exacta_cubre_negativos_y_rechaza_lo_que_redondearia() {
        assert_eq!(exacto(-5), Some(-5.0));
        assert_eq!(exacto(131_072), Some(131_072.0));
        assert_eq!(exacto(1 << 53), None);
    }
}
