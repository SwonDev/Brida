//! Leer un `Makefile`: qué hace cada objetivo y qué archivos incluye.

use std::collections::{BTreeMap, BTreeSet};

use super::{Arbol, unir};

/// Hasta dónde se sustituye una variable dentro de otra.
const HONDO: u8 = 8;
/// Las que `make` trae puestas.
const DE_MAKE: [(&str, &str); 5] = [
    ("MAKE", "make"),
    ("SHELL", "/bin/sh"),
    ("CC", "cc"),
    ("CXX", "c++"),
    ("RM", "rm -f"),
];

/// Lo que hace un objetivo.
#[derive(Debug, Clone, Default)]
pub(super) struct Regla {
    /// Los que van antes.
    pub(super) antes: Vec<String>,
    /// Lo que se ejecuta, con sus variables sustituidas. Las que no se saben quedan como en la consola.
    pub(super) receta: Vec<String>,
}

#[derive(Debug, Default)]
pub(super) struct Reglas {
    pub(super) de: BTreeMap<String, Regla>,
    /// El que se hace si no se dice ninguno.
    pub(super) primero: Option<String>,
    /// Los archivos que incluye, estén o no.
    pub(super) archivos: BTreeSet<String>,
    /// Lo que ejecuta para leerlo: lo que va en `$(shell …)`.
    pub(super) al_leer: Vec<String>,
    /// Hay algo que no se sabe leer.
    pub(super) incompletas: bool,
}

/// Lee el de `ruta`, que se usa desde `carpeta`, y los que incluye.
pub(super) fn leer(ruta: &str, carpeta: &str, arbol: &mut Arbol<'_>) -> Reglas {
    let mut lector = Lector {
        carpeta,
        variables: DE_MAKE.map(|(n, v)| (n.to_owned(), v.to_owned())).into(),
        reglas: Reglas::default(),
        crudas: Vec::new(),
        condicion: 0,
    };
    lector.archivo(ruta, arbol);
    lector.acabar()
}

/// Dónde se cierra lo que ya está abierto al empezar `texto`.
fn cierre(texto: &str, abre: char, cierra: char) -> Option<usize> {
    let mut hondo = 1;
    let fin = texto.char_indices().find(|(_, c)| {
        hondo += i32::from(*c == abre) - i32::from(*c == cierra);
        hondo == 0
    });
    fin.map(|(n, _)| n)
}

struct Lector<'a> {
    carpeta: &'a str,
    variables: BTreeMap<String, String>,
    reglas: Reglas,
    /// Los objetivos, lo que va antes y su receta. Las variables se sustituyen al final, cuando se saben todas.
    crudas: Vec<(String, String, Vec<String>)>,
    /// Dentro de cuántos `ifeq` se está.
    condicion: u32,
}

impl Lector<'_> {
    fn archivo(&mut self, ruta: &str, arbol: &mut Arbol<'_>) {
        if !self.reglas.archivos.insert(ruta.to_owned()) || !arbol.nombres.contains(ruta) {
            return;
        }
        let Some(texto) = (arbol.leer)(ruta) else {
            self.reglas.incompletas = true;
            return;
        };
        for linea in texto.replace("\\\n", " ").lines() {
            if let Some(receta) = linea.strip_prefix('\t') {
                match self.crudas.last_mut() {
                    Some((_, _, suyas)) => suyas.push(receta.to_owned()),
                    None => self.reglas.incompletas |= !receta.trim().is_empty(),
                }
                continue;
            }
            let linea = linea.split(" #").next().unwrap_or_default().trim();
            if !linea.is_empty() && !linea.starts_with('#') {
                self.linea(linea, arbol);
            }
        }
    }

    fn linea(&mut self, linea: &str, arbol: &mut Arbol<'_>) {
        self.funciones(linea);
        let (primera, resto) = linea.split_once(char::is_whitespace).unwrap_or((linea, ""));
        match primera {
            "include" | "-include" | "sinclude" => {
                let resto = self.sustituir(resto, HONDO);
                for nombre in resto.split_whitespace() {
                    match unir(self.carpeta, nombre)
                        .filter(|_| !nombre.contains(['$', '*', '?', '[']))
                    {
                        Some(ruta) => self.archivo(&ruta, arbol),
                        None => self.reglas.incompletas = true,
                    }
                }
                return;
            }
            // Se leen las dos ramas: así no falta ninguna.
            "ifeq" | "ifneq" | "ifdef" | "ifndef" => {
                self.condicion += 1;
                return;
            }
            "endif" => {
                self.condicion = self.condicion.saturating_sub(1);
                return;
            }
            "else" | "unexport" | "vpath" => return,
            "export" if !resto.contains('=') => return,
            "define" | "endef" | "load" => {
                self.reglas.incompletas = true;
                return;
            }
            _ => {}
        }
        let linea = linea
            .strip_prefix("export ")
            .or_else(|| linea.strip_prefix("override "))
            .unwrap_or(linea);
        // El primero que salga dice qué es: `a = b:c` pone una variable y `a: b=c`, un objetivo.
        let igual = linea.find('=');
        let puntos = linea
            .find(':')
            .filter(|n| linea.as_bytes().get(n + 1) != Some(&b'='));
        match (igual, puntos) {
            (Some(igual), puntos) if puntos.is_none_or(|p| igual < p) => {
                let (nombre, valor) = (&linea[..igual], linea[igual + 1..].trim());
                let se_anade = nombre.ends_with('+');
                let si_falta = nombre.ends_with('?');
                self.reglas.incompletas |= nombre.ends_with('!');
                self.reglas.incompletas |= super::consola::desvia(&format!(
                    "{}={valor}",
                    nombre.trim_end_matches(['+', '?', ':']).trim()
                ));
                let nombre = nombre
                    .trim_end_matches(['+', '?', ':', '!'])
                    .trim()
                    .to_owned();
                // Otra consola puede hacer lo que quiera con cada línea de las recetas.
                self.reglas.incompletas |= nombre.ends_with("SHELLFLAGS")
                    || (nombre == "SHELL"
                        && !["/bin/", "/usr/bin/"].iter().any(|c| valor.starts_with(c))
                        && !super::CONSOLAS.contains(&valor));
                // Cuál de sus valores toca depende de la condición, o de en qué línea se use.
                let otra_vez = !se_anade && !si_falta && self.puesta_antes(&nombre, valor);
                self.reglas.incompletas |= self.condicion > 0 || otra_vez;
                if se_anade {
                    let suya = self.variables.entry(nombre).or_default();
                    suya.push(' ');
                    suya.push_str(valor);
                } else if si_falta {
                    self.variables
                        .entry(nombre)
                        .or_insert_with(|| valor.to_owned());
                } else {
                    self.variables.insert(nombre, valor.to_owned());
                }
            }
            (_, Some(puntos)) => {
                let resto = linea[puntos + 1..].trim_start_matches(':');
                // Una variable solo para ese objetivo.
                if resto.split_once('=').is_some() {
                    self.reglas.incompletas = true;
                }
                let (antes, receta) = resto.split_once(';').unwrap_or((resto, ""));
                let receta = Some(receta.trim()).filter(|r| !r.is_empty());
                let nuevas = (
                    linea[..puntos].to_owned(),
                    antes.replace('|', " "),
                    receta.into_iter().map(str::to_owned).collect(),
                );
                self.crudas.push(nuevas);
            }
            _ => self.reglas.incompletas |= linea.contains('$'),
        }
    }

    /// Si el archivo ya le había dado otro valor. Cambiar uno de los que trae `make` no cuenta.
    fn puesta_antes(&self, nombre: &str, valor: &str) -> bool {
        let suya = self.variables.get(nombre);
        !DE_MAKE.iter().any(|(n, _)| *n == nombre) && suya.is_some_and(|v| v != valor)
    }

    /// Apunta lo que `make` ejecuta al leer esa línea. De otras funciones no se sabe qué hacen.
    fn funciones(&mut self, linea: &str) {
        let raras = ["call ", "eval ", "file ", "guile "];
        for (n, _) in linea.match_indices('$') {
            let (cierra, dentro) = match linea[n + 1..].chars().next() {
                Some('(') => (')', &linea[n + 2..]),
                Some('{') => ('}', &linea[n + 2..]),
                _ => continue,
            };
            self.reglas.incompletas |= raras.iter().any(|r| dentro.starts_with(r));
            let Some(orden) = dentro.strip_prefix("shell ") else {
                continue;
            };
            let abre = if cierra == ')' { '(' } else { '{' };
            match cierre(orden, abre, cierra) {
                Some(fin) => self.reglas.al_leer.push(orden[..fin].to_owned()),
                None => self.reglas.incompletas = true,
            }
        }
    }

    /// Las variables que se saben, y las demás como las escribe la consola.
    fn sustituir(&self, texto: &str, hondo: u8) -> String {
        let mut hecho = String::with_capacity(texto.len());
        let mut resto = texto;
        while let Some(n) = resto.find('$') {
            hecho.push_str(&resto[..n]);
            resto = &resto[n + 1..];
            let fin = match resto.bytes().next() {
                Some(b'$') => {
                    hecho.push('$');
                    resto = &resto[1..];
                    continue;
                }
                Some(b'(') => cierre(&resto[1..], '(', ')').map(|n| n + 1),
                Some(b'{') => cierre(&resto[1..], '{', '}').map(|n| n + 1),
                _ => None,
            };
            let Some(fin) = fin else {
                // `$@` y `$<`: qué archivo es se sabe al hacerlo.
                hecho.push_str("$_");
                resto = resto.get(1..).unwrap_or_default();
                continue;
            };
            let nombre = &resto[1..fin];
            resto = &resto[fin + 1..];
            match self.variables.get(nombre) {
                Some(valor) if hondo > 0 => hecho.push_str(&self.sustituir(valor, hondo - 1)),
                _ => hecho.push_str("$_"),
            }
        }
        hecho.push_str(resto);
        hecho
    }

    fn acabar(mut self) -> Reglas {
        for (objetivos, antes, receta) in std::mem::take(&mut self.crudas) {
            // `$(shell …)` y las demás funciones ejecutan o escriben lo que aquí no se ve.
            let funcion = |t: &String| {
                t.split("$(").skip(1).any(|r| {
                    let dentro = r.split(')').next().unwrap_or_default();
                    dentro.contains([' ', ','])
                })
            };
            if [&objetivos, &antes].into_iter().chain(&receta).any(funcion) {
                self.reglas.incompletas = true;
            }
            let antes = self.sustituir(&antes, HONDO);
            let antes: Vec<String> = antes.split_whitespace().map(str::to_owned).collect();
            let receta: Vec<String> = receta
                .iter()
                .map(|l| {
                    self.sustituir(l, HONDO)
                        .trim_start_matches(['@', '-', '+', ' '])
                        .to_owned()
                })
                .collect();
            for nombre in self.sustituir(&objetivos, HONDO).split_whitespace() {
                if !nombre.starts_with('.')
                    && !nombre.contains('%')
                    && self.reglas.primero.is_none()
                {
                    self.reglas.primero = Some(nombre.to_owned());
                }
                let regla = self.reglas.de.entry(nombre.to_owned()).or_default();
                regla.antes.extend(antes.iter().cloned());
                regla.receta.extend(receta.iter().cloned());
            }
        }
        let ordenes = std::mem::take(&mut self.reglas.al_leer);
        self.reglas.al_leer = ordenes.iter().map(|o| self.sustituir(o, HONDO)).collect();
        self.reglas
    }
}
