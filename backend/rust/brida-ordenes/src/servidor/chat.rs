//! `Handler._chat`: las peticiones a `…/chat/completions`. Se lee el JSON, se resuelve el modelo,
//! se espera sitio en la caché KV ([`super::turno`]), se asegura el backend y se le pasa la
//! petición tal cual ([`relay`]).
//!
//! Con `stream`, el 200 sale enseguida y la espera se acompaña de latidos ([`stream`]). Antes de
//! servir, se anota qué proceso usa el modelo ([`uso`]) y, si se pidió, se guarda el cuerpo
//! ([`volcado`]).
//!
//! Lo que esta versión aún no reproduce responde un 502 antes de cualquier efecto: `capacidad` de
//! los motores que se miden por su árbol de procesos, una modalidad con rutas por expandir y un
//! `puerto_proxy` sin `proxy_externo`. Una modalidad o un modelo con `servicio` y `puerto`, sin
//! servidor dedicado, se sirven como los demás.
//!
//! Un modelo con servidor dedicado (`compartido`, motor `externo` o LM Studio) no pasa por el
//! backend de la instancia: su petición espera turno en la cola compartida de dedicados y va a su
//! puerto ([`super::dedicado`]).

use std::collections::{HashMap, HashSet};
use std::fs;
use std::os::unix::fs::DirBuilderExt as _;
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use brida_nucleo::json_py;
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};

use super::activas;
use super::asegurar::{Asegurado, asegurar};
use super::cuerpo;
use super::dedicado::{Dedicado, Dedicados};
use super::gestor::{Fallo, Gestor, sin_portar_salvo_dedicado};
use super::http::{Peticion, Respuesta};
use super::huella;
use super::motivo;
use super::proxy;
use super::turno::{PresupuestoKV, Turno, tokens_estimados};

mod razonamiento;
mod registro;
mod relay;
mod stream;
pub(super) mod uso;
pub(super) mod vigia;
mod volcado;

/// `MARCAS_IMAGEN`: las marcas con las que los motores colocan imágenes en el prompt. Dentro de un
/// texto (un log o código que la cita), el procesador la contaría como otra imagen y rechazaría la
/// petición, así que se escapan ([`neutralizar_marcas_imagen`]).
const MARCAS_IMAGEN: [&str; 8] = [
    "<|unused_200054|>",
    "<__media__>",
    "<|image_pad|>",
    "<|video_pad|>",
    "<|vision_start|>",
    "<|vision_end|>",
    "<start_of_image>",
    "<image>",
];

/// La capacidad de un modelo cuya caché KV no comparten varias ranuras (`1 << 60`).
pub(super) const SIN_LIMITE: u64 = 1 << 60;

/// Una petición de chat ya leída.
struct Chat {
    ident: String,
    crudo: Vec<u8>,
    datos: Map<String, Value>,
    /// `_es_mlx(ident)`: `_reapuntar_modelo` reescribe la petición.
    mlx: bool,
    /// `peticion.get("stream") is True`.
    stream: bool,
    /// La sesión de Trabajar que la manda.
    sesion: Option<String>,
    /// `gestor.capacidad_kv(ident) or (1 << 60)`.
    capacidad: u64,
    /// Su servidor dedicado, si lo tiene.
    dedicado: Option<Dedicado>,
    /// Sin servidor dedicado, el servicio de su spec que `recuperar_compartido` reinicia.
    recuperable: Option<Dedicado>,
}

impl Chat {
    /// La cola compartida de dedicados, si tiene servidor propio; si no, usa la cola de la instancia.
    fn presupuesto(&self, gestor: &Gestor) -> Option<Arc<PresupuestoKV>> {
        self.dedicado
            .as_ref()
            .map(|_| gestor.dedicados().kv(&self.ident))
    }

    /// Dedicados que caben junto a este en la cola compartida; el resto espera.
    fn modelos_compatibles(&self, gestor: &Gestor) -> HashSet<String> {
        self.dedicado
            .as_ref()
            .map_or_else(HashSet::new, |_| Dedicados::conviven(gestor, &self.ident))
    }
}

/// `gestor.asegurar_backend(ident)`, o, con servidor dedicado, que su servidor responda.
pub(super) fn asegurar_chat(
    gestor: &Gestor,
    ident: &str,
    dedicado: Option<&Dedicado>,
    turno: &mut Turno<'_>,
) -> Asegurado {
    match dedicado {
        Some(dedicado) => dedicado.asegurar(gestor, ident, turno),
        None => asegurar(gestor, ident, turno),
    }
}

/// `_chat()`.
pub(super) fn chat(
    gestor: &Arc<Gestor>,
    (peticion, cuerpo): (&Peticion, Vec<u8>),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let crudo = preparar_imagenes(cuerpo);
    let Some(valor) = proxy::json_de(&crudo)? else {
        proxy::error(respuesta, 400, "cuerpo JSON inválido");
        return Ok(());
    };
    let Value::Object(datos) = valor else {
        return Err(Fallo::Lanza(
            "AttributeError: el cuerpo no es un objeto".into(),
        ));
    };
    let chat = match preparar(gestor, peticion, crudo, datos)? {
        Ok(chat) => chat,
        Err(motivo) => {
            proxy::error(respuesta, 400, &motivo);
            return Ok(());
        }
    };
    uso::registrar_uso(gestor, &chat.ident, respuesta)?;
    volcado::volcar(gestor, &chat.ident, &chat.crudo);
    let ident = chat.ident.clone();
    let servida = servir(gestor, chat, peticion, respuesta);
    // La respuesta ya está escrita: que no se pueda apuntar no la convierte en un fallo.
    let _ = uso::registrar_uso(gestor, &ident, respuesta);
    servida
}

/// Lo que `_chat` hace antes de registrar el uso: el modelo, lo que no va al motor y lo que esta
/// versión aún no reproduce. `Ok(Err(motivo))` es una petición que no se admite.
fn preparar(
    gestor: &Gestor,
    peticion: &Peticion,
    crudo: Vec<u8>,
    mut datos: Map<String, Value>,
) -> Result<Result<Chat, String>, Fallo> {
    gestor.refrescar()?;
    let catalogo = gestor.catalogo();
    let ident = ident_de_modelo(datos.get("model"), &catalogo);
    // El motor recibe el id del catálogo: con otro nombre, algunos buscarían ese modelo por su cuenta.
    let nombre = catalogo.contains_key(&ident).then_some(ident.as_str());
    let crudo = match cuerpo::revisar(gestor, &ident, &mut datos, nombre) {
        Ok(false) => crudo,
        Ok(true) => cuerpo::volcar(datos.clone())?,
        Err(motivo) => return Ok(Err(motivo)),
    };
    let ident = if ident == "lfm3-1.7b" && con_imagen(&datos) {
        "lfm3-vl-2b".to_owned()
    } else {
        ident
    };
    // `traducir_razonamiento` vuelve a releer el catálogo y lee la spec.
    gestor.refrescar()?;
    let catalogo = gestor.catalogo();
    let vacia = Map::new();
    let spec = match catalogo.get(&ident) {
        Some(Value::Object(spec)) => spec,
        Some(valor) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::Lanza(
                "AttributeError: la spec no es un objeto".into(),
            ));
        }
        _ => &vacia,
    };
    let motor_medido = huella::motor_de(spec.get("motor_elegido"), spec.get("motor"));
    huella::comprobar(gestor.rutas(), (spec.get("contexto"), motor_medido))?;
    if sin_portar_salvo_dedicado(&Value::Object(spec.clone())) {
        return Err(Fallo::NoPortado(
            "un puerto_proxy sin proxy_externo o un respaldo que no es un objeto",
        ));
    }
    let dedicado = Dedicado::de_spec(spec)?;
    // Sin servidor dedicado, una modalidad o un `servicio` con su `puerto` se sirven como cualquier
    // otro modelo; solo `recuperar_compartido` mira ese servicio.
    let recuperable = if dedicado.is_some() {
        None
    } else {
        Dedicado::recuperable(spec)?
    };
    let crudo = razonamiento::traducir(spec, &mut datos, crudo)?;
    let crudo = neutralizar_marcas_imagen(crudo, &datos)?;
    volcado::comprobar(gestor)?;
    let capacidad = capacidad_kv(spec)?.unwrap_or(SIN_LIMITE);
    let mlx = spec.get("motor").and_then(Value::as_str) == Some("mlx");
    if mlx && !json_py::fiel(&Value::Object(datos.clone())) {
        return Err(Fallo::NoPortado("un JSON que solo Python vuelca"));
    }
    // `http.client` rechaza una ruta con controles o que no es ASCII, y el relay lo reintentaría.
    let ruta = peticion
        .ruta
        .rsplit_once('#')
        .map_or(peticion.ruta.as_str(), |(r, _)| r);
    if ruta
        .chars()
        .any(|c| c <= ' ' || c == '\u{7f}' || !c.is_ascii())
    {
        return Err(Fallo::NoPortado("una ruta que http.client rechaza"));
    }
    let stream = datos.get("stream") == Some(&Value::Bool(true));
    let sesion = activas::sesion_de(&datos);
    Ok(Ok(Chat {
        ident,
        crudo,
        datos,
        mlx,
        stream,
        sesion,
        capacidad,
        dedicado,
        recuperable,
    }))
}

/// LFM3 tiene un id para el texto y otro para la visión: una petición a `lfm3-1.7b` con una imagen
/// en algún mensaje va a `lfm3-vl-2b`, aunque el cuerpo siga nombrando `lfm3-1.7b`.
fn con_imagen(datos: &Map<String, Value>) -> bool {
    let es_imagen = |parte: &Value| {
        parte
            .get("type")
            .and_then(Value::as_str)
            .is_some_and(|tipo| ["image_url", "input_image", "image"].contains(&tipo))
    };
    match datos.get("messages") {
        Some(Value::Array(mensajes)) => mensajes.iter().any(|mensaje| {
            matches!(mensaje.get("content"), Some(Value::Array(partes)) if partes.iter().any(es_imagen))
        }),
        _ => false,
    }
}

#[cfg(test)]
const SIPS: &str = "sips";
#[cfg(not(test))]
const SIPS: &str = "/usr/bin/sips";

const TOPE_IMAGENES_LISTAS: usize = 64 << 20;
static IMAGEN_EN_JSON: LazyLock<Option<regex::bytes::Regex>> = LazyLock::new(|| {
    regex::bytes::Regex::new(r#""data:image/[\w.+-]+;base64,([A-Za-z0-9+/=]+)""#).ok()
});
static IMAGENES_LISTAS: LazyLock<Mutex<HashMap<[u8; 32], Vec<u8>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static SIGUIENTE_TEMPORAL: AtomicU64 = AtomicU64::new(0);

struct CarpetaTemporal(PathBuf);

impl CarpetaTemporal {
    fn nueva() -> Option<Self> {
        for _ in 0..100 {
            let id = SIGUIENTE_TEMPORAL.fetch_add(1, Ordering::Relaxed);
            let ruta =
                std::env::temp_dir().join(format!("brida-imagen-{}-{id}", std::process::id()));
            let mut constructor = fs::DirBuilder::new();
            constructor.mode(0o700);
            match constructor.create(&ruta) {
                Ok(()) => return Some(Self(ruta)),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(_) => return None,
            }
        }
        None
    }
}

impl Drop for CarpetaTemporal {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[derive(Clone, Copy)]
enum Orden {
    Little,
    Big,
}

impl Orden {
    fn u16(self, datos: &[u8], inicio: usize) -> Option<u16> {
        let bytes = datos.get(inicio..inicio.checked_add(2)?)?;
        Some(match self {
            Self::Little => u16::from_le_bytes([bytes[0], bytes[1]]),
            Self::Big => u16::from_be_bytes([bytes[0], bytes[1]]),
        })
    }

    fn u32(self, datos: &[u8], inicio: usize) -> Option<u32> {
        let bytes = datos.get(inicio..inicio.checked_add(4)?)?;
        Some(match self {
            Self::Little => u32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]),
            Self::Big => u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]),
        })
    }

    fn a_u16(self, valor: u16) -> [u8; 2] {
        match self {
            Self::Little => valor.to_le_bytes(),
            Self::Big => valor.to_be_bytes(),
        }
    }
}

fn orientacion_exif(jpeg: &[u8]) -> Option<(u8, usize, Orden)> {
    if jpeg.len() < 4 || jpeg[0] != 0xff || jpeg[1] != 0xd8 {
        return None;
    }
    let mut i = 2_usize;
    while i + 4 <= jpeg.len() && jpeg[i] == 0xff && jpeg[i + 1] != 0xda {
        let largo = usize::from(u16::from_be_bytes([jpeg[i + 2], jpeg[i + 3]]));
        if jpeg[i + 1] == 0xe1 && jpeg.get(i + 4..i + 10) == Some(&b"Exif\0\0"[..]) {
            let t = i + 10;
            let orden = if jpeg.get(t..t + 2) == Some(&b"II"[..]) {
                Orden::Little
            } else {
                Orden::Big
            };
            let desplazamiento = usize::try_from(orden.u32(jpeg, t + 4)?).ok()?;
            let d = t.checked_add(desplazamiento)?;
            let numero = orden.u16(jpeg, d)?;
            for n in 0..usize::from(numero) {
                let e = d.checked_add(2 + 12 * n)?;
                if orden.u16(jpeg, e) == Some(0x0112) {
                    let valor = u8::try_from(orden.u16(jpeg, e + 8)?).ok()?;
                    let donde = e.checked_add(8)?;
                    return (1..=8).contains(&valor).then_some((valor, donde, orden));
                }
            }
            return None;
        }
        i = i.checked_add(2 + largo.max(2))?;
    }
    None
}

fn imagen_compatible(datos: &[u8]) -> bool {
    datos.starts_with(b"\xff\xd8\xff")
        || datos.starts_with(b"\x89PNG")
        || datos.starts_with(b"GIF8")
        || datos.starts_with(b"BM")
        || (datos.get(..4) == Some(&b"RIFF"[..]) && datos.get(8..12) == Some(&b"WEBP"[..]))
}

fn giros_exif(valor: u8) -> Option<&'static [&'static str]> {
    match valor {
        2 => Some(&["-f", "horizontal"]),
        3 => Some(&["-r", "180"]),
        4 => Some(&["-f", "vertical"]),
        5 => Some(&["-r", "270", "-f", "horizontal"]),
        6 => Some(&["-r", "90"]),
        7 => Some(&["-r", "90", "-f", "horizontal"]),
        8 => Some(&["-r", "270"]),
        _ => None,
    }
}

fn sips(datos: &[u8], opciones: &[&str]) -> Option<Vec<u8>> {
    let carpeta = CarpetaTemporal::nueva()?;
    let entrada = carpeta.0.join("entrada");
    let salida = carpeta.0.join("salida.jpg");
    fs::write(&entrada, datos).ok()?;
    let mut orden = Command::new(SIPS);
    orden
        .args(["-s", "format", "jpeg", "-s", "formatOptions", "100"])
        .args(opciones.iter().copied())
        .arg(&entrada)
        .arg("--out")
        .arg(&salida);
    let resultado = brida_nucleo::con_espera(&mut orden, Duration::from_secs(30)).ok()?;
    if resultado.codigo != Some(0) {
        return None;
    }
    fs::read(salida).ok()
}

fn enderezar(datos: &[u8]) -> Option<Vec<u8>> {
    let mut datos = if imagen_compatible(datos) {
        datos.to_vec()
    } else {
        sips(datos, &[])?
    };
    if !datos.starts_with(b"\xff\xd8") {
        return Some(datos);
    }
    let (valor, _, _) = orientacion_exif(&datos).unwrap_or((1, 0, Orden::Big));
    if valor == 1 {
        return Some(datos);
    }
    datos = sips(&datos, giros_exif(valor)?)?;
    let (valor, donde, orden) = orientacion_exif(&datos).unwrap_or((1, 0, Orden::Big));
    if valor != 1 {
        let fin = donde.checked_add(2)?;
        datos.get_mut(donde..fin)?.copy_from_slice(&orden.a_u16(1));
    }
    Some(datos)
}

fn cambiar_imagen(b64: &[u8], completo: &[u8]) -> Vec<u8> {
    let Ok(datos) = BASE64.decode(b64) else {
        return completo.to_vec();
    };
    if datos.starts_with(b"\xff\xd8") {
        if orientacion_exif(&datos).is_none_or(|(valor, _, _)| valor == 1) {
            return completo.to_vec();
        }
    } else {
        let marca = &completo[..completo.len().min(24)];
        if imagen_compatible(&datos) || marca.windows(3).any(|v| v == b"svg") {
            return completo.to_vec();
        }
    }
    let clave: [u8; 32] = Sha256::digest(b64).into();
    let lista = IMAGENES_LISTAS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .get(&clave)
        .cloned();
    if let Some(lista) = lista {
        return lista;
    }
    let Some(preparada) = enderezar(&datos) else {
        return completo.to_vec();
    };
    let mut lista = b"\"data:image/jpeg;base64,".to_vec();
    lista.extend_from_slice(BASE64.encode(preparada).as_bytes());
    lista.push(b'"');
    let mut listas = IMAGENES_LISTAS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    listas.insert(clave, lista.clone());
    let mut total: usize = listas.values().map(Vec::len).sum();
    while total > TOPE_IMAGENES_LISTAS && listas.len() > 1 {
        let Some(primera) = listas.keys().next().copied() else {
            break;
        };
        let Some(vieja) = listas.remove(&primera) else {
            break;
        };
        total = total.saturating_sub(vieja.len());
    }
    lista
}

fn preparar_imagenes(crudo: Vec<u8>) -> Vec<u8> {
    if !crudo
        .windows(b"\"data:image/".len())
        .any(|v| v == b"\"data:image/")
    {
        return crudo;
    }
    let Some(regex) = IMAGEN_EN_JSON.as_ref() else {
        return crudo;
    };
    regex
        .replace_all(&crudo, |capturas: &regex::bytes::Captures<'_>| {
            let completo = capturas.get(0).map_or(&[][..], |m| m.as_bytes());
            let b64 = capturas.get(1).map_or(&[][..], |m| m.as_bytes());
            cambiar_imagen(b64, completo)
        })
        .into_owned()
}

/// `neutralizar_marcas_imagen(crudo)`: si el cuerpo lleva alguna marca de imagen, el JSON se vuelve
/// a escribir compacto (`separators=(",", ":")`, sin `ensure_ascii`) con las marcas escapadas en
/// los textos de los mensajes, con un espacio de anchura cero tras «<». Las imágenes reales no se
/// tocan. Unos `messages` que no se pueden recorrer lanzan, como `TypeError` en el original.
fn neutralizar_marcas_imagen(crudo: Vec<u8>, datos: &Map<String, Value>) -> Result<Vec<u8>, Fallo> {
    let con_marca = MARCAS_IMAGEN
        .iter()
        .any(|m| crudo.windows(m.len()).any(|v| v == m.as_bytes()));
    if !con_marca {
        return Ok(crudo);
    }
    if !json_py::fiel(&Value::Object(datos.clone())) {
        return Err(Fallo::NoPortado("un JSON que solo Python vuelca"));
    }
    let mut peticion = datos.clone();
    match peticion.get_mut("messages") {
        Some(Value::Array(mensajes)) => {
            for mensaje in mensajes.iter_mut().filter_map(Value::as_object_mut) {
                match mensaje.get_mut("content") {
                    Some(Value::String(texto)) => neutralizar_marcas(texto),
                    Some(Value::Array(partes)) => {
                        for parte in partes.iter_mut().filter_map(Value::as_object_mut) {
                            if let Some(Value::String(texto)) = parte.get_mut("text") {
                                neutralizar_marcas(texto);
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
        // `peticion.get("messages") or []`: un número o `true` no se pueden recorrer.
        Some(valor @ (Value::Number(_) | Value::Bool(_))) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::Lanza(
                "TypeError: los messages no se pueden recorrer".into(),
            ));
        }
        // Un texto o un objeto se recorren sin dar ningún mensaje que sea un objeto.
        _ => {}
    }
    Ok(json_py::volcar_compacto(&Value::Object(peticion)).into_bytes())
}

/// `_neutralizar_marcas(texto)`: cada marca, en orden, con «<\u{200b}» en vez de «<».
fn neutralizar_marcas(texto: &mut String) {
    for marca in MARCAS_IMAGEN {
        if texto.contains(marca) {
            *texto = texto.replace(marca, &format!("<\u{200b}{}", &marca[1..]));
        }
    }
}

/// `ident_de_modelo(peticion.get("model") or "", catalogo)`: el id tal cual si está en el
/// catálogo; si no, sin el prefijo del proveedor. Lo que no es un texto es `""`.
fn ident_de_modelo(bruto: Option<&Value>, catalogo: &Map<String, Value>) -> String {
    let ident = bruto.and_then(Value::as_str).unwrap_or_default();
    if !ident.is_empty() && catalogo.contains_key(ident) {
        return ident.to_owned();
    }
    ident.rsplit('/').next().unwrap_or_default().to_owned()
}

/// `gestor.capacidad_kv(ident)`: los tokens de la caché KV que comparten las ranuras del modelo, o
/// `None` si no la comparten. Solo con llama-server, varias ranuras y `--kv-unified` (o `-kvu`):
/// con una ranura el propio servidor pone en cola, y mlx-serve tiene su propia admisión. Lo que el
/// original lee con `int()` y no es un entero (o un contexto negativo) deriva.
pub(super) fn capacidad_kv(spec: &Map<String, Value>) -> Result<Option<u64>, Fallo> {
    if spec.get("motor").and_then(Value::as_str) == Some("mlx") {
        return Ok(None);
    }
    let entero = |clave: &str, que: &'static str| match spec.get(clave) {
        None => Ok(None),
        Some(valor) if !json_py::verdadero(Some(valor)) => Ok(None),
        Some(Value::Number(n)) if n.is_i64() || n.is_u64() => Ok(n.as_i64()),
        Some(_) => Err(Fallo::NoPortado(que)),
    };
    let ranuras = entero("parallel_slots", "unas ranuras que no son un entero")?.unwrap_or(1);
    if ranuras <= 1 {
        return Ok(None);
    }
    let unificada = match spec.get("extra_args") {
        None => false,
        Some(valor) if !json_py::verdadero(Some(valor)) => false,
        Some(Value::Array(extra)) if extra.iter().all(Value::is_string) => extra
            .iter()
            .any(|a| matches!(a.as_str(), Some("--kv-unified" | "-kvu"))),
        Some(_) => return Err(Fallo::NoPortado("unos extra_args que no son textos")),
    };
    if !unificada {
        return Ok(None);
    }
    match entero("contexto", "un contexto que no es un entero")? {
        None => Ok(None),
        Some(contexto) => u64::try_from(contexto)
            .map(Some)
            .map_err(|_| Fallo::NoPortado("un contexto negativo")),
    }
}

/// `_servir_chat` sin `stream`: espera el turno, asegura el backend y le pasa la petición.
fn servir(
    gestor: &Arc<Gestor>,
    chat: Chat,
    peticion: &Peticion,
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    if chat.stream {
        return stream::servir(gestor, chat, peticion, respuesta);
    }
    let kv = chat.presupuesto(gestor);
    let compatibles = chat.modelos_compatibles(gestor);
    let Chat {
        ident,
        crudo,
        mut datos,
        mlx,
        capacidad,
        dedicado,
        recuperable,
        sesion,
        ..
    } = chat;
    let estimados = tokens_estimados(&crudo);
    let kv = kv.as_deref().unwrap_or_else(|| gestor.kv());
    let turno = Turno::con_conviven(kv, (capacidad, estimados), &ident, compatibles);
    let mut turno = Dedicado::sin_esperar_a_que_carguen(dedicado.as_ref(), (gestor, &ident), turno);
    let abandonado = AtomicBool::new(false);
    let sin_encender = |respuesta: &mut Respuesta<'_>, motivo: &str| {
        let mensaje = motivo::para_la_persona(gestor, &ident, motivo);
        proxy::error(respuesta, 503, &mensaje);
        Ok(())
    };
    if !vigia::esperar_turno(&mut turno, respuesta.cliente(), &abandonado) {
        return match otro_ocupado(gestor, &ident, &turno) {
            Some(motivo) => sin_encender(respuesta, &motivo),
            None => Ok(()),
        };
    }
    anotar_espera(gestor, &ident, &turno);
    if let Err(motivo) = asegurar_chat(gestor, &ident, dedicado.as_ref(), &mut turno)? {
        return sin_encender(respuesta, &motivo);
    }
    let crudo = if mlx {
        reapuntar_modelo(&mut datos).unwrap_or(crudo)
    } else {
        crudo
    };
    let relay = relay::Relay {
        gestor,
        ident: &ident,
        crudo: &crudo,
        peticion,
        sesion: sesion.as_deref(),
        stream: false,
        turno: Mutex::new(turno),
        dedicado: dedicado.as_ref(),
        recuperable: dedicado.as_ref().or(recuperable.as_ref()),
    };
    relay.relay(respuesta, (relay::Cabecera::Pendiente, true))
}

/// `_otro_ocupado(ident, turno)`: el motivo si otro modelo de esta instancia no dejó sitio a tiempo. El turno se da antes
/// de encender: el otro puede estar respondiendo o encendiéndose todavía.
pub(super) fn otro_ocupado(gestor: &Gestor, ident: &str, turno: &Turno<'_>) -> Option<String> {
    let otro = turno.ocupado.as_deref()?;
    let (que, motivo) = if gestor.respuestas().de(otro) > 0 {
        (
            "respondiendo",
            motivo::ocupado(gestor.rutas(), ident, Some(otro)),
        )
    } else {
        (
            "encendiéndose",
            motivo::encendiendose(gestor.rutas(), ident, Some(otro)),
        )
    };
    gestor.log(&format!(
        "{ident}: {otro} sigue {que} en esta instancia y no caben los dos; no espero más"
    ));
    Some(motivo)
}

/// `_anotar_espera`: si la petición esperó un segundo o más a caber.
pub(super) fn anotar_espera(gestor: &Gestor, ident: &str, turno: &Turno<'_>) {
    if turno.esperado >= 1.0 {
        gestor.log(&format!(
            "{ident}: una petición de ~{} tokens esperó {:.0} s a caber en la caché KV compartida ({} tokens)",
            turno.estimados, turno.esperado, turno.capacidad
        ));
    }
}

/// `_reapuntar_modelo`: `default_model` y el rol `developer` como `system`, para `mlx_lm.server`.
/// `None` si no hay nada que cambiar (va el cuerpo tal cual).
pub(super) fn reapuntar_modelo(datos: &mut Map<String, Value>) -> Option<Vec<u8>> {
    let mut reescribir = datos.get("model").and_then(Value::as_str) != Some("default_model");
    if let Some(Value::Array(mensajes)) = datos.get_mut("messages") {
        for mensaje in mensajes.iter_mut().filter_map(Value::as_object_mut) {
            if mensaje.get("role").and_then(Value::as_str) == Some("developer") {
                mensaje.insert("role".into(), "system".into());
                reescribir = true;
            }
        }
    }
    if !reescribir {
        return None;
    }
    datos.insert("model".into(), "default_model".into());
    Some(volcar(&Value::Object(datos.clone())).into_bytes())
}

/// `json.dumps(datos)`: separadores de Python y todo en ASCII.
fn volcar(datos: &Value) -> String {
    json_py::a_ascii(&json_py::volcar(datos))
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::super::banco::Banco;
    use super::*;

    fn neutralizado(cuerpo: &str) -> Result<String, Fallo> {
        let datos = json_py::analizar(cuerpo).unwrap();
        let datos = datos.as_object().unwrap();
        neutralizar_marcas_imagen(cuerpo.as_bytes().to_vec(), datos)
            .map(|b| String::from_utf8(b).unwrap())
    }

    /// Como `neutralizar_marcas_imagen` del original: sin marca, el cuerpo tal cual; con alguna,
    /// el JSON compacto con las marcas escapadas solo en los textos de los mensajes.
    #[test]
    fn las_marcas_de_imagen_se_escapan_en_los_textos() {
        let tal_cual = r#"{"model": "m", "messages": []}"#;
        assert_eq!(neutralizado(tal_cual).ok().as_deref(), Some(tal_cual));
        let cuerpo = r#"{"model": "<image>", "n": -0, "x": 1E2, "messages": [
            {"role": "user", "content": "a <image> b <start_of_image> ñ"},
            {"content": [{"type": "text", "text": "<|image_pad|><__media__>"}, {"text": 3}, "x"]},
            "otro", {"content": null}]}"#;
        assert_eq!(
            neutralizado(cuerpo).ok().as_deref(),
            Some(
                "{\"model\":\"<image>\",\"n\":0,\"x\":100.0,\"messages\":[{\"role\":\"user\",\
                 \"content\":\"a <\u{200b}image> b <\u{200b}start_of_image> ñ\"},{\"content\":[{\
                 \"type\":\"text\",\"text\":\"<\u{200b}|image_pad|><\u{200b}__media__>\"},{\"text\":3},\
                 \"x\"]},\"otro\",{\"content\":null}]}"
            )
        );
        for (messages, lanza) in [("3", true), ("true", true), ("0", false), ("\"ab\"", false)] {
            let cuerpo = format!(r#"{{"model": "<image>", "messages": {messages}}}"#);
            assert_eq!(
                matches!(neutralizado(&cuerpo), Err(Fallo::Lanza(_))),
                lanza,
                "{cuerpo}"
            );
        }
    }

    /// El turno se da antes de encender: quien lo tiene puede estar encendiéndose todavía.
    #[test]
    fn el_que_no_deja_sitio_responde_o_se_enciende() {
        let banco = Banco::nuevo(&json!({"a": {}, "b": {}}), Vec::new());
        let gestor = &banco.gestor;
        let nunca = AtomicBool::new(false);
        let mut primero = Turno::nuevo(gestor.kv(), (1, 1), "a");
        assert!(primero.esperar(&nunca));
        let motivo = || {
            let mut segundo = Turno::nuevo(gestor.kv(), (1, 1), "b");
            assert!(!segundo.esperar(&nunca));
            otro_ocupado(gestor, "b", &segundo).unwrap()
        };
        assert!(motivo().contains("«a» se está encendiendo"));
        primero.responde(gestor.respuestas());
        assert!(motivo().contains("«a» está respondiendo"));
    }

    #[test]
    fn el_id_pierde_el_proveedor_si_no_esta_en_el_catalogo() {
        let catalogo = json!({"a/b": {}}).as_object().cloned().unwrap_or_default();
        let ident = |v: Value| ident_de_modelo(Some(&v), &catalogo);
        assert_eq!(ident(json!("a/b")), "a/b");
        assert_eq!(ident(json!("p/c/d")), "d");
        assert_eq!(ident(json!(3)), "");
        assert_eq!(ident_de_modelo(None, &catalogo), "");
    }

    #[test]
    fn mlx_recibe_default_model_y_system() {
        let mut datos =
            json!({"model": "x", "messages": [{"role": "developer", "content": "é"}, 3]})
                .as_object()
                .cloned()
                .unwrap_or_default();
        let crudo = reapuntar_modelo(&mut datos).unwrap_or_default();
        assert_eq!(
            String::from_utf8(crudo).unwrap_or_default(),
            r#"{"model": "default_model", "messages": [{"role": "system", "content": "\u00e9"}, 3]}"#
        );
        let mut igual = json!({"model": "default_model"})
            .as_object()
            .cloned()
            .unwrap_or_default();
        assert!(reapuntar_modelo(&mut igual).is_none());
    }
}

#[cfg(test)]
mod pruebas_imagenes {
    use super::*;
    use base64::engine::general_purpose::STANDARD as BASE64;
    use brida_nucleo::{Entorno, RutasBrida};
    use std::collections::BTreeMap;
    use std::ffi::OsString;
    use std::fs;
    use std::io::{Read as _, Write as _};
    use std::net::{TcpListener, TcpStream};
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::PathBuf;
    use std::sync::Mutex;

    use super::super::gestor::{Gestor, Instancia};
    use super::super::http::{self, Protocolo};
    use super::super::importar::Gracia;

    const JPEG_PRUEBA_B64: &str = concat!(
        "/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAACAAMDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QA",
        "tRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6",
        "Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJ",
        "ytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQD",
        "BAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK",
        "U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX",
        "2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBQMDAwUGBQUFBQYIBgYGBgYICggICAgICAoKCgoKCgoKDAwMDAwM",
        "Dg4ODg4PDw8PDw8PDw8P/9sAQwECAgIEBAQHBAQHEAsJCxAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ",
        "EBAQEBAQEBAQ/90ABAAB/9oADAMBAAIRAxEAPwD8x/jR/wAj/P8A9eGk/wDput68rr1T40f8j/P/ANeGk/8Aput68rr/AGd+j3/y",
        "QPD/AP2B4b/0zA/O81/3qr/il+bP/9k="
    );
    static PATH_PRUEBA: Mutex<()> = Mutex::new(());
    static CARPETA_CONTADOR: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    struct CarpetaPrueba(PathBuf);

    impl CarpetaPrueba {
        fn nueva() -> Self {
            let contador = CARPETA_CONTADOR.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let ruta = std::env::temp_dir().join(format!(
                "brida-chat-imagenes-{}-{}",
                std::process::id(),
                contador
            ));
            fs::create_dir_all(&ruta).expect("crear carpeta de la focal");
            Self(ruta)
        }
    }

    impl Drop for CarpetaPrueba {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    struct RestaurarPath(Option<OsString>);

    impl Drop for RestaurarPath {
        fn drop(&mut self) {
            // SAFETY: la focal serializa el cambio con PATH_PRUEBA y restaura su valor original.
            match self.0.take() {
                Some(valor) => {
                    // SAFETY: la focal serializa el cambio con PATH_PRUEBA.
                    unsafe { std::env::set_var("PATH", valor) };
                }
                None => {
                    // SAFETY: la focal serializa el cambio con PATH_PRUEBA.
                    unsafe { std::env::remove_var("PATH") };
                }
            }
        }
    }

    fn jpeg_prueba() -> Vec<u8> {
        BASE64.decode(JPEG_PRUEBA_B64).expect("JPEG real válido")
    }

    fn segmento(marca: u8, datos: &[u8]) -> Vec<u8> {
        let mut resultado = vec![0xff, marca];
        resultado.extend_from_slice(
            &u16::try_from(datos.len() + 2)
                .expect("segmento demasiado grande")
                .to_be_bytes(),
        );
        resultado.extend_from_slice(datos);
        resultado
    }

    fn jpeg_con_orientacion(orientacion: u8, com: usize) -> Vec<u8> {
        let mut tiff = b"II".to_vec();
        tiff.extend_from_slice(&42_u16.to_le_bytes());
        tiff.extend_from_slice(&8_u32.to_le_bytes());
        tiff.extend_from_slice(&1_u16.to_le_bytes());
        tiff.extend_from_slice(&0x0112_u16.to_le_bytes());
        tiff.extend_from_slice(&3_u16.to_le_bytes());
        tiff.extend_from_slice(&1_u32.to_le_bytes());
        tiff.extend_from_slice(&u16::from(orientacion).to_le_bytes());
        tiff.extend_from_slice(&[0, 0]);
        tiff.extend_from_slice(&0_u32.to_le_bytes());
        let mut exif = b"Exif\0\0".to_vec();
        exif.extend_from_slice(&tiff);
        let mut extra = Vec::new();
        for i in 0..com {
            let datos = vec![u8::try_from(i).expect("COM demasiado grande"); 50_000];
            extra.extend_from_slice(&segmento(0xfe, &datos));
        }
        extra.extend_from_slice(&segmento(0xe1, &exif));
        let jpeg = jpeg_prueba();
        let mut i = 2_usize;
        while i + 4 <= jpeg.len() && jpeg[i + 1] != 0xda {
            i += 2 + usize::from(u16::from_be_bytes([jpeg[i + 2], jpeg[i + 3]]));
        }
        assert!(i + 4 <= jpeg.len(), "el JPEG de prueba no contiene SOS");
        let mut resultado = jpeg[..i].to_vec();
        resultado.extend_from_slice(&extra);
        resultado.extend_from_slice(&jpeg[i..]);
        resultado
    }

    fn peticion(mime: &[u8], datos: &[u8]) -> Vec<u8> {
        let mut cuerpo = b"{\"model\":\"m\",\"image\":\"data:image/".to_vec();
        cuerpo.extend_from_slice(mime);
        cuerpo.extend_from_slice(b";base64,");
        cuerpo.extend_from_slice(BASE64.encode(datos).as_bytes());
        cuerpo.extend_from_slice(b"\"}");
        cuerpo
    }

    fn datos_de(cuerpo: &[u8]) -> Vec<u8> {
        let texto = std::str::from_utf8(cuerpo).expect("la focal es ASCII");
        let inicio = texto.find("base64,").expect("base64") + 7;
        let fin = texto[inicio..].find('"').expect("cierre de URL") + inicio;
        BASE64.decode(&texto[inicio..fin]).expect("base64 válido")
    }

    fn dimensiones_jpeg(datos: &[u8]) -> (u32, u32, String) {
        let carpeta = CarpetaPrueba::nueva();
        let ruta = carpeta.0.join("salida.jpg");
        fs::write(&ruta, datos).expect("JPEG de salida");
        let salida = Command::new("/usr/bin/sips")
            .args(["-g", "pixelWidth", "-g", "pixelHeight", "-g", "format"])
            .arg(&ruta)
            .output()
            .expect("sips de verificación");
        assert!(salida.status.success(), "sips no pudo leer la salida");
        let texto = String::from_utf8(salida.stdout).expect("salida ASCII de sips");
        let valor = |clave: &str| {
            texto
                .lines()
                .find_map(|linea| linea.trim().strip_prefix(&format!("{clave}: ")))
                .unwrap_or_else(|| panic!("falta {clave}"))
                .to_owned()
        };
        (
            valor("pixelWidth").parse().expect("anchura numérica"),
            valor("pixelHeight").parse().expect("altura numérica"),
            valor("format"),
        )
    }

    fn crear_doble_sips(
        carpeta: &CarpetaPrueba,
        jpeg: &std::path::Path,
        registro: &std::path::Path,
    ) {
        let sips = carpeta.0.join("sips");
        let script = format!(
            r#"#!/usr/bin/env python3
import pathlib, sys
args = sys.argv[1:]
out = pathlib.Path(args[args.index("--out") + 1])
inp = pathlib.Path(args[args.index("--out") - 1])
data = inp.read_bytes()
with open({registro:?}, "a", encoding="utf-8") as f:
    f.write(" ".join(args) + "\n")
out.write_bytes(data if data.startswith(b"\xff\xd8") else pathlib.Path({jpeg:?}).read_bytes())
"#,
            registro = registro.to_string_lossy(),
            jpeg = jpeg.to_string_lossy(),
        );
        fs::write(&sips, script).expect("doble de sips");
        let mut permisos = fs::metadata(&sips).expect("doble presente").permissions();
        permisos.set_mode(0o755);
        fs::set_permissions(&sips, permisos).expect("doble ejecutable");
    }

    fn gestor_http(carpeta: &CarpetaPrueba) -> (Arc<Gestor>, PathBuf) {
        let home_http = carpeta.0.join("home-http");
        let btmp_http = carpeta.0.join("btmp-http");
        let prueba_http = btmp_http.join("pruebas-gestor/p");
        let nvme_http = prueba_http.join("datos");
        fs::create_dir_all(home_http.join(".minimax")).expect("HOME de la focal HTTP");
        fs::create_dir_all(&nvme_http).expect("NVME de la focal HTTP");
        fs::write(
            home_http.join(".minimax/modelos-locales.json"),
            br#"{"m":{"motor":"externo","puerto":0}}"#,
        )
        .expect("catálogo de la focal HTTP");
        fs::write(home_http.join(".minimax/.volcar-peticiones"), b"").expect("volcado");
        let texto = |ruta: &std::path::Path| ruta.to_string_lossy().into_owned();
        let entorno = Entorno::nuevo(
            BTreeMap::from([
                ("HOME".to_owned(), texto(&home_http)),
                ("BRIDA_TMP".to_owned(), texto(&btmp_http)),
                ("GESTOR_PRUEBA".to_owned(), texto(&prueba_http)),
                ("GESTOR_PRUEBA_RAIZ".to_owned(), texto(&nvme_http)),
            ]),
            texto(&home_http),
        );
        let rutas = RutasBrida::resolver(&entorno).expect("rutas de la focal HTTP");
        let gestor = Arc::new(
            Gestor::nuevo(
                &rutas,
                &home_http,
                Instancia {
                    nombre: "studio",
                    registro: home_http.join(".config/modelos-locales/studio.log"),
                    registro_backend: home_http.join(".minimax/mcode-backend.log"),
                    puerto_backend: 8801,
                    ajustes: serde_json::Map::new(),
                    hermanas: vec![],
                },
                Gracia {
                    ttl: serde_json::json!(300),
                    segundos: 300.0,
                    sin_envoltorio: 300.0,
                },
            )
            .expect("gestor de la focal HTTP"),
        );
        (gestor, home_http)
    }

    fn enviar_http(
        gestor: &Arc<Gestor>,
        home_http: &std::path::Path,
        cuerpo_http: &[u8],
    ) -> Vec<u8> {
        let oyente = TcpListener::bind(("127.0.0.1", 0)).expect("oyente de la focal HTTP");
        let puerto = oyente.local_addr().expect("puerto de la focal").port();
        let gestor_http = Arc::clone(gestor);
        let servidor = std::thread::spawn(move || {
            let (flujo, _) = oyente.accept().expect("aceptar la focal HTTP");
            let atiende = move |peticion: &http::Peticion,
                                lector: &mut dyn std::io::BufRead,
                                respuesta: &mut http::Respuesta<'_>| {
                let largo = peticion.cabecera("Content-Length").unwrap_or_default();
                let cuerpo = crate::cuerpo_http::leer(largo, "", lector).expect("cuerpo HTTP");
                chat(&gestor_http, (peticion, cuerpo), respuesta)
                    .map_err(|_| http::Excepcion("fallo de chat de la focal".into()))
            };
            http::conexion(&flujo, Protocolo::Http11, &["POST"], &atiende);
        });
        let mut cliente = TcpStream::connect(("127.0.0.1", puerto)).expect("cliente HTTP");
        let cabecera = format!(
            "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            cuerpo_http.len()
        );
        cliente
            .write_all(cabecera.as_bytes())
            .expect("cabecera HTTP");
        cliente.write_all(cuerpo_http).expect("cuerpo HTTP");
        cliente
            .shutdown(std::net::Shutdown::Write)
            .expect("cerrar la escritura HTTP");
        let mut respuesta = Vec::new();
        let _ = cliente.read_to_end(&mut respuesta);
        servidor.join().expect("servidor HTTP");
        let volcado = home_http.join(".minimax/volcado");
        let entradas: Vec<_> = fs::read_dir(volcado)
            .expect("volcado de la petición")
            .collect();
        assert_eq!(entradas.len(), 1);
        fs::read(entradas[0].as_ref().expect("entrada de volcado").path()).expect("cuerpo volcado")
    }

    #[test]
    fn el_chat_conserva_jpeg_y_prepara_exif_heic_avif_y_tiff() {
        let carpeta = CarpetaPrueba::nueva();
        let _bloqueo = PATH_PRUEBA
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let original_path = std::env::var_os("PATH");
        let _restaurar = RestaurarPath(original_path.clone());
        let jpeg = carpeta.0.join("jpeg.bin");
        let registro = carpeta.0.join("sips.log");
        fs::write(&jpeg, jpeg_prueba()).expect("JPEG real");
        crear_doble_sips(&carpeta, &jpeg, &registro);
        let camino_original = original_path.unwrap_or_default();
        let mut caminos = vec![carpeta.0.clone()];
        caminos.extend(std::env::split_paths(&camino_original));
        let camino = std::env::join_paths(caminos).expect("PATH de la focal");
        // SAFETY: la focal mantiene PATH_PRUEBA y restaura PATH al terminar.
        unsafe { std::env::set_var("PATH", camino) };

        let valido = peticion(b"jpeg", &jpeg_prueba());
        assert_eq!(preparar_imagenes(valido.clone()), valido);

        let girado = jpeg_con_orientacion(6, 0);
        let cuerpo = preparar_imagenes(peticion(b"jpeg", &girado));
        let preparado = datos_de(&cuerpo);
        assert_ne!(preparado, girado);
        assert!(
            preparado
                .windows(10)
                .any(|v| v == b"\x12\x01\x03\x00\x01\x00\x00\x00\x01\x00")
        );

        for (mime, datos) in [
            (&b"heic"[..], &b"\x00\x00\x00\x18ftypheic"[..]),
            (&b"avif"[..], &b"\x00\x00\x00\x18ftypavif"[..]),
            (&b"tiff"[..], &b"II*\x00\x08\x00\x00\x00"[..]),
        ] {
            let cuerpo = preparar_imagenes(peticion(mime, datos));
            assert!(
                cuerpo
                    .windows(b"\"data:image/jpeg;base64,".len())
                    .any(|v| v == b"\"data:image/jpeg;base64,")
            );
            assert_eq!(datos_de(&cuerpo), jpeg_prueba());
        }

        let (gestor, home_http) = gestor_http(&carpeta);
        let guardado = enviar_http(
            &gestor,
            &home_http,
            &peticion(b"heic", b"\x00\x00\x00\x18ftypheic-http"),
        );
        assert!(
            guardado
                .windows(b"\"data:image/jpeg;base64,".len())
                .any(|v| v == b"\"data:image/jpeg;base64,")
        );
        assert_eq!(datos_de(&guardado), jpeg_prueba());

        let registro = fs::read_to_string(registro).expect("llamadas de sips");
        assert!(registro.contains("-r 90"));
        assert_eq!(registro.lines().count(), 5);
    }

    #[test]
    fn el_chat_http_endereza_exif_despues_de_mas_de_128_kib() {
        let carpeta = CarpetaPrueba::nueva();
        let _bloqueo = PATH_PRUEBA
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let original = jpeg_con_orientacion(6, 3);
        let exif = original
            .windows(6)
            .position(|v| v == b"Exif\0\0")
            .expect("APP1 de la focal");
        assert!(exif > 128 * 1024, "EXIF debe quedar después de 128 KB");
        let (gestor, home_http) = gestor_http(&carpeta);
        let guardado = enviar_http(&gestor, &home_http, &peticion(b"jpeg", &original));
        let preparado = datos_de(&guardado);
        assert_ne!(preparado, original);
        assert_eq!(dimensiones_jpeg(&preparado), (2, 3, "jpeg".to_owned()));
    }
}
