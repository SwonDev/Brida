//! Los programas que tienen un modelo en la memoria de este Mac y no salen en la lista de modelos de Brida
//! (`gestor_modelos/programas_ajenos.py`).
//!
//! Se miran en vivo y sin lanzar nada: libproc dice cuánto ocupa cada proceso, qué archivos tiene mapeados y quién lo abrió.
//! Un proceso cuenta como modelo por lo que es, no por cómo se llama: tiene en memoria un archivo de pesos o una biblioteca de
//! modelos, o su programa es un motor conocido.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Value, json};

use crate::libproc::Ilegible;
use crate::{idioma, json_py, libproc, sistema};

/// Por debajo no hay un modelo que quite sitio: es un servidor en reposo, una ventana o quien lanzó al que sí lo tiene.
const MINIMO_BYTES: u64 = 512 << 20;

/// Con una de estas bibliotecas dentro, un proceso de ese tamaño está ejecutando un modelo.
static BIBLIOTECAS: LazyLock<Regex> = LazyLock::new(|| {
    compilar(
        r"/(libmlx\.dylib|mlx\.metallib|libllama[^/]*\.dylib|libggml[^/]*\.(?:dylib|so)|ggml-metal[^/]*|libwhisper[^/]*\.dylib|libtorch_cpu\.dylib|libonnxruntime[^/]*\.dylib)$",
    )
});
/// Los motores que no dejan ver ni sus pesos ni su biblioteca. Se busca en el programa y sus primeros argumentos.
static MOTORES: LazyLock<Regex> = LazyLock::new(|| {
    compilar(
        r"(?:^|[/ ])(llama-server|llamafile|koboldcpp|ollama runner|serve-native|omlx-server|omlx serve|mlx-serve|mlx_lm[. ]|mlx_vlm[. ]|qwg serve|strata serve|mtplx serve|mtplx\.server|sd-server|mkserve|nano session|vllm serve|vllm-mlx|rapid-mlx|local-ai)",
    )
});
static APLICACION: LazyLock<Regex> = LazyLock::new(|| compilar(r"/([^/]+)\.app/Contents/"));
static NOMBRE_OPACO: LazyLock<Regex> = LazyLock::new(|| compilar(r"^(?:sha256-)?[0-9a-f]{32,}$"));
static BLOB_DEL_HUB: LazyLock<Regex> =
    LazyLock::new(|| compilar(r"/blobs/(?:[0-9a-f]{2}/)?[0-9a-f]{64}$"));
static PYTHON: LazyLock<Regex> = LazyLock::new(|| compilar(r"(?i)^python[\d.]*$"));

/// El modelo que nombra la orden. Solo sale su nombre: la orden entera la escribió otro y puede llevar una clave.
const CON_MODELO: [&str; 4] = ["-m", "--model", "--model-path", "--model_path"];

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|_| unreachable!("patrón fijo válido: {patron}"))
}

/// Con qué se reconoce lo que ya cuenta Brida (sus modelos y servicios) y los trabajos que ha lanzado.
#[derive(Debug, Default)]
pub struct Brida {
    /// Los de sus modelos, instancias y servicios.
    pub puertos: HashSet<u16>,
    /// Los sockets de archivo de sus servicios.
    pub sockets: BTreeSet<String>,
    /// Los procesos que apuntó al cargar un modelo.
    pub modelos: HashSet<i32>,
    /// Los de sus trabajos en marcha.
    pub trabajos: HashSet<i32>,
}

/// Un programa con un modelo dentro.
#[derive(Debug, Clone, PartialEq)]
pub struct Programa {
    /// Su proceso.
    pub pid: i32,
    /// La huella más los pesos que mapea del disco, que la huella no cuenta.
    pub ram_gib: f64,
    /// La app que lo lleva dentro o el nombre de su programa.
    pub programa: String,
    /// El modelo, si lo dice la orden o el archivo de pesos.
    pub modelo: Option<String>,
    /// Los puertos en los que escucha.
    pub puertos: Vec<u16>,
    /// Lo abrió Brida para otra cosa: una imagen, un vídeo, un entrenamiento.
    pub de_brida: bool,
}

impl Programa {
    /// Como lo publica `estado-app`.
    #[must_use]
    pub fn a_json(&self) -> Value {
        json!({"pid": self.pid, "ram_gib": self.ram_gib, "programa": self.programa, "modelo": self.modelo,
               "puertos": self.puertos, "de_brida": self.de_brida})
    }

    /// `convivencia.nombre_de_otro(programa)`: cómo se le llama en un motivo.
    #[must_use]
    pub fn dicho(&self, codigo: &str) -> String {
        let nombre = self.modelo.as_ref().map_or_else(
            || self.programa.clone(),
            |modelo| format!("{} ({modelo})", self.programa),
        );
        if self.de_brida {
            nombre
        } else {
            idioma::texto("programa_ajeno", codigo, &[("programa", nombre.as_str())])
        }
    }
}

/// Un proceso con un modelo dentro, sea de quien sea.
struct Candidato {
    pid: i32,
    huella: u64,
    ejecutable: String,
    pesos: BTreeMap<String, u64>,
    argumentos: Vec<String>,
}

/// `detectar(lo_de_brida)`: del que más ocupa al que menos. `lo_de_brida` solo se pregunta si hay algo que repartir.
///
/// # Errors
///
/// Los de `lo_de_brida`.
pub fn detectar<E>(lo_de_brida: impl FnOnce() -> Result<Brida, E>) -> Result<Vec<Programa>, E> {
    let tabla: HashMap<i32, (i32, i32)> = libproc::tabla();
    let candidatos: Vec<Candidato> = que_mirar(&tabla)
        .into_iter()
        .filter_map(candidato)
        .collect();
    if candidatos.is_empty() {
        return Ok(Vec::new());
    }
    let brida = lo_de_brida()?;
    let duenos: Result<Vec<Option<i64>>, Ilegible> = (brida.sockets.iter())
        .map(|ruta| libproc::dueno_del_socket(ruta))
        .collect();
    // Sin saber qué procesos son de un servicio suyo, uno pasaría por programa ajeno.
    let Ok(duenos) = duenos else {
        return Ok(Vec::new());
    };
    let duenos: HashSet<i32> = (duenos.into_iter().flatten())
        .filter_map(|pid| i32::try_from(pid).ok())
        .collect();
    let mut contados: BTreeSet<String> = BTreeSet::new();
    let mut otros = Vec::new();
    for candidato in candidatos {
        let familia = familia(candidato.pid, &tabla);
        let ya_contado = familia.iter().any(|pid| {
            brida.modelos.contains(pid)
                || duenos.contains(pid)
                || escucha_en(*pid).iter().any(|p| brida.puertos.contains(p))
        });
        if ya_contado {
            contados.extend(candidato.pesos.into_keys());
            continue;
        }
        let suyo = familia.iter().any(|pid| {
            brida.trabajos.contains(pid)
                || libproc::ruta_ejecutable(*pid).is_some_and(|r| de_la_app(&r))
        });
        otros.push((candidato, suyo));
    }
    otros.sort_by_key(|(candidato, _)| candidato.pid);
    let mut programas: Vec<Programa> = otros
        .into_iter()
        .map(|(c, de_brida)| {
            let modelo = modelo_de(&c.argumentos, c.pesos.keys());
            let nuevos: u64 = c
                .pesos
                .into_iter()
                .filter(|(ruta, _)| contados.insert(ruta.clone()))
                .map(|(_, bytes)| bytes)
                .sum();
            Programa {
                pid: c.pid,
                ram_gib: json_py::redondear(gib(c.huella + nuevos), 1),
                programa: programa_de(&c.ejecutable, &c.argumentos),
                modelo,
                puertos: escucha_en(c.pid),
                de_brida,
            }
        })
        .collect();
    programas.sort_by(|a, b| b.ram_gib.total_cmp(&a.ram_gib).then(a.pid.cmp(&b.pid)));
    Ok(programas)
}

/// `_que_mirar(tabla)`: todos los procesos o, con `BRIDA_PROGRAMAS_PRUEBA`, solo los que diga: lo que haya abierto en este Mac
/// no puede cambiar el resultado de una prueba.
fn que_mirar(tabla: &HashMap<i32, (i32, i32)>) -> Vec<i32> {
    if let Ok(fijos) = std::env::var("BRIDA_PROGRAMAS_PRUEBA") {
        return fijos
            .split(',')
            .filter_map(|pid| pid.trim().parse().ok())
            .filter(|pid| tabla.contains_key(pid))
            .collect();
    }
    let propio = i32::try_from(std::process::id()).unwrap_or(0);
    tabla.keys().copied().filter(|p| *p != propio).collect()
}

fn candidato(pid: i32) -> Option<Candidato> {
    let (huella, residente) = sistema::huella_y_residente(pid)?;
    if huella.max(residente) < MINIMO_BYTES {
        return None;
    }
    let ejecutable = libproc::ruta_ejecutable(pid).unwrap_or_default();
    if de_la_app(&ejecutable) {
        return None;
    }
    let mut biblioteca = false;
    let pesos = libproc::archivos_mapeados(pid, |ruta| {
        let es_de_pesos = es_archivo_de_pesos(ruta);
        biblioteca |= !es_de_pesos && BIBLIOTECAS.is_match(ruta);
        es_de_pesos
    });
    let argumentos = libproc::argumentos(pid);
    let con_modelo =
        pesos.values().sum::<u64>() >= MINIMO_BYTES / 2 || biblioteca || es_motor(&argumentos);
    con_modelo.then_some(Candidato {
        pid,
        huella,
        ejecutable,
        pesos,
        argumentos,
    })
}

/// `procesos._es_archivo_de_pesos(ruta)`: un GGUF, también sin extensión (los blobs de Ollama y de Hugging Face).
fn es_archivo_de_pesos(ruta: &str) -> bool {
    ruta.to_lowercase().ends_with(".gguf")
        || ruta.contains("/blobs/sha256-")
        || BLOB_DEL_HUB.is_match(ruta)
}

fn de_la_app(ejecutable: &str) -> bool {
    ejecutable.contains("/Brida.app/Contents/")
}

/// `os.path.basename(ruta)`.
fn nombre(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// `_es_motor(argumentos)`: si lo que se ejecuta es un motor conocido. Se mira el programa y tres argumentos: más adelante, un
/// guion que solo nombra a un motor pasaría por él.
fn es_motor(argumentos: &[String]) -> bool {
    let Some((programa, resto)) = argumentos.split_first() else {
        return false;
    };
    let mut orden = vec![nombre(programa)];
    orden.extend(resto.iter().take(3).map(|a| {
        if a.starts_with('/') {
            nombre(a)
        } else {
            a.as_str()
        }
    }));
    MOTORES.is_match(&orden.join(" "))
}

/// `modelo_de(argumentos, pesos)`: el nombre del modelo, sin su ruta.
fn modelo_de<'a>(
    argumentos: &'a [String],
    pesos: impl Iterator<Item = &'a String>,
) -> Option<String> {
    let dichos = argumentos.iter().enumerate().filter_map(|(i, argumento)| {
        let (clave, valor) = argumento
            .split_once('=')
            .map_or((argumento.as_str(), None), |(c, v)| (c, Some(v)));
        CON_MODELO.contains(&clave).then(|| {
            valor
                .or_else(|| argumentos.get(i + 1).map(String::as_str))
                .unwrap_or_default()
        })
    });
    dichos
        .chain(pesos.map(String::as_str))
        .map(|dicho| nombre(dicho.trim_end_matches('/')))
        .find(|ultimo| !ultimo.is_empty() && !NOMBRE_OPACO.is_match(ultimo))
        .map(|ultimo| ultimo.chars().take(120).collect())
}

/// `programa_de(ejecutable, argumentos)`: la app que lo lleva dentro o, si no es de ninguna, el nombre de su programa.
fn programa_de(ejecutable: &str, argumentos: &[String]) -> String {
    if let Some(app) = APLICACION.captures(ejecutable).map(|c| c[1].to_owned())
        && app != "Python"
    {
        return app;
    }
    let orden: Vec<&str> = argumentos.iter().take(4).map(|a| nombre(a)).collect();
    if let Some(motor) = MOTORES.captures(&orden.join(" ")) {
        return motor[1].trim_matches([' ', '.']).to_owned();
    }
    let programa = nombre(argumentos.first().map_or(ejecutable, String::as_str));
    if PYTHON.is_match(programa) {
        let guion = match argumentos.get(1).map(String::as_str) {
            Some("-m") => argumentos.get(2).or_else(|| argumentos.get(1)),
            _ => argumentos.get(1),
        };
        // Con `-c` lo que sigue es código.
        if let Some(guion) = guion.filter(|g| !g.starts_with('-')) {
            return nombre(guion).to_owned();
        }
    }
    programa.to_owned()
}

/// `_familia(pid, tabla)`: el proceso, los que lo abrieron hasta `launchd` y los de su grupo.
fn familia(pid: i32, tabla: &HashMap<i32, (i32, i32)>) -> HashSet<i32> {
    let mut familia = HashSet::from([pid]);
    let mut actual = pid;
    while let Some((padre, _)) = tabla.get(&actual).filter(|(padre, _)| *padre > 1) {
        if !familia.insert(*padre) {
            break;
        }
        actual = *padre;
    }
    if let Some((_, grupo)) = tabla.get(&pid).filter(|(_, grupo)| *grupo > 1) {
        familia.extend(tabla.iter().filter(|(_, d)| d.1 == *grupo).map(|(p, _)| *p));
    }
    familia
}

/// Los puertos TCP en los que escucha el proceso, en orden.
fn escucha_en(pid: i32) -> Vec<u16> {
    let puertos: BTreeSet<u16> = libproc::puertos_tcp(pid)
        .into_iter()
        .filter_map(|(local, remoto)| (remoto == 0).then_some(local))
        .collect();
    puertos.into_iter().collect()
}

#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "bytes de memoria: caben exactos en un double"
)]
fn gib(bytes: u64) -> f64 {
    bytes as f64 / 1_073_741_824.0
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn orden(partes: &[&str]) -> Vec<String> {
        partes.iter().map(|p| (*p).to_owned()).collect()
    }

    #[test]
    fn de_la_orden_sale_el_nombre_del_modelo_y_nada_mas() {
        let servidor = orden(&[
            "/opt/x/llama-server",
            "-m",
            "/Users/alguien/privado/Grande-Q4.gguf",
            "--api-key",
            "secreto",
        ]);
        let nada: Vec<String> = Vec::new();
        assert_eq!(
            modelo_de(&servidor, nada.iter()).as_deref(),
            Some("Grande-Q4.gguf")
        );
        assert_eq!(
            modelo_de(&orden(&["x", "--model=/a/b/"]), nada.iter()).as_deref(),
            Some("b")
        );
        let opaco = [format!("/c/blobs/{}", "a".repeat(64))];
        assert_eq!(modelo_de(&orden(&["x"]), opaco.iter()), None);
        assert_eq!(
            programa_de("/opt/x/llama-server", &servidor),
            "llama-server"
        );
        let lm = "/Applications/LM Studio.app/Contents/MacOS/x";
        assert_eq!(programa_de(lm, &orden(&["x"])), "LM Studio");
        let python = "/x/Python.app/Contents/MacOS/Python";
        assert_eq!(
            programa_de(python, &orden(&["Python", "/a/entrena.py"])),
            "entrena.py"
        );
        let codigo = orden(&["python3", "-c", "clave = 'secreta'"]);
        assert_eq!(programa_de("/x/bin/python3", &codigo), "python3");
    }

    #[test]
    fn un_guion_que_solo_nombra_a_un_motor_no_es_un_motor() {
        assert!(es_motor(&orden(&["/x/llama-server", "-m", "a"])));
        assert!(es_motor(&orden(&["/x/python3", "-m", "mlx_lm.server"])));
        assert!(es_motor(&orden(&["/x/ollama", "runner", "--port", "1"])));
        assert!(!es_motor(&orden(&[
            "python3",
            "guardia.py",
            "prueba",
            "--",
            "/x/llama-server"
        ])));
    }

    #[test]
    fn la_familia_llega_hasta_launchd_y_suma_el_grupo() {
        let tabla = HashMap::from([
            (10, (1, 10)),
            (11, (10, 10)),
            (12, (11, 12)),
            (13, (1, 12)),
            (14, (1, 14)),
        ]);
        assert_eq!(familia(12, &tabla), HashSet::from([10, 11, 12, 13]));
    }

    #[test]
    fn el_ajeno_se_nombra_como_tal() {
        let mut programa = Programa {
            pid: 7,
            ram_gib: 51.0,
            programa: "llama-server".into(),
            modelo: Some("grande.gguf".into()),
            puertos: vec![18931],
            de_brida: false,
        };
        assert_eq!(
            programa.dicho("es"),
            "llama-server (grande.gguf), abierto fuera de Brida"
        );
        programa.de_brida = true;
        assert_eq!(programa.dicho("es"), "llama-server (grande.gguf)");
    }
}
