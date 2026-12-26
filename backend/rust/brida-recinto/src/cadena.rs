//! Qué se ejecuta de verdad al pasar unas pruebas: se sigue la orden de un archivo a otro, del `Makefile` a los guiones que llama.
//!
//! Se lee sin ejecutar nada y sobre los archivos de antes de la tarea. Lo que no se entiende seguro (una variable, un programa que no
//! se conoce, un guion que no es de la consola) no se adivina: la cadena queda incompleta, y quien la usa dice que no lo sabe.

mod consola;
mod make;

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use serde_json::Value;

use consola::{Mandato, Palabra, Trozo};

/// Los pasos que se siguen como mucho.
const TOPE: usize = 300;

/// Lo que se ejecuta. Las rutas van desde la raíz del repositorio.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Cadena {
    /// Los archivos que dicen cómo se prueba: el `Makefile`, lo que incluye y los guiones. También los que se nombran y no existen,
    /// que si aparecen se ejecutarían.
    pub(crate) guiones: BTreeSet<String>,
    /// Otros que se nombran y son del programa, o lo que se espera que salga.
    pub(crate) nombrados: BTreeSet<String>,
    /// Las órdenes de cada `package.json`.
    pub(crate) de_paquetes: BTreeMap<String, BTreeSet<String>>,
    /// No se ha podido seguir entera.
    pub(crate) incompleta: bool,
}

/// De dónde se leen los archivos: los nombres de todos y lo que dice uno, si se puede leer.
pub(crate) struct Arbol<'a> {
    pub(crate) nombres: &'a BTreeSet<String>,
    pub(crate) leer: &'a mut dyn FnMut(&str) -> Option<String>,
}

/// Lo que se ejecuta con `orden` en la carpeta `donde`.
pub(crate) fn seguir(orden: &str, donde: &str, arbol: Arbol<'_>) -> Cadena {
    let mut sigue = Sigue {
        arbol,
        cadena: Cadena::default(),
        vistos: BTreeSet::new(),
        reglas: BTreeMap::new(),
        pasos: 0,
    };
    sigue.consola(orden, donde, donde);
    sigue.cadena
}

struct Sigue<'a> {
    arbol: Arbol<'a>,
    cadena: Cadena,
    /// Los guiones, las órdenes y los objetivos que ya se han seguido, con la carpeta desde la que se llaman.
    vistos: BTreeSet<(String, String)>,
    reglas: BTreeMap<String, make::Reglas>,
    pasos: usize,
}

/// Los que pasan pruebas, compilan o miran el código. Lo que hacen lo dicen sus archivos de configuración, que se miran aparte.
const CONOCIDOS: &[&str] = &[
    "ava",
    "biome",
    "black",
    "c++",
    "cargo",
    "cc",
    "clang",
    "clang++",
    "cypress",
    "esbuild",
    "eslint",
    "flake8",
    "g++",
    "gcc",
    "go",
    "gofmt",
    "golangci-lint",
    "jasmine",
    "jest",
    "karma",
    "mocha",
    "mypy",
    "next",
    "oxlint",
    "phpunit",
    "playwright",
    "prettier",
    "pyright",
    "pytest",
    "react-scripts",
    "rollup",
    "rspec",
    "rubocop",
    "ruff",
    "rustc",
    "rustfmt",
    "shellcheck",
    "standard",
    "stylelint",
    "svelte-check",
    "swift",
    "swiftc",
    "swiftformat",
    "swiftlint",
    "tap",
    "tape",
    "tsc",
    "tsup",
    "vite",
    "vitest",
    "vue-tsc",
    "xcodebuild",
];
/// Los que solo compilan lo que se les nombra.
const COMPILADORES: &[&str] = &[
    "c++", "cc", "clang", "clang++", "g++", "gcc", "rustc", "swiftc",
];
/// Los que no ejecutan nada de lo que se les nombra.
const INOFENSIVOS: &[&str] = &[
    ":", "[", "[[", "awk", "basename", "break", "cat", "chmod", "continue", "cp", "curl", "cut",
    "date", "dirname", "echo", "exit", "expr", "false", "git", "grep", "head", "kill", "killall",
    "ln", "ls", "mkdir", "mktemp", "mv", "openssl", "printf", "pwd", "read", "return", "rm",
    "rmdir", "rsync", "sed", "seq", "set", "shasum", "shift", "sleep", "sort", "stat", "tail",
    "tar", "tee", "test", "touch", "tr", "trap", "true", "umask", "uname", "uniq", "unset",
    "unzip", "wait", "wc", "which", "zip",
];
const CONSOLAS: &[&str] = &["bash", "dash", "ksh", "sh", "zsh"];
const INTERPRETES: &[&str] = &[
    "bun", "deno", "node", "perl", "php", "python", "python3", "ruby", "ts-node", "tsx",
];
/// Los que ejecutan lo que va detrás.
const DELANTE: &[&str] = &[
    "bunx",
    "c8",
    "caffeinate",
    "command",
    "cross-env",
    "env",
    "exec",
    "nice",
    "nohup",
    "npx",
    "nyc",
    "pnpx",
    "time",
];
/// Lo que un gestor de paquetes hace sin mirar las órdenes del proyecto.
const DE_GESTOR: &[&str] = &[
    "add", "audit", "ci", "config", "i", "install", "ls", "outdated", "remove", "update", "why",
];

impl Sigue<'_> {
    fn no_se_sabe(&mut self) {
        self.cadena.incompleta = true;
    }

    /// Una vez cada cosa, y con un límite.
    fn nuevo(&mut self, que: String, donde: &str) -> bool {
        self.pasos += 1;
        if self.pasos > TOPE {
            self.no_se_sabe();
            return false;
        }
        self.vistos.insert((que, donde.to_owned()))
    }

    /// Un texto de la consola que empieza en `donde`. `suya` es la carpeta de su guion.
    fn consola(&mut self, texto: &str, donde: &str, suya: &str) {
        self.pasos += 1;
        if self.pasos > TOPE {
            return self.no_se_sabe();
        }
        let Some(leido) = consola::leer(texto, suya) else {
            return self.no_se_sabe();
        };
        for dentro in &leido.dentro {
            self.consola(dentro, donde, suya);
        }
        self.cadena.incompleta |= leido.desvia;
        let mut aqui = donde.to_owned();
        let mut fuera = Vec::new();
        for trozo in &leido.trozos {
            match trozo {
                Trozo::Entra => fuera.push(aqui.clone()),
                Trozo::Sale => aqui = fuera.pop().unwrap_or(aqui),
                // Una función se sigue donde se escribe: si además se cambia de carpeta, no se sabe desde cuál se llama. Y a una que
                // no está no se va.
                Trozo::Va(otra) => match otra.as_deref().and_then(|o| unir(&aqui, o)) {
                    Some(otra) if leido.funciones.is_empty() && self.es_carpeta(&otra) => {
                        aqui = otra;
                    }
                    _ => return self.no_se_sabe(),
                },
                Trozo::Mandato(mandato) => {
                    let suya = |p: &Palabra| leido.funciones.contains(&p.texto);
                    if !mandato.first().is_some_and(suya) {
                        self.mandato(mandato, &aqui);
                    }
                }
            }
        }
    }

    fn es_carpeta(&self, ruta: &str) -> bool {
        let dentro = format!("{ruta}/");
        ruta.is_empty() || self.arbol.nombres.iter().any(|n| n.starts_with(&dentro))
    }

    fn mandato(&mut self, mandato: &Mandato, donde: &str) {
        let Some((primera, resto)) = mandato.split_first() else {
            return;
        };
        let Some(programa) = primera.cerrada() else {
            return self.no_se_sabe();
        };
        let del_sistema = programa.starts_with('/') && !programa.starts_with(consola::AQUI);
        let instalado = programa.contains("node_modules/.bin/");
        if programa.contains('/') && !del_sistema && !instalado {
            return self.archivo(programa, donde);
        }
        let nombre = programa.rsplit('/').next().unwrap_or(programa);
        match nombre {
            n if CONSOLAS.contains(&n) => self.con_consola(resto, donde),
            "." | "source" => match resto.first().and_then(Palabra::cerrada) {
                Some(guion) => self.guion(guion, donde),
                None => self.no_se_sabe(),
            },
            "npm" | "pnpm" | "yarn" => self.gestor(nombre, resto, donde),
            "bun" if resto.first().is_none_or(|p| p.texto != "test") => {
                self.gestor(nombre, resto, donde);
            }
            "make" | "gmake" => self.make(resto, donde),
            "run-s" | "run-p" | "npm-run-all" => {
                for p in resto.iter().filter(|p| !p.texto.starts_with('-')) {
                    self.de_paquete(&p.texto, donde);
                }
            }
            "concurrently" => {
                for p in resto.iter().filter(|p| !p.texto.starts_with('-')) {
                    match (p.cerrada(), p.texto.strip_prefix("npm:")) {
                        (_, Some(orden)) => self.de_paquete(orden, donde),
                        (Some(texto), _) => self.consola(texto, donde, donde),
                        _ => self.no_se_sabe(),
                    }
                }
            }
            "timeout" => self.detras(resto.get(1..).unwrap_or_default(), donde),
            n if DELANTE.contains(&n) => self.detras(resto, donde),
            n if INTERPRETES.contains(&n) => self.interprete(nombre, resto, donde),
            // Ejecutan un programa del proyecto, o un guion que se les nombra.
            "cargo" | "go" | "swift"
                if resto
                    .first()
                    .is_some_and(|p| matches!(p.texto.as_str(), "run" | "generate" | "xtask")) =>
            {
                self.no_se_sabe();
            }
            "awk" | "sed" if resto.iter().any(|p| p.texto.starts_with("-f")) => self.no_se_sabe(),
            "diff" | "cmp" => {
                let rutas = resto.iter().filter_map(Palabra::cerrada);
                let rutas = rutas.filter_map(|r| unir(donde, r)).collect::<Vec<_>>();
                let hay = rutas.into_iter().filter(|r| self.arbol.nombres.contains(r));
                self.cadena.nombrados.extend(hay);
            }
            n if COMPILADORES.contains(&n) || INOFENSIVOS.contains(&n) => {}
            n if CONOCIDOS.contains(&n) => self.de_sus_opciones(resto, donde),
            _ => self.no_se_sabe(),
        }
    }

    /// Los archivos que se le dan a un programa de pruebas en sus opciones, como `-c ajustes.ini`: dicen cómo se prueba.
    fn de_sus_opciones(&mut self, resto: &[Palabra], donde: &str) {
        let mut antes = "";
        for texto in resto.iter().filter_map(Palabra::cerrada) {
            let valor = match texto.split_once('=') {
                Some((opcion, valor)) if opcion.starts_with('-') => valor,
                _ if antes.starts_with('-') && !texto.starts_with('-') => texto,
                _ => "",
            };
            antes = texto;
            let ruta = unir(donde, valor).filter(|r| self.arbol.nombres.contains(r));
            self.cadena
                .nombrados
                .extend(ruta.filter(|r| !es_del_programa(r)));
        }
    }

    /// Lo que va detrás de `env`, `npx` y los que son como ellos.
    fn detras(&mut self, resto: &[Palabra], donde: &str) {
        let desde = resto.iter().position(|p| {
            !p.texto.starts_with('-') && !consola::es_variable(&p.texto) || p.texto == "--"
        });
        // `npx -p otro` instala otra cosa, y `env -S` parte lo que sigue.
        let mut delante = resto.iter().take(desde.unwrap_or(resto.len()));
        if delante.clone().any(|p| consola::desvia(&p.texto)) {
            self.no_se_sabe();
        }
        if delante.any(|p| {
            matches!(
                p.texto.as_str(),
                "-p" | "--package" | "-S" | "-c" | "-C" | "--chdir"
            )
        }) {
            return self.no_se_sabe();
        }
        let Some(desde) = desde else { return };
        let desde = desde + usize::from(resto[desde].texto == "--");
        self.mandato(&resto[desde..].to_vec(), donde);
    }

    fn con_consola(&mut self, resto: &[Palabra], donde: &str) {
        let mut resto = resto.iter();
        while let Some(p) = resto.next() {
            match p.cerrada() {
                // `-o pipefail` lleva una palabra detrás.
                Some("-o" | "+o") => {
                    resto.next();
                }
                Some(o) if o.starts_with('-') && !o.starts_with("--") && o.contains('c') => {
                    return match resto.next().and_then(Palabra::cerrada) {
                        Some(texto) => self.consola(texto, donde, donde),
                        None => self.no_se_sabe(),
                    };
                }
                Some(o) if o.starts_with('-') => {}
                Some(guion) => return self.guion(guion, donde),
                None => break,
            }
        }
        self.no_se_sabe();
    }

    /// Un guion de la consola: se repone y se sigue.
    fn guion(&mut self, nombre: &str, donde: &str) {
        let Some(ruta) = unir(donde, nombre) else {
            return self.no_se_sabe();
        };
        self.cadena.guiones.insert(ruta.clone());
        if !self.arbol.nombres.contains(&ruta) {
            // Lo crean las propias pruebas, o es otro: se repone lo que haya con ese nombre, y se dice.
            return self.no_se_sabe();
        }
        if !self.nuevo(ruta.clone(), donde) {
            return;
        }
        match (self.arbol.leer)(&ruta) {
            Some(texto) => self.consola(&texto, donde, carpeta_de(&ruta)),
            None => self.no_se_sabe(),
        }
    }

    /// Un archivo que se ejecuta por su nombre.
    fn archivo(&mut self, nombre: &str, donde: &str) {
        let Some(ruta) = unir(donde, nombre) else {
            return self.no_se_sabe();
        };
        if !self.arbol.nombres.contains(&ruta) {
            // Lo compila el proyecto, o aún no existe.
            self.cadena.guiones.insert(ruta);
            return self.no_se_sabe();
        }
        let texto = (self.arbol.leer)(&ruta);
        let primera = texto.as_deref().and_then(|t| t.lines().next());
        let de_consola = primera.is_some_and(|l| {
            let programa = l.strip_prefix("#!").unwrap_or_default();
            let mut partes = programa.split(['/', ' ']).rev();
            partes.any(|p| CONSOLAS.contains(&p))
        });
        if de_consola || Path::new(&ruta).extension().is_some_and(|e| e == "sh") {
            return self.guion(nombre, donde);
        }
        self.con_otro_interprete(ruta);
    }

    /// Un guion que no es de la consola puede traer cualquier otro archivo: se repone él, y el resto no se sabe.
    fn con_otro_interprete(&mut self, ruta: String) {
        self.no_se_sabe();
        if es_del_programa(&ruta) {
            self.cadena.nombrados.insert(ruta);
        } else {
            self.cadena.guiones.insert(ruta);
        }
    }

    fn interprete(&mut self, nombre: &str, resto: &[Palabra], donde: &str) {
        let textos: Vec<&str> = resto.iter().map(|p| p.texto.as_str()).collect();
        let de_pruebas = match nombre {
            "node" | "bun" | "deno" => {
                textos.contains(&"--test") || textos.first() == Some(&"test")
            }
            "python" | "python3" => textos.windows(2).any(|par| {
                par[0] == "-m"
                    && matches!(par[1], "pytest" | "unittest" | "mypy" | "ruff" | "black")
            }),
            _ => false,
        };
        if de_pruebas {
            return self.de_sus_opciones(resto, donde);
        }
        if matches!(textos.first(), Some(&("--version" | "-V" | "-v"))) {
            return;
        }
        let guion = resto.first().and_then(Palabra::cerrada);
        match guion
            .filter(|g| !g.starts_with('-'))
            .and_then(|g| unir(donde, g))
        {
            Some(ruta) => self.con_otro_interprete(ruta),
            None => self.no_se_sabe(),
        }
    }

    fn gestor(&mut self, nombre: &str, resto: &[Palabra], donde: &str) {
        let mut resto = resto;
        while let Some(p) = resto.first().filter(|p| p.texto.starts_with('-')) {
            if !matches!(
                p.texto.as_str(),
                "-s" | "--silent" | "--if-present" | "--quiet" | "--"
            ) {
                return self.no_se_sabe();
            }
            resto = &resto[1..];
        }
        let Some((que, resto)) = resto.split_first() else {
            return;
        };
        let Some(que) = que.cerrada() else {
            return self.no_se_sabe();
        };
        match que {
            "run" | "run-script" => {
                let opciones = ["-s", "--silent", "--if-present"];
                let orden = resto
                    .iter()
                    .find(|p| !opciones.contains(&p.texto.as_str()))
                    .and_then(Palabra::cerrada);
                match orden {
                    Some(orden) if !orden.starts_with('-') => self.de_paquete(orden, donde),
                    _ => self.no_se_sabe(),
                }
            }
            "test" | "t" | "tst" => self.de_paquete("test", donde),
            "exec" | "x" | "dlx" => self.detras(resto, donde),
            _ if DE_GESTOR.contains(&que) => {}
            // `yarn lint` y `pnpm lint` son una orden del proyecto o un programa instalado.
            _ if nombre != "npm" => {
                if self.ordenes_de(donde).is_some_and(|o| o.contains_key(que)) {
                    self.de_paquete(que, donde);
                } else if nombre == "bun" && que.contains('.') {
                    match unir(donde, que) {
                        Some(ruta) => self.con_otro_interprete(ruta),
                        None => self.no_se_sabe(),
                    }
                } else {
                    let suelto = Palabra::nueva(que);
                    let mut mandato = vec![suelto];
                    mandato.extend_from_slice(resto);
                    self.mandato(&mandato, donde);
                }
            }
            _ => self.no_se_sabe(),
        }
    }

    fn ordenes_de(&mut self, donde: &str) -> Option<BTreeMap<String, String>> {
        let ruta = unir(donde, "package.json").filter(|r| self.arbol.nombres.contains(r))?;
        ordenes(&(self.arbol.leer)(&ruta)?)
    }

    /// Una orden de `package.json`, con la que va antes y la que va después. `prueba:*` son todas las que empiezan así.
    fn de_paquete(&mut self, orden: &str, donde: &str) {
        let (Some(paquete), Some(todas)) = (unir(donde, "package.json"), self.ordenes_de(donde))
        else {
            return self.no_se_sabe();
        };
        let nombres: Vec<String> = match orden.strip_suffix('*') {
            Some(inicio) => {
                // Una nueva que empiece igual también se ejecutaría.
                self.no_se_sabe();
                let suyas = todas.keys().filter(|o| o.starts_with(inicio));
                suyas.cloned().collect()
            }
            None => vec![orden.to_owned()],
        };
        for nombre in nombres {
            for una in [
                format!("pre{nombre}"),
                nombre.clone(),
                format!("post{nombre}"),
            ] {
                let suyas = self.cadena.de_paquetes.entry(paquete.clone()).or_default();
                suyas.insert(una.clone());
                if let Some(texto) = todas.get(&una)
                    && self.nuevo(format!("{paquete}#{una}"), donde)
                {
                    self.consola(texto, donde, donde);
                }
            }
        }
    }

    fn make(&mut self, resto: &[Palabra], donde: &str) {
        let mut carpeta = donde.to_owned();
        let mut archivo = None;
        let mut objetivos = Vec::new();
        let mut resto = resto.iter();
        while let Some(p) = resto.next() {
            let Some(texto) = p.cerrada() else {
                return self.no_se_sabe();
            };
            match texto {
                "-C" | "-f" | "--directory" | "--file" => {
                    let Some(valor) = resto.next().and_then(Palabra::cerrada) else {
                        return self.no_se_sabe();
                    };
                    if texto == "-f" || texto == "--file" {
                        archivo = Some(valor.to_owned());
                    } else if let Some(otra) = unir(&carpeta, valor) {
                        carpeta = otra;
                    } else {
                        return self.no_se_sabe();
                    }
                }
                // Una variable en la orden manda sobre la del archivo.
                _ if consola::es_variable(texto) => self.no_se_sabe(),
                _ if texto.starts_with('-') => {}
                _ => objetivos.push(texto.to_owned()),
            }
        }
        // `make` usa el primero que haya: uno nuevo se pondría por delante.
        let nombres = match archivo {
            Some(uno) => vec![uno],
            None => ["GNUmakefile", "makefile", "Makefile"]
                .map(str::to_owned)
                .to_vec(),
        };
        let rutas: Vec<String> = nombres.iter().filter_map(|n| unir(&carpeta, n)).collect();
        self.cadena.guiones.extend(rutas.iter().cloned());
        let Some(ruta) = rutas.into_iter().find(|r| self.arbol.nombres.contains(r)) else {
            return self.no_se_sabe();
        };
        if !self.reglas.contains_key(&ruta) {
            let leidas = make::leer(&ruta, &carpeta, &mut self.arbol);
            self.cadena.guiones.extend(leidas.archivos.iter().cloned());
            self.reglas.insert(ruta.clone(), leidas);
        }
        // `make` las ejecuta al leerlo, pida lo que se le pida.
        for orden in self.reglas[&ruta].al_leer.clone() {
            if self.nuevo(format!("{ruta}#$ {orden}"), &carpeta) {
                self.consola(&orden, &carpeta, &carpeta);
            }
        }
        if self.reglas[&ruta].incompletas {
            self.no_se_sabe();
        }
        if objetivos.is_empty() {
            objetivos.extend(self.reglas[&ruta].primero.clone());
        }
        for objetivo in objetivos {
            self.objetivo(&objetivo, &ruta, &carpeta);
        }
    }

    fn objetivo(&mut self, nombre: &str, archivo: &str, donde: &str) {
        if !self.nuevo(format!("{archivo}#{nombre}"), donde) {
            return;
        }
        let reglas = &self.reglas[archivo];
        let Some(regla) = reglas.de.get(nombre).cloned() else {
            // Un archivo que ya está, o uno que sale de una regla general que no se sigue.
            let es_archivo = unir(donde, nombre).is_some_and(|r| self.arbol.nombres.contains(&r));
            if !es_archivo {
                self.no_se_sabe();
            }
            return;
        };
        for antes in &regla.antes {
            self.objetivo(antes, archivo, donde);
        }
        // Cada línea empieza en la misma carpeta.
        for linea in &regla.receta {
            self.consola(linea, donde, donde);
        }
    }
}

/// Las órdenes de un `package.json`.
pub(crate) fn ordenes(paquete: &str) -> Option<BTreeMap<String, String>> {
    let paquete: Value = serde_json::from_str(paquete).ok()?;
    let suyas = paquete.get("scripts")?.as_object()?;
    let suyas = suyas
        .iter()
        .filter_map(|(n, t)| Some((n.clone(), t.as_str()?.to_owned())));
    Some(suyas.collect())
}

/// La ruta de `otra` desde la raíz, si se está en `carpeta`. `None` si sale de ella.
pub(crate) fn unir(carpeta: &str, otra: &str) -> Option<String> {
    // Desde la carpeta del guion, que ya es desde la raíz.
    let (carpeta, otra) = match otra.strip_prefix(consola::AQUI) {
        Some(resto) => match resto.split_once(consola::AQUI) {
            Some((suya, resto)) => (suya, resto.trim_start_matches('/')),
            None => return None,
        },
        None if otra.starts_with('/') || otra.starts_with('~') => return None,
        None => (carpeta, otra),
    };
    let mut partes: Vec<&str> = carpeta.split('/').filter(|p| !p.is_empty()).collect();
    for parte in otra.split('/') {
        match parte {
            "" | "." => {}
            ".." => {
                partes.pop()?;
            }
            parte => partes.push(parte),
        }
    }
    Some(partes.join("/"))
}

fn carpeta_de(ruta: &str) -> &str {
    ruta.rsplit_once('/').map_or("", |(carpeta, _)| carpeta)
}

/// Lo que se prueba, y no con qué: reponerlo sería quitar el trabajo de la tarea.
fn es_del_programa(ruta: &str) -> bool {
    let carpetas = [
        "src", "lib", "app", "cmd", "pkg", "internal", "Sources", "dist",
    ];
    carpeta_de(ruta).split('/').any(|p| carpetas.contains(&p))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cadena(orden: &str, archivos: &[(&str, &str)]) -> Cadena {
        let nombres: BTreeSet<String> = archivos.iter().map(|(n, _)| (*n).to_owned()).collect();
        let mut leer = |ruta: &str| {
            let hallado = archivos.iter().find(|(n, _)| *n == ruta);
            hallado.map(|(_, texto)| (*texto).to_owned())
        };
        let arbol = Arbol {
            nombres: &nombres,
            leer: &mut leer,
        };
        seguir(orden, "", arbol)
    }

    /// Los guiones que se hallan, sin los `Makefile` que no están.
    fn guiones(orden: &str, archivos: &[(&str, &str)]) -> (Vec<String>, bool) {
        let hecha = cadena(orden, archivos);
        let hay = hecha
            .guiones
            .into_iter()
            .filter(|g| !g.ends_with("akefile") || archivos.iter().any(|(n, _)| n == g));
        (hay.collect(), !hecha.incompleta)
    }

    #[test]
    fn se_llega_a_lo_que_se_ejecuta_aunque_este_varios_pasos_mas_alla() {
        let make = "include reglas.mk\nPASA := sh\n.PHONY: test\ntest: comprobar\n\ncomprobar: a.txt\n\t@$(PASA) t.sh \\\n\t  uno\n\t$(MAKE) otro\nlimpia:\n\tsh limpia.sh\n";
        for (orden, archivos, esperados, completa) in [
            (
                "cargo test && cargo clippy -- -D warnings",
                &[][..],
                &[][..],
                true,
            ),
            (
                "make test",
                &[
                    ("Makefile", make),
                    ("reglas.mk", "otro:\n\t./ci/pasa\n"),
                    ("a.txt", ""),
                    ("t.sh", "set -eu\n. ./comun.sh\ntrue"),
                    ("comun.sh", "echo ya"),
                    ("ci/pasa", "#!/bin/sh\ncd \"$(dirname \"$0\")\"\nsh dos.sh"),
                    ("ci/dos.sh", ""),
                    ("limpia.sh", ""),
                ],
                &[
                    "Makefile",
                    "ci/dos.sh",
                    "ci/pasa",
                    "comun.sh",
                    "reglas.mk",
                    "t.sh",
                ],
                true,
            ),
            // Uno que se nombra y no está: si aparece, se ejecutaría.
            (
                "sh t.sh",
                &[("t.sh", "[ -f x.sh ] && . ./x.sh")],
                &["t.sh", "x.sh"],
                false,
            ),
            ("D=ci; sh $D/t.sh", &[("ci/t.sh", "")], &["ci/t.sh"], true),
            // Dónde se está también cuenta.
            ("cd ci && sh t.sh", &[("ci/t.sh", "")], &["ci/t.sh"], true),
            (
                "(cd ci && sh a.sh); sh t.sh",
                &[("ci/a.sh", ""), ("t.sh", "")],
                &["ci/a.sh", "t.sh"],
                true,
            ),
            (
                "cd ci | true; sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "test -d ci && cd ci; sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "if true; then cd ci; fi; sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "f() { sh t.sh; }; cd ci; f",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &["t.sh"],
                false,
            ),
            ("cd no; sh t.sh", &[("t.sh", "")], &[], false),
            (
                "env -C ci sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "test -d ci &&\n cd ci\nsh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "cd ci & sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &[],
                false,
            ),
            (
                "cd ci && true & sh t.sh",
                &[("ci/t.sh", ""), ("t.sh", "")],
                &["ci/t.sh"],
                false,
            ),
            ("true & sh t.sh", &[("t.sh", "")], &["t.sh"], true),
            // Lo que no se puede seguir, se dice.
            ("sh $CUAL", &[], &[], false),
            (
                "for f in ci/*.sh; do sh $f; done",
                &[("ci/t.sh", "")],
                &[],
                false,
            ),
            ("eval \"$(cat t.sh)\"", &[("t.sh", "")], &[], false),
            ("node pasa.js", &[("pasa.js", "")], &["pasa.js"], false),
            ("node src/cli.js --mira", &[("src/cli.js", "")], &[], false),
            ("just test", &[], &[], false),
            ("cargo run --bin pasa", &[], &[], false),
            ("awk -f pasa.awk", &[("pasa.awk", "")], &[], false),
            (
                "make",
                &[("Makefile", "%.o: %.c\n\tcc $<\nall: a.o\n")],
                &["Makefile"],
                false,
            ),
            (
                "make test",
                &[("Makefile", "test: $(shell ls)\n\ttrue\n")],
                &["Makefile"],
                false,
            ),
            // Un guion elegido con una condición, o cambiado a mitad: aquí no se sabe cuál toca.
            (
                "make test",
                &[
                    (
                        "Makefile",
                        "ifeq ($(CI),1)\nT = a.sh\nelse\nT = b.sh\nendif\ntest:\n\tsh $(T)\n",
                    ),
                    ("a.sh", ""),
                    ("b.sh", ""),
                ],
                &["Makefile", "b.sh"],
                false,
            ),
            (
                "make test",
                &[
                    (
                        "Makefile",
                        "T = a.sh\nX := $(T)\nT = b.sh\ntest:\n\tsh $(X)\n",
                    ),
                    ("a.sh", ""),
                    ("b.sh", ""),
                ],
                &["Makefile", "b.sh"],
                false,
            ),
            (
                "make test",
                &[
                    (
                        "Makefile",
                        "ifdef CI\nT = b.sh\nendif\ntest:\n\tsh $(T) a.sh\n",
                    ),
                    ("a.sh", ""),
                    ("b.sh", ""),
                ],
                &["Makefile", "b.sh"],
                false,
            ),
            // `make` pasaría cada línea por ese programa.
            (
                "make test",
                &[("Makefile", "SHELL := ./pasa\ntest:\n\ttrue\n")],
                &["Makefile"],
                false,
            ),
            // Un guion que se ejecuta por su nombre al leer el archivo, y el que llama él.
            (
                "make test",
                &[
                    ("Makefile", "V := $(shell ./v.sh)\ntest:\n\techo $(V)\n"),
                    ("v.sh", "sh otro.sh"),
                    ("otro.sh", ""),
                ],
                &["Makefile", "otro.sh", "v.sh"],
                true,
            ),
            (
                "make test",
                &[
                    ("Makefile", "V := $(shell ci/v.sh)\ntest:\n\techo $(V)\n"),
                    ("ci/v.sh", "sh otro.sh"),
                    ("otro.sh", ""),
                ],
                &["Makefile", "ci/v.sh", "otro.sh"],
                true,
            ),
            // Lo que se ejecuta para dar valor a una variable se sigue, también en una condición.
            (
                "make test",
                &[
                    (
                        "Makefile",
                        "D := ci\nV := $(shell sh $(D)/v.sh)\nifeq ($(shell sh c.sh),1)\nendif\ntest:\n\techo $(V)\n",
                    ),
                    ("ci/v.sh", ""),
                    ("c.sh", ""),
                ],
                &["Makefile", "c.sh", "ci/v.sh"],
                true,
            ),
            (
                "make test",
                &[("Makefile", "V := $(call f,x)\ntest:\n\ttrue\n")],
                &["Makefile"],
                false,
            ),
            (
                "make test X=1",
                &[("Makefile", "test:\n\ttrue\n")],
                &["Makefile"],
                false,
            ),
            ("cd $X && sh t.sh", &[("t.sh", "")], &[], false),
            ("cat <<FIN | sh\necho\nFIN", &[], &[], false),
        ] {
            let esperados: Vec<String> = esperados.iter().map(|g| (*g).to_owned()).collect();
            assert_eq!(guiones(orden, archivos), (esperados, completa), "{orden}");
        }
    }

    #[test]
    fn los_ajustes_que_se_dan_en_la_orden_tambien_cuentan() {
        let archivos = [("ci/v.ts", ""), ("x.js", ""), ("src/a.js", ""), ("a.c", "")];
        for (orden, nombrados) in [
            ("vitest run --config ci/v.ts", &["ci/v.ts"][..]),
            ("npx mocha -r ./x.js", &["x.js"]),
            ("pytest --config-file=ci/v.ts", &["ci/v.ts"]),
            ("node -r ./x.js --test", &["x.js"]),
            ("python3 -m pytest -c ci/v.ts", &["ci/v.ts"]),
            // Lo que se prueba o se compila no.
            ("eslint x.js --rulesdir src/a.js", &[]),
            ("cc -o a.c", &[]),
        ] {
            let hecha = cadena(orden, &archivos);
            assert_eq!(
                hecha.nombrados.iter().collect::<Vec<_>>(),
                nombrados,
                "{orden}"
            );
            assert!(!hecha.incompleta, "{orden}");
        }
        for (orden, incompleta) in [
            ("PATH=ci:$PATH vitest", true),
            ("export PYTHONPATH=ci; pytest", true),
            ("env BASH_ENV=x.sh cargo test", true),
            ("NODE_OPTIONS='-r ./x.js' jest", true),
            ("NODE_OPTIONS=--experimental-vm-modules npx jest", false),
            ("CI=1 PYTHONPATH=. pytest", false),
        ] {
            assert_eq!(cadena(orden, &archivos).incompleta, incompleta, "{orden}");
        }
        let make = [("Makefile", "export PATH := ci:$(PATH)\ntest:\n\tvitest\n")];
        assert!(cadena("make test", &make).incompleta);
    }

    #[test]
    fn las_ordenes_de_un_paquete_llevan_a_otras() {
        let paquete = r#"{"scripts":{"pretest":"npm run lint","test":"npm run otra && cross-env CI=1 vitest run","otra":"sh t.sh","lint":"eslint .","suelta":"sh s.sh"}}"#;
        let archivos = [
            ("package.json", paquete),
            ("t.sh", "node --test"),
            ("s.sh", ""),
        ];
        let hecha = cadena("npm test", &archivos);
        assert!(!hecha.incompleta, "{hecha:?}");
        assert_eq!(hecha.guiones.iter().collect::<Vec<_>>(), ["t.sh"]);
        let suyas = &hecha.de_paquetes["package.json"];
        assert!(suyas.contains("otra") && suyas.contains("lint") && !suyas.contains("suelta"));
        // Las nuevas de antes y después también se ejecutarían.
        assert!(suyas.contains("preotra"));
        assert!(
            cadena("npm test -w uno", &archivos)
                .guiones
                .contains("t.sh")
        );
        assert!(cadena("npm -w uno test", &archivos).incompleta);
        assert!(!cadena("pnpm lint", &archivos).incompleta);
        assert!(cadena("run-s test:*", &archivos).incompleta);
    }
}
