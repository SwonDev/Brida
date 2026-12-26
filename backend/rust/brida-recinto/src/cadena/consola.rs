//! Leer un texto de la consola: qué órdenes tiene y con qué palabras. No es un intérprete: lo que no sabe leer lo dice.

use std::collections::{BTreeMap, BTreeSet};
use std::iter::Peekable;
use std::str::Chars;

/// Rodea la carpeta del guion que se lee, que es como se escribe `$(dirname "$0")`.
pub(super) const AQUI: char = '\u{1}';

/// Una palabra, sin sus comillas.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Palabra {
    pub(super) texto: String,
    /// Tiene algo que solo se sabe al ejecutarla: una variable, un comodín.
    abierta: bool,
}

impl Palabra {
    pub(super) fn nueva(texto: &str) -> Self {
        Self {
            texto: texto.to_owned(),
            abierta: false,
        }
    }

    /// Lo que dice, si se sabe entero.
    pub(super) fn cerrada(&self) -> Option<&str> {
        (!self.abierta).then_some(self.texto.as_str())
    }
}

/// Una orden: el programa y lo que lleva detrás.
pub(super) type Mandato = Vec<Palabra>;

/// Lo que hay en un texto, por orden.
#[derive(Debug)]
pub(super) enum Trozo {
    Mandato(Mandato),
    /// Un `cd`. `None` si no se sabe adónde, o si puede que ni se haga.
    Va(Option<String>),
    /// Lo que va entre paréntesis se hace aparte: al salir se está donde se estaba.
    Entra,
    Sale,
}

#[derive(Debug, Default)]
pub(super) struct Leido {
    pub(super) trozos: Vec<Trozo>,
    /// Lo que va dentro de `$(…)`, que también se ejecuta.
    pub(super) dentro: Vec<String>,
    pub(super) funciones: BTreeSet<String>,
    /// Pone alguna variable que cambia qué se ejecuta.
    pub(super) desvia: bool,
}

/// Lo que va delante de una orden y no lo es.
const DELANTE: [&str; 10] = [
    "!", "{", "do", "elif", "else", "if", "then", "until", "while", "time",
];
const CIERRES: [&str; 4] = ["}", "done", "fi", "esac"];

/// Si es `NOMBRE=valor`.
pub(super) fn es_variable(texto: &str) -> bool {
    texto
        .split_once('=')
        .is_some_and(|(nombre, _)| es_nombre(nombre))
}

/// Si `NOMBRE=valor` cambia qué programas se ejecutan o qué cargan al empezar.
pub(super) fn desvia(texto: &str) -> bool {
    let Some((nombre, valor)) = texto.split_once('=') else {
        return false;
    };
    let carga = ["-r", "--require", "--import", "--loader", "$"];
    match nombre {
        "BASH_ENV" | "ENV" | "MAKEFILES" | "MAKEFLAGS" | "NODE_PATH" | "PATH"
        | "PYTEST_ADDOPTS" | "PYTEST_PLUGINS" | "PYTHONSTARTUP" | "RUSTC" | "RUSTC_WRAPPER" => true,
        "PYTHONPATH" => valor != ".",
        "NODE_OPTIONS" => carga.iter().any(|c| valor.contains(c)),
        _ => nombre.starts_with("DYLD_"),
    }
}

fn es_nombre(nombre: &str) -> bool {
    !nombre.is_empty()
        && !nombre.starts_with(|c: char| c.is_ascii_digit())
        && nombre
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

/// Las órdenes de `texto`, que está en un guion de la carpeta `suya`. `None` si no se sabe leer.
pub(super) fn leer(texto: &str, suya: &str) -> Option<Leido> {
    let texto = con_su_carpeta(texto, suya).replace("\\\n", " ");
    let mut lector = Lector {
        letras: texto.chars().peekable(),
        leido: Leido::default(),
        variables: BTreeMap::new(),
        guardadas: Vec::new(),
        mandato: Vec::new(),
        condicion: 0,
        depende: false,
    };
    lector.todo()?;
    lector.guardadas.is_empty().then_some(lector.leido)
}

/// Pone la carpeta del guion donde la pregunta de la forma de siempre.
fn con_su_carpeta(texto: &str, suya: &str) -> String {
    let aqui = format!("{AQUI}{suya}{AQUI}");
    let mut texto = texto.to_owned();
    for forma in [
        "$(dirname \"$0\")",
        "$(dirname -- \"$0\")",
        "$(dirname $0)",
        "$(dirname \"${BASH_SOURCE[0]}\")",
        "$(dirname -- \"${BASH_SOURCE[0]}\")",
        "${0%/*}",
    ] {
        texto = texto.replace(forma, &aqui);
    }
    // `$(cd "…/.." && pwd)` es esa carpeta, dicha entera.
    while let Some(desde) = texto.find(&format!("$(cd \"{aqui}")) {
        let Some(largo) = texto[desde..].find(')') else {
            break;
        };
        let trozo = &texto[desde..=desde + largo];
        let Some(carpeta) = ["\" && pwd)", "\"; pwd)", "\" && pwd -P)"]
            .iter()
            .find_map(|fin| trozo.strip_prefix("$(cd \"")?.strip_suffix(fin))
        else {
            break;
        };
        texto = texto.replace(trozo, carpeta);
    }
    texto
}

/// Qué hay entre una orden y la siguiente.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Sigue {
    Suelta,
    SiVaBien,
    SiFalla,
    /// Una tubería: cada lado va en su proceso.
    Aparte,
    /// Se queda en marcha, y se sigue con lo demás.
    EnMarcha,
}

struct Lector<'a> {
    letras: Peekable<Chars<'a>>,
    leido: Leido,
    /// Las que se les da un valor que se sabe.
    variables: BTreeMap<String, String>,
    /// Las que había al entrar en cada paréntesis.
    guardadas: Vec<BTreeMap<String, String>>,
    mandato: Mandato,
    /// Dentro de cuántos `if`, bucles o llaves se está: lo de ahí puede que no se haga, o que se haga varias veces.
    condicion: u32,
    /// La orden va detrás de otra que decide si se hace.
    depende: bool,
}

impl Lector<'_> {
    fn todo(&mut self) -> Option<()> {
        while let Some(&c) = self.letras.peek() {
            match c {
                ' ' | '\t' | '\r' => {
                    self.letras.next();
                }
                '#' => while self.letras.next_if(|c| *c != '\n').is_some() {},
                '\n' | ';' => {
                    self.letras.next();
                    self.acaba(Sigue::Suelta)?;
                }
                ')' => {
                    self.letras.next();
                    self.acaba(Sigue::Suelta)?;
                    self.variables = self.guardadas.pop()?;
                    self.leido.trozos.push(Trozo::Sale);
                }
                '|' => {
                    self.letras.next();
                    let sigue = if self.letras.next_if_eq(&'|').is_some() {
                        Sigue::SiFalla
                    } else {
                        Sigue::Aparte
                    };
                    self.acaba(sigue)?;
                }
                '&' => {
                    self.letras.next();
                    // `&>` manda las dos salidas a un archivo.
                    if self.letras.peek() != Some(&'>') {
                        let sigue = if self.letras.next_if_eq(&'&').is_some() {
                            Sigue::SiVaBien
                        } else {
                            Sigue::EnMarcha
                        };
                        self.acaba(sigue)?;
                    }
                }
                '(' => {
                    self.letras.next();
                    match (self.mandato.len(), self.letras.next_if_eq(&')')) {
                        (0, None) => {
                            self.guardadas.push(self.variables.clone());
                            self.leido.trozos.push(Trozo::Entra);
                        }
                        // `nombre() {`
                        (1, Some(_)) => {
                            let nombre = self.mandato.pop()?.texto;
                            self.leido.funciones.insert(nombre);
                        }
                        _ => return None,
                    }
                }
                '<' | '>' => self.desvia()?,
                _ => {
                    let palabra = self.palabra()?;
                    let numero = palabra.texto.bytes().all(|b| b.is_ascii_digit());
                    // El `2` de `2>&1`.
                    if !(numero && matches!(self.letras.peek(), Some('<' | '>'))) {
                        self.mandato.push(palabra);
                    }
                }
            }
        }
        self.acaba(Sigue::Suelta)
    }

    /// Lo que va detrás de una flecha es un archivo, y no se ejecuta.
    fn desvia(&mut self) -> Option<()> {
        let flecha = self.letras.next()?;
        if self.letras.next_if_eq(&flecha).is_some() && flecha == '<' {
            // Un texto dentro del texto.
            return None;
        }
        if self.letras.next_if_eq(&'(').is_some() {
            return None;
        }
        self.letras.next_if(|c| matches!(c, '&' | '|'));
        while self.letras.next_if(|c| matches!(c, ' ' | '\t')).is_some() {}
        self.palabra().map(drop)
    }

    fn palabra(&mut self) -> Option<Palabra> {
        let mut palabra = Palabra::nueva("");
        while let Some(&c) = self.letras.peek() {
            match c {
                ' ' | '\t' | '\r' | '\n' | ';' | '|' | '&' | '(' | ')' | '<' | '>' => break,
                '\'' => {
                    self.letras.next();
                    loop {
                        match self.letras.next()? {
                            '\'' => break,
                            c => palabra.texto.push(c),
                        }
                    }
                }
                '"' => {
                    self.letras.next();
                    loop {
                        match self.letras.next()? {
                            '"' => break,
                            '\\' => palabra.texto.push(self.letras.next()?),
                            '$' => self.variable(&mut palabra)?,
                            '`' => self.entre_acentos(&mut palabra)?,
                            c => palabra.texto.push(c),
                        }
                    }
                }
                '\\' => {
                    self.letras.next();
                    palabra.texto.push(self.letras.next()?);
                }
                '$' => {
                    self.letras.next();
                    self.variable(&mut palabra)?;
                }
                '`' => {
                    self.letras.next();
                    self.entre_acentos(&mut palabra)?;
                }
                _ => {
                    self.letras.next();
                    // `[` suelto es un programa.
                    let suelto = c == '['
                        && palabra.texto.is_empty()
                        && matches!(self.letras.peek(), Some(' ' | '['));
                    palabra.abierta |= matches!(c, '*' | '?' | '[' | '~') && !suelto;
                    palabra.texto.push(c);
                }
            }
        }
        Some(palabra)
    }

    fn entre_acentos(&mut self, palabra: &mut Palabra) -> Option<()> {
        let mut dentro = String::new();
        loop {
            match self.letras.next()? {
                '`' => break,
                c => dentro.push(c),
            }
        }
        self.leido.dentro.push(dentro);
        palabra.abierta = true;
        palabra.texto.push('$');
        Some(())
    }

    /// Lo que va detrás de `$`.
    fn variable(&mut self, palabra: &mut Palabra) -> Option<()> {
        let mut nombre = String::new();
        match self.letras.peek() {
            Some('(') => {
                let dentro = self.hasta_cerrar('(', ')')?;
                // `$((1 + 1))` es una cuenta.
                if !dentro.starts_with('(') {
                    self.leido.dentro.push(dentro);
                }
            }
            Some('{') => nombre = self.hasta_cerrar('{', '}')?,
            Some(c) if c.is_ascii_alphabetic() || *c == '_' => {
                while let Some(c) = self
                    .letras
                    .next_if(|c| c.is_ascii_alphanumeric() || *c == '_')
                {
                    nombre.push(c);
                }
            }
            Some(c) if !c.is_whitespace() && !matches!(c, '"' | '\'') => {
                self.letras.next();
            }
            _ => {}
        }
        if let Some(valor) = self.variables.get(&nombre) {
            palabra.texto.push_str(valor);
        } else {
            palabra.abierta = true;
            palabra.texto.push('$');
        }
        Some(())
    }

    fn hasta_cerrar(&mut self, abre: char, cierra: char) -> Option<String> {
        self.letras.next();
        let (mut hondo, mut dentro) = (1, String::new());
        loop {
            let c = self.letras.next()?;
            hondo += i32::from(c == abre) - i32::from(c == cierra);
            if hondo == 0 {
                return Some(dentro);
            }
            dentro.push(c);
        }
    }

    /// Acaba una orden: se le quita lo que va delante y se apuntan las variables que pone.
    fn acaba(&mut self, sigue: Sigue) -> Option<()> {
        let mandato = std::mem::take(&mut self.mandato);
        let vacio = mandato.is_empty();
        // Lo que va unido con `&&` y se deja en marcha se va entero a otro proceso, también el `cd` del principio.
        let va = |t: &Trozo| matches!(t, Trozo::Va(_));
        self.leido.desvia |= sigue == Sigue::EnMarcha && self.leido.trozos.iter().any(va);
        let dependia = self.depende || self.condicion > 0;
        let antes = self.leido.trozos.len();
        self.suelta(mandato)?;
        // Un `cd` que puede que no se haga, o que se hace en otro proceso, deja sin saber dónde se está.
        let seguro =
            !dependia && self.condicion == 0 && !matches!(sigue, Sigue::Aparte | Sigue::EnMarcha);
        if !seguro {
            for trozo in self.leido.trozos.iter_mut().skip(antes) {
                if let Trozo::Va(donde) = trozo {
                    *donde = None;
                }
            }
        }
        // `cd uno && cd dos` se sabe: el primero se hace, porque se comprueba que la carpeta está.
        let fue_cd = matches!(self.leido.trozos.last(), Some(Trozo::Va(Some(_))));
        // Tras `&&` o `|` se puede cambiar de línea, y lo que siga depende igual.
        if !vacio {
            self.depende = match sigue {
                Sigue::Suelta | Sigue::EnMarcha => false,
                Sigue::SiVaBien => dependia || !fue_cd,
                Sigue::SiFalla | Sigue::Aparte => true,
            };
        }
        Some(())
    }

    fn suelta(&mut self, mut mandato: Mandato) -> Option<()> {
        loop {
            let Some(primera) = mandato.first() else {
                return Some(());
            };
            let texto = primera.texto.as_str();
            if DELANTE.contains(&texto) {
                self.condicion += u32::from(matches!(texto, "{" | "if" | "until" | "while"));
                mandato.remove(0);
            } else if CIERRES.contains(&texto) || matches!(texto, "for" | "select") {
                if CIERRES.contains(&texto) {
                    self.condicion = self.condicion.checked_sub(1)?;
                } else {
                    self.condicion += 1;
                }
                // Lo que recorre un `for` se sabe al ejecutarlo: quien use esa variable queda sin saber.
                if let Some(cual) = mandato.get(1) {
                    self.variables.remove(&cual.texto);
                }
                return Some(());
            } else if matches!(texto, "case" | "eval" | "function" | "xargs" | "alias") {
                return None;
            } else if matches!(texto, "export" | "local" | "readonly" | "declare") {
                mandato.remove(0);
                for p in &mandato {
                    self.apunta(p);
                }
                return Some(());
            } else if es_variable(texto) {
                let puesta = mandato.remove(0);
                self.leido.desvia |= desvia(&puesta.texto);
                // Delante de un programa solo vale para él.
                if mandato.is_empty() {
                    self.apunta(&puesta);
                }
            } else {
                break;
            }
        }
        if mandato[0].texto == "find" {
            // Solo busca, salvo que se le diga qué ejecutar.
            return (!mandato.iter().any(|p| p.texto.starts_with("-exec"))).then_some(());
        }
        self.leido.trozos.push(if mandato[0].texto == "cd" {
            let donde = mandato.get(1).filter(|_| mandato.len() == 2);
            Trozo::Va(donde.and_then(|p| p.cerrada()).map(str::to_owned))
        } else {
            Trozo::Mandato(mandato)
        });
        Some(())
    }

    fn apunta(&mut self, palabra: &Palabra) {
        self.leido.desvia |= desvia(&palabra.texto);
        let Some((nombre, valor)) = palabra.texto.split_once('=') else {
            return;
        };
        if palabra.abierta {
            self.variables.remove(nombre);
        } else {
            self.variables.insert(nombre.to_owned(), valor.to_owned());
        }
    }
}
