//! Las peticiones en curso de los gestores (`peticiones_en_curso` y `abortar_peticion` de
//! `modelos-control`): `peticiones` pregunta a cada gestor del registro de instancias por su
//! `/actividad` y estima el progreso del prefill con las medidas; `abortar-peticion <instancia>
//! <id>` pide al gestor que corte una.
//!
//! Lo que el original lanzaría, o resolvería de otra forma, deriva antes de tocar ningún gestor.
//! Después del `POST` de `abortar-peticion` ya no se puede derivar: cada respuesta del gestor se
//! traduce como la traduce `urllib`.

use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::Path;
use std::process::ExitCode;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, frases, json_py};
use serde_json::{Map, Value, json};

use super::medidas::{numero, representativas, uso_real};
use super::{linea, preparar};
use crate::http_local::{Peticion, pedir};
use crate::py;

/// Plazo de `get()` del original para `/actividad`.
const PLAZO_ACTIVIDAD: Duration = Duration::from_secs(2);
/// Plazo de `urlopen` para `/abortar`.
const PLAZO_ABORTAR: Duration = Duration::from_secs(10);
/// Tokens por byte de la petición que estima el original.
const BYTES_POR_TOKEN: f64 = 3.3;
/// Lo que dice el original de la estimación del prefill con el barrido.
const FUENTE_BARRIDO: &str = "barrido de prefill en frío (sin caché: cota baja)";
/// El mayor entero que un `f64` representa exacto.
const ENTERO_EXACTO: f64 = 9_007_199_254_740_992.0;

/// Responde `peticiones …` (el original no mira el resto) o declina (`None`).
pub(crate) fn ejecutar_peticiones(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let respuesta = peticiones(&rutas).ok()?;
    Some(imprimir(&rutas, &respuesta))
}

/// Responde `abortar-peticion <instancia> <id> …` o declina (`None`).
pub(crate) fn ejecutar_abortar(argumentos: &[String]) -> Option<ExitCode> {
    // Con menos de dos argumentos el original no la reconoce y enseña la ayuda.
    let [_, instancia, id, ..] = argumentos else {
        return None;
    };
    let rutas = preparar(argumentos)?;
    let respuesta = abortar(&rutas, instancia, id)?;
    Some(imprimir(&rutas, &respuesta))
}

fn imprimir(rutas: &RutasBrida, respuesta: &Map<String, Value>) -> ExitCode {
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), Value::Object(respuesta.clone())),
    );
    rutas.limpiar_scratch_aislado();
    ExitCode::SUCCESS
}

/// `_gestores()`: `{instancia: puerto}` de las instancias del registro con un puerto verdadero.
/// `Err(Original)` si el original lanzaría o usaría un puerto que no es un entero.
fn gestores(rutas: &RutasBrida) -> Result<Vec<(String, u16)>, Fallo> {
    let registro = Path::new(rutas.home()).join(".config/modelos-locales/instancias.json");
    let datos = match std::fs::read(&registro).map(String::from_utf8) {
        Ok(Ok(texto)) => py::cargar_json(&texto)?.unwrap_or(Value::Null),
        // `leer_json` devuelve `{}` si no se abre o no es UTF-8.
        _ => Value::Null,
    };
    let instancias = match datos {
        Value::Object(mapa) => mapa,
        // `leer_json(...) or {}`: lo falso es un registro vacío; lo demás no tiene `.items()`.
        valor if !json_py::verdadero(Some(&valor)) => Map::new(),
        _ => return Err(Fallo::Original),
    };
    let mut lista = Vec::new();
    for (nombre, valor) in instancias {
        let Some(puerto) = valor.get("puerto").filter(|p| json_py::verdadero(Some(p))) else {
            continue;
        };
        // Un puerto que no es un entero válido: `urllib` lo trataría a su manera.
        let puerto = puerto
            .as_u64()
            .and_then(|p| u16::try_from(p).ok())
            .ok_or(Fallo::Original)?;
        lista.push((nombre, puerto));
    }
    Ok(lista)
}

/// `peticiones_en_curso()`.
fn peticiones(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let medidas = representativas(
        &rutas.estado("medidas.jsonl"),
        super::medidas::Modo::Estricto,
    )?;
    let uso = uso_real(&rutas.estado("peticiones.jsonl"), super::medidas::ahora())?;
    let (mut lista, mut esperas) = (Vec::new(), Vec::new());
    for (_, puerto) in gestores(rutas)? {
        let (peticiones, suyas) = actividad(puerto)?;
        for peticion in peticiones {
            lista.push(Value::Object(estimar(peticion, &medidas, &uso)?));
        }
        esperas.extend(suyas);
    }
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), json!(1));
    respuesta.insert("error".to_owned(), Value::Null);
    respuesta.insert("peticiones".to_owned(), Value::Array(lista));
    respuesta.insert("esperas".to_owned(), Value::Array(esperas));
    Ok(respuesta)
}

/// Las peticiones de un gestor y sus esperas.
type Actividad = (Vec<Map<String, Value>>, Vec<Value>);

/// `(get(".../actividad") or {}).get("peticiones") or []`: las peticiones en curso de un gestor y,
/// igual, sus `esperas`, las que aún no han llegado al motor.
fn actividad(puerto: u16) -> Result<Actividad, Fallo> {
    let Some(cuerpo) = pedir(puerto, &Peticion::get("/actividad", PLAZO_ACTIVIDAD)) else {
        return Ok((Vec::new(), Vec::new()));
    };
    let mut datos = match json_de_bytes(&cuerpo)?.unwrap_or(Value::Null) {
        Value::Object(mapa) => mapa,
        valor if !json_py::verdadero(Some(&valor)) => Map::new(),
        _ => return Err(Fallo::Original),
    };
    let mut lista = |nombre: &str| match datos.remove(nombre).unwrap_or(Value::Null) {
        Value::Array(lista) => Ok(lista),
        valor if !json_py::verdadero(Some(&valor)) => Ok(Vec::new()),
        _ => Err(Fallo::Original),
    };
    let peticiones = lista("peticiones")?
        .into_iter()
        .map(|p| match p {
            Value::Object(p) => Ok(p),
            _ => Err(Fallo::Original),
        })
        .collect::<Result<_, _>>()?;
    Ok((peticiones, lista("esperas")?))
}

/// `json.loads(bytes)`: `Some` si lo lee, `None` si el original tampoco. Las codificaciones que
/// el original detecta aparte (BOM, UTF-16 y UTF-32) y los sustitutos sueltos derivan.
fn json_de_bytes(bytes: &[u8]) -> Result<Option<Value>, Fallo> {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF])
        || bytes.starts_with(&[0xFF, 0xFE])
        || bytes.starts_with(&[0xFE, 0xFF])
        || bytes.iter().take(4).any(|b| *b == 0)
    {
        return Err(Fallo::Original);
    }
    match std::str::from_utf8(bytes) {
        Ok(texto) => py::cargar_json(texto),
        // `surrogatepass` acepta los sustitutos codificados (0xED 0xA0…); lo demás no se lee.
        Err(_) if bytes.contains(&0xED) => Err(Fallo::Original),
        Err(_) => Ok(None),
    }
}

/// Añade a una petición los tokens estimados y, en el prefill, su progreso estimado.
fn estimar(
    mut p: Map<String, Value>,
    medidas: &Map<String, Value>,
    uso: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let bytes = match p.get("bytes_peticion") {
        None => 0.0,
        Some(valor) => numero(valor)?.ok_or(Fallo::Original)?,
    };
    let estimados = redondear(bytes / BYTES_POR_TOKEN)?;
    p.insert("prompt_tokens_estimados".to_owned(), json!(estimados));
    if p.get("fase").and_then(Value::as_str) != Some("prefill") {
        return Ok(p);
    }
    let modelo = clave(p.get("modelo"))?;
    let motor = clave(p.get("motor"))?;
    let de = |mapa: &Map<String, Value>| -> Option<Map<String, Value>> {
        let por_motor = mapa.get(modelo.as_deref()?)?.as_object()?;
        por_motor.get(motor.as_deref()?)?.as_object().cloned()
    };
    let medida = de(medidas).unwrap_or_default();
    let velocidades = velocidades(&medida)?;
    let real = de(uso).unwrap_or_default();
    match minimo(&velocidades)? {
        Some((vel, valor_vel)) if estimados != 0 => {
            let transcurrido = p.get("transcurrido_s").ok_or(Fallo::Original)?;
            let pct = porcentaje(transcurrido, vel, valor_vel, estimados)?;
            p.insert("prefill_pct_estimado".to_owned(), json!(pct.min(99)));
            p.insert("prefill_fuente".to_owned(), json!(FUENTE_BARRIDO));
        }
        _ => {
            if let Some(p50) = real
                .get("prefill_p50_s")
                .filter(|v| json_py::verdadero(Some(v)))
            {
                p.insert("prefill_p50_s_uso_real".to_owned(), p50.clone());
            }
        }
    }
    Ok(p)
}

/// Una clave de búsqueda en un `dict` de Python: solo un texto puede coincidir con las de las
/// medidas; una lista o un objeto no se pueden usar como clave y el original lanza.
fn clave(valor: Option<&Value>) -> Result<Option<String>, Fallo> {
    match valor {
        Some(Value::String(texto)) => Ok(Some(texto.clone())),
        Some(Value::Array(_) | Value::Object(_)) => Err(Fallo::Original),
        _ => Ok(None),
    }
}

/// Las velocidades de prefill en frío verdaderas del resumen del barrido, en su orden.
fn velocidades(medida: &Map<String, Value>) -> Result<Vec<Value>, Fallo> {
    let resumen = medida
        .get("prefill")
        .filter(|v| json_py::verdadero(Some(v)))
        .map(|prefill| match prefill {
            Value::Object(prefill) => Ok(prefill.get("resumen").cloned()),
            _ => Err(Fallo::Original),
        })
        .transpose()?
        .flatten();
    let resumen = match resumen {
        Some(Value::Object(resumen)) => resumen,
        Some(valor) if json_py::verdadero(Some(&valor)) => return Err(Fallo::Original),
        _ => return Ok(Vec::new()),
    };
    let mut lista = Vec::new();
    for v in resumen.values() {
        let Value::Object(v) = v else {
            return Err(Fallo::Original);
        };
        if let Some(velocidad) = v
            .get("prefill_frio_tok_s")
            .filter(|x| json_py::verdadero(Some(x)))
        {
            lista.push(velocidad.clone());
        }
    }
    Ok(lista)
}

/// `min(velocidades)`: el primero de los menores, con su valor numérico. Algo que no es un número
/// no se compara igual en Rust.
fn minimo(velocidades: &[Value]) -> Result<Option<(f64, &Value)>, Fallo> {
    let mut menor: Option<(f64, &Value)> = None;
    for valor in velocidades {
        let n = numero(valor)?.ok_or(Fallo::Original)?;
        if menor.is_none_or(|(m, _)| n < m) {
            menor = Some((n, valor));
        }
    }
    Ok(menor)
}

/// `round(100 * transcurrido * vel / estimados)`, con la aritmética de Python: entera mientras los
/// dos factores lo son y en coma flotante desde el primero que no.
fn porcentaje(
    transcurrido: &Value,
    vel: f64,
    valor_vel: &Value,
    estimados: i64,
) -> Result<i64, Fallo> {
    let t = numero(transcurrido)?.ok_or(Fallo::Original)?;
    let entero = |v: &Value| v.is_boolean() || v.is_i64() || v.is_u64();
    let producto = 100.0 * t * vel;
    // Con enteros, Python multiplica exacto y divide con un solo redondeo: el `f64` da lo mismo
    // mientras el producto quepa exacto.
    if entero(transcurrido) && entero(valor_vel) && producto.abs() > ENTERO_EXACTO {
        return Err(Fallo::Original);
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_precision_loss,
        reason = "estimados < 2^53"
    )]
    let cociente = producto / estimados as f64;
    redondear(cociente)
}

/// `round(x)` de Python sobre un flotante: al par en los empates, como entero.
fn redondear(x: f64) -> Result<i64, Fallo> {
    let r = x.round_ties_even();
    if r.abs() >= ENTERO_EXACTO {
        return Err(Fallo::Original);
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        reason = "|r| < 2^53"
    )]
    Ok(r as i64)
}

/// `abortar_peticion(instancia, pid)`. `None` si deriva, siempre antes del `POST`.
fn abortar(rutas: &RutasBrida, instancia: &str, id: &str) -> Option<Map<String, Value>> {
    let puerto = gestores(rutas)
        .ok()?
        .into_iter()
        .find_map(|(nombre, puerto)| (nombre == instancia).then_some(puerto));
    // `re.fullmatch(r"[0-9a-f]{12}", pid)`.
    let id_valido = id.len() == 12 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    let (Some(puerto), true) = (puerto, id_valido) else {
        return Some(sobre(
            json!({"codigo": "orden", "mensaje": "instancia o id no válidos"}),
        ));
    };
    let cuerpo = json_py::volcar(&json!({"id": id}));
    Some(match post(puerto, "/abortar", cuerpo.as_bytes()) {
        Ok((200..=299, _, respuesta)) => fusionar(&respuesta),
        Ok((404, _, _)) => {
            sobre(json!({"codigo": "no-encontrada", "mensaje": "esa petición ya no está en curso"}))
        }
        Ok((codigo, razon, _)) => {
            sobre(json!({"codigo": "gestor", "mensaje": format!("HTTP Error {codigo}: {razon}")}))
        }
        Err(error) => no_responde(&error),
    })
}

/// `{"version_contrato": 1, "error": error}`.
fn sobre(error: Value) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert("error".to_owned(), error);
    m
}

fn no_responde(error: &str) -> Map<String, Value> {
    sobre(json!({"codigo": "gestor", "mensaje": format!("el gestor no responde ({error})")}))
}

/// `{"version_contrato": 1, "error": None, **json.load(r)}`: las claves del gestor sustituyen las
/// del sobre en su sitio. Lo que no es un objeto lanza dentro del `try` y es su mensaje.
fn fusionar(cuerpo: &[u8]) -> Map<String, Value> {
    match leer_respuesta(cuerpo) {
        Ok(Value::Object(datos)) => {
            let mut m = sobre(Value::Null);
            m.extend(datos);
            m
        }
        Ok(otro) => no_responde(&format!("'{}' object is not a mapping", tipo_py(&otro))),
        Err(mensaje) => no_responde(&mensaje),
    }
}

fn tipo_py(valor: &Value) -> &'static str {
    match valor {
        Value::Null => "NoneType",
        Value::Bool(_) => "bool",
        Value::Number(n) if n.is_f64() => "float",
        Value::Number(_) => "int",
        Value::String(_) => "str",
        Value::Array(_) => "list",
        Value::Object(_) => "dict",
    }
}

/// `json.load(r)` sobre la respuesta del gestor, o el texto de su excepción. Fuera de los errores
/// que se reproducen (sin valor al principio y datos de más), el mensaje es aproximado.
fn leer_respuesta(cuerpo: &[u8]) -> Result<Value, String> {
    // `json.loads(bytes)` quita la marca de UTF-8 antes de leer.
    let cuerpo = cuerpo.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(cuerpo);
    let Ok(texto) = std::str::from_utf8(cuerpo) else {
        return Err("respuesta que no es UTF-8".to_owned());
    };
    let espacio = |c: char| matches!(c, ' ' | '\t' | '\n' | '\r');
    let inicio = texto.len() - texto.trim_start_matches(espacio).len();
    let mut valores = serde_json::Deserializer::from_str(texto).into_iter::<Value>();
    match valores.next() {
        Some(Ok(valor)) => {
            let fin = valores.byte_offset();
            let resto = texto[fin..].trim_start_matches(espacio);
            if resto.is_empty() {
                Ok(valor)
            } else {
                Err(error_json("Extra data", texto, texto.len() - resto.len()))
            }
        }
        None => Err(error_json("Expecting value", texto, inicio)),
        Some(Err(_)) if !texto[inicio..].starts_with(empieza_valor) => {
            Err(error_json("Expecting value", texto, inicio))
        }
        Some(Err(error)) => Err(format!("respuesta JSON no válida: {error}")),
    }
}

/// Si un carácter puede empezar un valor para el escáner de `json`.
fn empieza_valor(c: char) -> bool {
    matches!(
        c,
        '{' | '[' | '"' | '-' | 't' | 'f' | 'n' | 'N' | 'I' | '0'..='9'
    )
}

/// El texto de `json.JSONDecodeError(mensaje, texto, posición)`, con la posición en caracteres.
fn error_json(mensaje: &str, texto: &str, byte: usize) -> String {
    let antes = &texto[..byte];
    let pos = antes.chars().count();
    let linea = antes.matches('\n').count() + 1;
    let columna = antes
        .rfind('\n')
        .map_or(pos + 1, |n| antes[n + 1..].chars().count() + 1);
    format!("{mensaje}: line {linea} column {columna} (char {pos})")
}

/// Un `POST` como el de `urlopen`: `(código, razón, cuerpo)` de la respuesta, o el texto de la
/// excepción que lanzaría. El cuerpo solo se lee en las 2xx: en las demás `urllib` no lo mira.
fn post(puerto: u16, ruta: &str, cuerpo: &[u8]) -> Result<(u16, String, Vec<u8>), String> {
    let direccion = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
    let urlopen = |e: &std::io::Error| format!("<urlopen error {}>", error_py(e));
    let mut conexion =
        TcpStream::connect_timeout(&direccion, PLAZO_ABORTAR).map_err(|e| urlopen(&e))?;
    let _ = conexion.set_read_timeout(Some(PLAZO_ABORTAR));
    let _ = conexion.set_write_timeout(Some(PLAZO_ABORTAR));
    let cabecera = format!(
        "POST {ruta} HTTP/1.1\r\nAccept-Encoding: identity\r\nContent-Type: application/json\r\n\
         Content-Length: {}\r\nHost: 127.0.0.1:{puerto}\r\nConnection: close\r\n\r\n",
        cuerpo.len()
    );
    conexion
        .write_all(cabecera.as_bytes())
        .and_then(|()| conexion.write_all(cuerpo))
        .map_err(|e| urlopen(&e))?;
    let mut lector = BufReader::new(conexion);
    let mut estado = String::new();
    match lector.read_line(&mut estado) {
        Ok(0) => return Err("Remote end closed connection without response".to_owned()),
        Ok(_) => {}
        Err(e) => return Err(error_py(&e)),
    }
    // `http.client`: versión, código y razón separados por espacios; una línea sin `HTTP/` es
    // `BadStatusLine`, cuyo texto es la propia línea.
    let mut partes = estado
        .trim_end_matches(['\r', '\n'])
        .splitn(2, char::is_whitespace);
    let version = partes.next().unwrap_or_default();
    let mut resto = partes
        .next()
        .unwrap_or_default()
        .trim_start()
        .splitn(2, char::is_whitespace);
    let codigo = resto.next().and_then(|c| c.parse::<u16>().ok());
    let (true, Some(codigo)) = (version.starts_with("HTTP/"), codigo) else {
        return Err(estado.clone());
    };
    let razon = resto.next().unwrap_or_default().trim().to_owned();
    let mut largo = None;
    let mut troceado = false;
    loop {
        let mut linea = String::new();
        lector.read_line(&mut linea).map_err(|e| error_py(&e))?;
        let linea = linea.trim_end_matches(['\r', '\n']);
        if linea.is_empty() {
            break;
        }
        if let Some((nombre, valor)) = linea.split_once(':') {
            let valor = valor.trim();
            if nombre.eq_ignore_ascii_case("content-length") {
                largo = valor.parse::<usize>().ok();
            } else if nombre.eq_ignore_ascii_case("transfer-encoding") {
                troceado = valor.eq_ignore_ascii_case("chunked");
            }
        }
    }
    if !(200..300).contains(&codigo) {
        return Ok((codigo, razon, Vec::new()));
    }
    let mut respuesta = Vec::new();
    if troceado {
        leer_troceado(&mut lector, &mut respuesta)?;
    } else if let Some(largo) = largo {
        let leidos = lector
            .by_ref()
            .take(u64::try_from(largo).unwrap_or(u64::MAX))
            .read_to_end(&mut respuesta)
            .map_err(|e| error_py(&e))?;
        if leidos < largo {
            return Err(format!(
                "IncompleteRead({leidos} bytes read, {} more expected)",
                largo - leidos
            ));
        }
    } else {
        lector
            .read_to_end(&mut respuesta)
            .map_err(|e| error_py(&e))?;
    }
    Ok((codigo, razon, respuesta))
}

/// El cuerpo con `Transfer-Encoding: chunked`.
fn leer_troceado(lector: &mut BufReader<TcpStream>, salida: &mut Vec<u8>) -> Result<(), String> {
    loop {
        let mut linea = String::new();
        lector.read_line(&mut linea).map_err(|e| error_py(&e))?;
        let tamano = linea.split(';').next().unwrap_or_default().trim();
        let tamano = usize::from_str_radix(tamano, 16)
            .map_err(|_| "IncompleteRead(0 bytes read)".to_owned())?;
        if tamano == 0 {
            return Ok(());
        }
        let mut trozo = vec![0; tamano + 2];
        lector.read_exact(&mut trozo).map_err(|e| error_py(&e))?;
        trozo.truncate(tamano);
        salida.extend(trozo);
    }
}

/// `str(OSError)` de Python: `[Errno N] texto`, o `timed out` si venció el plazo.
fn error_py(error: &std::io::Error) -> String {
    if matches!(
        error.kind(),
        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
    ) {
        return "timed out".to_owned();
    }
    match error.raw_os_error() {
        Some(n) => {
            let texto = error.to_string();
            let texto = texto
                .strip_suffix(&format!(" (os error {n})"))
                .unwrap_or(&texto);
            format!("[Errno {n}] {texto}")
        }
        None => error.to_string(),
    }
}
