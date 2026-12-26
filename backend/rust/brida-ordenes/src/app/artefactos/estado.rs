//! `artefactos estado --json` (`artefactos_busqueda.estado`): el resumen del índice, la memoria libre
//! y los dos modelos de embeddings con su disponibilidad (`adaptador_mistral_embed`: medida de memoria,
//! `elegir_variante` sin exigir pesos locales y `snapshot_local`).
//!
//! Se deriva si hay un trabajo de indexado (su vida la mide el original), si un volumen adicional
//! sirve los modelos (`_raiz_montada` no está en Rust), si el troncal no se puede verificar o si una
//! medida o configuración solo la lee Python igual.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, almacenamiento, idioma, json_py};
use serde_json::{Map, Value};

use super::super::ok;
use super::{
    Indice, MODELO_DEFECTO, MODELO_MISTRAL, cerrojo, espacio_py, hay_trabajo_de_indexado, recortar,
};
use crate::harness::proceso;

/// `RAM_SUELO_GIB` y `RAM_UMBRAL_BF16_GIB`.
const SUELO_GIB: f64 = 16.0;
const UMBRAL_BF16_GIB: f64 = 24.0;
/// Las variantes de Mistral (`VARIANTES`): nombre, repositorio y revisión fijados.
const VARIANTES: [(&str, &str, &str); 2] = [
    (
        "4bit",
        "nativ-community/Mistral-Multimodal-Embed-1B-4bit",
        "c7cbea8bbb872f6482fe8c5822e0f6568107db47",
    ),
    (
        "bf16",
        "nativ-community/Mistral-Multimodal-Embed-1B-bf16",
        "625384b8f5ea38fa937235ec1c544a48dfec9566",
    ),
];

/// `estado()`.
pub(in crate::app) fn estado(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let _cerrojo = cerrojo(rutas)?;
    if hay_trabajo_de_indexado(rutas)? {
        return Err(Fallo::Original);
    }
    let indice = Indice::leer(rutas)?;
    let archivos = indice.archivos();
    let con_error = archivos
        .iter()
        .filter(|a| {
            a.get("error")
                .and_then(Value::as_object)
                .is_some_and(|e| !e.is_empty())
        })
        .count();
    let ram_libre = memoria_disponible(rutas)?;
    let modelos = modelos_disponibles(rutas, ram_libre)?;
    let cuantizacion = match indice.texto("cuantizacion_embed", Value::from("bf16")) {
        Value::String(t) if t.is_empty() => Value::from("bf16"),
        otro => otro,
    };
    let mut archivos_resumen = Map::new();
    archivos_resumen.insert("total".to_owned(), Value::from(archivos.len()));
    archivos_resumen.insert(
        "indexados".to_owned(),
        Value::from(archivos.len() - con_error),
    );
    archivos_resumen.insert("con_error".to_owned(), Value::from(con_error));
    let mut trabajo = Map::new();
    trabajo.insert("estado".to_owned(), Value::Null);
    trabajo.insert("fase".to_owned(), Value::Null);
    trabajo.insert("progreso".to_owned(), Value::Object(Map::new()));
    Ok(ok([
        (
            "estado_indice",
            indice.texto("estado", Value::from("sin_indice")),
        ),
        ("modelo_embed", Value::from(indice.modelo().0)),
        ("dimension", indice.dimension()),
        ("cuantizacion_embed", cuantizacion),
        (
            "ram_libre_gib",
            ram_libre.map_or_else(|| indice.numero("ram_libre_gib"), Value::from),
        ),
        ("aplazado_ram", indice.texto("aplazado_ram", Value::Null)),
        ("modelos_disponibles", Value::Array(modelos)),
        ("trabajando", Value::Bool(false)),
        ("trabajo", Value::Object(trabajo)),
        ("archivos", Value::Object(archivos_resumen)),
        ("errores", indice.lista("errores")),
        (
            "problemas",
            problemas(&archivos, idioma::resolver(rutas.entorno())),
        ),
        ("actualizado", indice.numero("actualizado")),
        ("comprobado", indice.numero("comprobado")),
    ]))
}

/// `problemas()`: los archivos que se quedaron fuera, contados por causa y con una frase para cada una.
fn problemas(archivos: &[&Map<String, Value>], codigo: &str) -> Value {
    let mut cuantos: BTreeMap<(&str, bool), usize> = BTreeMap::new();
    for error in archivos
        .iter()
        .filter_map(|a| a.get("error").and_then(Value::as_object))
        .filter(|e| !e.is_empty())
    {
        let causa = match error.get("codigo").and_then(Value::as_str) {
            Some("servicio") => ("servicio", true),
            Some("ruta") => ("ruta", true),
            Some("tamaño") => ("tamano", false),
            Some("peso" | "secreto") => ("a_proposito", false),
            _ => ("otro", true),
        };
        *cuantos.entry(causa).or_default() += 1;
    }
    cuantos
        .into_iter()
        .map(|((causa, reintentable), n)| {
            let clave = format!("busqueda_{causa}_{}", if n == 1 { "1" } else { "n" });
            let texto = idioma::texto(&clave, codigo, &[("n", &n.to_string())]);
            serde_json::json!({"causa": causa, "archivos": n, "reintentable": reintentable, "texto": texto})
        })
        .collect()
}

/// `_medida_de_prueba(variable)`: el valor fijado por una prueba, solo dentro de la prueba aislada.
fn medida_de_prueba<'a>(rutas: &'a RutasBrida, variable: &str) -> Option<&'a str> {
    rutas.prueba()?;
    rutas.entorno().var_no_vacia(variable)
}

/// Si el texto lo leería `int()`/`float()` de otra manera que aquí: guiones bajos, espacios por
/// dentro o caracteres fuera del ASCII.
fn solo_python(texto: &str) -> bool {
    !texto.is_ascii() || texto.contains('_') || texto.chars().any(espacio_py)
}

/// `float(texto)`: `None` si Python lanza `ValueError`; deriva lo que no es un número finito
/// escrito con cifras (`nan`, `inf`, `1e400`) y lo que solo Python lee.
fn flotante_py(texto: &str) -> Result<Option<f64>, Fallo> {
    let t = recortar(texto);
    if solo_python(t) {
        return Err(Fallo::Original);
    }
    if !t
        .bytes()
        .all(|b| b.is_ascii_digit() || b"+-.eE".contains(&b))
    {
        let palabra = t.trim_start_matches(['+', '-']).to_ascii_lowercase();
        return if ["nan", "inf", "infinity"].contains(&palabra.as_str()) {
            Err(Fallo::Original)
        } else {
            Ok(None)
        };
    }
    match t.parse::<f64>() {
        Ok(x) if x.is_finite() => Ok(Some(x)),
        Ok(_) => Err(Fallo::Original),
        Err(_) => Ok(None),
    }
}

/// `int(texto)`: `None` si Python lanza `ValueError`; deriva un entero de más de 64 bits y lo que
/// solo Python lee.
fn entero_py(texto: &str) -> Result<Option<i64>, Fallo> {
    let t = recortar(texto);
    if solo_python(t) {
        return Err(Fallo::Original);
    }
    let cifras = t.strip_prefix(['+', '-']).unwrap_or(t);
    if cifras.is_empty() || !cifras.bytes().all(|b| b.is_ascii_digit()) {
        return Ok(None);
    }
    t.parse::<i64>().map(Some).map_err(|_| Fallo::Original)
}

/// `subprocess.check_output(orden, text=True, timeout=…)`: la salida, o `None` si no arranca,
/// vence o sale con error. Una salida que no es ASCII sin `\r` la decodifica solo Python.
fn salida_de(programa: &str, argumentos: &[&str], plazo: u64) -> Result<Option<String>, Fallo> {
    let mut orden = Command::new(programa);
    orden.args(argumentos);
    let Ok(hecho) = proceso::corre(orden, Duration::from_secs(plazo)) else {
        return Ok(None);
    };
    if hecho.codigo != Some(0) {
        return Ok(None);
    }
    if !hecho.stdout.is_ascii() || hecho.stdout.contains('\r') {
        return Err(Fallo::Original);
    }
    Ok(Some(hecho.stdout))
}

/// `memoria_disponible_gib()`: libres, inactivas, especulativas y purgables según `vm_stat`, en GiB
/// con dos decimales.
fn memoria_disponible(rutas: &RutasBrida) -> Result<Option<f64>, Fallo> {
    if let Some(fijada) = medida_de_prueba(rutas, "GESTOR_RAM_LIBRE_GIB") {
        return flotante_py(fijada);
    }
    let Some(salida) = salida_de("/usr/bin/vm_stat", &[], 5)? else {
        return Ok(None);
    };
    // `splitlines()` también corta en estos separadores.
    if salida.contains(['\x0b', '\x0c', '\x1c', '\x1d', '\x1e']) {
        return Err(Fallo::Original);
    }
    let pagina = match tamano_pagina(&salida) {
        Some(cifras) => cifras.parse::<u128>().map_err(|_| Fallo::Original)?,
        None => 16384,
    };
    let claves = [
        "Pages free:",
        "Pages inactive:",
        "Pages speculative:",
        "Pages purgeable:",
    ];
    let mut paginas: u128 = 0;
    let mut encontradas = 0;
    for linea in salida.lines() {
        for clave in claves {
            if !linea.starts_with(clave) {
                continue;
            }
            if let Some(cifras) = cifras_tras_dos_puntos(linea) {
                let n = cifras.parse::<u128>().map_err(|_| Fallo::Original)?;
                paginas = paginas.checked_add(n).ok_or(Fallo::Original)?;
                encontradas += 1;
            }
        }
    }
    if encontradas == 0 {
        return Ok(None);
    }
    let bytes = paginas.checked_mul(pagina).ok_or(Fallo::Original)?;
    // Hasta 2^53 la conversión es exacta y dividir por 2^30 también: como `int / int` de Python.
    if bytes > (1_u128 << 53) {
        return Err(Fallo::Original);
    }
    let alto = u32::try_from(bytes >> 32).map_err(|_| Fallo::Original)?;
    let bajo = u32::try_from(bytes & 0xffff_ffff).map_err(|_| Fallo::Original)?;
    let gib = (f64::from(alto) * 4_294_967_296.0 + f64::from(bajo)) / f64::from(1_u32 << 30);
    Ok(Some(json_py::redondear(gib, 2)))
}

/// `re.search(r"page size of (\d+) bytes", salida)`.
fn tamano_pagina(salida: &str) -> Option<&str> {
    salida
        .match_indices("page size of ")
        .find_map(|(i, patron)| {
            let resto = salida.get(i + patron.len()..)?;
            let fin = resto
                .find(|c: char| !c.is_ascii_digit())
                .unwrap_or(resto.len());
            (fin > 0 && resto.get(fin..)?.starts_with(" bytes")).then(|| resto.get(..fin))?
        })
}

/// `re.search(r":\s+(\d+)", linea)`: las cifras tras los primeros dos puntos seguidos de blancos.
fn cifras_tras_dos_puntos(linea: &str) -> Option<&str> {
    linea.match_indices(':').find_map(|(i, _)| {
        let resto = linea.get(i + 1..)?;
        let sin_blancos = resto.trim_start_matches([' ', '\t', '\n', '\r', '\x0b', '\x0c']);
        if sin_blancos.len() == resto.len() {
            return None;
        }
        let fin = sin_blancos
            .find(|c: char| !c.is_ascii_digit())
            .unwrap_or(sin_blancos.len());
        (fin > 0).then(|| sin_blancos.get(..fin))?
    })
}

/// `presion_memoria_nivel()`: `kern.memorystatus_vm_pressure_level`.
///
/// En una prueba aislada lo fija `GESTOR_PRESION_MEMORIA` (si existe) o, si no,
/// `BRIDA_PRESION_PRUEBA` (1, 2 o 4).
fn presion_memoria(rutas: &RutasBrida) -> Result<Option<i64>, Fallo> {
    if let Some(fijada) = medida_de_prueba(rutas, "GESTOR_PRESION_MEMORIA") {
        return entero_py(fijada);
    }
    if let Some(fijada) = medida_de_prueba(rutas, "BRIDA_PRESION_PRUEBA")
        && matches!(fijada, "1" | "2" | "4")
    {
        return entero_py(fijada);
    }
    match salida_de(
        "/usr/sbin/sysctl",
        &["-n", "kern.memorystatus_vm_pressure_level"],
        3,
    )? {
        Some(salida) => entero_py(&salida),
        None => Ok(None),
    }
}

/// `elegir_variante(disponible_gib, exigir_local=False)`: la variante y el motivo.
fn elegir_variante(
    rutas: &RutasBrida,
    disponible: Option<f64>,
) -> Result<(Option<&'static str>, String), Fallo> {
    match presion_memoria(rutas)? {
        None => {
            return Ok((
                None,
                "No se pudo comprobar la carga de memoria del equipo; el indexado queda en pausa por \
                 seguridad hasta poder medirla."
                    .to_owned(),
            ));
        }
        Some(nivel) if nivel >= 2 => {
            return Ok((
                None,
                "El equipo está usando casi toda la memoria disponible; el indexado queda en pausa \
                 hasta que baje la carga."
                    .to_owned(),
            ));
        }
        Some(_) => {}
    }
    let disponible = match disponible {
        Some(d) => Some(d),
        None => memoria_disponible(rutas)?,
    };
    let Some(d) = disponible else {
        return Ok((
            None,
            "No se pudo medir la memoria libre del equipo; el indexado queda en pausa por \
             seguridad hasta poder medirla."
                .to_owned(),
        ));
    };
    if d < SUELO_GIB {
        return Ok((
            None,
            format!(
                "Hay poca memoria libre en el equipo ({d:.1} GB); el indexado queda en pausa \
                 hasta que haya espacio suficiente."
            ),
        ));
    }
    let (variante, nombre) = if d < UMBRAL_BF16_GIB {
        ("4bit", "Modo ligero")
    } else {
        ("bf16", "Modo de máxima precisión")
    };
    Ok((Some(variante), format!("{nombre} ({d:.1} GB libres)")))
}

/// `almacenamiento_config.cargar()`, derivando lo que solo Python lee.
fn configuracion(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let ruta = almacenamiento::ruta_configuracion(rutas.entorno());
    let Ok(texto) = std::fs::read_to_string(ruta) else {
        return Ok(Map::new());
    };
    Ok(match json_py::cargar(&texto)? {
        Some(Value::Object(mapa)) if json_py::igual_a_uno(mapa.get("version")) => mapa,
        _ => Map::new(),
    })
}

/// Las cachés de Hugging Face donde `snapshot_local` busca: la de la biblioteca de modelos, la
/// elegida en `raices.json` y la de `HF_HUB_CACHE`. Con más bibliotecas, las recorre el original.
fn caches_hf(rutas: &RutasBrida, config: &Map<String, Value>) -> Result<Vec<String>, Fallo> {
    if almacenamiento::hay_otras_bibliotecas(rutas) {
        return Err(Fallo::Original);
    }
    // `raiz_biblioteca("modelos")`: un volumen adicional para modelos lo resuelve el original.
    match config.get("adicionales") {
        None => {}
        Some(Value::Array(adicionales)) => {
            for adicional in adicionales.iter().filter_map(Value::as_object) {
                match adicional.get("tipos") {
                    None => {}
                    Some(Value::Array(tipos)) if !tipos.contains(&Value::from("modelos")) => {}
                    Some(_) => return Err(Fallo::Original),
                }
            }
        }
        Some(_) => return Err(Fallo::Original),
    }
    let entorno = rutas.entorno();
    let troncal = almacenamiento::raiz_troncal(entorno).map_err(|_| Fallo::Original)?;
    let mut hubs = Vec::new();
    if let Some(raiz) = almacenamiento::raiz_modelos(troncal.as_deref(), entorno.home_canonico()) {
        hubs.push(format!("{raiz}/huggingface/hub"));
    }
    for indicada in [Some(rutas.hf_hub()), entorno.var_no_vacia("HF_HUB_CACHE")]
        .into_iter()
        .flatten()
    {
        if !hubs.iter().any(|h| h == indicada) {
            hubs.push(indicada.to_owned());
        }
    }
    Ok(hubs)
}

/// `snapshot_local(variante)`: la carpeta de la revisión fijada con `model.safetensors`.
fn hay_snapshot(hubs: &[String], repo: &str, revision: &str) -> bool {
    let carpeta = format!("models--{}", repo.replace('/', "--"));
    hubs.iter().any(|hub| {
        let candidata = Path::new(hub)
            .join(&carpeta)
            .join("snapshots")
            .join(revision);
        candidata.is_dir() && candidata.join("model.safetensors").is_file()
    })
}

/// `almacenamiento_config.nombre_visible(forma)` con la configuración leída.
fn nombre_visible(
    rutas: &RutasBrida,
    config: &Map<String, Value>,
    forma: &str,
) -> Result<String, Fallo> {
    // `nombre_troncal` recorta con `str.strip()`, que también quita `\x1c`–`\x1f`.
    let nombre = almacenamiento::nombre_troncal(config);
    if nombre
        .as_ref()
        .is_some_and(|n| n.contains(['\x1c', '\x1d', '\x1e', '\x1f']))
    {
        return Err(Fallo::Original);
    }
    // `_disco_de_la_biblioteca`: el nombre del disco del Mac lo lee el original.
    let entorno = rutas.entorno();
    if nombre.is_none() && almacenamiento::almacen_en_este_mac(rutas.nvme(), entorno) {
        return Err(Fallo::Original);
    }
    almacenamiento::nombre_visible(forma, config).ok_or(Fallo::excepcion())
}

/// `nombre_visible(forma)` del almacenamiento configurado ahora.
pub(in crate::app) fn almacenamiento_visible(
    rutas: &RutasBrida,
    forma: &str,
) -> Result<String, Fallo> {
    nombre_visible(rutas, &configuracion(rutas)?, forma)
}

/// `_modelos_disponibles_resumen(disponible_gib)`.
fn modelos_disponibles(rutas: &RutasBrida, disponible: Option<f64>) -> Result<Vec<Value>, Fallo> {
    let (variante, motivo) = elegir_variante(rutas, disponible)?;
    let config = configuracion(rutas)?;
    let hubs = caches_hf(rutas, &config)?;
    let local = VARIANTES
        .iter()
        .any(|(_, repo, revision)| hay_snapshot(&hubs, repo, revision));
    let motivo = if local {
        motivo
    } else {
        let donde = nombre_visible(rutas, &config, "en")?;
        format!("pesos de Mistral Multimodal Embed no descargados {donde}")
    };
    let modelo = |campos: [(&str, Value); 7]| {
        Value::Object(campos.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
    };
    Ok(vec![
        modelo([
            ("id", Value::from(MODELO_DEFECTO.0)),
            ("nombre", Value::from("EmbeddingGemma 2")),
            ("dimension", Value::from(MODELO_DEFECTO.1)),
            ("cuantizacion", Value::from("bf16")),
            ("licencia", Value::from("Apache-2.0")),
            ("disponible", Value::Bool(true)),
            ("motivo", Value::from("servicio local en 127.0.0.1:8737")),
        ]),
        modelo([
            ("id", Value::from(MODELO_MISTRAL.0)),
            ("nombre", Value::from("Mistral Multimodal Embed")),
            ("dimension", Value::from(MODELO_MISTRAL.1)),
            ("cuantizacion", Value::from(variante.unwrap_or("4bit"))),
            ("licencia", Value::from("apache-2.0")),
            ("disponible", Value::Bool(local && variante.is_some())),
            ("motivo", Value::from(motivo)),
        ]),
    ])
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn lee_la_salida_de_vm_stat_como_las_expresiones_del_original() {
        let salida = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
                      Pages free:                               100.\n\
                      Pages inactive:  x 5\n";
        assert_eq!(tamano_pagina(salida), Some("16384"));
        assert_eq!(tamano_pagina("page size of bytes"), None);
        assert_eq!(cifras_tras_dos_puntos("Pages free:   100."), Some("100"));
        assert_eq!(cifras_tras_dos_puntos("Pages inactive:  x 5"), None);
        assert_eq!(cifras_tras_dos_puntos("a:b:  7"), Some("7"));
    }

    #[test]
    fn los_numeros_de_prueba_se_leen_como_int_y_float() {
        assert_eq!(flotante_py(" 16.5 ").ok(), Some(Some(16.5)));
        assert_eq!(flotante_py("abc").ok(), Some(None));
        assert!(flotante_py("nan").is_err());
        assert!(flotante_py("1e400").is_err());
        assert!(flotante_py("1_0").is_err());
        assert_eq!(entero_py("1\n").ok(), Some(Some(1)));
        assert_eq!(entero_py("").ok(), Some(None));
        assert_eq!(entero_py("1.5").ok(), Some(None));
        assert!(entero_py("99999999999999999999").is_err());
    }

    #[derive(Clone, Copy)]
    enum ConAislamiento {
        Si,
        No,
    }

    fn rutas_para_presion(
        etiqueta: &str,
        variables: &[(&str, &str)],
        aislada: ConAislamiento,
    ) -> (std::path::PathBuf, RutasBrida) {
        use std::time::{SystemTime, UNIX_EPOCH};
        let marca = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let base = std::env::temp_dir().join(format!(
            "brida-estado-presion-{}-{etiqueta}-{marca}",
            std::process::id()
        ));
        let prueba = base.join("btmp/pruebas-gestor/p");
        std::fs::create_dir_all(prueba.join("datos")).expect("crear prueba");
        std::fs::create_dir_all(base.join("home")).expect("crear home");
        let mut vars = std::collections::BTreeMap::from([
            (
                "HOME".to_owned(),
                base.join("home").to_string_lossy().into_owned(),
            ),
            (
                "BRIDA_TMP".to_owned(),
                base.join("btmp").to_string_lossy().into_owned(),
            ),
        ]);
        if matches!(aislada, ConAislamiento::Si) {
            vars.insert(
                "GESTOR_PRUEBA".to_owned(),
                prueba.to_string_lossy().into_owned(),
            );
            vars.insert(
                "GESTOR_PRUEBA_RAIZ".to_owned(),
                prueba.join("datos").to_string_lossy().into_owned(),
            );
        }
        for (nombre, valor) in variables {
            vars.insert((*nombre).to_owned(), (*valor).to_owned());
        }
        let home = vars.get("HOME").cloned().unwrap_or_default();
        let rutas = RutasBrida::resolver(&brida_nucleo::Entorno::nuevo(vars, home))
            .expect("rutas de prueba");
        (base, rutas)
    }

    #[test]
    fn la_presion_de_prueba_solo_vale_en_una_prueba_aislada() {
        let (base, rutas) = rutas_para_presion("real", &[], ConAislamiento::No);
        let real = presion_memoria(&rutas)
            .ok()
            .flatten()
            .expect("la presión real se lee");
        let _ = std::fs::remove_dir_all(&base);
        let otro = if real == 4 { "2" } else { "4" };

        let (base, rutas) = rutas_para_presion(
            "aislada",
            &[("BRIDA_PRESION_PRUEBA", "4")],
            ConAislamiento::Si,
        );
        assert_eq!(
            presion_memoria(&rutas).unwrap(),
            Some(4),
            "en prueba aislada manda BRIDA_PRESION_PRUEBA"
        );
        let _ = std::fs::remove_dir_all(&base);

        let (base, rutas) = rutas_para_presion(
            "fuera",
            &[("BRIDA_PRESION_PRUEBA", otro)],
            ConAislamiento::No,
        );
        assert_eq!(
            presion_memoria(&rutas).unwrap(),
            Some(real),
            "sin GESTOR_PRUEBA la variable se ignora"
        );
        let _ = std::fs::remove_dir_all(&base);

        let (base, rutas) = rutas_para_presion(
            "invalida",
            &[("BRIDA_PRESION_PRUEBA", "3")],
            ConAislamiento::Si,
        );
        assert_eq!(
            presion_memoria(&rutas).unwrap(),
            Some(real),
            "un valor que no es 1, 2 ni 4 se ignora"
        );
        let _ = std::fs::remove_dir_all(&base);

        let (base, rutas) = rutas_para_presion(
            "previa",
            &[
                ("GESTOR_PRESION_MEMORIA", "1"),
                ("BRIDA_PRESION_PRUEBA", "4"),
            ],
            ConAislamiento::Si,
        );
        assert_eq!(
            presion_memoria(&rutas).unwrap(),
            Some(1),
            "GESTOR_PRESION_MEMORIA conserva la prioridad"
        );
        let _ = std::fs::remove_dir_all(&base);
    }
}
