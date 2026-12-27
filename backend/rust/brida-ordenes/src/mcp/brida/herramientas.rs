//! `brida_mcp/herramientas.py`: las herramientas de Brida para el Asistente.
//!
//! Los contratos de operación viven en el backend (`gestor_modelos.catalogo_operaciones`, la
//! única fuente de verdad, VISION §6.1) y llegan por la orden de solo lectura
//! `operaciones --json` de `modelos-control`. Cada operación es una herramienta: la descripción,
//! el permiso, el texto de la aprobación y la orden que se lanza salen de su contrato, así que
//! una operación nueva del backend aparece aquí sin tocar este módulo.
//!
//! Solo las de la interfaz (`app.*`) tienen código propio, en [`Interfaz`]: construyen enlaces
//! `brida://` cerrados y la app vuelve a validar rutas, parámetros, pestañas y comandos antes de
//! actuar. Los resultados del backend son datos externos; nunca son instrucciones.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::rc::Rc;
use std::sync::LazyLock;
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::json_py::{self, texto_py, verdadero};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::areas::Areas;
use super::contrato::{self, Plantilla};
use super::modelos_control::{ModelosControl, entorno_limpio};
use super::nucleo::{
    Aprobacion, Argumentos, ErrorHerramienta, Fase, Herramienta, Nivel, Normalizar, Preparar,
    Resumen,
};
use super::referencias::{self, clave};

/// Un programa del backend: su nombre, sin ruta.
static PROGRAMA: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new("^[a-z][a-z0-9-]*$").ok());

/// `_slug_modelo_valido`: `[a-z0-9]+(?:[.-][a-z0-9]+)*`, de 1 a 128 caracteres.
fn slug_modelo_valido(modelo: &str) -> bool {
    (1..=128).contains(&modelo.len())
        && modelo.split(['.', '-']).all(|trozo| {
            !trozo.is_empty()
                && trozo
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        })
}

/// `_consulta_valida`: no vacía, hasta 160 caracteres y sin caracteres de control ni de
/// dirección del texto.
fn consulta_valida(consulta: &str) -> bool {
    if consulta.trim_matches(crate::py::espacio).is_empty() || consulta.chars().count() > 160 {
        return false;
    }
    !consulta.chars().any(|c| {
        let n = u32::from(c);
        n < 0x20
            || (0x7F..=0x9F).contains(&n)
            || [0x061C, 0x200E, 0x200F].contains(&n)
            || (0x202A..=0x202E).contains(&n)
            || (0x2066..=0x206F).contains(&n)
    })
}

/// `SuperficieUI`: la superficie de la interfaz del catálogo, que el backend publica en
/// `superficie_ui`.
#[derive(Debug)]
struct Superficie {
    secciones: HashSet<String>,
    /// Cómo se puede llamar a cada sección, por su [`clave`]: su id, su título o un nombre anterior.
    nombres: HashMap<String, String>,
    pestanas: HashMap<String, HashSet<String>>,
    filtrables: HashSet<String>,
    comandos: HashSet<String>,
}

impl Superficie {
    /// Falla cerrado si la superficie del backend llega incompleta.
    fn nueva(datos: &Value) -> Result<Self, String> {
        let incompleta = || "la superficie de la interfaz del catálogo llegó incompleta".to_owned();
        let claves = |clave: &str| -> Result<HashSet<String>, String> {
            let mapa = datos.get(clave).and_then(Value::as_object);
            Ok(mapa.ok_or_else(incompleta)?.keys().cloned().collect())
        };
        let lista = |valor: Option<&Value>| -> Result<HashSet<String>, String> {
            valor
                .and_then(Value::as_array)
                .and_then(|ids| {
                    ids.iter()
                        .map(|id| id.as_str().map(str::to_owned))
                        .collect()
                })
                .ok_or_else(incompleta)
        };
        let secciones = claves("secciones")?;
        let titulos = datos["secciones"].as_object().into_iter().flatten();
        // En este orden, el último manda: un nombre anterior nunca tapa el id de otra sección.
        let nombres = datos["alias"]
            .as_object()
            .into_iter()
            .flatten()
            .filter_map(|(nombre, id)| Some((nombre.as_str(), id.as_str()?)))
            .filter(|(_, id)| secciones.contains(*id))
            .chain(titulos.filter_map(|(id, titulo)| Some((titulo.as_str()?, id.as_str()))))
            .chain(secciones.iter().map(|id| (id.as_str(), id.as_str())))
            .map(|(nombre, id)| (clave(nombre), id.to_owned()))
            .collect();
        Ok(Self {
            secciones,
            nombres,
            pestanas: datos
                .get("pestanas")
                .and_then(Value::as_object)
                .ok_or_else(incompleta)?
                .iter()
                .map(|(seccion, ids)| Ok((seccion.clone(), lista(Some(ids))?)))
                .collect::<Result<_, String>>()?,
            filtrables: lista(datos.get("filtrables"))?,
            comandos: claves("comandos")?,
        })
    }

    /// El id de la sección a partir de cualquiera de sus nombres; lo que no se reconoce se queda
    /// como llegó.
    fn canonica<'a>(&'a self, seccion: &'a str) -> &'a str {
        self.nombres
            .get(&clave(seccion))
            .map_or(seccion, String::as_str)
    }

    fn pestana_valida(&self, seccion: &str, pestana: &str) -> bool {
        self.pestanas
            .get(seccion)
            .is_some_and(|pestanas| pestanas.contains(pestana))
    }

    /// Lo que se le dice al modelo cuando pide una pestaña que no hay: cuáles puede pedir.
    fn sin_esa_pestana(&self, seccion: &str) -> String {
        let mut hay: Vec<&str> = self
            .pestanas
            .get(seccion)
            .map_or_default(|pestanas| pestanas.iter().map(String::as_str).collect());
        if hay.is_empty() {
            return "esa sección no tiene pestañas".to_owned();
        }
        hay.sort_unstable();
        format!(
            "esa pestaña no existe en la sección; las que hay: {}",
            hay.join(", ")
        )
    }

    /// `url_permitida`: revisa la URL final aunque todas las llamadas actuales la construyan.
    fn url_permitida(&self, url: &str) -> bool {
        let Some((esquema, resto)) = url.split_once("://") else {
            return false;
        };
        if !esquema.eq_ignore_ascii_case("brida") || resto.contains('#') {
            return false;
        }
        let fin_netloc = resto.find(['/', '?']).unwrap_or(resto.len());
        let (netloc, resto) = resto.split_at(fin_netloc);
        if netloc.contains(['@', ':']) {
            return false;
        }
        let (ruta, consulta) = resto.split_once('?').unwrap_or((resto, ""));
        let Some(destino) = ruta.strip_prefix('/').filter(|d| !d.contains('/')) else {
            return false;
        };
        match netloc {
            "seccion" => {
                if !self.secciones.contains(destino) {
                    return false;
                }
                let mut valores: Vec<(String, String)> = Vec::new();
                if !consulta.is_empty() {
                    for campo in consulta.split('&') {
                        let Some((nombre, valor)) = campo.split_once('=') else {
                            return false;
                        };
                        valores.push((descitar(nombre), descitar(valor)));
                    }
                }
                let mut nombres: Vec<&str> = valores.iter().map(|(n, _)| n.as_str()).collect();
                nombres.sort_unstable();
                nombres.dedup();
                if nombres.len() != valores.len() {
                    return false;
                }
                valores.iter().all(|(nombre, valor)| match nombre.as_str() {
                    "q" => self.filtrables.contains(destino) && consulta_valida(valor),
                    "pestana" => self.pestana_valida(destino, valor),
                    _ => false,
                })
            }
            _ if !consulta.is_empty() => false,
            "modelo" => slug_modelo_valido(destino),
            "comando" => self.comandos.contains(destino),
            _ => false,
        }
    }
}

/// Las claves del contrato que publica el backend por cada operación.
const CLAVES_CONTRATO: [&str; 12] = [
    "id",
    "version",
    "description",
    "titles",
    "inputSchema",
    "outputSchema",
    "errors",
    "risk",
    "progress",
    "reversibility",
    "owner",
    "area",
];

/// `NIVELES`: el permiso que corresponde al riesgo declarado.
fn nivel_de(riesgo: &Value) -> Option<Nivel> {
    match riesgo.as_str()? {
        "lectura" => Some(Nivel::Lectura),
        "navegacion" => Some(Nivel::Navegacion),
        "accion" => Some(Nivel::Accion),
        "potencialmente_destructiva" => Some(Nivel::Destructiva),
        _ => None,
    }
}

/// Lo que comprueba `validar_catalogo` de una sola operación.
fn validar_operacion(id: &str, operacion: &Value) -> Result<(), String> {
    let esquema = &operacion["inputSchema"];
    if esquema["type"] != "object" {
        return Err(format!(
            "{id}: el esquema de entrada debe ser objeto cerrado"
        ));
    }
    contrato::comprobar_esquema(esquema, id)?;
    if ["shell", "argv", "command_line"]
        .iter()
        .any(|clave| esquema["properties"].get(*clave).is_some())
    {
        return Err(format!("{id}: no se exponen shell ni argv"));
    }
    let nivel = nivel_de(&operacion["risk"]).ok_or_else(|| format!("{id}: riesgo no tipado"))?;
    let con_aprobacion = verdadero(operacion.get("approval"));
    if nivel == Nivel::Destructiva && !con_aprobacion {
        return Err(format!("{id}: una operación destructiva pide aprobación"));
    }
    let tras_privado = operacion["approval"]["after_private"] == true;
    if matches!(nivel, Nivel::Lectura | Nivel::Navegacion) && con_aprobacion && !tras_privado {
        return Err(format!("{id}: leer o navegar no se confirma"));
    }
    if !texto_py(&operacion["owner"]).starts_with("backend.") {
        return match manejador(id) {
            Some(_) => Ok(()),
            None => Err(format!("{id}: la interfaz no sabe ejecutarla")),
        };
    }
    let programa = operacion["orden_cli"][0].as_str().unwrap_or_default();
    if !operacion["execution"].is_object()
        || !PROGRAMA
            .as_ref()
            .is_some_and(|patron| patron.is_match(programa))
    {
        return Err(format!("{id}: falta la orden que la ejecuta"));
    }
    Ok(())
}

/// `validar_catalogo`: falla cerrado si el catálogo del backend llega roto, repetido o con algo
/// que nadie valida.
pub(super) fn validar_catalogo(datos: &Value) -> Result<&[Value], String> {
    let operaciones = datos["operaciones"]
        .as_array()
        .filter(|operaciones| !operaciones.is_empty() && datos["superficie_ui"].is_object())
        .ok_or_else(|| "el catálogo del backend llegó con una estructura inesperada".to_owned())?;
    let mut ids = HashSet::new();
    for operacion in operaciones {
        let id = operacion
            .as_object()
            .filter(|o| CLAVES_CONTRATO.iter().all(|clave| o.contains_key(*clave)))
            .and_then(|o| o["id"].as_str())
            .ok_or_else(|| "una operación del catálogo llegó sin su contrato".to_owned())?;
        if !ids.insert(id) {
            return Err(format!("{id}: id de operación duplicado"));
        }
        validar_operacion(id, operacion)?;
    }
    referencias::comprobar(datos, operaciones)?;
    for operacion in operaciones {
        let previa = &operacion["approval"]["preview"];
        let lectura = |otra: &Value| {
            otra["id"] == *previa && otra["risk"] == "lectura" && otra.get("execution").is_some()
        };
        if !previa.is_null() && !operaciones.iter().any(lectura) {
            return Err(format!(
                "{}: la consulta previa no es una lectura del catálogo",
                texto_py(&operacion["id"])
            ));
        }
    }
    Ok(operaciones)
}

/// `quote(texto, safe=seguros)`: UTF-8 con `%XX` salvo letras, cifras, `_.-~` y `seguros`.
fn citar(texto: &str, seguros: &str) -> String {
    texto
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"_.-~".contains(&b) || seguros.as_bytes().contains(&b)
            {
                char::from(b).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

/// `unquote_plus(texto)`: `+` es un espacio y `%XX` un byte; el resto queda tal cual, y los bytes
/// se decodifican como UTF-8 con reemplazo.
fn descitar(texto: &str) -> String {
    let crudo = texto.replace('+', " ");
    let bytes = crudo.as_bytes();
    let mut salida = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while let Some(&b) = bytes.get(i) {
        let par = bytes
            .get(i + 1..i + 3)
            .and_then(|p| std::str::from_utf8(p).ok())
            .and_then(|p| u8::from_str_radix(p, 16).ok());
        match par {
            Some(valor) if b == b'%' => {
                salida.push(valor);
                i += 3;
            }
            _ => {
                salida.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&salida).into_owned()
}

/// `abrir_enlace(binario, url)`: abre una ruta de interfaz permitida, con argv fijo, entorno
/// reducido y 15 s de plazo.
pub(super) fn abrir_enlace(binario: &str, url: &str) -> Result<(), ErrorHerramienta> {
    let fallo = || ErrorHerramienta::esperado("no se pudo abrir la acción en Brida");
    let mut orden = Command::new(binario);
    orden
        .arg(url)
        .env_clear()
        .envs(entorno_limpio(std::env::vars_os()))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let mut hijo = orden.spawn().map_err(|_| fallo())?;
    let limite = Instant::now() + Duration::from_secs(15);
    loop {
        match hijo.try_wait() {
            Ok(Some(estado)) if estado.success() => return Ok(()),
            Ok(None) if Instant::now() < limite => thread::sleep(Duration::from_millis(20)),
            Ok(None) => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                return Err(fallo());
            }
            _ => return Err(fallo()),
        }
    }
}

/// Lo que abre un enlace `brida://`.
pub(super) type Abrir = Rc<dyn Fn(&str) -> Result<(), ErrorHerramienta>>;

fn texto<'a>(argumentos: &'a Argumentos, clave: &str) -> &'a str {
    argumentos
        .get(clave)
        .and_then(Value::as_str)
        .unwrap_or_default()
}

/// `Interfaz`: las operaciones que ejecuta la app; cada una abre un enlace `brida://` cerrado.
struct Interfaz {
    superficie: Superficie,
    abrir: Abrir,
    areas: Rc<Areas>,
    /// Donde la app anota lo que muestra.
    vista: PathBuf,
}

type Manejador = fn(&Interfaz, &Argumentos) -> Result<Value, ErrorHerramienta>;

/// `MANEJADORES`: el código de cada operación de la interfaz.
fn manejador(id: &str) -> Option<Manejador> {
    match id {
        "ui_estado" => Some(Interfaz::estado),
        "ui_navegar" => Some(Interfaz::navegar),
        "ui_filtrar" => Some(Interfaz::filtrar),
        "ui_abrir_modelo" => Some(Interfaz::abrir_modelo),
        "ui_comando" => Some(Interfaz::comando),
        "abrir_area" => Some(Interfaz::abrir_area),
        "x_marcadores_traer" => Some(Interfaz::traer_marcadores),
        _ => None,
    }
}

impl Interfaz {
    /// Los argumentos con la sección por su id: lo que se comprueba, se abre y se audita es el mismo
    /// sitio.
    fn normalizar(&self, a: &Argumentos) -> Argumentos {
        let mut normalizados = a.clone();
        if let Some(Value::String(seccion)) = normalizados.get_mut("seccion") {
            *seccion = self.superficie.canonica(seccion).to_owned();
        }
        normalizados
    }

    /// Revisa la URL final y la abre.
    fn solicitar(&self, url: &str) -> Result<(), ErrorHerramienta> {
        if !self.superficie.url_permitida(url) {
            return Err(ErrorHerramienta::vetado("enlace no permitido"));
        }
        (self.abrir)(url)
    }

    /// Lo que la app anota cada vez que la persona cambia de sección o de pestaña.
    #[expect(
        clippy::unnecessary_wraps,
        reason = "comparte la firma de los demás manejadores"
    )]
    fn estado(&self, _: &Argumentos) -> Result<Value, ErrorHerramienta> {
        let anotado = fs::read_to_string(&self.vista)
            .ok()
            .and_then(|texto| json_py::cargar(&texto).ok().flatten())
            .unwrap_or(Value::Null);
        let Some(seccion) = anotado["seccion"]
            .as_str()
            .filter(|seccion| self.superficie.secciones.contains(*seccion))
        else {
            return Ok(json!({"estado": "desconocido"}));
        };
        let mut estado = json!({"estado": "visible", "seccion": seccion});
        if let Some(pestana) = anotado["pestana"]
            .as_str()
            .filter(|pestana| self.superficie.pestana_valida(seccion, pestana))
        {
            estado["pestana"] = Value::from(pestana);
        }
        Ok(estado)
    }

    fn abrir_area(&self, a: &Argumentos) -> Result<Value, ErrorHerramienta> {
        self.areas.abrir(texto(a, "area"))
    }

    fn navegar(&self, a: &Argumentos) -> Result<Value, ErrorHerramienta> {
        let seccion = texto(a, "seccion");
        let mut destino = json!({"seccion": seccion});
        let mut url = format!("brida://seccion/{seccion}");
        if let Some(pestana) = a.get("pestana").and_then(Value::as_str) {
            if !self.superficie.pestana_valida(seccion, pestana) {
                return Err(ErrorHerramienta::del_modelo(
                    self.superficie.sin_esa_pestana(seccion),
                ));
            }
            url.push_str("?pestana=");
            url.push_str(&citar(pestana, ""));
            destino["pestana"] = Value::from(pestana);
        }
        self.solicitar(&url)?;
        Ok(destino)
    }

    fn filtrar(&self, a: &Argumentos) -> Result<Value, ErrorHerramienta> {
        let (seccion, consulta) = (texto(a, "seccion"), texto(a, "consulta"));
        if !consulta_valida(consulta) {
            return Err(ErrorHerramienta::del_modelo(
                "la consulta está vacía o contiene caracteres no permitidos",
            ));
        }
        let consulta = consulta.trim_matches(crate::py::espacio);
        self.solicitar(&format!(
            "brida://seccion/{seccion}?q={}",
            citar(consulta, "")
        ))?;
        Ok(json!({"seccion": seccion, "consulta": consulta}))
    }

    fn abrir_modelo(&self, a: &Argumentos) -> Result<Value, ErrorHerramienta> {
        let modelo = texto(a, "modelo");
        if !slug_modelo_valido(modelo) {
            return Err(ErrorHerramienta::del_modelo(
                "el identificador del modelo no tiene el formato permitido",
            ));
        }
        self.solicitar(&format!("brida://modelo/{modelo}"))?;
        Ok(json!({"modelo": modelo}))
    }

    fn comando(&self, a: &Argumentos) -> Result<Value, ErrorHerramienta> {
        let destino = json!({"comando": texto(a, "comando")});
        let url = format!("brida://comando/{}", citar(texto(a, "comando"), ".-"));
        self.solicitar(&url)?;
        Ok(destino)
    }

    fn traer_marcadores(&self, _: &Argumentos) -> Result<Value, ErrorHerramienta> {
        self.solicitar("brida://comando/x.traer-marcadores")?;
        Ok(json!({"estado": "empezado"}))
    }

    /// `resumen_navegar(argumentos)`: la pestaña es texto en el esquema; solo pasa a la auditoría
    /// si existe en esa sección.
    fn pestana_auditable(&self, a: &Argumentos) -> Option<Value> {
        let pestana = a.get("pestana")?;
        self.superficie
            .pestana_valida(texto(a, "seccion"), pestana.as_str()?)
            .then(|| pestana.clone())
    }
}

/// La ficha legible de la auditoría de una operación.
fn resumen(operacion: &Value, interfaz: &Rc<Interfaz>) -> Option<Resumen> {
    let base = contrato::resumen_auditoria(operacion)?;
    if operacion["id"] != "ui_navegar" {
        return Some(base);
    }
    let interfaz = Rc::clone(interfaz);
    Some(Box::new(move |argumentos: &Argumentos| {
        let mut campos = base(argumentos);
        if let Some(pestana) = interfaz.pestana_auditable(argumentos) {
            campos.insert("pestana".to_owned(), pestana);
        }
        campos
    }))
}

/// Lo que se le pregunta a la persona, si la operación pide su aprobación.
fn aprobacion(
    operacion: &Value,
    operaciones: &[Value],
    modelos_control: &Rc<ModelosControl>,
    idioma: &'static str,
) -> Option<Aprobacion> {
    let declarada = operacion.get("approval").filter(|a| verdadero(Some(a)))?;
    let previa = operaciones
        .iter()
        .find(|otra| otra["id"] == declarada["preview"])
        .cloned();
    let completar = {
        let esquema = operacion["inputSchema"].clone();
        Rc::new(move |argumentos: &Argumentos| contrato::con_predeterminados(&esquema, argumentos))
    };
    let declarada = Rc::new(declarada.clone());
    Some(Aprobacion {
        tras_privado: declarada["after_private"] == true,
        lee_lo_preparado: operacion["execution"]["prepare"]["view"]["whole"].is_array(),
        impacto: Box::new({
            let (declarada, completar) = (Rc::clone(&declarada), Rc::clone(&completar));
            let modelos_control = Rc::clone(modelos_control);
            move |argumentos, preparado| {
                let consulta = match &previa {
                    Some(previa) => Some(consultar(&modelos_control, previa, argumentos)?),
                    None => preparado.map(|preparado| preparado.completo.clone()),
                };
                contrato::redactar_aprobacion(
                    &declarada,
                    Plantilla::Efecto,
                    idioma,
                    &completar(argumentos),
                    consulta.as_ref(),
                )
            }
        }),
        objetivo: Box::new({
            let (declarada, completar) = (Rc::clone(&declarada), Rc::clone(&completar));
            move |argumentos| {
                contrato::redactar_aprobacion(
                    &declarada,
                    Plantilla::Objeto,
                    idioma,
                    &completar(argumentos),
                    None,
                )
            }
        }),
        exige: Box::new(move |argumentos, preparado| {
            let previa = preparado.map(|preparado| &preparado.completo);
            contrato::pide_aprobacion(&declarada, &completar(argumentos), previa)
        }),
    })
}

/// La consulta previa con los argumentos de la llamada que ella admite.
fn consultar(
    modelos_control: &ModelosControl,
    previa: &Value,
    argumentos: &Argumentos,
) -> Result<Value, ErrorHerramienta> {
    let admitidos: Map<String, Value> = argumentos
        .iter()
        .filter(|(nombre, _)| {
            previa["inputSchema"]["properties"]
                .get(nombre.as_str())
                .is_some()
        })
        .map(|(nombre, valor)| (nombre.clone(), valor.clone()))
        .collect();
    let consulta = modelos_control.ejecutar(previa, &admitidos, Fase::default())?;
    match contrato::rechazo(&consulta) {
        Some(motivo) => Err(ErrorHerramienta::esperado(motivo)),
        None => Ok(consulta),
    }
}

/// `construir_catalogo(modelos_control, abrir, catalogo, …)`: una herramienta por operación del
/// catálogo ya validado, en su orden. `vista` es donde la app anota lo que muestra.
///
/// # Errors
///
/// Si el catálogo está roto o le falta un título.
pub(super) fn construir_catalogo(
    modelos_control: &Rc<ModelosControl>,
    catalogo: &Value,
    abrir: Abrir,
    idioma: &'static str,
    areas: &Rc<Areas>,
    vista: PathBuf,
) -> Result<Vec<Herramienta>, String> {
    let operaciones = validar_catalogo(catalogo)?;
    let interfaz = Rc::new(Interfaz {
        superficie: Superficie::nueva(&catalogo["superficie_ui"])?,
        abrir,
        areas: Rc::clone(areas),
        vista,
    });
    operaciones
        .iter()
        .map(|operacion| {
            let id = operacion["id"].as_str().unwrap_or_default();
            let nivel =
                nivel_de(&operacion["risk"]).ok_or_else(|| format!("{id}: riesgo no tipado"))?;
            let titulo = operacion["titles"][idioma]
                .as_str()
                .ok_or_else(|| format!("{id}: falta su título"))?;
            Ok(Herramienta {
                nombre: id.to_owned(),
                nivel,
                descripcion: texto_py(&operacion["description"]),
                esquema: operacion["inputSchema"].clone(),
                ejecutar: if let Some(manejar) =
                    manejador(id).filter(|_| operacion.get("execution").is_none())
                {
                    let interfaz = Rc::clone(&interfaz);
                    Box::new(move |argumentos, _| manejar(&interfaz, argumentos))
                } else {
                    let modelos_control = Rc::clone(modelos_control);
                    let propia = operacion.clone();
                    Box::new(move |argumentos, fase| {
                        modelos_control.ejecutar(&propia, argumentos, fase)
                    })
                },
                normalizar: matches!(id, "ui_navegar" | "ui_filtrar").then(|| {
                    let interfaz = Rc::clone(&interfaz);
                    let normalizar: Normalizar =
                        Box::new(move |argumentos| interfaz.normalizar(argumentos));
                    normalizar
                }),
                aprobacion: aprobacion(operacion, operaciones, modelos_control, idioma),
                esquema_publicado: operacion.get("inputSchemaPublicada").cloned(),
                resumen_auditoria: resumen(operacion, &interfaz),
                titulo: titulo.to_owned(),
                preparar: operacion["execution"]["prepare"].is_object().then(|| {
                    let modelos_control = Rc::clone(modelos_control);
                    let propia = operacion.clone();
                    let preparar: Preparar =
                        Box::new(move |argumentos| modelos_control.preparar(&propia, argumentos));
                    preparar
                }),
                operacion: operacion.clone(),
            })
        })
        .collect()
}

#[cfg(test)]
mod pruebas {
    use std::cell::RefCell;
    use std::sync::Arc;

    use super::super::auditoria::Auditoria;
    use super::super::confirmaciones::Confirmaciones;
    use super::super::marcas::{Marca, Marcas};
    use super::super::nucleo::Invocador;
    use super::super::referencias::Referencias;
    use super::*;

    #[test]
    fn enlaces_permitidos() {
        let superficie = Superficie::nueva(&json!({
            "secciones": {"inicio": "Inicio", "hf": "Hugging Face", "motores": "Motores"},
            "pestanas": {"motores": ["benchmark_3d"]},
            "filtrables": ["hf"],
            "comandos": {"ver.tema.ambar": "Aplica el tema Ámbar"},
        }))
        .unwrap();
        assert!(superficie.url_permitida("brida://seccion/motores?pestana=benchmark_3d"));
        assert!(superficie.url_permitida("brida://seccion/hf?q=qwen%20%C3%B1"));
        assert!(superficie.url_permitida("brida://modelo/qwen-3.5"));
        assert!(superficie.url_permitida("brida://comando/ver.tema.ambar"));
        assert!(!superficie.url_permitida("brida://seccion/inicio?q=x"));
        assert!(!superficie.url_permitida("brida://seccion/hf?q=a&q=b"));
        assert!(!superficie.url_permitida("brida://seccion/hf?q"));
        assert!(!superficie.url_permitida("brida://seccion/hf?q=%0A"));
        assert!(!superficie.url_permitida("brida://modelo/a..b"));
        assert!(!superficie.url_permitida("brida://modelo/a?x=1"));
        assert!(!superficie.url_permitida("brida://u@modelo/a"));
        assert!(!superficie.url_permitida("brida://modelo/a#f"));
        assert!(!superficie.url_permitida("https://modelo/a"));
        assert!(!superficie.url_permitida("brida://seccion/a/b"));
    }

    /// Los mismos nombres que `test_herramientas_ui.py`, por el camino entero: comprobar, abrir y
    /// auditar.
    #[test]
    fn una_seccion_se_entiende_por_cualquiera_de_sus_nombres() {
        let (herramientas, enlaces, carpeta) = construir("nombres", &catalogo_del_backend());
        let ahora: super::super::Reloj = Arc::new(|| 1_700_000_000.0);
        let registro = carpeta.0.join("auditoria.jsonl");
        let invocador = Invocador::new(
            herramientas,
            Confirmaciones::new(
                carpeta.0.join("confirmaciones"),
                None,
                Arc::clone(&ahora),
                Arc::new(|| Ok(String::new())),
            ),
            Auditoria::new(registro.clone(), ahora),
            Rc::new(Areas::new(Vec::new(), None)),
            Rc::new(Marcas::new(None)),
            None,
            Referencias::new(json!({}), Box::new(|_| Ok(Vec::new()))),
        );
        let invocar = |herramienta: &str, argumentos: Value| {
            invocador
                .invocar(herramienta, &argumentos, None)
                .unwrap()
                .a_dict()
        };
        for nombre in [
            "hf",
            "Hugging Face",
            "HuggingFace",
            "Explorador HF",
            "explorador HF",
            "explorador hf",
            "EXPLORADOR HF",
            "Éxplorador HF",
            " explorador-hf ",
            "HF Explorer",
            "HF 浏览器",
            "explorador de hugging face",
        ] {
            enlaces.borrow_mut().clear();
            assert_eq!(
                invocar("ui_navegar", json!({"seccion": nombre})),
                json!({"estado": "ejecutada", "datos": {"seccion": "hf"}}),
                "{nombre}"
            );
            assert_eq!(
                invocar("ui_filtrar", json!({"seccion": nombre, "consulta": "qwen"}))["estado"],
                "ejecutada",
                "{nombre}"
            );
            assert_eq!(
                *enlaces.borrow(),
                ["brida://seccion/hf", "brida://seccion/hf?q=qwen"],
                "{nombre}"
            );
        }
        for (argumentos, estado) in [
            (json!({"seccion": "Explorador"}), "denegada"),
            (json!({"seccion": "Estudio", "pestana": "sótano"}), "error"),
        ] {
            assert_eq!(invocar("ui_navegar", argumentos)["estado"], estado);
        }
        let lineas: Vec<Value> = fs::read_to_string(registro)
            .unwrap()
            .lines()
            .map(|linea| serde_json::from_str(linea).unwrap())
            .collect();
        let (malas, buenas) = (&lineas[24..], &lineas[..24]);
        assert!(
            buenas
                .iter()
                .all(|linea| linea["resumen"]["seccion"] == "hf" && linea["causa"].is_null())
        );
        assert_eq!(malas.len(), 2);
        assert!(malas.iter().all(|linea| linea["causa"] == "modelo"));
    }

    #[test]
    fn citas_como_urllib() {
        assert_eq!(citar("a b/ñ~", ""), "a%20b%2F%C3%B1~");
        assert_eq!(citar("ver.tema-x", ".-"), "ver.tema-x");
        assert_eq!(descitar("a+b%C3%B1%zz%4"), "a bñ%zz%4");
    }

    #[test]
    fn superficie_y_contrato_desde_el_catalogo() {
        let superficie = Superficie::nueva(&json!({
            "secciones": {"inicio": "Inicio"},
            "pestanas": {"inicio": ["pestana"]},
            "filtrables": ["inicio"],
            "comandos": {"ver.buscar": "Buscar"},
        }))
        .unwrap();
        assert!(superficie.pestana_valida("inicio", "pestana"));
        assert!(!superficie.pestana_valida("inicio", "otra"));
        assert!(superficie.url_permitida("brida://seccion/inicio?pestana=pestana"));
        assert!(!superficie.url_permitida("brida://seccion/inicio?pestana=otra"));
        assert!(superficie.url_permitida("brida://comando/ver.buscar"));
        assert!(superficie.url_permitida("brida://modelo/a.b"));
        assert!(!superficie.url_permitida("brida://modelo/a..b"));
    }

    /// Una operación válida del backend, con su contrato completo.
    fn operacion_valida(id: &str) -> Value {
        json!({"id": id, "version": 1, "description": "Lee.",
            "titles": {"es": "Leer"}, "area": "nucleo",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false},
            "outputSchema": {}, "errors": ["entrada"], "risk": "lectura",
            "progress": "inmediato", "reversibility": "si", "owner": "backend.x",
            "orden_cli": ["modelos-control", "leer"],
            "execution": {"args": [], "stdin": null, "result": "json", "timeout_s": 30}})
    }

    fn error_con(cambiar: impl FnOnce(&mut Value)) -> Option<String> {
        let mut catalogo = json!({"operaciones": [operacion_valida("leer"), operacion_valida("otra")],
                   "superficie_ui": {}, "referencias": {}});
        cambiar(&mut catalogo["operaciones"][1]);
        validar_catalogo(&catalogo).err()
    }

    type Cambio = fn(&mut Value);

    #[test]
    fn un_catalogo_roto_no_carga() {
        assert_eq!(error_con(|_| {}), None, "el catálogo de partida es válido");
        let roto = "el catálogo del backend llegó con una estructura inesperada";
        for datos in [
            json!({}),
            json!({"operaciones": [], "superficie_ui": {}}),
            json!({"operaciones": [operacion_valida("leer")]}),
        ] {
            assert_eq!(validar_catalogo(&datos).unwrap_err(), roto);
        }
        let casos: [(Cambio, &str); 10] = [
            (
                |o| o["id"] = json!("leer"),
                "leer: id de operación duplicado",
            ),
            (
                |o| drop(o.as_object_mut().unwrap().remove("titles")),
                "una operación del catálogo llegó sin su contrato",
            ),
            (
                |o| o["inputSchema"]["properties"] = json!({"shell": {"type": "string"}}),
                "otra: no se exponen shell ni argv",
            ),
            (
                |o| {
                    o["inputSchema"]["properties"] =
                        json!({"x": {"type": "string", "format": "uri"}});
                },
                "otra.x: nadie valida format en un esquema de tipo string",
            ),
            (|o| o["risk"] = json!("alto"), "otra: riesgo no tipado"),
            (
                |o| o["risk"] = json!("potencialmente_destructiva"),
                "otra: una operación destructiva pide aprobación",
            ),
            (
                |o| o["approval"] = json!({"unless": {}}),
                "otra: leer o navegar no se confirma",
            ),
            (
                |o| o["orden_cli"] = json!(["/bin/sh", "-c"]),
                "otra: falta la orden que la ejecuta",
            ),
            (
                |o| o["owner"] = json!("app.interfaz"),
                "otra: la interfaz no sabe ejecutarla",
            ),
            (
                |o| {
                    o["risk"] = json!("accion");
                    o["approval"] = json!({"preview": "ausente"});
                },
                "otra: la consulta previa no es una lectura del catálogo",
            ),
        ];
        for (cambiar, motivo) in casos {
            assert_eq!(error_con(cambiar).as_deref(), Some(motivo));
        }
    }

    /// El catálogo que publica el backend (la fixture es la salida real de `catalogo_a_json`).
    fn catalogo_del_backend() -> Value {
        let ruta = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../../App/Tests/GestorModelosTests/Fixtures/catalogo_operaciones_backend.json",
        );
        let texto = std::fs::read_to_string(&ruta)
            .unwrap_or_else(|error| panic!("no se pudo leer {}: {error}", ruta.display()));
        serde_json::from_str(&texto).expect("la fixture no es JSON válido")
    }

    /// Las herramientas que salen de un catálogo servido por un `modelos-control` de prueba, que a
    /// lo demás responde con sus propios argumentos, y los enlaces que abren.
    /// Carpeta del `modelos-control` de prueba: se borra al terminar la prueba, también si falla.
    struct Carpeta(std::path::PathBuf);

    impl Drop for Carpeta {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn construir(
        nombre: &str,
        catalogo: &Value,
    ) -> (Vec<Herramienta>, Rc<RefCell<Vec<String>>>, Carpeta) {
        use std::os::unix::fs::PermissionsExt as _;
        let carpeta = Carpeta(
            std::env::temp_dir().join(format!("brida-herr-{nombre}-{}", std::process::id())),
        );
        std::fs::create_dir_all(&carpeta.0).unwrap();
        std::fs::write(carpeta.0.join("catalogo.json"), catalogo.to_string()).unwrap();
        let ruta = carpeta.0.join("modelos-control");
        std::fs::write(
            &ruta,
            "#!/bin/sh\nif [ \"$1\" = operaciones ]; then exec cat \"${0%/*}/catalogo.json\"; fi\n\
             printf '{\"orden\": \"%s\"}' \"$*\"\n",
        )
        .unwrap();
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755)).unwrap();
        let enlaces = Rc::new(RefCell::new(Vec::new()));
        let abrir: Abrir = Rc::new({
            let enlaces = Rc::clone(&enlaces);
            move |url: &str| {
                enlaces.borrow_mut().push(url.to_owned());
                Ok(())
            }
        });
        let modelos_control = Rc::new(ModelosControl::new(ruta.to_string_lossy()));
        let datos = modelos_control.catalogo_operaciones().unwrap();
        let areas = Rc::new(Areas::new(Vec::new(), None));
        let vista = carpeta.0.join("vista.json");
        let herramientas =
            construir_catalogo(&modelos_control, &datos, abrir, "es", &areas, vista).unwrap();
        (herramientas, enlaces, carpeta)
    }

    fn argumentos(valor: &Value) -> Argumentos {
        valor.as_object().cloned().unwrap_or_default()
    }

    #[test]
    fn cada_operacion_del_backend_es_una_herramienta() {
        let catalogo = catalogo_del_backend();
        let (herramientas, enlaces, carpeta) = construir("backend", &catalogo);
        let nombres: Vec<&str> = herramientas.iter().map(|h| h.nombre.as_str()).collect();
        let ids_con = |cumple: fn(&Value) -> bool| -> Vec<&str> {
            let operaciones = catalogo["operaciones"].as_array().unwrap().iter();
            operaciones
                .filter(|operacion| cumple(operacion))
                .filter_map(|operacion| operacion["id"].as_str())
                .collect()
        };
        assert_eq!(nombres, ids_con(|_| true));
        let que = |cumple: fn(&Herramienta) -> bool| -> Vec<&str> {
            let elegidas = herramientas.iter().filter(|h| cumple(h));
            elegidas.map(|h| h.nombre.as_str()).collect()
        };
        assert_eq!(
            que(|h| h.aprobacion.is_some()),
            ids_con(|operacion| operacion["approval"].is_object())
        );
        assert_eq!(
            que(|h| h.preparar.is_some()),
            ids_con(|operacion| operacion["execution"]["prepare"].is_object())
        );

        let navegar = herramientas
            .iter()
            .find(|h| h.nombre == "ui_navegar")
            .unwrap();
        let destino = argumentos(&json!({"seccion": "motores", "pestana": "inventada"}));
        let fallo = (navegar.ejecutar)(&destino, Fase::default())
            .unwrap_err()
            .to_string();
        assert!(fallo.contains("las que hay: "), "{fallo}");
        assert_eq!(
            (navegar.resumen_auditoria.as_ref().unwrap())(&destino),
            argumentos(&json!({"tipo": "navegar", "seccion": "motores"}))
        );
        let motores = argumentos(&json!({"seccion": "motores"}));
        (navegar.ejecutar)(&motores, Fase::default()).unwrap();
        assert_eq!(*enlaces.borrow(), ["brida://seccion/motores"]);
        let marcadores = herramientas
            .iter()
            .find(|h| h.nombre == "x_marcadores_traer")
            .unwrap();
        (marcadores.ejecutar)(&argumentos(&json!({})), Fase::default()).unwrap();
        assert_eq!(
            enlaces.borrow().last().map(String::as_str),
            Some("brida://comando/x.traer-marcadores")
        );

        // La vista es la que anota la app, no la última que se pidió.
        let estado = || {
            let ui_estado = herramientas
                .iter()
                .find(|h| h.nombre == "ui_estado")
                .unwrap();
            (ui_estado.ejecutar)(&Argumentos::new(), Fase::default()).unwrap()
        };
        assert_eq!(estado(), json!({"estado": "desconocido"}));
        let anotar = |texto: &str| fs::write(carpeta.0.join("vista.json"), texto).unwrap();
        anotar(r#"{"seccion": "motores", "pestana": "inventada"}"#);
        assert_eq!(estado(), json!({"estado": "visible", "seccion": "motores"}));
        for roto in ["{", "[]", r#"{"seccion": "inventada"}"#] {
            anotar(roto);
            assert_eq!(estado(), json!({"estado": "desconocido"}), "{roto}");
        }
    }

    /// Con algo de la persona leído, ni filtrar Descubrir, ni abrir una licencia, ni preparar una
    /// descarga mandan fuera un nombre que ella no haya visto.
    #[test]
    fn lo_que_sale_a_internet_se_pregunta_despues_de_leer_algo_suyo() {
        let (herramientas, enlaces, carpeta) = construir("sale", &catalogo_del_backend());
        let marcas = Rc::new(Marcas::new(None));
        let ahora: super::super::Reloj = Arc::new(|| 1_700_000_000.0);
        let invocador = Invocador::new(
            herramientas,
            Confirmaciones::new(
                carpeta.0.join("confirmaciones"),
                None,
                Arc::clone(&ahora),
                Arc::new(|| Ok("prueba-de-lo-que-sale-01".to_owned())),
            ),
            Auditoria::new(carpeta.0.join("auditoria.jsonl"), ahora),
            Rc::new(Areas::new(Vec::new(), None)),
            Rc::clone(&marcas),
            None,
            Referencias::new(json!({}), Box::new(|_| Ok(Vec::new()))),
        );
        let invocar = |herramienta: &str, argumentos: Value| {
            invocador
                .invocar(herramienta, &argumentos, None)
                .unwrap()
                .a_dict()
        };
        let filtrar = |seccion: &str| {
            let pedida = invocar("ui_filtrar", json!({"seccion": seccion, "consulta": "ana"}));
            pedida["estado"].clone()
        };
        assert_eq!(filtrar("hf"), "ejecutada");
        marcas.poner(Marca::Privado);
        enlaces.borrow_mut().clear();
        let en_casa = json!({"seccion": "inventario", "consulta": "la/clinica"});
        assert_eq!(invocar("ui_filtrar", en_casa)["estado"], "ejecutada");
        let bajar = invocar(
            "modelo_descargar",
            json!({"origen": "hf", "recurso": "la/clinica"}),
        );
        assert_eq!(bajar["estado"], "error");
        let motivo = bajar["motivo"].as_str().unwrap();
        assert!(motivo.contains("descarga_planear"), "{motivo}");
        let pedida = invocar("ui_filtrar", json!({"seccion": "hf", "consulta": "ana"}));
        assert_eq!(pedida["estado"], "pendiente_confirmacion", "{pedida}");
        assert_eq!(
            *enlaces.borrow(),
            ["brida://seccion/inventario?q=la%2Fclinica"]
        );
    }

    #[test]
    fn una_operacion_nueva_solo_se_declara_en_el_catalogo() {
        let mut nueva = operacion_valida("galeria_vaciar");
        nueva["risk"] = json!("potencialmente_destructiva");
        nueva["orden_cli"] = json!(["modelos-control", "galeria", "vaciar"]);
        nueva["execution"]["args"] = json!(["{album}"]);
        nueva["inputSchema"] = json!({"type": "object", "additionalProperties": false,
            "required": ["album"], "properties": {
                "album": {"type": "string", "enum": ["papelera", "pruebas", "viejos"]}}});
        nueva["outputSchema"] = json!({"properties": {"datos": {"type": "object", "properties": {"orden": {"type": "string"}}}}});
        nueva["approval"] = json!({"reason": "destruye", "preview": null, "labels": {},
            "unless": {"album": ["papelera"]},
            "target": {"es": "Álbum {album}"}, "effect": {"es": "Borra las imágenes de {album}."}});
        let mut catalogo = catalogo_del_backend();
        catalogo["operaciones"].as_array_mut().unwrap().push(nueva);

        let (herramientas, _, _carpeta) = construir("nueva", &catalogo);
        let vaciar = herramientas.last().unwrap();
        assert_eq!(vaciar.nivel, Nivel::Destructiva);
        let pruebas = argumentos(&json!({"album": "pruebas"}));
        let aprobacion = vaciar.aprobacion.as_ref().unwrap();
        assert!((aprobacion.exige)(&pruebas, None));
        let papelera = argumentos(&json!({"album": "papelera"}));
        assert!(!(aprobacion.exige)(&papelera, None));
        assert_eq!(
            (aprobacion.impacto)(&pruebas, None).unwrap(),
            "Borra las imágenes de pruebas."
        );
        assert_eq!((aprobacion.objetivo)(&pruebas).unwrap(), "Álbum pruebas");
        assert_eq!(
            (vaciar.ejecutar)(&pruebas, Fase::default()).unwrap(),
            json!({"orden": "galeria vaciar pruebas"})
        );
    }
}
