//! `argparse` de Python para los ejecutables que solo tienen opciones (sin posicionales): la misma
//! ayuda, los mismos errores y los mismos códigos (0 con la ayuda, 2 con un error), para que el
//! contrato no cambie. Reproduce Python 3.14 con `allow_abbrev=False`.
//!
//! El ancho sale de `COLUMNS` o, si no está, 80 columnas, como `shutil.get_terminal_size()` cuando
//! la salida no es un terminal; con un terminal Python mide la ventana y aquí se usan 80.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::Write;
use std::process::ExitCode;

/// Lo que recibe una opción.
#[derive(Debug, Clone, Copy)]
pub(crate) enum Tipo {
    /// `action="store_true"`.
    Bandera,
    /// Un valor opcional; el `metavar` es el nombre en mayúsculas. Con una lista (`choices=[…]`), solo vale uno de ella.
    Valor(&'static [&'static str]),
    /// Un valor libre obligatorio (`required=True`); en `usage:` va sin corchetes.
    ValorRequerido,
    /// Un entero (`type=int`).
    Entero,
    /// Un real (`type=float`).
    Flotante,
}

impl Tipo {
    fn es_requerido(self) -> bool {
        matches!(self, Self::ValorRequerido)
    }
}

/// Una opción larga (`--nombre`) con su ayuda.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Opcion {
    pub(crate) nombre: &'static str,
    pub(crate) ayuda: &'static str,
    pub(crate) tipo: Tipo,
}

/// Un analizador: programa, descripción y opciones en el orden en que se declararon.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Analizador {
    pub(crate) programa: &'static str,
    pub(crate) descripcion: &'static str,
    pub(crate) opciones: &'static [Opcion],
}

/// Lo que quedó tras analizar: las banderas puestas y el último valor de cada opción con valor.
#[derive(Debug, Default)]
pub(crate) struct Analisis {
    banderas: Vec<&'static str>,
    valores: BTreeMap<&'static str, String>,
}

impl Analisis {
    /// Si la bandera `--nombre` se puso.
    pub(crate) fn bandera(&self, nombre: &str) -> bool {
        self.banderas.contains(&nombre)
    }

    /// El valor de `--nombre`, si se dio.
    pub(crate) fn valor(&self, nombre: &str) -> Option<&str> {
        self.valores.get(nombre).map(String::as_str)
    }
}

fn ancho() -> usize {
    std::env::var("COLUMNS")
        .ok()
        .and_then(|c| c.trim().parse::<usize>().ok())
        .filter(|c| *c > 0)
        .unwrap_or(80)
        .saturating_sub(2)
}

/// Divide una palabra en fragmentos cortables por guion como `textwrap.wrap(break_on_hyphens=True)`:
/// corta tras un `-` solo si el carácter anterior y el siguiente no son `-` (así `--inactividad` no
/// se parte, pero `mcode-servidor.` sí da `["mcode-", "servidor."]`).
fn trozos_guion(palabra: &str) -> Vec<&str> {
    let mut trozos = Vec::new();
    let mut inicio = 0;
    let chars: Vec<(usize, char)> = palabra.char_indices().collect();
    for pos in 1..chars.len().saturating_sub(1) {
        let (idx, c) = chars[pos];
        if c == '-' && chars[pos - 1].1 != '-' && chars[pos + 1].1 != '-' {
            let fin = idx + 1;
            trozos.push(&palabra[inicio..fin]);
            inicio = fin;
        }
    }
    trozos.push(&palabra[inicio..]);
    trozos
}

/// `textwrap.wrap`: palabras separadas por espacios en líneas de `ancho` como mucho, partiendo por
/// guiones internos si la palabra completa no cabe.
fn envuelve(texto: &str, ancho: usize) -> Vec<String> {
    let mut lineas = Vec::new();
    let mut linea = String::new();
    for palabra in texto.split_whitespace() {
        let trozos = trozos_guion(palabra);
        for (i, trozo) in trozos.iter().enumerate() {
            let sep = usize::from(i == 0 && !linea.is_empty());
            let largo = linea.chars().count();
            if !linea.is_empty() && largo + sep + trozo.chars().count() > ancho {
                lineas.push(std::mem::take(&mut linea));
            }
            if i == 0 && !linea.is_empty() {
                linea.push(' ');
            }
            linea.push_str(trozo);
        }
    }
    if !linea.is_empty() {
        lineas.push(linea);
    }
    lineas
}

/// Valida dígitos ASCII con guiones bajos permitidos solo entre dígitos (gramática de Python).
fn digitos_py(digitos: &str) -> bool {
    let bytes = digitos.as_bytes();
    if bytes.is_empty() || !bytes[0].is_ascii_digit() || !bytes[bytes.len() - 1].is_ascii_digit() {
        return false;
    }
    let mut prev_guion = false;
    for &b in bytes {
        if b == b'_' {
            if prev_guion {
                return false;
            }
            prev_guion = true;
        } else if b.is_ascii_digit() {
            prev_guion = false;
        } else {
            return false;
        }
    }
    true
}

/// Analiza un entero según la gramática de `int()` de Python (`_` permitido solo entre dígitos).
pub(crate) fn parsear_entero_py(texto: &str) -> Option<i64> {
    let recortada = texto.trim();
    let (signo, resto) = if let Some(r) = recortada.strip_prefix('+') {
        ("", r)
    } else if let Some(r) = recortada.strip_prefix('-') {
        ("-", r)
    } else {
        ("", recortada)
    };
    if !digitos_py(resto) {
        return None;
    }
    let mut normalizado = String::with_capacity(signo.len() + resto.len());
    normalizado.push_str(signo);
    for c in resto.chars() {
        if c != '_' {
            normalizado.push(c);
        }
    }
    normalizado.parse::<i64>().ok()
}

/// Analiza un real según la gramática de `float()` de Python (`_` permitido solo entre dígitos).
pub(crate) fn parsear_flotante_py(texto: &str) -> Option<f64> {
    let recortada = texto.trim();
    let (signo, resto) = if let Some(r) = recortada.strip_prefix('+') {
        ("", r)
    } else if let Some(r) = recortada.strip_prefix('-') {
        ("-", r)
    } else {
        ("", recortada)
    };
    let baja = resto.to_ascii_lowercase();
    if matches!(baja.as_str(), "inf" | "infinity" | "nan") {
        return format!("{signo}{baja}").parse::<f64>().ok();
    }
    let (mantisa, exp_opt) = match resto.find(['e', 'E']) {
        Some(pos) => (&resto[..pos], Some(&resto[pos + 1..])),
        None => (resto, None),
    };
    if let Some((ent, frac)) = mantisa.split_once('.') {
        if ent.is_empty() && frac.is_empty() {
            return None;
        }
        if !ent.is_empty() && !digitos_py(ent) {
            return None;
        }
        if !frac.is_empty() && !digitos_py(frac) {
            return None;
        }
    } else if !digitos_py(mantisa) {
        return None;
    }
    if let Some(exp) = exp_opt {
        let exp_dig = exp
            .strip_prefix('+')
            .or_else(|| exp.strip_prefix('-'))
            .unwrap_or(exp);
        if !digitos_py(exp_dig) {
            return None;
        }
    }
    let mut normalizado = String::with_capacity(recortada.len());
    for c in recortada.chars() {
        if c != '_' {
            normalizado.push(c);
        }
    }
    normalizado.parse::<f64>().ok()
}

/// Reconoce números negativos como `argparse._negative_number_matcher` (`-\d+` o `-\d*\.\d+`).
fn es_numero_negativo(texto: &str) -> bool {
    let Some(resto) = texto.strip_prefix('-') else {
        return false;
    };
    if resto.is_empty() {
        return false;
    }
    if let Some((ent, dec)) = resto.split_once('.') {
        ent.bytes().all(|b| b.is_ascii_digit())
            && !dec.is_empty()
            && dec.bytes().all(|b| b.is_ascii_digit())
    } else {
        resto.bytes().all(|b| b.is_ascii_digit())
    }
}

impl Analizador {
    fn metavar(opcion: &Opcion) -> Option<String> {
        match opcion.tipo {
            Tipo::Bandera => None,
            Tipo::Valor(lista) if !lista.is_empty() => Some(format!("{{{}}}", lista.join(","))),
            Tipo::Valor(_) | Tipo::ValorRequerido | Tipo::Entero | Tipo::Flotante => Some(
                opcion
                    .nombre
                    .trim_start_matches('-')
                    .replace('-', "_")
                    .to_uppercase(),
            ),
        }
    }

    fn partes_uso(&self) -> Vec<String> {
        let mut partes = vec!["[-h]".to_owned()];
        for o in self.opciones {
            partes.push(match Self::metavar(o) {
                Some(m) if o.tipo.es_requerido() => format!("{} {m}", o.nombre),
                Some(m) => format!("[{} {m}]", o.nombre),
                None => format!("[{}]", o.nombre),
            });
        }
        partes
    }

    /// La línea `usage:`, partida como la parte argparse cuando no cabe.
    fn uso(&self) -> String {
        let prefijo = "usage: ";
        let ancho = ancho();
        let partes = self.partes_uso();
        let entera = format!("{prefijo}{} {}", self.programa, partes.join(" "));
        if entera.chars().count() <= ancho {
            return entera;
        }
        let sangria = " ".repeat(prefijo.len() + self.programa.chars().count() + 1);
        let mut lineas: Vec<String> = Vec::new();
        let mut linea: Vec<String> = Vec::new();
        let mut largo = prefijo.len() - 1;
        for parte in std::iter::once(self.programa.to_owned()).chain(partes) {
            if largo + 1 + parte.chars().count() > ancho && !linea.is_empty() {
                lineas.push(format!("{sangria}{}", linea.join(" ")));
                linea.clear();
                largo = sangria.len() - 1;
            }
            largo += parte.chars().count() + 1;
            linea.push(parte);
        }
        if !linea.is_empty() {
            lineas.push(format!("{sangria}{}", linea.join(" ")));
        }
        if let Some(primera) = lineas.first_mut() {
            *primera = primera[sangria.len()..].to_owned();
        }
        format!("{prefijo}{}", lineas.join("\n"))
    }

    /// El texto de `--help`.
    pub(crate) fn ayuda(&self) -> String {
        let ancho = ancho();
        let mut salida = format!("{}\n\n", self.uso());
        for linea in envuelve(self.descripcion, ancho) {
            salida.push_str(&linea);
            salida.push('\n');
        }
        salida.push_str("\noptions:\n");
        let mut filas = vec![("-h, --help".to_owned(), "show this help message and exit")];
        for o in self.opciones {
            let invocacion = match Self::metavar(o) {
                Some(m) => format!("{} {m}", o.nombre),
                None => o.nombre.to_owned(),
            };
            filas.push((invocacion, o.ayuda));
        }
        let maximo = filas
            .iter()
            .map(|(i, _)| i.chars().count() + 2)
            .max()
            .unwrap_or(0);
        let posicion = (maximo + 2).min(24);
        let hueco = posicion - 4;
        let ancho_ayuda = ancho.saturating_sub(posicion).max(11);
        for (invocacion, texto) in filas {
            let lineas = envuelve(texto, ancho_ayuda);
            let largo = invocacion.chars().count();
            let mut resto = lineas.iter();
            if largo <= hueco {
                let primera = resto.next().map_or("", String::as_str);
                let fila = format!("  {invocacion:<hueco$}  {primera}");
                let _ = writeln!(salida, "{}", fila.trim_end());
            } else {
                let _ = writeln!(salida, "  {invocacion}");
            }
            for linea in resto {
                let _ = writeln!(salida, "{}{linea}", " ".repeat(posicion));
            }
        }
        salida
    }

    fn error(&self, mensaje: &str) -> ExitCode {
        let _ = write!(
            std::io::stderr(),
            "{}\n{}: error: {mensaje}\n",
            self.uso(),
            self.programa
        );
        ExitCode::from(2)
    }

    fn validar_valor(&self, opcion: &Opcion, valor: &str) -> Result<(), ExitCode> {
        match opcion.tipo {
            Tipo::Valor(lista) if !lista.is_empty() && !lista.contains(&valor) => {
                Err(self.error(&format!(
                    "argument {}: invalid choice: {} (choose from {})",
                    opcion.nombre,
                    crate::py::repr(valor),
                    lista.join(", ")
                )))
            }
            Tipo::Entero if parsear_entero_py(valor).is_none() => Err(self.error(&format!(
                "argument {}: invalid int value: {}",
                opcion.nombre,
                crate::py::repr(valor)
            ))),
            Tipo::Flotante if parsear_flotante_py(valor).is_none() => Err(self.error(&format!(
                "argument {}: invalid float value: {}",
                opcion.nombre,
                crate::py::repr(valor)
            ))),
            _ => Ok(()),
        }
    }

    /// Analiza `args`. `Err` lleva el código con el que salir: 0 tras la ayuda, 2 tras un error.
    pub(crate) fn analiza(&self, args: &[String]) -> Result<Analisis, ExitCode> {
        let mut analisis = Analisis::default();
        let mut sobrantes: Vec<&str> = Vec::new();
        let mut i = 0;
        while let Some(arg) = args.get(i) {
            i += 1;
            if arg == "--" {
                // Sin posicionales, `--` y lo que le sigue son sobrantes tal cual (Python 3.14).
                sobrantes.extend(args[i - 1..].iter().map(String::as_str));
                break;
            }
            let (nombre, explicito) = match arg.split_once('=') {
                Some((n, v)) if n.starts_with("--") || n == "-h" => (n, Some(v)),
                _ => (arg.as_str(), None),
            };
            // `-hx` agrupa `-h` con otras letras: la ayuda sale antes de mirar el resto.
            let nombre =
                if explicito.is_none() && nombre.starts_with("-h") && !nombre.starts_with("--") {
                    "-h"
                } else {
                    nombre
                };
            if nombre == "-h" || nombre == "--help" {
                if let Some(v) = explicito {
                    return Err(self.error(&format!(
                        "argument -h/--help: ignored explicit argument {}",
                        crate::py::repr(v)
                    )));
                }
                let _ = write!(std::io::stdout(), "{}", self.ayuda());
                return Err(ExitCode::SUCCESS);
            }
            let Some(opcion) = self.opciones.iter().find(|o| o.nombre == nombre) else {
                sobrantes.push(arg);
                continue;
            };
            match opcion.tipo {
                Tipo::Bandera => {
                    if let Some(v) = explicito {
                        return Err(self.error(&format!(
                            "argument {}: ignored explicit argument {}",
                            opcion.nombre,
                            crate::py::repr(v)
                        )));
                    }
                    analisis.banderas.push(opcion.nombre);
                }
                Tipo::Valor(_) | Tipo::ValorRequerido | Tipo::Entero | Tipo::Flotante => {
                    let valor = match explicito {
                        Some(v) => v.to_owned(),
                        None => match args.get(i).filter(|s| {
                            !s.starts_with('-') || s.as_str() == "-" || es_numero_negativo(s)
                        }) {
                            Some(v) => {
                                i += 1;
                                v.clone()
                            }
                            None => {
                                return Err(self.error(&format!(
                                    "argument {}: expected one argument",
                                    opcion.nombre
                                )));
                            }
                        },
                    };
                    self.validar_valor(opcion, &valor)?;
                    analisis.valores.insert(opcion.nombre, valor);
                }
            }
        }
        let faltan: Vec<&str> = self
            .opciones
            .iter()
            .filter(|o| o.tipo.es_requerido() && !analisis.valores.contains_key(o.nombre))
            .map(|o| o.nombre)
            .collect();
        if !faltan.is_empty() {
            return Err(self.error(&format!(
                "the following arguments are required: {}",
                faltan.join(", ")
            )));
        }
        if sobrantes.is_empty() {
            Ok(analisis)
        } else {
            Err(self.error(&format!("unrecognized arguments: {}", sobrantes.join(" "))))
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::{Analizador, Opcion, Tipo};

    const COLOR: Analizador = Analizador {
        programa: "pintar-cosa",
        descripcion: "Pinta una cosa de un color de la lista",
        opciones: &[
            Opcion {
                nombre: "--estado",
                ayuda: "Consultar el estado sin actualizar",
                tipo: Tipo::Bandera,
            },
            Opcion {
                nombre: "--render",
                ayuda: "Regenerar los archivos gestionados",
                tipo: Tipo::Bandera,
            },
            Opcion {
                nombre: "--forzar",
                ayuda: "Forzar la comprobación de versiones",
                tipo: Tipo::Bandera,
            },
            Opcion {
                nombre: "--colores",
                ayuda: "Elegir el color de la cosa.",
                tipo: Tipo::Valor(&["amarillo", "violeta"]),
            },
        ],
    };

    #[test]
    fn la_ayuda_parte_el_uso_como_argparse() {
        assert_eq!(
            COLOR.ayuda(),
            "usage: pintar-cosa [-h] [--estado] [--render] [--forzar]
                   [--colores {amarillo,violeta}]

Pinta una cosa de un color de la lista

options:
  -h, --help            show this help message and exit
  --estado              Consultar el estado sin actualizar
  --render              Regenerar los archivos gestionados
  --forzar              Forzar la comprobación de versiones
  --colores {amarillo,violeta}
                        Elegir el color de la cosa.
"
        );
    }

    #[test]
    fn analiza_banderas_y_valores() {
        let a = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let r = COLOR.analiza(&a(&["--colores=amarillo", "--estado"])).ok();
        assert!(r.as_ref().is_some_and(|r| r.bandera("--estado")));
        assert_eq!(
            r.and_then(|r| r.valor("--colores").map(str::to_owned))
                .as_deref(),
            Some("amarillo")
        );
        assert!(COLOR.analiza(&a(&["--colores", "x"])).is_err());
        assert!(COLOR.analiza(&a(&["--pers"])).is_err());
    }

    #[test]
    fn analiza_enteros_y_reales_con_gramatica_python() {
        use super::{parsear_entero_py, parsear_flotante_py};

        assert_eq!(
            parsear_entero_py("1_8921"),
            Some(18_921),
            "guion bajo entre dígitos"
        );
        assert_eq!(
            parsear_entero_py("-1_0"),
            Some(-10),
            "negativo con guion bajo"
        );
        assert_eq!(
            parsear_entero_py("+4_2"),
            Some(42),
            "positivo con guion bajo"
        );
        for malo in ["_1", "1_", "1__2", "+_1", "-_1", "1.0", "abc"] {
            assert_eq!(parsear_entero_py(malo), None, "entero inválido {malo}");
        }

        assert_eq!(
            parsear_flotante_py("1_0.5_0"),
            Some(10.5),
            "real con guion bajo"
        );
        assert_eq!(
            parsear_flotante_py("1_0."),
            Some(10.0),
            "real sin decimales"
        );
        assert_eq!(parsear_flotante_py(".5_0"), Some(0.5), "real sin enteros");
        assert_eq!(
            parsear_flotante_py("1_0e+1_0"),
            Some(1e11),
            "real con exponente"
        );
        assert!(
            parsear_flotante_py("inf").is_some_and(f64::is_infinite),
            "infinito aceptado como float()"
        );
        assert!(
            parsear_flotante_py("nan").is_some_and(f64::is_nan),
            "nan aceptado como float()"
        );
        for malo in [
            "1_.0", "1._0", "1_e2", "1e_2", "_1.0", "1.0_", "1__0.0", ".",
        ] {
            assert_eq!(parsear_flotante_py(malo), None, "real inválido {malo}");
        }
    }
}
