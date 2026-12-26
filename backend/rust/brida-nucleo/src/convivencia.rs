//! Los modelos cargados a la vez y el presupuesto de memoria que comparten
//! (`gestor_modelos/convivencia.py`).
//!
//! `cargas.json` guarda con qué configuración arrancó cada modelo que sigue cargado, ligada al PID y
//! a la marca de inicio de su proceso, para que caduque sola cuando se apaga. Quien va a arrancar un
//! modelo apunta la suya con [`turno`] tomado, antes de cargar: dos arranques simultáneos se ven
//! entre sí aunque ninguno responda todavía.
//!
//! [`repartir`] decide sin tocar nada: si la suma pasa del presupuesto, el que entra baja su tope
//! propio o sus peticiones simultáneas; el contexto y lo que fijó la persona no se tocan. Si ni así
//! cabe, espera y dice por qué. Antes quita lo que Brida añadió a la configuración del modelo si la
//! guardia de memoria no lo admite. Las pruebas de un modelo se apuntan aparte: ocupan memoria, pero
//! no son su carga.

use std::collections::BTreeSet;
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value, json};

use crate::cantidades::cifra;
use crate::estado::Fallo;
use crate::memoria::{self, CampoTope};
use crate::{Cerrojo, Error, RutasBrida, idioma, json_py, memoria_sistema, util};

type Spec = Map<String, Value>;

/// `CONFIGURACION`: los campos de la spec que cambian el rendimiento de un modelo cargado.
const CONFIGURACION: [&str; 5] = [
    "contexto",
    "parallel_slots",
    "cache_type_k",
    "max_memoria",
    "guardia_gb",
];

/// Los campos con los que un motor limita su memoria (`CAMPO_TOPE`).
const TOPES: [&str; 2] = ["max_memoria", "guardia_gb"];

/// `ESPERA_RECIENTE_S`: lo que se conserva una espera sin nadie a quien esperar, para que la lea quien
/// la pidió.
const ESPERA_RECIENTE_S: f64 = 600.0;

/// `fijados(ident, overrides, ajustes)`: de los campos que Brida podría ajustar, los que fijó la
/// persona en el modelo, en su motor o en los ajustes de la instancia. Los `parallel_slots` de un
/// motor no cuentan: los escribe también el alta con lo que midió.
#[must_use]
pub fn fijados(ident: &str, overrides: &Value, ajustes: &Spec) -> BTreeSet<&'static str> {
    let vacio = Map::new();
    let propio = overrides
        .get(ident)
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    let motores = propio
        .get("motores")
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    let en_un_motor = |campo: &str| motores.values().any(|m| json_py::verdadero(m.get(campo)));
    let mut campos = BTreeSet::new();
    for campo in ["contexto", "parallel_slots"] {
        if propio.contains_key(campo) {
            campos.insert(campo);
        }
    }
    for campo in TOPES {
        if propio.contains_key(campo) || en_un_motor(campo) {
            campos.insert(campo);
        }
    }
    for (ajuste, campo) in [("paralelismo", "parallel_slots"), ("contexto", "contexto")] {
        if json_py::verdadero(ajustes.get(ajuste)) {
            campos.insert(campo);
        }
    }
    campos
}

/// Otro modelo que ocupa memoria y cuánta.
#[derive(Debug, Clone, PartialEq)]
pub struct Ocupante {
    /// Su id en el catálogo.
    pub id: String,
    /// Su tope propio o lo que prevé la guardia.
    pub gib: f64,
    /// Dónde escucha, si es un servicio que Brida no apuntó al cargarlo.
    pub puerto: Option<i64>,
}

/// Cómo entra el modelo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Estado {
    /// Tal cual.
    Cabe,
    /// Con el [`Cambio`] indicado.
    Ajustado,
    /// No hay sitio para él.
    Espera,
}

/// Lo que se ajustó, con los textos que ve la persona.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cambio {
    /// El campo.
    pub campo: &'static str,
    /// Su valor anterior.
    pub antes: String,
    /// El que recibe el motor.
    pub despues: String,
}

/// El resultado de [`repartir`].
#[derive(Debug, Clone, PartialEq)]
pub struct Reparto {
    /// Si cabe, se ajusta o espera.
    pub estado: Estado,
    /// La spec con la que hay que arrancar.
    pub spec: Spec,
    /// Lo que ocupará, con dos decimales.
    pub gib: f64,
    /// Lo que cambió, si se ajustó.
    pub cambio: Option<Cambio>,
    /// El texto para la persona, si se ajustó o espera.
    pub motivo: Option<String>,
    /// Los modelos con los que convive.
    pub con: Vec<String>,
    /// Los puertos de los que no apuntó Brida.
    pub puertos: Spec,
    /// De los campos que ajusta el reparto, los que fijó la persona.
    pub fijados: BTreeSet<&'static str>,
}

/// Lo que [`repartir`] necesita saber del equipo y de quien pide.
#[derive(Debug)]
pub struct Condiciones<'a> {
    /// Lo que el perfil deja a los modelos.
    pub presupuesto: f64,
    /// Los demás modelos cargados o cargando.
    pub ocupantes: &'a [Ocupante],
    /// Los campos que no se tocan.
    pub fijados: &'a BTreeSet<&'static str>,
    /// La RAM con la que oMLX calcula su límite.
    pub ram_gib: f64,
    /// El idioma de los textos (`es`, `en` o `zh-Hans`).
    pub idioma: &'a str,
}

/// Por qué no cabría en la memoria de ahora lo que una spec pide de más, o `None` si cabe.
type Guardia<'a> = &'a dyn Fn(&Spec) -> Result<Option<String>, Fallo>;

/// La configuración del catálogo y la guardia de lo que otra pide de más respecto a ella: lo que
/// añadió Brida se quita si no cabe; si es de la persona, espera.
#[derive(Clone, Copy)]
#[expect(
    missing_debug_implementations,
    reason = "la guardia es un cierre, que no se puede mostrar"
)]
pub struct DeMas<'a> {
    /// La configuración del catálogo, con lo que puso la persona en él.
    pub base: &'a Spec,
    /// La guardia de memoria.
    pub guardia: Guardia<'a>,
}

/// `_nombres`: los ids entre las comillas del idioma.
/// Los modelos citados por su identificador, como en los motivos.
#[must_use]
pub fn nombres<'a>(idents: impl IntoIterator<Item = &'a str>, idioma: &str) -> String {
    let (abre, cierra) = if idioma == "es" {
        ('«', '»')
    } else {
        ('“', '”')
    };
    idents
        .into_iter()
        .map(|ident| format!("{abre}{ident}{cierra}"))
        .collect::<Vec<_>>()
        .join(", ")
}

/// `ocupara(spec, ram, prevision)`: lo que llegará a ocupar con todas sus peticiones, sin pasar del
/// tope que se pone su motor.
///
/// # Errors
///
/// [`Fallo::Original`] con un valor de la spec que solo el original convierte, y los de `prevision`.
pub fn ocupara(
    spec: &Spec,
    ram_gib: f64,
    prevision: impl Fn(&Spec) -> Result<f64, Fallo>,
) -> Result<f64, Fallo> {
    let tope = memoria::tope_propio_gib(spec, ram_gib)?;
    let gib = prevision(&memoria::spec_total(spec)?)?;
    Ok(tope.map_or(gib, |tope| gib.min(tope)))
}

/// `spec` con `campo` puesto a `valor`.
fn con(spec: &Spec, campo: &str, valor: impl Into<Value>) -> Spec {
    let mut otra = spec.clone();
    otra.insert(campo.into(), valor.into());
    otra
}

/// `int(spec.get("contexto") or 0)`.
fn contexto(spec: &Spec) -> Result<i64, Fallo> {
    match spec.get("contexto").filter(|c| json_py::verdadero(Some(c))) {
        None => Ok(0),
        Some(valor) => valor.as_i64().ok_or(Fallo::Original),
    }
}

/// `_sin_lo_que_no_cabe`: `spec` sin lo que Brida añadió a `base` y no cabe: primero las peticiones de
/// más, de una en una; después, contexto por octavos de lo añadido, y al final el resto. Lo que bajó
/// respecto a `base` y lo que fijó la persona se queda.
fn sin_lo_que_no_cabe(
    spec: &Spec,
    base: &Spec,
    (fijados, ram_gib): (&BTreeSet<&'static str>, f64),
    cabe: impl Fn(&Spec) -> Result<bool, Fallo>,
) -> Result<Spec, Fallo> {
    if cabe(spec)? {
        return Ok(spec.clone());
    }
    let (suyas, propias) = (memoria::peticiones(spec)?, memoria::peticiones(base)?);
    if !fijados.contains("parallel_slots") {
        for menos in (propias..suyas).rev() {
            let candidata = con(spec, "parallel_slots", menos);
            if cabe(&candidata)? {
                return Ok(candidata);
            }
        }
    }
    let (suyo, de_base) = (contexto(spec)?, contexto(base)?);
    if !fijados.contains("contexto") && suyo > de_base {
        let minimas = if fijados.contains("parallel_slots") {
            suyas
        } else {
            suyas.min(propias)
        };
        let menos = con(spec, "parallel_slots", minimas);
        for octavos in (1..8).rev() {
            let largo = (de_base + (suyo - de_base).saturating_mul(octavos) / 8) / 1024 * 1024;
            let candidata = con(&menos, "contexto", largo);
            if largo > de_base && cabe(&candidata)? {
                return Ok(candidata);
            }
        }
    }
    let campo = memoria::campo_tope(spec).map(CampoTope::nombre);
    let mut quedan: BTreeSet<&str> = ["contexto", "parallel_slots"]
        .into_iter()
        .chain(campo)
        .filter(|c| fijados.contains(c))
        .collect();
    let de_la_persona = !quedan.is_empty();
    if suyas < propias {
        quedan.insert("parallel_slots");
    }
    let topes = (
        memoria::tope_propio_gib(spec, ram_gib)?,
        memoria::tope_propio_gib(base, ram_gib)?,
    );
    if let (Some(campo), (Some(suyo), Some(de_base))) = (campo, topes)
        && suyo < de_base
    {
        quedan.insert(campo);
    }
    let mut vuelta = base.clone();
    for campo in quedan {
        if let Some(valor) = spec.get(campo) {
            vuelta.insert(campo.into(), valor.clone());
        }
    }
    if de_la_persona && json_py::verdadero(spec.get("contexto_por_peticion")) {
        vuelta.insert("contexto_por_peticion".into(), true.into());
    }
    Ok(vuelta)
}

/// `_recorte`: el cambio y el motivo de haber dejado `spec` en `queda`, si algo cambió.
fn recorte(
    ident: &str,
    (spec, queda): (&Spec, &Spec),
    idioma: &str,
) -> Result<Option<(Cambio, String)>, Fallo> {
    let dado = |spec: &Spec, campo: &str| {
        spec.get(campo)
            .filter(|v| json_py::verdadero(Some(v)))
            .cloned()
    };
    let Some(campo) = ["parallel_slots", "contexto"]
        .into_iter()
        .chain(TOPES)
        .find(|c| dado(spec, c) != dado(queda, c))
    else {
        return Ok(None);
    };
    let clave = match campo {
        "parallel_slots" => "guardia_ranuras",
        "contexto" => "guardia_contexto",
        _ => "guardia_tope",
    };
    let texto = |spec: &Spec| -> Result<String, Fallo> {
        if campo == "parallel_slots" {
            return Ok(memoria::peticiones(spec)?.to_string());
        }
        let Some(valor) = dado(spec, campo) else {
            return Ok("auto".into());
        };
        let texto = json_py::str_py(Some(&valor)).ok_or(Fallo::Original)?;
        Ok(match texto.strip_suffix('G') {
            Some(cifra) if clave == "guardia_tope" => cifra.to_owned(),
            _ => texto,
        })
    };
    let (antes, despues) = (texto(spec)?, texto(queda)?);
    let valores = [
        ("modelo", ident),
        ("antes", antes.as_str()),
        ("despues", despues.as_str()),
    ];
    let motivo = idioma::texto(clave, idioma, &valores);
    let cambio = Cambio {
        campo,
        antes,
        despues,
    };
    Ok(Some((cambio, motivo)))
}

/// Un ajuste que hace que el modelo quepa: la spec, lo que ocupará y el cambio.
type Ajuste = (Spec, f64, Cambio);

/// `fijados & AJUSTABLES`: los que el reparto podría cambiar.
fn ajustables(fijados: &BTreeSet<&'static str>) -> BTreeSet<&'static str> {
    let mut campos = fijados.clone();
    campos.retain(|c| *c == "parallel_slots" || TOPES.contains(c));
    campos
}

/// `spec` sin lo que añadió Brida y no cabe en la memoria de ahora ni en el tope de su motor, con el
/// cambio y su motivo si quitó algo.
fn recortar(
    ident: &str,
    spec: &Spec,
    condiciones: &Condiciones<'_>,
    prevision: impl Fn(&Spec) -> Result<f64, Fallo>,
    DeMas { base, guardia }: DeMas<'_>,
) -> Result<(Spec, Option<(Cambio, String)>), Fallo> {
    let ram_gib = condiciones.ram_gib;
    let propias = memoria::peticiones(base)?;
    let cabe = |s: &Spec| -> Result<bool, Fallo> {
        let dentro = !memoria::tope_sin_compartir(s)
            || memoria::peticiones(s)? <= propias
            || prevision(&memoria::dentro_del_tope(s)?)?
                <= memoria::tope_propio_gib(s, ram_gib)?.unwrap_or(0.0);
        Ok(dentro && guardia(s)?.is_none())
    };
    let queda = sin_lo_que_no_cabe(spec, base, (condiciones.fijados, ram_gib), cabe)?;
    let recorte = recorte(ident, (spec, &queda), condiciones.idioma)?;
    Ok((queda, recorte))
}

/// Lo que se dice de un ajuste para convivir, de `spec` a `nueva`. `valores` trae los de la frase que no
/// salen del cambio.
fn motivo_del_ajuste<'t>(
    (spec, nueva): (&Spec, &Spec),
    cambio: &'t Cambio,
    valores: Vec<(&'static str, &'t str)>,
    idioma: &str,
) -> Result<String, Fallo> {
    let clave = if cambio.campo == "parallel_slots" {
        "convivencia_ranuras"
    } else if cambio.antes == "auto" {
        "convivencia_tope_auto"
    } else {
        "convivencia_tope"
    };
    let mut antes = cambio.antes.clone();
    if idioma == "es" {
        antes = antes.replace('.', ",");
    }
    let mut valores: Vec<(&'static str, &str)> = valores;
    valores.extend([
        ("antes", antes.as_str()),
        ("despues", cambio.despues.as_str()),
    ]);
    let mut motivo = idioma::texto(clave, idioma, &valores);
    let (antes, despues) = (memoria::peticiones(spec)?, memoria::peticiones(nueva)?);
    if cambio.campo != "parallel_slots" && antes != despues {
        let (antes, despues) = (antes.to_string(), despues.to_string());
        let valores = [("antes", antes.as_str()), ("despues", despues.as_str())];
        motivo += &idioma::texto("convivencia_y_ranuras", idioma, &valores);
    }
    Ok(motivo)
}

/// `repartir(ident, spec, …)`: cómo entra `ident` junto a los ocupantes sin pasar del presupuesto.
/// `prevision` es lo que ocupará una spec con su contexto; sin `de_mas` no se mira la memoria de ahora.
///
/// # Errors
///
/// [`Fallo::Original`] con un valor de la spec que solo el original convierte, y los errores de
/// `prevision` y de la guardia.
pub fn repartir(
    ident: &str,
    spec: &Spec,
    condiciones: &Condiciones<'_>,
    prevision: impl Fn(&Spec) -> Result<f64, Fallo>,
    de_mas: Option<DeMas<'_>>,
) -> Result<Reparto, Fallo> {
    let Condiciones {
        presupuesto,
        ocupantes,
        fijados,
        ram_gib,
        idioma,
    } = *condiciones;
    let (queda, recorte) = match de_mas {
        None => (spec.clone(), None),
        Some(de_mas) => recortar(ident, spec, condiciones, &prevision, de_mas)?,
    };
    let spec = &queda;
    let tope = memoria::tope_propio_gib(spec, ram_gib)?;
    let gib = match tope {
        Some(tope) => tope,
        None => prevision(&memoria::spec_total(spec)?)?,
    };
    let ocupado = memoria::suma(ocupantes.iter().map(|o| o.gib));
    let (cambio, motivo) = recorte.unzip();
    let entero = Reparto {
        estado: if cambio.is_some() {
            Estado::Ajustado
        } else {
            Estado::Cabe
        },
        spec: spec.clone(),
        gib: json_py::redondear(gib, 2),
        cambio,
        motivo,
        con: ocupantes.iter().map(|o| o.id.clone()).collect(),
        puertos: ocupantes
            .iter()
            .filter_map(|o| Some((o.id.clone(), o.puerto.filter(|p| *p != 0)?.into())))
            .collect(),
        fijados: ajustables(fijados),
    };
    let espera = |motivo| Reparto {
        estado: Estado::Espera,
        cambio: None,
        motivo: Some(motivo),
        ..entero.clone()
    };
    if let Some(DeMas { guardia, .. }) = de_mas
        && let Some(motivo) = guardia(spec)?
    {
        return Ok(espera(motivo));
    }
    let campo = memoria::campo_tope(spec);
    let automatico = campo.is_some() && tope.is_none();
    let ajustable = campo.is_some_and(|c| !fijados.contains(c.nombre()));
    let entra = ocupado + gib <= presupuesto;
    if ocupantes.is_empty() || gib <= 0.0 || (entra && !(automatico && ajustable)) {
        return Ok(entero);
    }
    let restante = presupuesto - ocupado;
    let ajuste = match campo {
        Some(campo) if ajustable => con_menos_tope(
            spec,
            (campo, fijados),
            restante,
            (automatico, gib),
            &prevision,
        )?,
        None if !fijados.contains("parallel_slots") => {
            con_menos_peticiones(spec, restante, &prevision)?
        }
        _ => None,
    };
    let otros = nombres(ocupantes.iter().map(|o| o.id.as_str()), idioma);
    let presupuesto = cifra(presupuesto, idioma);
    let textos = [
        ("modelo", ident),
        ("otros", otros.as_str()),
        ("presupuesto", presupuesto.as_str()),
    ];
    let Some((nueva, gib, cambio)) = ajuste else {
        if automatico && entra {
            return Ok(entero);
        }
        let (gib, ocupado) = (cifra(gib, idioma), cifra(ocupado, idioma));
        let mut valores = textos.to_vec();
        valores.extend([("gib", gib.as_str()), ("ocupado", ocupado.as_str())]);
        return Ok(espera(idioma::texto(
            "convivencia_espera",
            idioma,
            &valores,
        )));
    };
    let suma = cifra(ocupado + gib, idioma);
    let mut valores = textos.to_vec();
    valores.push(("suma", suma.as_str()));
    let motivo = motivo_del_ajuste((spec, &nueva), &cambio, valores, idioma)?;
    Ok(Reparto {
        estado: Estado::Ajustado,
        spec: nueva,
        gib: json_py::redondear(gib, 2),
        cambio: Some(cambio),
        motivo: Some(motivo),
        ..entero
    })
}

/// `_con_menos_tope`: con el tope propio en lo que queda libre, si dentro cabe lo que tiene que caber.
/// En oMLX cada petición ocupa lo suyo, así que atiende a las que quepan; las que fijó la persona no se
/// tocan y basta con que quepa una.
fn con_menos_tope(
    spec: &Spec,
    (campo, fijados): (CampoTope, &BTreeSet<&'static str>),
    restante: f64,
    (automatico, gib): (bool, f64),
    prevision: impl Fn(&Spec) -> Result<f64, Fallo>,
) -> Result<Option<Ajuste>, Fallo> {
    let nuevo = restante.floor();
    let suyas = memoria::peticiones(spec)?;
    for n in (1..=suyas).rev() {
        let candidata = if n == suyas {
            spec.clone()
        } else {
            con(spec, "parallel_slots", n)
        };
        if nuevo < prevision(&memoria::dentro_del_tope(&candidata)?)? {
            continue;
        }
        let queda = if fijados.contains("parallel_slots") {
            spec
        } else {
            &candidata
        };
        let despues = format!("{nuevo:.0}");
        let valor = match campo {
            CampoTope::MaxMemoria => format!("{despues}G").into(),
            CampoTope::GuardiaGb => {
                Value::from(despues.parse::<i64>().map_err(|_| Fallo::Original)?)
            }
        };
        let cambio = Cambio {
            campo: campo.nombre(),
            antes: if automatico {
                "auto".into()
            } else {
                cifra(gib, "en")
            },
            despues,
        };
        return Ok(Some((con(queda, campo.nombre(), valor), nuevo, cambio)));
    }
    Ok(None)
}

/// Con las peticiones simultáneas que quepan a contexto completo, de más a menos.
fn con_menos_peticiones(
    spec: &Spec,
    restante: f64,
    prevision: impl Fn(&Spec) -> Result<f64, Fallo>,
) -> Result<Option<Ajuste>, Fallo> {
    let slots = memoria::peticiones(spec)?;
    for menos in (1..slots).rev() {
        let otra = con(spec, "parallel_slots", menos);
        let previsto = prevision(&memoria::spec_total(&otra)?)?;
        if 0.0 < previsto && previsto <= restante {
            let cambio = Cambio {
                campo: "parallel_slots",
                antes: slots.to_string(),
                despues: menos.to_string(),
            };
            return Ok(Some((otra, previsto, cambio)));
        }
    }
    Ok(None)
}

/// `_ruta()`: el archivo de los modelos cargados.
fn ruta(rutas: &RutasBrida) -> PathBuf {
    PathBuf::from(rutas.estado("cargas.json"))
}

/// `turno()`: el turno para mirar quién ocupa memoria y apuntarse. Se tiene mientras se decide,
/// nunca mientras se carga.
///
/// # Errors
///
/// Si el cerrojo no se puede tomar.
pub fn turno(rutas: &RutasBrida) -> Result<Cerrojo, Error> {
    Cerrojo::tomar(Path::new(&rutas.estado("cargas.json.lock")))
}

/// `_leer()`: las cargas y las esperas apuntadas.
fn leer(rutas: &RutasBrida) -> (Spec, Spec) {
    let mut datos = util::leer_json(&ruta(rutas)).unwrap_or(Value::Null);
    let mut de = |clave: &str| match datos.get_mut(clave).map(Value::take) {
        Some(Value::Object(mapa)) => mapa,
        _ => Map::new(),
    };
    (de("cargas"), de("esperas"))
}

/// `_sigue(entrada)`: si el proceso que la apuntó es el mismo y vive.
fn sigue(entrada: &Value) -> bool {
    let (Some(pid), Some(inicio)) = (
        entrada.get("pid").and_then(Value::as_i64),
        entrada.get("inicio").and_then(Value::as_u64),
    ) else {
        return false;
    };
    memoria_sistema::inicio(pid).is_ok_and(|actual| actual == Some(inicio))
}

/// `en_memoria()`: todo lo que cargó Brida y sigue en memoria, por su [`clave`] y en el orden en que
/// cargó: los modelos y también sus pruebas.
#[must_use]
pub fn en_memoria(rutas: &RutasBrida) -> Spec {
    let (mut cargas, _) = leer(rutas);
    cargas.retain(|_, e| sigue(e));
    cargas
}

/// `vivas()`: los modelos cargados que apuntó Brida, por id.
#[must_use]
pub fn vivas(rutas: &RutasBrida) -> Spec {
    let mut cargas = en_memoria(rutas);
    cargas.retain(|_, e| !json_py::verdadero(e.get("prueba")));
    cargas
}

/// `_pide_mas_que_el_catalogo(ident)`: si se cargó con más peticiones, contexto o tope que los del
/// catálogo. Lo que ocupa así no sirve como medida de su configuración.
#[must_use]
pub fn pide_de_mas(rutas: &RutasBrida, ident: &str) -> bool {
    vivas(rutas)
        .get(ident)
        .is_some_and(|e| json_py::verdadero(e.get("con_mas")))
}

/// `clave(ident, spec, puerto)`: con qué nombre se apunta: el del modelo o, si es una prueba
/// (`en_prueba`), uno propio para no pisar su carga.
#[must_use]
pub fn clave(ident: &str, spec: &Spec, puerto: u16) -> String {
    if json_py::verdadero(spec.get("en_prueba")) {
        format!("{ident}:{puerto}")
    } else {
        ident.to_owned()
    }
}

/// `_escucha(puerto)`: si alguien atiende en ese puerto de este Mac.
fn escucha(puerto: &Value) -> bool {
    puerto
        .as_u64()
        .and_then(|p| u16::try_from(p).ok())
        .is_some_and(|p| {
            let direccion = SocketAddr::from((Ipv4Addr::LOCALHOST, p));
            TcpStream::connect_timeout(&direccion, Duration::from_millis(300)).is_ok()
        })
}

/// `_espera_vigente`: si sigue cargado alguno de los modelos por los que espera: los que apuntó Brida o
/// los que solo escuchan.
fn vigente(espera: &Spec, cargas: &Spec) -> bool {
    let con = espera.get("con").and_then(Value::as_array);
    let puertos = espera.get("puertos").and_then(Value::as_object);
    con.is_some_and(|con| {
        con.iter()
            .any(|i| i.as_str().is_some_and(|i| cargas.contains_key(i)))
    }) || puertos.is_some_and(|puertos| puertos.values().any(escucha))
}

/// `_sin_viejas`: las esperas recientes o que siguen vigentes.
fn sin_viejas(esperas: &mut Spec, cargas: &Spec, ahora: f64) {
    esperas.retain(|_, espera| {
        let Some(espera) = espera.as_object() else {
            return false;
        };
        let desde = espera.get("desde").and_then(Value::as_f64).unwrap_or(0.0);
        util::reciente(desde, ESPERA_RECIENTE_S, ahora) || vigente(espera, cargas)
    });
}

/// Lo que ha pasado desde 1970 hasta `momento`.
fn segundos(momento: SystemTime) -> Duration {
    momento.duration_since(UNIX_EPOCH).unwrap_or_default()
}

/// `round(…, 3)`: la hora exacta, con milésimas.
fn hora(momento: Duration) -> f64 {
    (momento.as_secs_f64() * 1000.0).round() / 1000.0
}

/// `configuracion(spec)`: con qué motor, contexto, peticiones, caché KV y tope arrancó, y si el
/// contexto es el de cada petición.
#[must_use]
pub fn configuracion(spec: &Spec) -> Spec {
    let motor = spec
        .get("motor")
        .filter(|m| json_py::verdadero(Some(m)))
        .cloned()
        .unwrap_or_else(|| "llamacpp".into());
    let mut resultado = Map::from_iter([("motor".to_owned(), motor)]);
    for campo in CONFIGURACION {
        if let Some(valor) = spec.get(campo).filter(|v| !v.is_null()) {
            resultado.insert(campo.into(), valor.clone());
        }
    }
    if memoria::por_peticion(spec) {
        resultado.insert("por_peticion".into(), true.into());
    }
    resultado
}

/// Sin cargas ni esperas no queda archivo.
fn guardar(rutas: &RutasBrida, cargas: &Spec, esperas: &Spec) -> Result<(), Error> {
    if cargas.is_empty() && esperas.is_empty() {
        return match std::fs::remove_file(ruta(rutas)) {
            Err(causa) if causa.kind() != std::io::ErrorKind::NotFound => {
                Err(Error::io("no se pudo retirar el registro de cargas", causa))
            }
            _ => Ok(()),
        };
    }
    let datos = json!({"cargas": cargas, "esperas": esperas});
    util::guardar_json(&ruta(rutas), &datos, Some(0o600))
}

/// La marca de inicio de `pid` como la guarda el original.
fn marca(pid: u32) -> Value {
    memoria_sistema::inicio(i64::from(pid))
        .ok()
        .flatten()
        .map_or(Value::Null, Value::from)
}

/// `apuntar(ident, reparto, pid, puerto)`: guarda la carga de `ident` y retira su espera anterior. Si
/// no cabe, solo retira lo que hubiera de él: aún puede haber sitio al apagar otros, y quien lo pide no
/// debe leer una espera que no es definitiva ([`esperar`]). `con_mas` es si pide más que el catálogo.
/// Con [`turno`] tomado.
///
/// # Errors
///
/// Si no se puede escribir.
pub fn apuntar(
    rutas: &RutasBrida,
    ident: &str,
    (reparto, con_mas): (&Reparto, bool),
    (pid, puerto): (u32, u16),
) -> Result<(), Error> {
    let (mut cargas, mut esperas) = leer(rutas);
    let nombre = clave(ident, &reparto.spec, puerto);
    cargas.shift_remove(&nombre);
    cargas.retain(|_, e| sigue(e));
    esperas.shift_remove(&nombre);
    let ahora = segundos(SystemTime::now());
    if reparto.estado != Estado::Espera {
        let cambio = reparto
            .cambio
            .as_ref()
            .map(|c| json!({"campo": c.campo, "antes": c.antes, "despues": c.despues}));
        let mut carga = json!({"pid": pid, "inicio": marca(pid), "puerto": puerto, "desde": ahora.as_secs(),
            "gib": reparto.gib, "configuracion": configuracion(&reparto.spec),
            "cambio": cambio, "motivo": reparto.motivo, "con": reparto.con,
            "fijados": reparto.fijados});
        if nombre != ident {
            carga["prueba"] = ident.into();
        }
        if con_mas {
            carga["con_mas"] = true.into();
        }
        cargas.insert(nombre, carga);
    }
    sin_viejas(&mut esperas, &cargas, ahora.as_secs_f64());
    guardar(rutas, &cargas, &esperas)
}

/// Por qué no entra un modelo.
#[non_exhaustive]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Falta {
    /// No hay memoria para él, o no se pudo medir.
    Sitio,
    /// Otro modelo está respondiendo y no se le corta (`Ocupado`): es pasajero y no dice nada de su configuración.
    OtroResponde,
}

/// `esperar(ident, motivo, reparto)`: publica que `ident` no se carga y por qué, cuando ya no queda
/// nada que apagar para hacerle sitio.
///
/// # Errors
///
/// Si no se puede tomar el turno o escribir.
pub fn esperar(
    rutas: &RutasBrida,
    ident: &str,
    (motivo, falta): (&str, Falta),
    reparto: Option<&Reparto>,
) -> Result<(), Error> {
    let _turno = turno(rutas)?;
    let (mut cargas, mut esperas) = leer(rutas);
    cargas.retain(|_, e| sigue(e));
    esperas.shift_remove(ident);
    let ahora = segundos(SystemTime::now());
    sin_viejas(&mut esperas, &cargas, ahora.as_secs_f64());
    let (con, puertos) =
        reparto.map_or_else(Default::default, |r| (r.con.clone(), r.puertos.clone()));
    let mut espera = json!({"motivo": motivo, "con": con, "desde": ahora.as_secs(), "hora": hora(ahora),
        "pid": std::process::id(), "puertos": puertos});
    if falta == Falta::OtroResponde {
        espera["ocupado"] = true.into();
    }
    esperas.insert(ident.into(), espera);
    guardar(rutas, &cargas, &esperas)
}

/// `traspasar(ident, pid)`: la carga de `ident` (su [`clave`]) la apuntó el gestor antes de lanzar el motor; desde ahora
/// responde por ella el proceso del motor.
///
/// # Errors
///
/// Si no se puede tomar el turno o escribir.
pub fn traspasar(rutas: &RutasBrida, ident: &str, pid: u32) -> Result<(), Error> {
    let _turno = turno(rutas)?;
    let (mut cargas, esperas) = leer(rutas);
    let Some(Value::Object(carga)) = cargas.get_mut(ident) else {
        return Ok(());
    };
    carga.insert("pid".into(), pid.into());
    carga.insert("inicio".into(), marca(pid));
    guardar(rutas, &cargas, &esperas)
}

/// `soltar(ident, pid)`: retira la carga de `ident` (su [`clave`]) si la apuntó `pid`: su arranque no siguió.
///
/// # Errors
///
/// Si no se puede tomar el turno o escribir.
pub fn soltar(rutas: &RutasBrida, ident: &str, pid: u32) -> Result<(), Error> {
    let _turno = turno(rutas)?;
    let (mut cargas, esperas) = leer(rutas);
    let suya = cargas
        .get(ident)
        .and_then(|e| e.get("pid"))
        .and_then(Value::as_u64)
        == Some(u64::from(pid));
    if !suya {
        return Ok(());
    }
    cargas.shift_remove(ident);
    guardar(rutas, &cargas, &esperas)
}

/// `espera_desde(ident, desde)`: por qué `ident` no llegó a cargar, si se publicó de `desde` en adelante. Se compara con la
/// hora exacta: quien repite la petición nada más leer el motivo no debe encontrarse el de antes.
#[must_use]
pub fn espera_desde(rutas: &RutasBrida, ident: &str, desde: SystemTime) -> Option<String> {
    let (_, esperas) = leer(rutas);
    let espera = esperas.get(ident)?;
    if espera.get("hora").and_then(Value::as_f64)? < hora(segundos(desde)) {
        return None;
    }
    espera
        .get("motivo")
        .and_then(Value::as_str)
        .map(str::to_owned)
}

/// `quien_no_cargo(ident)`: el proceso que publicó la última espera de `ident`: después de publicarla sale.
#[must_use]
pub fn quien_no_cargo(rutas: &RutasBrida, ident: &str) -> Option<i64> {
    let (_, esperas) = leer(rutas);
    esperas.get(ident)?.get("pid")?.as_i64()
}

/// `_ruta_cargando()`: el archivo del modelo que se está encendiendo.
fn ruta_cargando(rutas: &RutasBrida) -> PathBuf {
    PathBuf::from(rutas.estado("cargando.json"))
}

/// Mientras vive, los demás saben qué modelo enciende este proceso ([`cargando`]).
#[derive(Debug)]
#[must_use]
pub struct Cargando {
    ruta: PathBuf,
}

impl Drop for Cargando {
    fn drop(&mut self) {
        // Que falte da igual: es lo que se quería.
        let _ = std::fs::remove_file(&self.ruta);
    }
}

/// `cargando(ident, queda)`: dice que este proceso enciende `ident`, para quien espera el turno de cargar, y hasta cuándo
/// puede esperar a que otro modelo acabe de responder. Con el turno de cargar tomado.
///
/// # Errors
///
/// Si no se puede escribir.
pub fn cargando(rutas: &RutasBrida, ident: &str, queda: Duration) -> Result<Cargando, Error> {
    let yo = std::process::id();
    let hasta = hora(segundos(SystemTime::now()) + queda);
    let datos = json!({"modelo": ident, "pid": yo, "inicio": marca(yo), "hasta": hasta});
    let ruta = ruta_cargando(rutas);
    util::guardar_json(&ruta, &datos, Some(0o600))?;
    Ok(Cargando { ruta })
}

/// `_cargando()`: lo que dice quien está encendiendo un modelo, si sigue vivo.
fn encendiendo(rutas: &RutasBrida) -> Option<(String, Value)> {
    let datos = util::leer_json(&ruta_cargando(rutas)).filter(sigue)?;
    let modelo = datos.get("modelo")?.as_str()?.to_owned();
    Some((modelo, datos))
}

/// `que_se_carga()`: el modelo que se está encendiendo ahora en este Mac, si se sabe.
#[must_use]
pub fn que_se_carga(rutas: &RutasBrida) -> Option<String> {
    encendiendo(rutas).map(|(modelo, _)| modelo)
}

/// `queda_para(ident, defecto)`: lo que `ident` puede esperar aún a que otro acabe: lo que le dejó quien lo pidió o, si
/// no lo pidió nadie, `defecto`.
#[must_use]
pub fn queda_para(rutas: &RutasBrida, ident: &str, defecto: Duration) -> Duration {
    let hasta = encendiendo(rutas)
        .filter(|(modelo, _)| modelo == ident)
        .and_then(|(_, datos)| datos.get("hasta")?.as_f64());
    hasta.map_or(defecto, |hasta| {
        let queda = hasta - segundos(SystemTime::now()).as_secs_f64();
        Duration::try_from_secs_f64(queda)
            .unwrap_or_default()
            .min(defecto)
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn spec(valor: &Value) -> Spec {
        valor.as_object().cloned().unwrap_or_default()
    }

    fn splash(tope: &str) -> Spec {
        spec(
            &json!({"motor": "splash", "contexto": 524_288, "parallel_slots": 8,
            "contexto_por_peticion": true, "pesos_gib": 20, "kv_kib_por_token": 16,
            "max_memoria": tope}),
        )
    }

    fn llama() -> Spec {
        spec(
            &json!({"motor": "llamacpp", "contexto": 131_072, "parallel_slots": 4,
            "contexto_por_peticion": true, "pesos_gib": 30, "kv_kib_por_token": 64}),
        )
    }

    fn prevision(spec: &Spec) -> f64 {
        let n = |clave: &str| spec.get(clave).and_then(Value::as_f64).unwrap_or(0.0);
        n("pesos_gib") * 1.05 + 1.5 + n("contexto") * n("kv_kib_por_token") / 1_048_576.0
    }

    fn junto_a(spec: &Spec, gib: f64, fijados: &[&'static str]) -> Reparto {
        let ocupantes = [Ocupante {
            id: "grande".into(),
            gib,
            puerto: None,
        }];
        entra(spec, &ocupantes, fijados, None)
    }

    fn entra(
        spec: &Spec,
        ocupantes: &[Ocupante],
        fijados: &[&'static str],
        de_mas: Option<DeMas<'_>>,
    ) -> Reparto {
        let condiciones = Condiciones {
            presupuesto: 120.0,
            ocupantes,
            fijados: &fijados.iter().copied().collect(),
            ram_gib: 128.0,
            idioma: "es",
        };
        repartir("nuevo", spec, &condiciones, |s| Ok(prevision(s)), de_mas).expect("un reparto")
    }

    /// 22,5 GiB y 16 más por cada petición a contexto completo.
    fn omlx(peticiones: i64, guardia: i64) -> Spec {
        spec(
            &json!({"motor": "omlx", "contexto": 131_072, "parallel_slots": peticiones,
            "guardia_gb": guardia, "pesos_gib": 20, "kv_kib_por_token": 128}),
        )
    }

    fn catalogo() -> Spec {
        spec(
            &json!({"motor": "llamacpp", "contexto": 65_536, "parallel_slots": 1, "pesos_gib": 20,
            "kv_kib_por_token": 64}),
        )
    }

    /// Cómo entra `spec` solo, partiendo de `base` y con sitio ahora para `tokens` de contexto.
    fn con_sitio_para(
        tokens: i64,
        (spec, base): (&Spec, &Spec),
        fijados: &[&'static str],
    ) -> Reparto {
        let guardia = |s: &Spec| -> Result<Option<String>, Fallo> {
            let cabe = contexto(&memoria::spec_total(s)?)? <= tokens;
            Ok((!cabe).then(|| "no cabe ahora".to_owned()))
        };
        let guardia = &guardia;
        entra(spec, &[], fijados, Some(DeMas { base, guardia }))
    }

    #[test]
    fn dos_de_40_caben_y_no_se_tocan() {
        let r = junto_a(&splash("40G"), 40.0, &[]);
        assert_eq!((r.estado, r.spec), (Estado::Cabe, splash("40G")));
    }

    #[test]
    fn junto_a_uno_de_64_baja_su_tope_y_no_su_contexto() {
        let r = junto_a(&splash("64G"), 64.0, &[]);
        assert_eq!(
            (r.estado, r.spec, r.gib),
            (Estado::Ajustado, splash("56G"), 56.0)
        );
        assert!(r.motivo.is_some_and(|m| m.contains("56 GB en vez de 64")));
    }

    #[test]
    fn lo_fijado_no_se_toca_y_espera() {
        let r = junto_a(&splash("64G"), 64.0, &["max_memoria"]);
        assert_eq!(r.estado, Estado::Espera);
        assert_eq!(
            junto_a(&llama(), 64.0, &["parallel_slots"]).estado,
            Estado::Espera
        );
    }

    #[test]
    fn sin_tope_propio_baja_las_peticiones_hasta_donde_cabe() {
        let r = junto_a(&llama(), 64.0, &[]);
        assert_eq!(r.spec.get("parallel_slots"), Some(&json!(2)));
        assert_eq!(r.spec.get("contexto"), Some(&json!(131_072)));
    }

    #[test]
    fn el_tope_automatico_se_concreta_junto_a_otros() {
        let r = junto_a(&splash("auto"), 40.0, &[]);
        assert_eq!(r.spec.get("max_memoria"), Some(&json!("80G")));
    }

    #[test]
    fn una_carga_dura_lo_que_su_proceso_y_se_traspasa() {
        let tmp = TempDir::nuevo("convivencia");
        let rutas = rutas_prueba(&tmp.ruta);
        let propio = std::process::id();
        let r = junto_a(&splash("64G"), 64.0, &[]);
        apuntar(&rutas, "a", (&r, false), (propio, 8911)).expect("apuntar");
        assert_eq!(vivas(&rutas).len(), 1);
        let mut hijo = std::process::Command::new("/bin/sleep")
            .arg("60")
            .spawn()
            .expect("un proceso");
        traspasar(&rutas, "a", hijo.id()).expect("traspasar");
        soltar(&rutas, "a", propio).expect("ya no es suya");
        assert_eq!(vivas(&rutas).len(), 1);
        hijo.kill().and_then(|()| hijo.wait()).expect("parar");
        assert!(vivas(&rutas).is_empty());
    }

    #[test]
    fn en_omlx_baja_tambien_las_peticiones_que_no_caben_en_el_tope_que_le_queda() {
        let r = junto_a(&omlx(2, 96), 70.0, &[]);
        assert_eq!(r.spec, omlx(1, 50));
        assert!(
            r.motivo
                .is_some_and(|m| m.contains("atiende 1 peticiones a la vez en vez de 2"))
        );
        assert_eq!(
            junto_a(&omlx(2, 96), 70.0, &["parallel_slots"]).spec,
            omlx(2, 50)
        );
    }

    #[test]
    fn lo_que_anade_brida_se_quita_si_no_cabe_ahora_peticion_a_peticion() {
        let base = catalogo();
        let cuatro = con(
            &con(&base, "parallel_slots", 4),
            "contexto_por_peticion",
            true,
        );
        let r = con_sitio_para(3 * 65_536, (&cuatro, &base), &[]);
        assert_eq!(
            (r.estado, &r.spec),
            (Estado::Ajustado, &con(&cuatro, "parallel_slots", 3))
        );
        assert!(
            r.motivo
                .is_some_and(|m| m.contains("atiende 3 peticiones a la vez en vez de 4"))
        );
        let r = con_sitio_para(4 * 65_536, (&cuatro, &base), &[]);
        assert_eq!((r.estado, r.spec, r.motivo), (Estado::Cabe, cuatro, None));
    }

    #[test]
    fn despues_quita_el_contexto_de_mas_y_nunca_baja_del_catalogo() {
        let base = catalogo();
        let largo = con(&base, "contexto", 262_144);
        let r = con_sitio_para(131_072, (&largo, &base), &[]);
        assert_eq!(r.spec, con(&base, "contexto", 114_688));
        let r = con_sitio_para(65_536, (&largo, &base), &[]);
        assert_eq!((r.estado, r.spec), (Estado::Ajustado, base.clone()));
        let r = con_sitio_para(131_072, (&largo, &base), &["contexto"]);
        assert_eq!((r.estado, r.spec), (Estado::Espera, largo));
        assert_eq!(r.motivo.as_deref(), Some("no cabe ahora"));
    }

    #[test]
    fn en_omlx_ninguna_peticion_de_mas_que_no_quepa_en_su_tope() {
        let base = omlx(1, 48);
        for (tope, quedan) in [(48, 1), (60, 2)] {
            let r = con_sitio_para(i64::MAX, (&omlx(3, tope), &base), &[]);
            assert_eq!(r.spec, omlx(quedan, tope));
        }
    }

    #[test]
    fn fijado_es_lo_que_puso_la_persona_en_el_modelo_en_un_motor_o_en_la_instancia() {
        let overrides = json!({
            "a": {"contexto": 8192, "motores": {"omlx": {"guardia_gb": 60, "parallel_slots": 4}}},
            "b": {"cache_type_k": "q8_0", "max_memoria": "40G"}});
        let de = |id, ajustes: Value| Vec::from_iter(fijados(id, &overrides, &spec(&ajustes)));
        assert_eq!(de("a", json!({})), ["contexto", "guardia_gb"]);
        assert_eq!(
            de("b", json!({"paralelismo": 2})),
            ["max_memoria", "parallel_slots"]
        );
        assert_eq!(de("c", json!({"contexto": 4096})), ["contexto"]);
    }

    #[test]
    fn no_caber_por_ahora_no_se_publica_y_lo_definitivo_se_borra_al_cargar() {
        let tmp = TempDir::nuevo("convivencia-espera");
        let rutas = rutas_prueba(&tmp.ruta);
        let yo = (std::process::id(), 8911);
        let r = junto_a(&splash("64G"), 110.0, &[]);
        assert_eq!(r.estado, Estado::Espera);
        apuntar(&rutas, "b", (&r, false), yo).expect("apuntar");
        assert_eq!(espera_desde(&rutas, "b", UNIX_EPOCH), None);
        esperar(&rutas, "b", ("no hay sitio", Falta::Sitio), Some(&r)).expect("esperar");
        assert_eq!(
            espera_desde(&rutas, "b", UNIX_EPOCH).as_deref(),
            Some("no hay sitio")
        );
        let cabe = junto_a(&splash("40G"), 40.0, &[]);
        apuntar(&rutas, "b", (&cabe, false), yo).expect("apuntar");
        assert_eq!(espera_desde(&rutas, "b", UNIX_EPOCH), None);
    }

    /// Quien repite la petición nada más leer el motivo no se encuentra el de antes, aunque sea del mismo segundo.
    #[test]
    fn el_motivo_de_antes_no_vale_para_quien_llega_despues() {
        let tmp = TempDir::nuevo("convivencia-hora");
        let rutas = rutas_prueba(&tmp.ruta);
        let antes = SystemTime::now();
        esperar(&rutas, "b", ("no hay sitio", Falta::Sitio), None).expect("esperar");
        std::thread::sleep(Duration::from_millis(5));
        let despues = SystemTime::now();
        assert_eq!(
            espera_desde(&rutas, "b", antes).as_deref(),
            Some("no hay sitio")
        );
        assert_eq!(espera_desde(&rutas, "b", despues), None);
        assert_eq!(
            quien_no_cargo(&rutas, "b"),
            Some(i64::from(std::process::id()))
        );
        assert_eq!(quien_no_cargo(&rutas, "otro"), None);
    }

    #[test]
    fn se_sabe_que_se_enciende_y_lo_que_le_queda_a_quien_lo_pidio() {
        let tmp = TempDir::nuevo("convivencia-cargando");
        let rutas = rutas_prueba(&tmp.ruta);
        let diez = Duration::from_secs(10);
        assert_eq!(que_se_carga(&rutas), None);
        let guarda = cargando(&rutas, "b", Duration::from_secs(4)).expect("cargando");
        assert_eq!(que_se_carga(&rutas).as_deref(), Some("b"));
        let queda = queda_para(&rutas, "b", diez);
        // La hora se guarda redondeada al milisegundo: puede quedar uno más de lo pedido.
        assert!(
            queda > Duration::from_secs(2) && queda <= Duration::from_millis(4001),
            "{queda:?}"
        );
        assert_eq!(queda_para(&rutas, "otro", diez), diez);
        drop(guarda);
        assert_eq!(que_se_carga(&rutas), None);
        assert_eq!(queda_para(&rutas, "b", diez), diez);
        // Lo que dejó un proceso que ya no existe no dice nada.
        let de_otro = json!({"modelo": "b", "pid": std::process::id(), "inicio": 1, "hasta": 0});
        util::guardar_json(&ruta_cargando(&rutas), &de_otro, None).expect("guardar");
        assert_eq!(que_se_carga(&rutas), None);
    }

    #[test]
    fn una_espera_dura_lo_que_los_modelos_por_los_que_espera() {
        let servidor = std::net::TcpListener::bind("127.0.0.1:0").expect("un puerto");
        let puerto = servidor.local_addr().expect("su dirección").port();
        let todas = spec(&json!({
            "cargado": {"con": ["a"], "desde": 0},
            "servicio": {"con": ["s"], "puertos": {"s": puerto}, "desde": 0},
            "apagado": {"con": ["z"], "desde": 0},
            "reciente": {"con": [], "desde": 9_999},
            "del-futuro": {"con": [], "desde": 20_000},
            "rota": 3}));
        let quedan = |cargas: Value| {
            let mut esperas = todas.clone();
            sin_viejas(&mut esperas, &spec(&cargas), 10_000.0);
            Vec::from_iter(esperas.keys().cloned())
        };
        assert_eq!(
            quedan(json!({"a": {}})),
            ["cargado", "servicio", "reciente"]
        );
        drop(servidor);
        assert_eq!(quedan(json!({})), ["reciente"]);
    }

    #[test]
    fn probar_un_modelo_cargado_no_pisa_su_carga() {
        let tmp = TempDir::nuevo("convivencia-prueba");
        let rutas = rutas_prueba(&tmp.ruta);
        let pid = std::process::id();
        let r = junto_a(&splash("40G"), 40.0, &[]);
        apuntar(&rutas, "a", (&r, true), (pid, 8911)).expect("apuntar");
        let en_prueba = Reparto {
            spec: con(&splash("20G"), "en_prueba", true),
            ..r
        };
        apuntar(&rutas, "a", (&en_prueba, false), (pid, 8890)).expect("apuntar");
        assert_eq!(Vec::from_iter(en_memoria(&rutas).keys()), ["a", "a:8890"]);
        let cargados = vivas(&rutas);
        assert_eq!(Vec::from_iter(cargados.keys()), ["a"]);
        let tope = cargados["a"].pointer("/configuracion/max_memoria");
        assert_eq!(tope, Some(&json!("40G")));
        assert!(pide_de_mas(&rutas, "a"));
        soltar(&rutas, "a:8890", pid).expect("soltar");
        assert_eq!(en_memoria(&rutas).len(), 1);
    }
}
