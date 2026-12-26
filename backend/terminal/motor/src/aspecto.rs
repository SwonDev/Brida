//! El aspecto de Brida dentro del terminal: sus colores, su letra y sus esquinas, con los nombres de `DESIGN.md`.
//!
//! Tern dibuja todo con variables de estilo. Aquí se les da valor con los de Brida, en una hoja que manda sobre las suyas; las que Tern
//! deriva de otras (el tono de un botón al pasar por encima, por ejemplo) salen solas.

use std::{collections::HashMap, fmt::Write as _, fs, path::PathBuf};

use brida_terminal_protocolo::colores::{Color, Colores};
use serde_json::Value;
use stencil_ui::{Document, SheetOrigin};

const HOJA: &str = "brida-aspecto.css";
/// Lo que Tern fija en sus reglas y no en una variable.
const REGLAS: &str = include_str!("../estilos/aspecto.css");
/// Lo que tiene que contrastar un texto con su fondo.
const CONTRASTE: f64 = 4.5;
const BLANCO: Color = [255; 3];

/// Las variables de Tern que toman tal cual un color de Brida.
const VARIABLES: &[(&str, &[&str])] = &[
    ("fondo", &["--bg-2", "--cv-base", "--fog"]),
    ("superficie", &["--bg-3", "--bg-6", "--tv-bg", "--tv-cur-ink", "--composer-face", "--pop-fill", "--modal-fill", "--topbar-bg", "--sheet-a", "--sheet-b"]),
    ("relleno", &["--bg-1", "--bg-4", "--fill-1", "--fill-2"]),
    ("rellenoHover", &["--bg-5", "--fill-3", "--fill-4", "--row-cur", "--sel-bg"]),
    ("linea", &["--l1", "--l2", "--glass-l1", "--glass-l2"]),
    ("lineaFuerte", &["--l3", "--pop-edge"]),
    ("bordeControl", &["--l4"]),
    ("texto", &["--t1", "--tv-fg", "--glass-t1"]),
    ("textoCuerpo", &["--t2", "--glass-t2"]),
    // El más tenue de Tern también lleva texto: el terciario de Brida es solo para trazos.
    ("textoSecundario", &["--t3", "--t4", "--glass-t3", "--glass-t4"]),
    ("acento", &["--accent", "--accent-ink", "--a1", "--a2", "--live", "--live-ink", "--rail", "--ink-pen", "--tv-cur", "--b-acento"]),
    ("sobreAcento", &["--grad-ink", "--b-sobre-acento"]),
    ("estadoActivo", &["--ok", "--ok-ink"]),
    ("estadoTrabajando", &["--warn", "--warn-ink"]),
    ("estadoError", &["--bad", "--bad-ink"]),
    ("seleccion", &["--tv-sel"]),
];

/// Las que llevan texto blanco encima: el mismo tono, oscurecido lo justo para que se lea.
const BAJO_BLANCO: &[(&str, &[&str])] = &[
    ("acento", &["--accent-fill", "--live-fill", "--ink-pen-fill"]),
    ("estadoActivo", &["--ok-fill"]),
    ("estadoTrabajando", &["--warn-fill"]),
    ("estadoError", &["--bad-fill"]),
];

const RADIOS: &[(&str, &[&str])] = &[
    ("radioControl", &["--r-chip", "--r-ctl", "--ctl-r-sm", "--ctl-r", "--ctl-r-touch", "--row-r"]),
    ("radioPanel", &["--r-card", "--r-panel", "--win-r"]),
];

/// El código, con los colores del terminal.
const SINTAXIS: &[(&str, usize)] = &[
    ("--tk-tag", 1),
    ("--tk-string", 2),
    ("--tk-escape", 2),
    ("--tk-number", 3),
    ("--tk-constant", 3),
    ("--tk-type", 4),
    ("--tk-property", 4),
    ("--tk-keyword", 5),
    ("--tk-macro", 5),
    ("--tk-heading", 5),
    ("--tk-function", 6),
    ("--tk-link", 6),
    ("--tk-operator", 7),
    ("--tk-doc", 8),
];

/// Tern redondea muchas piezas sin pasar por una variable. En un estilo de esquinas rectas o casi, ninguna pasa de esto, en puntos.
const CASI_RECTAS: f32 = 4.0;
/// Más que esto, la pestaña que Tern pone en el borde del cuadro de escribir se sale de su esquina.
const TARJETA: f32 = 16.0;

/// Brida no usa cristal ni desenfoques, y separa con líneas, no con sombras.
const FIJAS: &str = "--composer-filter:none;--pop-filter:none;--modal-filter:none;--modal-dim-filter:none;--ov-frost:none;\
--composer-specular:transparent;--glass-hi:transparent;--rim:none;--sheet-rim:none;--sheet-in:none;--sheet-drop:none;--cv-glow:none;\
--composer-shadow:0 0 0 1px var(--l3);--composer-shadow-dark:0 0 0 1px var(--l3);--pop-shadow:0 0 0 1px var(--l3);\
--pop-shadow-busy:0 0 0 1px var(--l3);--modal-shadow:0 0 0 1px var(--l3);--modal-shadow-busy:0 0 0 1px var(--l3);\
--card-shadow:0 0 0 1px var(--l1);--lift-shadow:0 0 0 1px var(--l3);--sel-shadow:inset 0 0 0 1px var(--l3);";

/// Lo que la app manda en JSON, ya comprobado.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Aspecto {
    pub(crate) oscuro: bool,
    colores: HashMap<String, Color>,
    ansi: [Color; 16],
    radios: HashMap<String, f32>,
    letras: Letras,
}

/// Los archivos de cada letra.
#[derive(Clone, Debug, PartialEq)]
struct Letras {
    /// La del terminal y el código.
    mono: PathBuf,
    lectura: PathBuf,
    /// La de los botones.
    rotulo: PathBuf,
    /// Nada si la de lectura no tiene: entonces sale de la de Tern.
    negrita: Option<PathBuf>,
}

/// Las mismas, como las nombra la hoja de estilos.
struct Familias {
    mono: String,
    lectura: String,
    rotulo: String,
    negrita: String,
}

impl Aspecto {
    /// Nada si falta algo o no tiene la forma esperada: el panel se queda como estaba.
    pub(crate) fn leer(json: &str) -> Option<Self> {
        let datos: Value = serde_json::from_str(json).ok()?;
        let nombres = VARIABLES.iter().map(|(nombre, _)| *nombre);
        Some(Self {
            oscuro: datos["oscuro"].as_bool()?,
            colores: nombres
                .map(|n| Some((n.to_owned(), color(&datos["colores"][n])?)))
                .collect::<Option<_>>()?,
            ansi: datos["ansi"]
                .as_array()?
                .iter()
                .map(color)
                .collect::<Option<Vec<_>>>()?
                .try_into()
                .ok()?,
            radios: RADIOS
                .iter()
                .map(|(n, _)| {
                    let radio = datos[*n].as_f64().filter(|r| (0.0..=64.0).contains(r))?;
                    Some(((*n).to_owned(), radio as f32))
                })
                .collect::<Option<_>>()?,
            letras: Letras {
                mono: datos["mono"].as_str()?.into(),
                lectura: datos["lectura"].as_str()?.into(),
                rotulo: datos["rotulo"].as_str()?.into(),
                negrita: datos["negrita"].as_str().map(Into::into),
            },
        })
    }

    pub(crate) fn colores(&self) -> Colores {
        Colores {
            fondo: self.colores["superficie"],
            texto: self.colores["texto"],
            cursor: self.colores["acento"],
            seleccion: self.colores["seleccion"],
            ansi: self.ansi,
        }
    }

    /// Lo pone en `ui`, encima de lo de Tern y de lo que hubiera.
    pub(crate) fn poner(&self, ui: &mut Document) {
        let Letras {
            mono,
            lectura,
            rotulo,
            negrita,
        } = &self.letras;
        let familias = Familias {
            mono: registrar(ui, mono, "'Ioskeley Mono Term', monospace"),
            lectura: registrar(ui, lectura, "'Geist', sans-serif"),
            rotulo: registrar(ui, rotulo, "'Geist', sans-serif"),
            negrita: negrita.as_ref().map_or_else(
                || "'Geist', sans-serif".to_owned(),
                |n| registrar(ui, n, "'Geist', sans-serif"),
            ),
        };
        let hoja = self.hoja(&familias);
        let fallos = ui.replace_sheet_in(HOJA, &hoja, SheetOrigin::Override);
        debug_assert!(fallos.is_empty(), "{fallos:?}");
    }

    fn hoja(&self, letras: &Familias) -> String {
        let mut hoja = String::from(":root{");
        let mut poner = |nombre: &str, valor: &str| {
            // A una cadena no falla.
            let _ = write!(hoja, "{nombre}:{valor};");
        };
        for (variables, tinta) in [(VARIABLES, false), (BAJO_BLANCO, true)] {
            for (nombre, suyas) in variables {
                let mut color = self.colores[*nombre];
                if tinta {
                    color = bajo_blanco(color);
                }
                suyas.iter().for_each(|v| poner(v, &hexadecimal(color)));
            }
        }
        for (nombre, suyas) in RADIOS {
            let radio = format!("{}px", self.radios[*nombre]);
            suyas.iter().for_each(|v| poner(v, &radio));
        }
        for (i, color) in self.ansi.iter().enumerate() {
            poner(&format!("--ansi{i}"), &hexadecimal(*color));
        }
        // Gráficas y etiquetas: los seis tonos de la paleta, una y otra vez.
        for i in 0..10 {
            poner(&format!("--data-{i}"), &hexadecimal(self.ansi[1 + i % 6]));
        }
        for (nombre, tono) in SINTAXIS {
            poner(nombre, &hexadecimal(self.ansi[*tono]));
        }
        poner("--mono", &letras.mono);
        poner("--sans", &letras.lectura);
        poner("--b-rotulo", &letras.rotulo);
        poner("--b-negrita", &letras.negrita);
        poner(
            "--b-tarjeta",
            &format!("{}px", self.radios["radioPanel"].min(TARJETA)),
        );
        hoja.push_str(FIJAS);
        hoja.push('}');
        hoja.push_str(REGLAS);
        let mayor = self.radios.values().copied().fold(0.0, f32::max);
        if mayor <= CASI_RECTAS {
            let _ = write!(hoja, "*,*::before,*::after{{border-radius:{mayor}px}}");
        }
        hoja
    }
}

/// Las letras ya registradas en un documento: su nombre es el lugar que ocupan.
#[derive(Default)]
struct Puestas(Vec<PathBuf>);

/// Registra la letra con un nombre propio, que no choca con una instalada en el Mac, y devuelve su familia de estilos con `reserva`
/// detrás. Si el archivo no sirve, solo la reserva.
fn registrar(ui: &mut Document, archivo: &PathBuf, reserva: &str) -> String {
    let puestas = &ui.ext::<Puestas>().0;
    let numero = puestas
        .iter()
        .position(|p| p == archivo)
        .unwrap_or(puestas.len());
    let familia = format!("brida-{numero}");
    if numero == puestas.len() {
        let puesta = fs::read(archivo).is_ok_and(|datos| {
            ui.fonts
                .add_face_data(&familia, datos, (100.0, 900.0), false)
                .is_ok()
        });
        if !puesta {
            return reserva.to_owned();
        }
        ui.ext::<Puestas>().0.push(archivo.clone());
    }
    format!("'{familia}', {reserva}")
}

/// `#rrggbb`, y nada más: lo que llega acaba en una hoja de estilos.
fn color(valor: &Value) -> Option<Color> {
    let cifras = valor.as_str()?.strip_prefix('#')?;
    if cifras.len() != 6 || !cifras.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let [_, r, g, b] = u32::from_str_radix(cifras, 16).ok()?.to_be_bytes();
    Some([r, g, b])
}

fn hexadecimal([r, g, b]: Color) -> String {
    format!("#{r:02x}{g:02x}{b:02x}")
}

fn bajo_blanco(color: Color) -> Color {
    (0..=100)
        .rev()
        .map(|parte| color.map(|c| (u32::from(c) * parte / 100) as u8))
        .find(|c| contraste(*c, BLANCO) >= CONTRASTE)
        .unwrap_or_default()
}

/// El de WCAG, de 1 a 21.
fn contraste(a: Color, b: Color) -> f64 {
    let luz = |color: Color| {
        let [r, g, b] = color.map(|c| {
            let c = f64::from(c) / 255.0;
            if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
        });
        0.2126f64.mul_add(r, 0.7152f64.mul_add(g, 0.0722 * b))
    };
    let (a, b) = (luz(a), luz(b));
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn de_brida(cambio: impl FnOnce(&mut Value)) -> String {
        let nombres = VARIABLES.iter().map(|(n, _)| ((*n).to_owned(), "#7fd8d0".into()));
        let mut datos = serde_json::json!({
            "oscuro": true,
            "colores": serde_json::Map::from_iter(nombres),
            "ansi": vec!["#102030"; 16],
            "radioControl": 0,
            "radioPanel": 3.5,
            "mono": "/no-esta.ttf",
            "lectura": "/tampoco.ttf",
            "rotulo": "/ni-esta.ttf",
            "negrita": null,
        });
        cambio(&mut datos);
        datos.to_string()
    }

    fn familias() -> Familias {
        let [mono, lectura, rotulo, negrita] = ["m", "l", "r", "n"].map(str::to_owned);
        Familias {
            mono,
            lectura,
            rotulo,
            negrita,
        }
    }

    #[test]
    fn el_redondeo_es_el_del_estilo() {
        let hoja = |control: f32, panel: f32| {
            let json =
                de_brida(|d| (d["radioControl"], d["radioPanel"]) = (control.into(), panel.into()));
            Aspecto::leer(&json).expect("está entero").hoja(&familias())
        };
        assert!(hoja(0.0, 0.0).contains("*::after{border-radius:0px}"));
        assert!(
            hoja(4.0, 0.0).contains("*::after{border-radius:4px}"),
            "lo que Tern fija tampoco pasa de ahí"
        );
        assert!(!hoja(9.0, 16.0).contains("*::after"));
        assert!(hoja(14.0, 22.0).contains("--b-tarjeta:16px"));
    }

    #[test]
    fn toda_la_hoja_se_entiende_y_manda_sobre_la_de_tern() {
        let aspecto = Aspecto::leer(&de_brida(|_| {})).expect("está entero");
        let (_, fallos) = stencil_ui::css::parse_stylesheet(&aspecto.hoja(&familias()), HOJA);
        assert!(fallos.is_empty(), "{fallos:?}");
        // Cada variable que se toca existe en Tern: si cambia de nombre en otra versión, aquí se nota.
        let suyas: String = [
            stencil_theme_geist::THEME.css,
            stencil_theme_geist::PRODUCT_TOKENS.css,
            stencil_termview::SHEET.css,
        ]
        .into_iter()
        .chain(stencil_markdown_view::SHEETS.iter().map(|h| h.css))
        .chain(tern_surface::SHEETS.iter().map(|h| h.css))
        .collect();
        let hoja = aspecto.hoja(&familias());
        for variable in hoja.split([';', '{']).filter_map(|d| d.split_once(':')) {
            let nombre = variable.0.trim();
            if nombre.starts_with("--") && !nombre.starts_with("--b-") {
                assert!(suyas.contains(&format!("{nombre}:")), "{nombre}");
            }
        }
    }

    #[test]
    fn lo_que_no_es_un_color_no_llega_a_la_hoja() {
        for malo in ["red", "#12345", "#12345g", "#123456;}*{color:red"] {
            let json = de_brida(|d| d["colores"]["acento"] = malo.into());
            assert_eq!(Aspecto::leer(&json), None, "{malo}");
        }
        assert_eq!(Aspecto::leer(&de_brida(|d| d["ansi"] = vec!["#102030"; 15].into())), None);
        assert_eq!(Aspecto::leer(&de_brida(|d| d["radioPanel"] = (-1).into())), None);
    }

    #[test]
    fn bajo_letra_blanca_se_lee() {
        for tono in [[0x7f, 0xd8, 0xd0], [0xff, 0xb4, 0x54], [255; 3], [0x0b, 0x6e, 0x77]] {
            assert!(contraste(bajo_blanco(tono), BLANCO) >= CONTRASTE, "{tono:?}");
        }
        assert_eq!(bajo_blanco([0x0b, 0x6e, 0x77]), [0x0b, 0x6e, 0x77], "el que ya se lee no cambia");
    }
}
