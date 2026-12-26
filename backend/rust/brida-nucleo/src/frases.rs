//! Las respuestas del servicio en el idioma de la orden: lo mismo que `gestor_modelos/idioma_frases.py`,
//! con sus mismos catálogos. `frases_casos.json` comprueba a los dos.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::{LazyLock, OnceLock};

use regex::{Captures, Regex, RegexBuilder};
use serde_json::{Map, Value};

use crate::{Entorno, idioma, json_py};

const CATALOGOS: [&str; 7] = [
    include_str!("../../../gestor_modelos/frases/al_dia.json"),
    include_str!("../../../gestor_modelos/frases/diagnostico.json"),
    include_str!("../../../gestor_modelos/frases/firma.json"),
    include_str!("../../../gestor_modelos/frases/generacion.json"),
    include_str!("../../../gestor_modelos/frases/idioma.json"),
    include_str!("../../../gestor_modelos/frases/instalacion.json"),
    include_str!("../../../gestor_modelos/frases/resto.json"),
];
/// En un hueco, esto dice que el texto son varias frases: antes de darlo por una sola se buscan por separado.
const DE_VARIAS: [&str; 5] = [". ", "; ", ", y", "\n", " · "];
/// Más trozos no son una frase del servicio, sino un registro pegado: no se busca en él cada combinación.
const TROZOS_MAXIMOS: usize = 24;

/// Lo que tiene que fijar una frase con huecos. Las más cortas («en {1}») solo se buscan dentro de un hueco, y
/// donde también escriben otros hace falta más.
const PESO: usize = 5;
const PESO_COMPARTIDO: usize = 12;
/// «en {1}», «de {1}» y «a {1}» dicen dónde está algo: no valen si lo que sigue es una palabra española («en uso»).
const PESO_NOMBRE: usize = 4;
/// Una frase más corta («{1} vacío») también encaja dentro de otra: no vale si deja español en un hueco.
const PESO_CORTO: usize = 12;

/// Qué campos de una respuesta lee la persona. Los demás son valores para el programa.
struct Campos {
    /// Solo llevan mensajes del servicio.
    de_brida: HashSet<String>,
    /// Del servicio, y una palabra suelta («generando») también es para la persona.
    palabras: HashSet<String>,
    /// También llevan nombres o textos de la persona, de un modelo o de un repositorio.
    compartidos: HashSet<String>,
    /// Son del servicio cuando a su lado va alguno de esos otros campos.
    con_hermano: Map<String, Value>,
    /// Cada clave es un nombre (un repositorio) y su valor, un mensaje del servicio.
    mapas: HashSet<String>,
}

impl Campos {
    fn leer() -> Self {
        let mut datos: Map<String, Value> =
            serde_json::from_str(include_str!("../../../gestor_modelos/frases_campos.json"))
                .unwrap_or_default();
        let con_hermano = match datos.remove("con_hermano") {
            Some(Value::Object(parejas)) => parejas,
            _ => Map::new(),
        };
        let nombres = |clave: &str| {
            let lista = datos.get(clave).and_then(Value::as_array);
            lista
                .into_iter()
                .flatten()
                .filter_map(|n| n.as_str().map(str::to_owned))
                .collect()
        };
        Self {
            de_brida: nombres("de_brida"),
            palabras: nombres("palabras"),
            compartidos: nombres("compartidos"),
            mapas: nombres("mapas"),
            con_hermano,
        }
    }
}

static CAMPOS: LazyLock<Campos> = LazyLock::new(Campos::leer);
/// `_SIN_DECIR`: palabras que en inglés y chino solo salen si algo se quedó en español.
static SIN_DECIR: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"\b(?:el|los|las|del|que|una|está|para|con|pero)\b").ok());
/// `_CITADO`: lo que va entre comillas es un nombre.
static CITADO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new("“[^”]*”").ok());
static HUECO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"\{([0-9]+)\}").ok());
static PALABRA_SUYA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^[a-záéíóúñü]+(?: \d+)?\.?$").ok());
static ESPANOL: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"\b(?:el|la|los|las|un|una|de|del|que|no|se|en|con|por|para|es|está)\b").ok()
});
static PALABRA: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"\w+").ok());
static SEPARADOR: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"\. |; |: |\n+| · | — |, y ").ok());
static DECIMAL: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^[-~≈]?\d+,\d+(?: ?[\w/%]+)?$").ok());
/// «25,2 GB» entre dos frases no es de nadie: se dice con el decimal de cada idioma.
static CIFRA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^[-~≈]?\d[\d.,]*(?: ?(?:[KMGT]?B|K|M|m?s|tok/s|%))?$").ok());
static CATALOGO: LazyLock<Catalogo> = LazyLock::new(Catalogo::leer);

/// Cómo se busca una frase con huecos.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Busqueda {
    /// Sin otra frase dentro de un hueco.
    Estricta,
    Flexible,
}

#[derive(Clone, Copy)]
enum Inicial {
    Mayuscula,
    Minuscula,
}

struct Frase {
    trozos: Vec<String>,
    huecos: Vec<String>,
    /// Caracteres que la frase fija.
    peso: usize,
    ingles: String,
    chino: String,
    patron: OnceLock<Option<Regex>>,
}

impl Frase {
    fn nueva(espanol: &str, ingles: String, chino: String) -> Option<Self> {
        let hueco = HUECO.as_ref()?;
        let trozos: Vec<String> = hueco.split(espanol).map(str::to_owned).collect();
        Some(Self {
            huecos: hueco
                .captures_iter(espanol)
                .map(|c| c[1].to_owned())
                .collect(),
            peso: trozos.iter().map(|t| t.chars().count()).sum(),
            trozos,
            ingles,
            chino,
            patron: OnceLock::new(),
        })
    }

    fn traduccion(&self, codigo: &str) -> &str {
        if codigo == "en" {
            &self.ingles
        } else {
            &self.chino
        }
    }

    /// Lo que hay en cada hueco si `texto` sale de esta frase.
    fn valores<'t>(
        &self,
        texto: &'t str,
        largo: usize,
        busqueda: Busqueda,
    ) -> Option<HashMap<&str, &'t str>> {
        if largo <= self.peso || !self.trozos.iter().all(|t| texto.contains(t.as_str())) {
            return None;
        }
        let patron = self.patron.get_or_init(|| {
            let fijos: Vec<String> = self.trozos.iter().map(|t| regex::escape(t)).collect();
            RegexBuilder::new(&format!("^{}$", fijos.join("(.+?)")))
                .dot_matches_new_line(true)
                .build()
                .ok()
        });
        let hallado = patron.as_ref()?.captures(texto)?;
        let mut valores = HashMap::new();
        for (hueco, valor) in self.huecos.iter().zip(hallado.iter().skip(1)) {
            let valor = valor?.as_str();
            if busqueda == Busqueda::Estricta && DE_VARIAS.iter().any(|marca| valor.contains(marca))
            {
                return None;
            }
            valores.insert(hueco.as_str(), valor);
        }
        Some(valores)
    }

    /// Los huecos que van «entre comillas»: llevan un nombre y se copian.
    fn citado(&self, hueco: &str) -> bool {
        self.huecos
            .iter()
            .zip(self.trozos.windows(2))
            .any(|(h, lados)| h == hueco && lados[0].ends_with('«') && lados[1].starts_with('»'))
    }

    /// La palabra más larga que la frase lleva siempre entera; vacía si no lleva ninguna.
    fn clave(&self) -> String {
        let mut clave = "";
        let ultimo = self.trozos.len().saturating_sub(1);
        for (i, trozo) in self.trozos.iter().enumerate() {
            for palabra in PALABRA.iter().flat_map(|p| p.find_iter(trozo)) {
                let pegada =
                    palabra.start() == 0 && i > 0 || palabra.end() == trozo.len() && i < ultimo;
                if !pegada && palabra.as_str().chars().count() > clave.chars().count() {
                    clave = palabra.as_str();
                }
            }
        }
        clave.to_lowercase()
    }
}

struct Catalogo {
    fijas: HashMap<String, Frase>,
    /// Primero las que más texto fijan.
    con_huecos: Vec<Frase>,
    /// Cuáles de `con_huecos` llevan cada palabra; las que no llevan ninguna entera, en la vacía.
    por_palabra: HashMap<String, Vec<usize>>,
}

impl Catalogo {
    fn leer() -> Self {
        let mut frases: HashMap<String, Frase> = HashMap::new();
        for json in CATALOGOS {
            let lote: HashMap<String, (String, String)> =
                serde_json::from_str(json).unwrap_or_default();
            for (espanol, (ingles, chino)) in lote {
                if let Some(frase) = Frase::nueva(&espanol, ingles, chino) {
                    frases.insert(espanol, frase);
                }
            }
        }
        let (fijas, con_huecos): (HashMap<_, _>, HashMap<_, _>) = frases
            .into_iter()
            .partition(|(_, frase)| frase.huecos.is_empty());
        let mut con_huecos: Vec<(String, Frase)> = con_huecos.into_iter().collect();
        con_huecos.sort_by(|(a, x), (b, y)| y.peso.cmp(&x.peso).then_with(|| a.cmp(b)));
        let con_huecos: Vec<Frase> = con_huecos.into_iter().map(|(_, frase)| frase).collect();
        let mut por_palabra: HashMap<String, Vec<usize>> = HashMap::new();
        for (i, frase) in con_huecos.iter().enumerate() {
            por_palabra.entry(frase.clave()).or_default().push(i);
        }
        Self {
            fijas,
            con_huecos,
            por_palabra,
        }
    }

    /// Las frases con huecos de las que puede salir `texto`, en su orden.
    fn candidatas(&self, texto: &str) -> impl Iterator<Item = &Frase> {
        let minusculas = texto.to_lowercase();
        let palabras: HashSet<&str> = PALABRA
            .iter()
            .flat_map(|p| p.find_iter(&minusculas))
            .map(|p| p.as_str())
            .chain([""])
            .collect();
        let indices: BTreeSet<usize> = palabras
            .into_iter()
            .filter_map(|p| self.por_palabra.get(p))
            .flatten()
            .copied()
            .collect();
        indices.into_iter().filter_map(|i| self.con_huecos.get(i))
    }
}

type Dice = fn(&str, &str) -> String;

fn decimal(valor: &str) -> Option<String> {
    DECIMAL
        .as_ref()?
        .is_match(valor)
        .then(|| valor.replacen(',', ".", 1))
}

fn valor_dicho(valor: &str, codigo: &str) -> String {
    decimal(valor).unwrap_or_else(|| traducir_palabras(valor, codigo))
}

fn valor_compartido(valor: &str, codigo: &str) -> String {
    decimal(valor).unwrap_or_else(|| compartido(valor, codigo))
}

fn fija(texto: &str, codigo: &str) -> Option<String> {
    Some(CATALOGO.fijas.get(texto)?.traduccion(codigo).to_owned())
}

/// «aplazado: el registro», delante de «está dañado», no es un nombre: es otra frase y el comienzo de esta.
fn lleva_otra(principio: &str, codigo: &str) -> bool {
    let exacta = |t: &str| fija(t, codigo);
    principio.rsplit(": ").skip(1).any(|parte| {
        exacta(parte)
            .or_else(|| otras_formas(parte, codigo, exacta))
            .is_some()
    })
}

fn con_huecos(
    texto: &str,
    codigo: &str,
    busqueda: Busqueda,
    peso: usize,
    dice_valor: Dice,
) -> Option<String> {
    let largo = texto.chars().count();
    CATALOGO
        .candidatas(texto)
        .filter(|f| f.peso >= peso)
        .find_map(|frase| {
            let valores = frase.valores(texto, largo, busqueda)?;
            if frase.trozos.first().is_some_and(String::is_empty)
                && let Some(principio) = frase.huecos.first().and_then(|h| valores.get(h.as_str()))
                && lleva_otra(principio, codigo)
            {
                return None;
            }
            let dichos: HashMap<&str, String> = valores
                .iter()
                .map(|(hueco, valor)| {
                    let dicho = if frase.citado(hueco) {
                        (*valor).to_owned()
                    } else {
                        dice_valor(valor, codigo)
                    };
                    (*hueco, dicho)
                })
                .collect();
            let queda = |patron: &Option<Regex>| {
                valores.iter().any(|(hueco, valor)| {
                    dichos.get(hueco).is_some_and(|dicho| dicho == valor)
                        && patron.as_ref().is_some_and(|p| p.is_match(valor))
                })
            };
            if frase.peso < PESO_NOMBRE && queda(&PALABRA_SUYA)
                || frase.peso < PESO_CORTO && queda(&ESPANOL)
            {
                return None;
            }
            let dicho = HUECO
                .as_ref()?
                .replace_all(frase.traduccion(codigo), |c: &Captures<'_>| {
                    dichos.get(&c[1]).cloned().unwrap_or_default()
                });
            Some(dicho.into_owned())
        })
}

fn con_inicial(texto: &str, inicial: Inicial) -> String {
    let mut letras = texto.chars();
    let Some(primera) = letras.next() else {
        return String::new();
    };
    let primera: String = match inicial {
        Inicial::Mayuscula => primera.to_uppercase().collect(),
        Inicial::Minuscula => primera.to_lowercase().collect(),
    };
    format!("{primera}{}", letras.as_str())
}

/// La frase con la inicial o el punto final cambiados, como la deja quien la une a otra.
fn otras_formas(
    texto: &str,
    codigo: &str,
    buscar: impl Fn(&str) -> Option<String>,
) -> Option<String> {
    let con_punto = texto.ends_with('.') && !texto.ends_with("..");
    let otro_punto = if con_punto {
        texto[..texto.len() - 1].to_owned()
    } else {
        format!("{texto}.")
    };
    let (propia, contraria) = if texto.chars().next().is_some_and(char::is_uppercase) {
        (Inicial::Mayuscula, Inicial::Minuscula)
    } else {
        (Inicial::Minuscula, Inicial::Mayuscula)
    };
    for (forma, cambia_inicial, cambia_punto) in [
        (con_inicial(texto, contraria), true, false),
        (otro_punto.clone(), false, true),
        (con_inicial(&otro_punto, contraria), true, true),
    ] {
        if forma.chars().count() < 2 {
            continue;
        }
        let Some(mut dicho) = buscar(&forma) else {
            continue;
        };
        if cambia_inicial {
            dicho = con_inicial(&dicho, propia);
        }
        if cambia_punto {
            dicho.truncate(dicho.trim_end_matches(['.', '。']).len());
            if con_punto {
                dicho.push_str(if codigo == "en" { "." } else { "。" });
            }
        }
        return Some(dicho);
    }
    None
}

/// La frase entera; una con huecos tiene que fijar al menos `peso` caracteres.
fn frase(texto: &str, codigo: &str, peso: usize, dice_valor: Dice) -> Option<String> {
    let exacta = |t: &str| fija(t, codigo);
    let abierta = |t: &str| con_huecos(t, codigo, Busqueda::Estricta, peso, dice_valor);
    exacta(texto)
        .or_else(|| otras_formas(texto, codigo, exacta))
        .or_else(|| abierta(texto))
        .or_else(|| otras_formas(texto, codigo, abierta))
}

fn separador<'t>(texto: &'t str, codigo: &str) -> &'t str {
    match (codigo, texto) {
        ("zh-Hans", ". ") => "。",
        ("zh-Hans", "; ") => "；",
        ("zh-Hans", ": ") => "：",
        ("zh-Hans", " — ") => "——",
        ("zh-Hans", ", y ") => "，",
        ("en", ", y ") => ", and ",
        _ => texto,
    }
}

/// Las frases de un texto que son varias, una a una, y si se conocen todas; `None` si no se conoce ninguna.
fn por_trozos(texto: &str, codigo: &str) -> Option<(String, bool)> {
    let mut trozos: Vec<(usize, usize)> = Vec::new();
    let mut desde = 0;
    for corte in SEPARADOR.as_ref()?.find_iter(texto) {
        trozos.push((desde, corte.start()));
        desde = corte.end();
    }
    trozos.push((desde, texto.len()));
    if trozos.len() < 2 || trozos.len() > TROZOS_MAXIMOS {
        return None;
    }
    let (mut dicho, mut i, mut hallada, mut completa) = (String::new(), 0, false, true);
    while i < trozos.len() {
        // Cada vez, el tramo más largo que sea una frase.
        let tramo = (i..trozos.len())
            .rev()
            .filter(|hasta| *hasta - i + 1 < trozos.len())
            .find_map(|hasta| {
                frase(
                    &texto[trozos[i].0..trozos[hasta].1],
                    codigo,
                    PESO,
                    valor_dicho,
                )
                .map(|t| (hasta, t))
            });
        hallada |= tramo.is_some();
        let (hasta, parte) = tramo.unwrap_or_else(|| {
            let suelto = &texto[trozos[i].0..trozos[i].1];
            if CIFRA.as_ref().is_some_and(|cifra| cifra.is_match(suelto)) {
                return (i, suelto.replace(',', "."));
            }
            completa = false;
            (i, suelto.to_owned())
        });
        dicho.push_str(&parte);
        if let Some(siguiente) = trozos.get(hasta + 1) {
            dicho.push_str(separador(&texto[trozos[hasta].1..siguiente.0], codigo));
        }
        i = hasta + 1;
    }
    hallada.then_some((dicho, completa))
}

/// `texto`, escrito en español, en `codigo`; lo que no sale del catálogo se queda como está. Una palabra suelta es un
/// código («memoria») que compara el programa.
pub fn traducir(texto: &str, codigo: &str) -> String {
    traducir_con(texto, codigo, PESO)
}

/// Lo mismo, y también una palabra suelta.
fn traducir_palabras(texto: &str, codigo: &str) -> String {
    traducir_con(texto, codigo, 0)
}

fn traducir_con(texto: &str, codigo: &str, peso: usize) -> String {
    let limpio = texto.trim();
    if codigo == "es" || limpio.is_empty() || peso > 0 && !limpio.contains(' ') {
        return texto.to_owned();
    }
    let dicho = frase(limpio, codigo, peso, valor_dicho).or_else(|| {
        let por_trozos = por_trozos(limpio, codigo);
        match por_trozos {
            Some((dicho, true)) => Some(dicho),
            // Entero o nada: media frase en cada idioma se entiende peor que una en español.
            parcial => con_huecos(limpio, codigo, Busqueda::Flexible, PESO, valor_dicho)
                .or(parcial.map(|(dicho, _)| dicho))
                .filter(|dicho| !queda_espanol(dicho)),
        }
    });
    en_su_sitio(texto, limpio, dicho)
}

/// `texto` con lo que lleva escrito cambiado por `dicho`; sus espacios de los lados se quedan.
fn en_su_sitio(texto: &str, limpio: &str, dicho: Option<String>) -> String {
    dicho.map_or_else(
        || texto.to_owned(),
        |dicho| texto.replacen(limpio, &dicho, 1),
    )
}

/// `texto` en `codigo` si entero son frases de Brida; si no, es de otro y se queda como está. Dentro de una frase larga
/// también puede ir un texto de otro («2 menciones en 7 días; la más reciente: …»), que se copia.
fn compartido(texto: &str, codigo: &str) -> String {
    let limpio = texto.trim();
    if !limpio.contains(' ') {
        return texto.to_owned();
    }
    let dicho = frase(limpio, codigo, PESO_COMPARTIDO, valor_compartido).or_else(|| {
        let por_trozos = por_trozos(limpio, codigo).filter(|(_, completa)| *completa);
        por_trozos.map(|(dicho, _)| dicho).or_else(|| {
            let peso = 2 * PESO_COMPARTIDO;
            con_huecos(limpio, codigo, Busqueda::Flexible, peso, valor_compartido)
        })
    });
    en_su_sitio(texto, limpio, dicho)
}

/// `conocida(texto, codigo)`: `texto` en `codigo` si se conoce entero: para decirlo o callarlo, sin mezclar idiomas.
#[must_use]
pub fn conocida(texto: &str, codigo: &str) -> Option<String> {
    let limpio = texto.trim();
    let dicho = frase(limpio, codigo, PESO, valor_dicho).or_else(|| {
        por_trozos(limpio, codigo)
            .and_then(|(dicho, completa)| completa.then_some(dicho))
            .or_else(|| con_huecos(limpio, codigo, Busqueda::Flexible, PESO, valor_dicho))
    })?;
    (!queda_espanol(&dicho)).then_some(dicho)
}

fn queda_espanol(dicho: &str) -> bool {
    CITADO
        .as_ref()
        .zip(SIN_DECIR.as_ref())
        .is_some_and(|(citado, sin_decir)| sin_decir.is_match(&citado.replace_all(dicho, "")))
}

/// `texto` en el idioma de la orden.
pub fn dicho(entorno: &Entorno, texto: &str) -> String {
    traducir_palabras(texto, idioma::resolver(entorno))
}

/// Con qué se traduce ese campo de una respuesta; `None` si no lo lee la persona.
fn como_se_dice(campo: &str, objeto: &Map<String, Value>) -> Option<Dice> {
    let hermanos = CAMPOS.con_hermano.get(campo).and_then(Value::as_array);
    let con_hermano = hermanos
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .any(|hermano| objeto.contains_key(hermano));
    if con_hermano || CAMPOS.palabras.contains(campo) {
        return Some(traducir_palabras);
    }
    if CAMPOS.de_brida.contains(campo) {
        return Some(traducir);
    }
    let compartido: Dice = compartido;
    CAMPOS.compartidos.contains(campo).then_some(compartido)
}

/// Traduce lo que lee la persona, a cualquier profundidad.
fn en_idioma(datos: &mut Value, codigo: &str, dice: Option<Dice>) {
    match datos {
        Value::String(texto) => {
            if let Some(dice) = dice.filter(|_| !texto.trim().is_empty()) {
                *texto = dice(texto, codigo);
            }
        }
        Value::Array(lista) => lista.iter_mut().for_each(|v| en_idioma(v, codigo, dice)),
        Value::Object(objeto) => {
            let maneras: Vec<(bool, Option<Dice>)> = objeto
                .keys()
                .map(|campo| (CAMPOS.mapas.contains(campo), como_se_dice(campo, objeto)))
                .collect();
            for (valor, (mapa, dice)) in objeto.values_mut().zip(maneras) {
                match valor {
                    Value::Object(mensajes) if mapa => mensajes
                        .values_mut()
                        .for_each(|mensaje| en_idioma(mensaje, codigo, Some(traducir))),
                    _ => en_idioma(valor, codigo, dice),
                }
            }
        }
        _ => {}
    }
}

/// La respuesta de una orden como la escribe `json.dumps`, con lo que lee la persona en su idioma.
pub fn volcar(entorno: &Entorno, mut datos: Value) -> String {
    let codigo = idioma::resolver(entorno);
    if codigo != "es" {
        en_idioma(&mut datos, codigo, None);
    }
    json_py::volcar(&datos)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn dice_lo_mismo_que_el_servicio_en_python() {
        let casos: Vec<(String, String, String)> = serde_json::from_str(include_str!(
            "../../../gestor_modelos/pruebas/frases_casos.json"
        ))
        .expect("los casos comunes son JSON");
        assert!(casos.len() > 20);
        for (espanol, ingles, chino) in casos {
            assert_eq!(traducir(&espanol, "en"), ingles);
            assert_eq!(traducir(&espanol, "zh-Hans"), chino);
        }
    }

    #[test]
    fn los_valores_del_programa_no_se_traducen() {
        let mut datos = serde_json::json!({
            "error": {"codigo": "el motor no arrancó", "mensaje": "el motor no arrancó"},
            "pasos": ["el motor no arrancó"],
        });
        en_idioma(&mut datos, "en", None);
        assert_eq!(datos["error"]["codigo"], "el motor no arrancó");
        assert_eq!(datos["error"]["mensaje"], "the engine didn’t start");
        assert_eq!(datos["pasos"][0], "the engine didn’t start");
    }

    #[test]
    fn lo_que_escriben_otros_no_se_toca() {
        let mut datos = serde_json::json!({
            "texto": "el motor no arrancó",
            "titulo": "Falta el prompt. Un cuento de barcos",
            "resumen": "el motor no arrancó; falta el prompt",
            "motivo": "memoria",
            "paso": "generando",
            "avisos": [{"texto": "el motor no arrancó", "severidad": "error"}],
        });
        en_idioma(&mut datos, "en", None);
        assert_eq!(datos["texto"], "el motor no arrancó");
        assert_eq!(datos["titulo"], "Falta el prompt. Un cuento de barcos");
        assert_eq!(
            datos["resumen"],
            "the engine didn’t start; the prompt is missing"
        );
        assert_eq!(datos["motivo"], "memoria");
        assert_eq!(datos["paso"], "generating");
        assert_eq!(datos["avisos"][0]["texto"], "the engine didn’t start");
    }
}
