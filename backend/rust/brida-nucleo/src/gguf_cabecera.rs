//! `gguf_cabecera.py`: los metadatos del preámbulo de un GGUF leídos por rangos del Hub, sin
//! bajar sus pesos, con un caché por SHA-256 que nunca borra entradas y deja de crecer al llegar
//! a su tope.

use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Map, Value, json};

use crate::RutasBrida;
use crate::hf::red::Cliente;
use crate::hf::{self, ErrorHf};
use crate::json_py;
use crate::util;

/// `VERSION`.
const VERSION: i64 = 1;
/// `MAX_CABECERA`.
const MAX_CABECERA: u64 = 16 * 1024 * 1024;
/// `MAX_CACHE`.
const MAX_CACHE: u64 = 512 * 1024 * 1024;
/// `TRAMOS`.
const TRAMOS: [i64; 5] = [
    64 * 1024,
    256 * 1024,
    1024 * 1024,
    4 * 1024 * 1024,
    16 * 1024 * 1024,
];
/// Las claves de texto que se guardan.
const CLAVES_TEXTO: [&str; 3] = [
    "general.architecture",
    "general.name",
    "tokenizer.ggml.model",
];

/// Por qué no se pudo analizar el preámbulo: las tres excepciones del original.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Analisis {
    /// `_Incompleta`: hacen falta más bytes.
    Incompleta,
    /// `_Invalida()` (subclase de `ValueError`, sin texto): un tamaño fuera de los límites o un
    /// tipo desconocido.
    Invalida,
    /// `ValueError(texto)`: la cabecera o una clave no son válidas.
    Valor(&'static str),
}

/// `ValueError("cabecera GGUF no válida")`.
const CABECERA_NO_VALIDA: Analisis = Analisis::Valor("cabecera GGUF no válida");

/// `_FORMATOS[tipo_archivo]`: los valores de `llama_ftype` en llama.h.
fn formato(tipo: i128) -> Option<&'static str> {
    Some(match tipo {
        0 => "F32",
        1 => "F16",
        2 => "Q4_0",
        3 => "Q4_1",
        4 => "Q4_1_SOME_F16",
        7 => "Q8_0",
        8 => "Q5_0",
        9 => "Q5_1",
        10 => "Q2_K",
        11 => "Q3_K_S",
        12 => "Q3_K_M",
        13 => "Q3_K_L",
        14 => "Q4_K_S",
        15 => "Q4_K_M",
        16 => "Q5_K_S",
        17 => "Q5_K_M",
        18 => "Q6_K",
        19 => "IQ2_XXS",
        20 => "IQ2_XS",
        21 => "Q2_K_S",
        22 => "IQ3_XS",
        23 => "IQ3_XXS",
        24 => "IQ1_S",
        25 => "IQ4_NL",
        26 => "IQ3_S",
        27 => "IQ3_M",
        28 => "IQ2_S",
        29 => "IQ2_M",
        30 => "IQ4_XS",
        31 => "IQ1_M",
        32 => "BF16",
        36 => "TQ1_0",
        37 => "TQ2_0",
        38 => "MXFP4_MOE",
        39 => "NVFP4",
        40 => "Q1_0",
        41 => "Q2_0",
        42 => "F8_E4M3",
        143 => "PTQ1_0",
        _ => return None,
    })
}

/// Un valor fijo de `_TIPOS` ya leído.
enum Fijo {
    Entero(i128),
    Flotante,
    Logico,
}

/// `_TIPOS[tipo][0]`: el tamaño de un valor fijo.
fn tamano_fijo(tipo: u32) -> Option<u64> {
    match tipo {
        0 | 1 | 7 => Some(1),
        2 | 3 => Some(2),
        4..=6 => Some(4),
        10..=12 => Some(8),
        _ => None,
    }
}

/// `_Lector`.
struct Lector<'a> {
    datos: &'a [u8],
    pos: usize,
}

impl<'a> Lector<'a> {
    /// `_tomar(n)`.
    fn tomar(&mut self, n: u64) -> Result<&'a [u8], Analisis> {
        if n > MAX_CABECERA {
            return Err(Analisis::Invalida);
        }
        let n = usize::try_from(n).map_err(|_| Analisis::Invalida)?;
        let fin = self.pos.checked_add(n).ok_or(Analisis::Invalida)?;
        let trozo = self.datos.get(self.pos..fin).ok_or(Analisis::Incompleta)?;
        self.pos = fin;
        Ok(trozo)
    }

    fn bytes<const N: usize>(&mut self) -> Result<[u8; N], Analisis> {
        let trozo = self.tomar(u64::try_from(N).map_err(|_| Analisis::Invalida)?)?;
        trozo.try_into().map_err(|_| Analisis::Invalida)
    }

    fn u32(&mut self) -> Result<u32, Analisis> {
        Ok(u32::from_le_bytes(self.bytes()?))
    }

    fn u64(&mut self) -> Result<u64, Analisis> {
        Ok(u64::from_le_bytes(self.bytes()?))
    }

    /// `entero(_TIPOS[tipo][1])`.
    fn fijo(&mut self, tipo: u32) -> Result<Fijo, Analisis> {
        Ok(match tipo {
            0 => Fijo::Entero(i128::from(u8::from_le_bytes(self.bytes()?))),
            1 => Fijo::Entero(i128::from(i8::from_le_bytes(self.bytes()?))),
            2 => Fijo::Entero(i128::from(u16::from_le_bytes(self.bytes()?))),
            3 => Fijo::Entero(i128::from(i16::from_le_bytes(self.bytes()?))),
            4 => Fijo::Entero(i128::from(self.u32()?)),
            5 => Fijo::Entero(i128::from(i32::from_le_bytes(self.bytes()?))),
            7 => {
                self.bytes::<1>()?;
                Fijo::Logico
            }
            10 => Fijo::Entero(i128::from(self.u64()?)),
            11 => Fijo::Entero(i128::from(i64::from_le_bytes(self.bytes()?))),
            6 => {
                self.tomar(4)?;
                Fijo::Flotante
            }
            12 => {
                self.tomar(8)?;
                Fijo::Flotante
            }
            _ => return Err(Analisis::Invalida),
        })
    }

    /// `cadena(limite)`: `None` si no es UTF-8.
    fn cadena(&mut self, limite: u64) -> Result<Option<String>, Analisis> {
        let n = self.u64()?;
        if n > limite {
            return Err(Analisis::Invalida);
        }
        let b = self.tomar(n)?;
        Ok(std::str::from_utf8(b).ok().map(str::to_owned))
    }

    /// `saltar(tipo)` sin el valor (quien lo necesita llama a `fijo`).
    fn saltar(&mut self, tipo: u32) -> Result<(), Analisis> {
        match tipo {
            8 => {
                self.cadena(MAX_CABECERA)?;
            }
            9 => {
                let elemento = self.u32()?;
                let n = self.u64()?;
                if let Some(tam) = tamano_fijo(elemento) {
                    let bytes = tam.checked_mul(n).ok_or(Analisis::Invalida)?;
                    if bytes > MAX_CABECERA {
                        return Err(Analisis::Invalida);
                    }
                    self.tomar(bytes)?;
                } else if elemento == 8 {
                    // Cada texto ocupa al menos su longitud (8 bytes): más entradas que bytes de cabecera es imposible.
                    if n > MAX_CABECERA / 8 {
                        return Err(Analisis::Invalida);
                    }
                    for _ in 0..n {
                        let longitud = self.u64()?;
                        self.tomar(longitud)?;
                    }
                } else {
                    return Err(Analisis::Invalida);
                }
            }
            _ => {
                self.fijo(tipo)?;
            }
        }
        Ok(())
    }
}

/// Lo que da `valor(tipo)` para las claves que interesan.
enum Leido {
    Texto(Option<String>),
    Entero(i128),
    Otro,
}

/// Un entero de 64 bits (con o sin signo) como número de JSON.
fn numero(n: i128) -> Value {
    i64::try_from(n).map_or_else(
        |_| u64::try_from(n).map_or(Value::Null, Value::from),
        Value::from,
    )
}

/// `valor(tipo)`.
fn valor(l: &mut Lector<'_>, tipo: u32) -> Result<Leido, Analisis> {
    if tipo == 8 {
        return Ok(Leido::Texto(l.cadena(4096)?));
    }
    if tamano_fijo(tipo).is_none() {
        l.saltar(tipo)?;
        return Ok(Leido::Otro);
    }
    Ok(match l.fijo(tipo)? {
        Fijo::Entero(n) => Leido::Entero(n),
        Fijo::Flotante | Fijo::Logico => Leido::Otro,
    })
}

/// `valor[:160]`.
fn recortar(texto: &str) -> String {
    texto.chars().take(160).collect()
}

/// `analizar(datos)`: los metadatos del preámbulo.
///
/// # Errors
///
/// [`Analisis::Incompleta`] si faltan bytes o la arquitectura, y [`Analisis::Invalida`] o
/// [`Analisis::Valor`] con un GGUF malformado, como el original.
pub fn analizar(datos: &[u8]) -> Result<Map<String, Value>, Analisis> {
    let mut l = Lector { datos, pos: 0 };
    if l.tomar(4)? != b"GGUF" {
        return Err(CABECERA_NO_VALIDA);
    }
    let version = l.u32()?;
    let tensores = l.u64()?;
    let cantidad = l.u64()?;
    if !(1..=3).contains(&version) || tensores > 10_000_000 || cantidad > 100_000 {
        return Err(CABECERA_NO_VALIDA);
    }
    let mut arquitectura: Option<String> = None;
    let mut nombre: Option<String> = None;
    let mut contexto: Option<i128> = None;
    let mut tipo_archivo: Option<i128> = None;
    for _ in 0..cantidad {
        let clave = l
            .cadena(1024)?
            .ok_or(Analisis::Valor("metadato GGUF no válido"))?;
        let tipo = l.u32()?;
        let contexto_clave = clave.ends_with(".context_length");
        if CLAVES_TEXTO.contains(&clave.as_str()) || contexto_clave || clave == "general.file_type"
        {
            match valor(&mut l, tipo)? {
                Leido::Texto(Some(t)) if CLAVES_TEXTO.contains(&clave.as_str()) => {
                    match clave.as_str() {
                        "general.architecture" => arquitectura = Some(recortar(&t)),
                        "general.name" => nombre = Some(recortar(&t)),
                        // `tokenizer.ggml.model` se guarda en el original pero no sale.
                        _ => {}
                    }
                }
                Leido::Entero(n) if contexto_clave => {
                    if 0 < n && n <= 10_000_000 {
                        contexto = Some(n);
                    }
                }
                Leido::Entero(n) if clave == "general.file_type" => tipo_archivo = Some(n),
                _ => {}
            }
        } else {
            l.saltar(tipo)?;
        }
        if arquitectura.is_some() && contexto.is_some() && tipo_archivo.is_some() {
            break;
        }
    }
    let arquitectura = arquitectura
        .filter(|a| !a.is_empty())
        .ok_or(Analisis::Incompleta)?;
    let mut m = Map::new();
    m.insert("estado".to_owned(), json!("verificada"));
    m.insert("version".to_owned(), json!(version));
    m.insert("tensores".to_owned(), json!(tensores));
    m.insert("arquitectura".to_owned(), json!(arquitectura));
    m.insert("nombre".to_owned(), json!(nombre));
    m.insert(
        "contexto_maximo".to_owned(),
        contexto.map_or(Value::Null, numero),
    );
    m.insert(
        "tipo_archivo".to_owned(),
        tipo_archivo.map_or(Value::Null, numero),
    );
    m.insert(
        "formato_aproximado".to_owned(),
        json!(tipo_archivo.and_then(formato)),
    );
    Ok(m)
}

/// `{"estado": estado, "motivo": motivo}`.
fn estado(estado: &str, motivo: &str) -> Value {
    json!({ "estado": estado, "motivo": motivo })
}

/// `_ruta_cache(sha256)`.
#[must_use]
pub fn ruta_cache(rutas: &RutasBrida, sha: &str) -> String {
    format!(
        "{}/{}/{sha}.json",
        rutas.estado("gguf-cabeceras"),
        sha.get(..2).unwrap_or_default()
    )
}

/// `leer_json(ruta)` con la fidelidad de `json.load`.
fn leer_json(ruta: &str) -> Result<Option<Value>, ErrorHf> {
    let Ok(bruto) = std::fs::read(ruta) else {
        return Ok(None);
    };
    let Ok(texto) = String::from_utf8(bruto) else {
        return Ok(None);
    };
    Ok(json_py::cargar(&texto)?)
}

/// `== 1` de Python: `1`, `1.0` y `True`.
fn es_uno(v: Option<&Value>) -> bool {
    match v {
        Some(Value::Number(n)) => n.as_i64() == Some(VERSION) || n.as_f64() == Some(1.0),
        Some(Value::Bool(b)) => *b,
        _ => false,
    }
}

/// `_desde_cache(sha256)`.
fn desde_cache(rutas: &RutasBrida, sha: &str) -> Result<Option<Value>, ErrorHf> {
    let Some(Value::Object(d)) = leer_json(&ruta_cache(rutas, sha))? else {
        return Ok(None);
    };
    let Some(Value::Object(meta)) = d.get("metadatos") else {
        return Ok(None);
    };
    if !es_uno(d.get("version_cache"))
        || d.get("sha256").and_then(Value::as_str) != Some(sha)
        || meta.get("estado").and_then(Value::as_str) != Some("verificada")
    {
        return Ok(None);
    }
    let mut sal = meta.clone();
    sal.insert("fuente".to_owned(), json!("cache"));
    sal.insert("sha256".to_owned(), json!(sha));
    Ok(Some(Value::Object(sal)))
}

/// La suma de los `.json` de una carpeta y sus subcarpetas sin seguir enlaces, como `os.walk` con
/// `lstat`: un enlace a una carpeta no se recorre ni cuenta, uno a un archivo (o roto) cuenta lo
/// que ocupa el enlace. Con una pila, no con recursión: un árbol muy hondo no agota la pila.
fn suma_json(carpeta: &Path) -> u64 {
    let mut total: u64 = 0;
    let mut pendientes: Vec<PathBuf> = vec![carpeta.to_path_buf()];
    while let Some(actual) = pendientes.pop() {
        let Ok(entradas) = std::fs::read_dir(&actual) else {
            continue;
        };
        for entrada in entradas.flatten() {
            let Ok(tipo) = entrada.file_type() else {
                continue;
            };
            let ruta = entrada.path();
            if tipo.is_dir() {
                pendientes.push(ruta);
            } else if tipo.is_symlink() && std::fs::metadata(&ruta).is_ok_and(|m| m.is_dir()) {
                // `os.walk` lo lista como carpeta y no entra.
            } else if entrada.file_name().to_string_lossy().ends_with(".json")
                && let Ok(m) = std::fs::symlink_metadata(&ruta)
            {
                total = total.saturating_add(m.len());
            }
        }
    }
    total
}

/// `_cabe_en_cache(carpeta, entrada, reemplazo)`.
fn cabe_en_cache(carpeta: &str, entrada: &Value, reemplazo: &str) -> bool {
    let mut total = i128::from(suma_json(Path::new(carpeta)));
    if let Ok(m) = std::fs::symlink_metadata(reemplazo) {
        total -= i128::from(m.len());
    }
    let serializada = json_py::volcar_con_sangria(entrada, 1).len() + 1;
    total + i128::try_from(serializada).unwrap_or(i128::MAX) <= i128::from(MAX_CACHE)
}

/// `bytes (\d+)-(\d+)/(\d+)` en entero: `None` si no encaja o no cabe.
fn rango_de(cabecera: &str) -> Option<(u64, u64, u64)> {
    let resto = cabecera.strip_prefix("bytes ")?;
    let (a, resto) = resto.split_once('-')?;
    let (b, c) = resto.split_once('/')?;
    let numero = |t: &str| {
        (!t.is_empty() && t.bytes().all(|x| x.is_ascii_digit()))
            .then(|| t.parse::<u64>().ok())
            .flatten()
    };
    Some((numero(a)?, numero(b)?, numero(c)?))
}

/// `_rango(...)`: los bytes `[inicio, fin]`, o `None` si el servidor no los da como se pidieron.
fn rango(
    cliente: &Cliente,
    destino: &str,
    inicio: u64,
    fin: u64,
    tam: u64,
) -> Result<Option<Vec<u8>>, ErrorHf> {
    let cabecera = format!("bytes={inicio}-{fin}");
    let respuesta = cliente.abrir(destino, &[("Range", &cabecera)], Duration::from_secs(20))?;
    if respuesta.codigo != 206 {
        return Ok(None);
    }
    let pedido = Some((inicio, fin, tam));
    if respuesta.content_range.as_deref().and_then(rango_de) != pedido {
        return Ok(None);
    }
    let esperado = usize::try_from(fin - inicio + 1).map_err(|_| ErrorHf::Original)?;
    let datos = respuesta.leer(esperado)?;
    Ok((datos.len() == esperado).then_some(datos))
}

/// `leer(repo, commit, archivo, sha256, tam, token)`.
///
/// # Errors
///
/// `ValueError` con un repo, commit o ruta no válidos o un archivo que no es GGUF, y
/// [`ErrorHf::Original`] donde solo el original sabe qué pasa (un fallo de lectura a mitad del
/// cuerpo, un `sha256` que no es texto, un caché con valores que `json` no da igual).
pub fn leer(
    rutas: &RutasBrida,
    cliente: &Cliente,
    repo: &str,
    commit: &str,
    archivo: &str,
    sha256: Option<&Value>,
    tam: i64,
) -> Result<Value, ErrorHf> {
    hf::validar_repo(repo)?;
    hf::validar_revision(commit)?;
    hf::validar_ruta(archivo)?;
    if !archivo.to_lowercase().ends_with(".gguf") {
        return Err(ErrorHf::Valor("el archivo debe ser GGUF".to_owned()));
    }
    if tam < 24 {
        return Ok(estado("sin_datos", "tamaño no disponible"));
    }
    let sha = match sha256 {
        v if !json_py::verdadero(v) => String::new(),
        Some(Value::String(s)) => s.to_lowercase(),
        _ => return Err(ErrorHf::Original),
    };
    if sha.len() != 64 || !sha.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return Ok(estado(
            "sin_cache",
            "Hugging Face no publica la huella de este archivo",
        ));
    }
    if let Some(cache) = desde_cache(rutas, &sha)? {
        return Ok(cache);
    }
    let sin_datos = || estado("sin_datos", "no se pudieron leer metadatos GGUF");
    let destino = cliente.url(&format!(
        "{repo}/resolve/{}/{}",
        hf::citar(commit, ""),
        hf::citar(archivo, "/")
    ));
    let tam_u = u64::try_from(tam).map_err(|_| ErrorHf::Original)?;
    let mut datos: Vec<u8> = Vec::new();
    for limite in TRAMOS {
        let objetivo = u64::try_from(tam.min(limite)).map_err(|_| ErrorHf::Original)?;
        let largo = u64::try_from(datos.len()).map_err(|_| ErrorHf::Original)?;
        if objetivo <= largo {
            continue;
        }
        let parte = match rango(cliente, &destino, largo, objetivo - 1, tam_u) {
            Ok(Some(p)) => p,
            Ok(None) => {
                return Ok(estado(
                    "sin_rangos",
                    "el Hub o su CDN no admite cabeceras Range",
                ));
            }
            Err(ErrorHf::Remoto { .. } | ErrorHf::Hf(_) | ErrorHf::Red | ErrorHf::Valor(_)) => {
                return Ok(sin_datos());
            }
            Err(otro) => return Err(otro),
        };
        datos.extend(parte);
        let meta = match analizar(&datos) {
            Ok(m) => m,
            Err(Analisis::Incompleta) => continue,
            Err(Analisis::Invalida | Analisis::Valor(_)) => return Ok(sin_datos()),
        };
        let entrada = json!({ "version_cache": VERSION, "sha256": sha, "metadatos": meta });
        let ruta = ruta_cache(rutas, &sha);
        if cabe_en_cache(&rutas.estado("gguf-cabeceras"), &entrada, &ruta)
            && util::guardar_json(Path::new(&ruta), &entrada, Some(0o600)).is_err()
        {
            return Ok(sin_datos());
        }
        let mut sal = meta;
        sal.insert("fuente".to_owned(), json!("range"));
        sal.insert("sha256".to_owned(), json!(sha));
        return Ok(Value::Object(sal));
    }
    Ok(estado(
        "incompleta",
        "los metadatos exceden el límite de cabecera",
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn cadena(texto: &str) -> Vec<u8> {
        let mut v = u64::try_from(texto.len())
            .unwrap_or_default()
            .to_le_bytes()
            .to_vec();
        v.extend(texto.as_bytes());
        v
    }

    #[test]
    fn analiza_un_preambulo_y_pide_mas_si_se_corta() {
        let mut d = b"GGUF".to_vec();
        d.extend(3u32.to_le_bytes());
        d.extend(5u64.to_le_bytes());
        d.extend(3u64.to_le_bytes());
        d.extend(cadena("general.architecture"));
        d.extend(8u32.to_le_bytes());
        d.extend(cadena("llama"));
        d.extend(cadena("llama.context_length"));
        d.extend(4u32.to_le_bytes());
        d.extend(8192u32.to_le_bytes());
        d.extend(cadena("general.file_type"));
        d.extend(4u32.to_le_bytes());
        d.extend(15u32.to_le_bytes());
        let m = analizar(&d).expect("preámbulo válido");
        assert_eq!(m.get("contexto_maximo"), Some(&json!(8192)));
        assert_eq!(m.get("formato_aproximado"), Some(&json!("Q4_K_M")));
        assert_eq!(
            analizar(d.get(..30).unwrap_or_default()),
            Err(Analisis::Incompleta)
        );
    }

    #[test]
    fn la_cuantizacion_sale_del_enum_de_llama_ftype() {
        for (codigo, esperado) in [
            (2, "Q4_0"),
            (12, "Q3_K_M"),
            (14, "Q4_K_S"),
            (15, "Q4_K_M"),
            (23, "IQ3_XXS"),
            (26, "IQ3_S"),
            (32, "BF16"),
            (38, "MXFP4_MOE"),
            (39, "NVFP4"),
            (40, "Q1_0"),
            (41, "Q2_0"),
            (42, "F8_E4M3"),
            (143, "PTQ1_0"),
        ] {
            assert_eq!(formato(codigo), Some(esperado), "código {codigo}");
        }
    }

    #[test]
    fn salta_una_lista_de_textos_mas_larga_que_el_limite_y_lee_la_cuantizacion() {
        let grandes: u64 = 260_000;
        let mut d = b"GGUF".to_vec();
        d.extend(3u32.to_le_bytes());
        d.extend(4u64.to_le_bytes());
        d.extend(4u64.to_le_bytes());
        d.extend(cadena("general.architecture"));
        d.extend(8u32.to_le_bytes());
        d.extend(cadena("qwen3"));
        d.extend(cadena("tokenizer.ggml.merges"));
        d.extend(9u32.to_le_bytes());
        d.extend(8u32.to_le_bytes());
        d.extend(grandes.to_le_bytes());
        for _ in 0..grandes {
            d.extend(0u64.to_le_bytes());
        }
        d.extend(cadena("qwen3.context_length"));
        d.extend(4u32.to_le_bytes());
        d.extend(4096u32.to_le_bytes());
        d.extend(cadena("general.file_type"));
        d.extend(4u32.to_le_bytes());
        d.extend(14u32.to_le_bytes());
        let m = analizar(&d).expect("preámbulo válido");
        assert_eq!(m.get("contexto_maximo"), Some(&json!(4096)));
        assert_eq!(m.get("formato_aproximado"), Some(&json!("Q4_K_S")));
    }

    #[test]
    fn un_gguf_valido_sin_tensores_se_analiza() {
        let mut d = b"GGUF".to_vec();
        d.extend(3u32.to_le_bytes());
        d.extend(0u64.to_le_bytes());
        d.extend(3u64.to_le_bytes());
        d.extend(cadena("general.architecture"));
        d.extend(8u32.to_le_bytes());
        d.extend(cadena("llama"));
        d.extend(cadena("llama.context_length"));
        d.extend(4u32.to_le_bytes());
        d.extend(4096u32.to_le_bytes());
        d.extend(cadena("general.file_type"));
        d.extend(4u32.to_le_bytes());
        d.extend(0u32.to_le_bytes());
        let m = analizar(&d).expect("preámbulo válido");
        assert_eq!(m.get("tensores"), Some(&json!(0)));
        assert_eq!(m.get("formato_aproximado"), Some(&json!("F32")));
    }
}
