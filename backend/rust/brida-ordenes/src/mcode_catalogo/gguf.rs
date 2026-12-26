//! `kv_por_token_de` y `_cabecera_gguf`: la caché KV por token de un modelo, de la tabla medida, de
//! la cabecera de su GGUF o por defecto.
//!
//! La cuenta de la cabecera se hace con la aritmética de Python sobre los valores tal como llegan
//! (enteros, reales, booleanos o textos): una excepción del original (un tipo que no se suma, una
//! división por cero, un `round` de un infinito) da el valor por defecto, igual que su `except`. Lo
//! que Rust no puede reproducir sin reimplementar Python (listas de listas, enteros que no caben o
//! que pierden precisión al pasar a real) declina la orden.
//!
//! La cabecera es una entrada no confiable y puede traer listas enormes (los tokens, o un array de
//! 20 GB hecho a propósito). La cuenta solo usa `general.architecture` y siete claves por su
//! sufijo, así que solo esas se guardan; las demás se saltan sin guardar nada (con `seek` si sus
//! elementos son de tamaño fijo). De una lista solo se guarda su mayor, que es lo que toma
//! `_escalar`, calculado al leerla. Lo que se guarda (claves y textos) tiene un tope de
//! [`PRESUPUESTO`] por cabecera; por encima, declina.

use std::cmp::Ordering;
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufReader, Read, Seek};

/// `KV_KIB_POR_TOKEN`: medido en este Mac, manda sobre la cabecera. En orden.
const TABLA: [(&str, i64); 5] = [
    ("lfm2.5", 12),
    ("ornith", 17),
    ("qwen3.6", 20),
    ("bonsai", 21),
    ("mimo-v2.6", 17),
];
/// `KV_KIB_POR_DEFECTO`.
const POR_DEFECTO: i64 = 32;
/// Bytes de claves y textos que se guardan (o se leen para compararlos) por cabecera.
const PRESUPUESTO: u64 = 16 << 20;
/// Lo que cuesta guardar una clave además de su texto.
const COSTE_ENTRADA: u64 = 64;
/// Los sufijos de las claves que usa la cuenta (`{arquitectura}.{sufijo}`).
const SUFIJOS: [&str; 7] = [
    ".block_count",
    ".attention.head_count",
    ".attention.head_count_kv",
    ".attention.key_length",
    ".embedding_length",
    ".attention.value_length",
    ".full_attention_interval",
];
/// Hasta aquí un entero pasa a real sin perder nada (2^53).
const ENTERO_EXACTO: i128 = 1 << 53;
/// Un `range(capas)` más largo lo recorre el original (tardaría lo mismo en los dos lados).
const CAPAS_MAXIMAS: i128 = 10_000_000;

/// Un valor de la cabecera, con los tipos de Python que importan.
#[derive(Clone, Debug)]
enum V {
    Ent(i128),
    Real(f64),
    Bool(bool),
    Texto(String),
    Lista(Resumen),
}

/// Lo que `_escalar` toma de una lista: vacía (el defecto), su mayor o el error de `max`.
#[derive(Clone, Debug)]
enum Resumen {
    Vacia,
    Mayor(Box<V>),
    Fallo(Fallo),
}

/// Por qué no sale la cuenta: el original la cuenta por defecto (`Python`) o Rust no la
/// reproduce y declina (`Declina`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Fallo {
    Python,
    Declina,
}

type R<T> = Result<T, Fallo>;

/// `kv_por_token_de(ident, pesos)`: `(KiB por token, fuente)`, o `None` para declinar.
pub(super) fn kv_por_token_de(ident: &str, pesos: Option<&str>) -> Option<(i64, &'static str)> {
    if let Some((_, valor)) = TABLA.iter().find(|(clave, _)| ident.contains(clave)) {
        return Some((*valor, "tabla"));
    }
    let Some(pesos) = pesos.filter(|p| std::path::Path::new(p).is_file()) else {
        return Some((POR_DEFECTO, "defecto"));
    };
    match cabecera(pesos).and_then(|meta| cuenta(&meta)) {
        Ok(Some(kib)) => Some((kib, "cabecera")),
        Ok(None) | Err(Fallo::Python) => Some((POR_DEFECTO, "defecto")),
        Err(Fallo::Declina) => None,
    }
}

/// `_cabecera_gguf(ruta)`: los metadatos; vacíos si no empieza por `GGUF`.
fn cabecera(ruta: &str) -> R<HashMap<String, V>> {
    let archivo = File::open(ruta).map_err(|_| Fallo::Python)?;
    let total = archivo.metadata().map_err(|_| Fallo::Python)?.len();
    let mut fh = BufReader::new(archivo);
    let mut meta = HashMap::new();
    if leer_hasta(&mut fh, 4)? != b"GGUF" {
        return Ok(meta);
    }
    let cabeza = exacto(&mut fh, 20)?;
    let n_kv = u64::from_le_bytes(trozo(&cabeza[12..20]));
    let mut lector = Lector {
        fh,
        total,
        presupuesto: PRESUPUESTO,
    };
    for _ in 0..n_kv {
        let clave = lector.cadena()?;
        let tipo = u32::from_le_bytes(trozo(&exacto(&mut lector.fh, 4)?));
        let usada = clave == "general.architecture" || SUFIJOS.iter().any(|s| clave.ends_with(s));
        if usada {
            let coste = u64::try_from(clave.len()).unwrap_or(u64::MAX) + COSTE_ENTRADA;
            lector.gastar(coste)?;
            let v = lector.valor(tipo)?;
            meta.insert(clave, v);
        } else {
            lector.saltar(tipo)?;
        }
    }
    Ok(meta)
}

/// `fh.read(n)`: hasta `n` bytes (menos al final del archivo).
fn leer_hasta(fh: &mut impl Read, n: u64) -> R<Vec<u8>> {
    let mut datos = Vec::new();
    fh.take(n)
        .read_to_end(&mut datos)
        .map_err(|_| Fallo::Python)?;
    Ok(datos)
}

/// `struct.unpack` sobre `fh.read(n)`: exige los `n` bytes (`struct.error` si faltan).
fn exacto(fh: &mut impl Read, n: u64) -> R<Vec<u8>> {
    let datos = leer_hasta(fh, n)?;
    if u64::try_from(datos.len()).ok() == Some(n) {
        Ok(datos)
    } else {
        Err(Fallo::Python)
    }
}

/// Los `N` primeros bytes de un trozo ya leído entero.
fn trozo<const N: usize>(datos: &[u8]) -> [u8; N] {
    let mut salida = [0; N];
    salida.copy_from_slice(&datos[..N]);
    salida
}

/// Lo que ocupa en el archivo un valor de tipo `tipo` si es de tamaño fijo.
fn tamano_fijo(tipo: u32) -> Option<u64> {
    match tipo {
        0 | 1 | 7 => Some(1),
        2 | 3 => Some(2),
        4..=6 => Some(4),
        10..=12 => Some(8),
        _ => None,
    }
}

/// Lo mínimo que ocupa en el archivo un valor de tipo `tipo` (1 si es desconocido: el original
/// falla en el primero).
fn tamano_minimo(tipo: u32) -> u64 {
    match tipo {
        8 => 8,
        9 => 12,
        _ => tamano_fijo(tipo).unwrap_or(1),
    }
}

/// La lectura de la cabecera, con el tamaño del archivo y lo que queda del presupuesto.
struct Lector<F> {
    fh: F,
    total: u64,
    presupuesto: u64,
}

impl<F: Read + Seek> Lector<F> {
    /// Descuenta `n` bytes del presupuesto; sin bastante, declina.
    fn gastar(&mut self, n: u64) -> R<()> {
        self.presupuesto = self.presupuesto.checked_sub(n).ok_or(Fallo::Declina)?;
        Ok(())
    }

    /// Lo que queda del archivo desde la posición actual.
    fn restante(&mut self) -> R<u64> {
        let posicion = self.fh.stream_position().map_err(|_| Fallo::Python)?;
        Ok(self.total.saturating_sub(posicion))
    }

    /// `cadena(fh)`: longitud de 8 bytes y el texto, con los bytes no válidos sustituidos. Se lee
    /// entera en memoria, así que no puede pasar del presupuesto que queda (sin descontarlo: quien
    /// la guarda lo descuenta).
    fn cadena(&mut self) -> R<String> {
        let n = u64::from_le_bytes(trozo(&exacto(&mut self.fh, 8)?));
        if n > self.presupuesto {
            return Err(Fallo::Declina);
        }
        Ok(String::from_utf8_lossy(&leer_hasta(&mut self.fh, n)?).into_owned())
    }

    /// Avanza `n` bytes sin leerlos. Pasar del final es lo mismo que el `fh.read` corto del
    /// original: la lectura siguiente ya no encuentra nada.
    fn avanzar(&mut self, n: u64) -> R<()> {
        let n = i64::try_from(n).map_err(|_| Fallo::Python)?;
        self.fh
            .seek(std::io::SeekFrom::Current(n))
            .map_err(|_| Fallo::Python)?;
        Ok(())
    }

    /// Lee un valor que la cuenta no usa sin guardar nada.
    fn saltar(&mut self, tipo: u32) -> R<()> {
        if let Some(tamano) = tamano_fijo(tipo) {
            // `struct.unpack` exige los bytes enteros.
            if self.restante()? < tamano {
                return Err(Fallo::Python);
            }
            return self.avanzar(tamano);
        }
        match tipo {
            8 => {
                let n = u64::from_le_bytes(trozo(&exacto(&mut self.fh, 8)?));
                self.avanzar(n)
            }
            9 => {
                let (tipo_elemento, n) = self.cabeza_de_lista()?;
                if let Some(tamano) = tamano_fijo(tipo_elemento) {
                    return self.avanzar(n.saturating_mul(tamano));
                }
                for _ in 0..n {
                    self.saltar(tipo_elemento)?;
                }
                Ok(())
            }
            _ => Err(Fallo::Python),
        }
    }

    /// El tipo de elemento y la longitud de una lista, después de las defensas: una lista de listas
    /// declina sin recursión (un GGUF de verdad no las anida, la cuenta no las usa y un anidamiento
    /// hecho a propósito agotaría la pila, como el `RecursionError` del original), y una lista que
    /// no cabe en lo que queda del archivo acaba en el `struct.error` del original al llegar al
    /// final, así que se corta antes.
    fn cabeza_de_lista(&mut self) -> R<(u32, u64)> {
        let cabeza = exacto(&mut self.fh, 12)?;
        let tipo_elemento = u32::from_le_bytes(trozo(&cabeza[..4]));
        let n = u64::from_le_bytes(trozo(&cabeza[4..12]));
        if tipo_elemento == 9 {
            return Err(Fallo::Declina);
        }
        if n.saturating_mul(tamano_minimo(tipo_elemento)) > self.restante()? {
            return Err(Fallo::Python);
        }
        Ok((tipo_elemento, n))
    }

    /// Una lista de una clave que se usa se recorre elemento a elemento para su mayor: más larga
    /// que [`CAPAS_MAXIMAS`] no es una lista por capa y la resuelve el original.
    fn cabeza_de_lista_usada(&mut self) -> R<(u32, u64)> {
        let (tipo_elemento, n) = self.cabeza_de_lista()?;
        if i128::from(n) > CAPAS_MAXIMAS {
            return Err(Fallo::Declina);
        }
        Ok((tipo_elemento, n))
    }

    /// `valor(fh, t)` con los tipos de la especificación GGUF, para una clave que se guarda.
    fn valor(&mut self, tipo: u32) -> R<V> {
        if tipo == 9 {
            let (tipo_elemento, n) = self.cabeza_de_lista_usada()?;
            // `max(v)` sobre la marcha: `if elemento > mayor`, como CPython. El primer error de la
            // comparación es el de `max`, aunque la lista se sigue leyendo (si se acaba antes, el
            // error del original es el de la lectura).
            let mut resumen = Resumen::Vacia;
            for _ in 0..n {
                let elemento = self.escalar(tipo_elemento)?;
                resumen = match resumen {
                    Resumen::Vacia => Resumen::Mayor(Box::new(elemento)),
                    Resumen::Mayor(mejor) => match mayor(&elemento, &mejor) {
                        Ok(true) => Resumen::Mayor(Box::new(elemento)),
                        Ok(false) => Resumen::Mayor(mejor),
                        Err(fallo) => Resumen::Fallo(fallo),
                    },
                    Resumen::Fallo(fallo) => Resumen::Fallo(fallo),
                };
            }
            if let Resumen::Mayor(mejor) = &resumen
                && let V::Texto(texto) = mejor.as_ref()
            {
                self.gastar(u64::try_from(texto.len()).unwrap_or(u64::MAX))?;
            }
            return Ok(V::Lista(resumen));
        }
        let v = self.escalar(tipo)?;
        if let V::Texto(texto) = &v {
            self.gastar(u64::try_from(texto.len()).unwrap_or(u64::MAX))?;
        }
        Ok(v)
    }

    /// Un valor que no es una lista.
    fn escalar(&mut self, tipo: u32) -> R<V> {
        let ent = |b: Vec<u8>, con_signo: bool| -> V {
            let mut ampliado = [0u8; 16];
            ampliado[..b.len()].copy_from_slice(&b);
            if con_signo && b.last().is_some_and(|ultimo| ultimo & 0x80 != 0) {
                ampliado[b.len()..].fill(0xff);
            }
            V::Ent(i128::from_le_bytes(ampliado))
        };
        let fh = &mut self.fh;
        Ok(match tipo {
            0 => ent(exacto(fh, 1)?, false),
            1 => ent(exacto(fh, 1)?, true),
            2 => ent(exacto(fh, 2)?, false),
            3 => ent(exacto(fh, 2)?, true),
            4 => ent(exacto(fh, 4)?, false),
            5 => ent(exacto(fh, 4)?, true),
            6 => V::Real(f64::from(f32::from_le_bytes(trozo(&exacto(fh, 4)?)))),
            7 => V::Bool(exacto(fh, 1)?[0] != 0),
            10 => ent(exacto(fh, 8)?, false),
            11 => ent(exacto(fh, 8)?, true),
            12 => V::Real(f64::from_le_bytes(trozo(&exacto(fh, 8)?))),
            8 => V::Texto(self.cadena()?),
            _ => return Err(Fallo::Python),
        })
    }
}

/// La cuenta de `kv_por_token_de` sobre la cabecera: `None` si sale «defecto» sin excepción.
fn cuenta(meta: &HashMap<String, V>) -> R<Option<i64>> {
    let prefijo = match meta.get("general.architecture") {
        None => String::new(),
        Some(V::Texto(arq)) => arq.clone(),
        Some(_) => return Err(Fallo::Declina),
    };
    let campo = |nombre: &str| meta.get(&format!("{prefijo}.{nombre}"));
    let capas = escalar(campo("block_count"), Some(V::Ent(0)))?;
    let heads = escalar(campo("attention.head_count"), Some(V::Ent(1)))?;
    let kv_heads = escalar(campo("attention.head_count_kv"), heads.clone())?;
    let klen = match escalar(campo("attention.key_length"), None)? {
        Some(k) if verdadero(&k) => Some(k),
        _ => {
            let embedding = escalar(campo("embedding_length"), Some(V::Ent(0)))?;
            let divisor = maximo_con_uno(heads.as_ref())?;
            Some(division_entera(embedding.as_ref(), &divisor)?)
        }
    };
    let vlen = escalar(campo("attention.value_length"), klen.clone())?;
    let intervalo = escalar(campo("full_attention_interval"), None)?;
    let con_kv = match intervalo {
        Some(iv) if verdadero(&iv) && mayor(&iv, &V::Ent(1))? => {
            Some(V::Ent(capas_con_kv(capas.as_ref(), &iv)?))
        }
        _ => capas,
    };
    let falso = |v: Option<&V>| v.is_none_or(|v| !verdadero(v));
    if falso(con_kv.as_ref()) || falso(kv_heads.as_ref()) || falso(klen.as_ref()) {
        return Ok(None);
    }
    let kib = kib(
        con_kv.as_ref(),
        kv_heads.as_ref(),
        klen.as_ref(),
        vlen.as_ref(),
    )?;
    redondear(kib).map(Some)
}

/// `_escalar(v, defecto)`: de una lista, el mayor; si falta, el defecto.
fn escalar(v: Option<&V>, defecto: Option<V>) -> R<Option<V>> {
    match v {
        None | Some(V::Lista(Resumen::Vacia)) => Ok(defecto),
        Some(V::Lista(Resumen::Mayor(mejor))) => Ok(Some(mejor.as_ref().clone())),
        Some(V::Lista(Resumen::Fallo(fallo))) => Err(*fallo),
        Some(otro) => Ok(Some(otro.clone())),
    }
}

/// `bool(v)`.
fn verdadero(v: &V) -> bool {
    match v {
        V::Ent(n) => *n != 0,
        V::Real(r) => *r != 0.0,
        V::Bool(b) => *b,
        V::Texto(t) => !t.is_empty(),
        V::Lista(resumen) => !matches!(resumen, Resumen::Vacia),
    }
}

/// Un número de Python: entero (los booleanos lo son) o real.
#[derive(Clone, Copy)]
enum Num {
    Ent(i128),
    Real(f64),
}

/// El número de `v`, o el `TypeError` de operar con un texto.
fn num(v: &V) -> R<Num> {
    match v {
        V::Ent(n) => Ok(Num::Ent(*n)),
        V::Bool(b) => Ok(Num::Ent(i128::from(*b))),
        V::Real(r) => Ok(Num::Real(*r)),
        V::Texto(_) => Err(Fallo::Python),
        V::Lista(_) => Err(Fallo::Declina),
    }
}

/// Un entero como real, si pasa sin perder nada.
fn real_de(n: i128) -> R<f64> {
    if n.abs() <= ENTERO_EXACTO {
        #[expect(
            clippy::as_conversions,
            clippy::cast_precision_loss,
            reason = "acotado a 2^53, donde la conversión es exacta"
        )]
        Ok(n as f64)
    } else {
        Err(Fallo::Declina)
    }
}

/// `a > b` de Python entre números (o entre textos); un texto con un número es `TypeError`.
fn mayor(a: &V, b: &V) -> R<bool> {
    if let (V::Texto(x), V::Texto(y)) = (a, b) {
        return Ok(x > y);
    }
    Ok(match (num(a)?, num(b)?) {
        (Num::Ent(x), Num::Ent(y)) => x > y,
        (x, y) => comparar(x, y)? == Some(Ordering::Greater),
    })
}

/// La comparación entre dos números con alguno real (`None` con un NaN).
fn comparar(a: Num, b: Num) -> R<Option<Ordering>> {
    let real = |n: Num| match n {
        Num::Ent(e) => real_de(e),
        Num::Real(r) => Ok(r),
    };
    Ok(real(a)?.partial_cmp(&real(b)?))
}

/// `max(heads, 1)`: `heads` salvo que 1 sea mayor.
fn maximo_con_uno(heads: Option<&V>) -> R<V> {
    let Some(heads) = heads else {
        return Err(Fallo::Declina);
    };
    if mayor(&V::Ent(1), heads)? {
        Ok(V::Ent(1))
    } else {
        Ok(heads.clone())
    }
}

/// `a // b` de Python.
fn division_entera(a: Option<&V>, b: &V) -> R<V> {
    let Some(a) = a else {
        return Err(Fallo::Declina);
    };
    match (num(a)?, num(b)?) {
        (Num::Ent(_), Num::Ent(0)) => Err(Fallo::Python),
        (Num::Ent(x), Num::Ent(y)) => Ok(V::Ent(
            x.div_euclid(y) - i128::from(y < 0 && x.rem_euclid(y) != 0),
        )),
        (x, y) => {
            let (x, y) = (como_real(x)?, como_real(y)?);
            if y == 0.0 {
                return Err(Fallo::Python);
            }
            Ok(V::Real(division_entera_real(x, y)))
        }
    }
}

fn como_real(n: Num) -> R<f64> {
    match n {
        Num::Ent(e) => real_de(e),
        Num::Real(r) => Ok(r),
    }
}

/// `float_floor_div` de `CPython` (`divmod` de reales).
fn division_entera_real(x: f64, y: f64) -> f64 {
    let resto = x % y;
    let mut div = (x - resto) / y;
    if resto != 0.0 && ((y < 0.0) != (resto < 0.0)) {
        div -= 1.0;
    }
    if div == 0.0 {
        return 0.0_f64.copysign(x / y);
    }
    let suelo = div.floor();
    if div - suelo > 0.5 {
        suelo + 1.0
    } else {
        suelo
    }
}

/// `sum(1 for i in range(capas) if (i + 1) % intervalo == 0)`.
fn capas_con_kv(capas: Option<&V>, intervalo: &V) -> R<i128> {
    let capas = match capas {
        Some(V::Ent(n)) => *n,
        Some(V::Bool(b)) => i128::from(*b),
        Some(V::Lista(_)) | None => return Err(Fallo::Declina),
        Some(_) => return Err(Fallo::Python),
    };
    if capas > CAPAS_MAXIMAS {
        return Err(Fallo::Declina);
    }
    let iv = num(intervalo)?;
    let mut total = 0;
    for i in 0..capas.max(0) {
        let cero = match iv {
            Num::Ent(d) => (i + 1) % d == 0,
            Num::Real(d) => modulo_real(real_de(i + 1)?, d) == 0.0,
        };
        total += i128::from(cero);
    }
    Ok(total)
}

/// `a % b` de Python con reales: el signo del divisor.
fn modulo_real(a: f64, b: f64) -> f64 {
    let resto = a % b;
    if resto != 0.0 && ((resto < 0.0) != (b < 0.0)) {
        resto + b
    } else {
        resto
    }
}

/// `2 * con_kv * kv_heads * ((klen + vlen) / 2) * 2 / 1024`, de izquierda a derecha.
fn kib(con_kv: Option<&V>, kv_heads: Option<&V>, klen: Option<&V>, vlen: Option<&V>) -> R<f64> {
    let todos = [con_kv, kv_heads, klen, vlen];
    let [Some(con_kv), Some(kv_heads), Some(klen), Some(vlen)] = todos else {
        return Err(Fallo::Declina);
    };
    // Un texto multiplicado por un entero se repite, pero acaba multiplicado por un real: siempre
    // `TypeError`.
    let (con_kv, kv_heads, klen, vlen) = (num(con_kv)?, num(kv_heads)?, num(klen)?, num(vlen)?);
    let producto = multiplicar(multiplicar(Num::Ent(2), con_kv)?, kv_heads)?;
    let media = como_real(sumar(klen, vlen)?)? / 2.0;
    let total = como_real(producto)? * media * 2.0 / 1024.0;
    Ok(total)
}

fn multiplicar(a: Num, b: Num) -> R<Num> {
    match (a, b) {
        (Num::Ent(x), Num::Ent(y)) => x.checked_mul(y).map(Num::Ent).ok_or(Fallo::Declina),
        (x, y) => Ok(Num::Real(como_real(x)? * como_real(y)?)),
    }
}

fn sumar(a: Num, b: Num) -> R<Num> {
    match (a, b) {
        (Num::Ent(x), Num::Ent(y)) => x.checked_add(y).map(Num::Ent).ok_or(Fallo::Declina),
        (x, y) => Ok(Num::Real(como_real(x)? + como_real(y)?)),
    }
}

/// `round(kib)`: al entero más cercano, con los empates al par; un infinito o un NaN es la
/// excepción del original.
fn redondear(kib: f64) -> R<i64> {
    if !kib.is_finite() {
        return Err(Fallo::Python);
    }
    let r = kib.round_ties_even();
    if r.abs() > 9.0e15 {
        return Err(Fallo::Declina);
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        reason = "entero y acotado a 9e15, por debajo de 2^53"
    )]
    Ok(r as i64)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::io::Write as _;

    fn texto(t: &str) -> Vec<u8> {
        let mut b = u64::try_from(t.len())
            .unwrap_or_default()
            .to_le_bytes()
            .to_vec();
        b.extend_from_slice(t.as_bytes());
        b
    }

    fn gguf(pares: &[(&str, u32, Vec<u8>)]) -> Vec<u8> {
        let mut b = b"GGUF".to_vec();
        b.extend_from_slice(&3u32.to_le_bytes());
        b.extend_from_slice(&0u64.to_le_bytes());
        b.extend_from_slice(&u64::try_from(pares.len()).unwrap_or_default().to_le_bytes());
        for (clave, tipo, valor) in pares {
            b.extend(texto(clave));
            b.extend_from_slice(&tipo.to_le_bytes());
            b.extend_from_slice(valor);
        }
        b
    }

    fn escribir(nombre: &str, datos: &[u8]) -> String {
        let ruta = std::env::temp_dir().join(format!("brida-gguf-{}-{nombre}", std::process::id()));
        if let Ok(mut f) = File::create(&ruta) {
            let _ = f.write_all(datos);
        }
        ruta.to_string_lossy().into_owned()
    }

    #[test]
    fn la_cabecera_cuenta_solo_las_capas_de_atencion() {
        let ruta = escribir(
            "hibrido.gguf",
            &gguf(&[
                ("general.architecture", 8, texto("qwen35")),
                ("qwen35.block_count", 4, 32u32.to_le_bytes().to_vec()),
                (
                    "qwen35.attention.head_count",
                    4,
                    16u32.to_le_bytes().to_vec(),
                ),
                (
                    "qwen35.attention.head_count_kv",
                    4,
                    4u32.to_le_bytes().to_vec(),
                ),
                (
                    "qwen35.attention.key_length",
                    4,
                    256u32.to_le_bytes().to_vec(),
                ),
                (
                    "qwen35.full_attention_interval",
                    4,
                    4u32.to_le_bytes().to_vec(),
                ),
            ]),
        );
        // 8 capas con KV × 4 cabezas × 256 × 2 (K y V) × 2 bytes = 32 KiB.
        assert_eq!(
            kv_por_token_de("nuevo", Some(&ruta)),
            Some((32, "cabecera"))
        );
        let _ = std::fs::remove_file(&ruta);
    }

    #[test]
    fn la_tabla_manda_y_lo_ilegible_va_por_defecto() {
        assert_eq!(kv_por_token_de("ornith-1.5-9b", None), Some((17, "tabla")));
        let ruta = escribir("roto.gguf", b"GGUF\x03\x00");
        assert_eq!(kv_por_token_de("nuevo", Some(&ruta)), Some((32, "defecto")));
        let _ = std::fs::remove_file(&ruta);
    }

    #[test]
    fn un_gguf_malicioso_no_agota_la_pila_ni_la_memoria() {
        // Listas anidadas: declina sin recursión.
        let mut anidada = Vec::new();
        for _ in 0..100_000 {
            anidada.extend_from_slice(&9u32.to_le_bytes());
            anidada.extend_from_slice(&1u64.to_le_bytes());
        }
        let ruta = escribir("anidado.gguf", &gguf(&[("x", 9, anidada)]));
        assert_eq!(kv_por_token_de("nuevo", Some(&ruta)), None);
        let _ = std::fs::remove_file(&ruta);
        // Una lista con `n` enorme y casi nada detrás: por defecto, sin reservar memoria.
        let mut enorme = 0u32.to_le_bytes().to_vec();
        enorme.extend_from_slice(&u64::MAX.to_le_bytes());
        enorme.push(1);
        let ruta = escribir("enorme.gguf", &gguf(&[("x", 9, enorme.clone())]));
        assert_eq!(kv_por_token_de("nuevo", Some(&ruta)), Some((32, "defecto")));
        let _ = std::fs::remove_file(&ruta);
        // Se corta antes de leer ningún elemento.
        let mut lector = Lector {
            fh: std::io::Cursor::new(enorme),
            total: 13,
            presupuesto: PRESUPUESTO,
        };
        assert!(matches!(lector.valor(9), Err(Fallo::Python)));
        assert_eq!(lector.fh.position(), 12);
    }

    /// Los pares de la cabecera híbrida de `la_cabecera_cuenta_solo_las_capas_de_atencion`, con
    /// `head_count_kv` por capa (su mayor es 4): 32 KiB por token.
    fn pares_hibridos() -> Vec<(&'static str, u32, Vec<u8>)> {
        let mut por_capa = 4u32.to_le_bytes().to_vec();
        por_capa.extend_from_slice(&32u64.to_le_bytes());
        for capa in 0..32u32 {
            por_capa.extend_from_slice(&(if capa % 4 == 3 { 4u32 } else { 0 }).to_le_bytes());
        }
        vec![
            ("qwen35.block_count", 4, 32u32.to_le_bytes().to_vec()),
            (
                "qwen35.attention.head_count",
                4,
                16u32.to_le_bytes().to_vec(),
            ),
            ("qwen35.attention.head_count_kv", 9, por_capa),
            (
                "qwen35.attention.key_length",
                4,
                256u32.to_le_bytes().to_vec(),
            ),
            (
                "qwen35.full_attention_interval",
                4,
                4u32.to_le_bytes().to_vec(),
            ),
        ]
    }

    fn par(clave: &str, tipo: u32, valor: &[u8]) -> Vec<u8> {
        let mut b = texto(clave);
        b.extend_from_slice(&tipo.to_le_bytes());
        b.extend_from_slice(valor);
        b
    }

    #[test]
    fn un_array_de_20_gb_se_salta_sin_guardarlo() {
        // Un array de u8 de 20 GB en un archivo disperso, y detrás las claves de la cuenta.
        const N: u64 = 20 << 30;
        let mut cabeza_lista = 0u32.to_le_bytes().to_vec();
        cabeza_lista.extend_from_slice(&N.to_le_bytes());
        let mut datos = gguf(&[
            ("general.architecture", 8, texto("qwen35")),
            ("relleno", 9, cabeza_lista),
        ]);
        let pares = pares_hibridos();
        datos[16..24].copy_from_slice(
            &u64::try_from(2 + pares.len())
                .unwrap_or_default()
                .to_le_bytes(),
        );
        let ruta = escribir("disperso.gguf", &datos);
        let escrito = (|| -> std::io::Result<()> {
            let mut f = std::fs::OpenOptions::new().write(true).open(&ruta)?;
            let fin = f.metadata()?.len() + N;
            f.set_len(fin)?;
            f.seek(std::io::SeekFrom::Start(fin))?;
            for (clave, tipo, valor) in &pares {
                f.write_all(&par(clave, *tipo, valor))?;
            }
            Ok(())
        })();
        assert!(escrito.is_ok(), "no se pudo escribir el archivo disperso");
        let inicio = std::time::Instant::now();
        assert_eq!(
            kv_por_token_de("nuevo", Some(&ruta)),
            Some((32, "cabecera"))
        );
        assert!(
            inicio.elapsed().as_secs() < 5,
            "se leyó el array en vez de saltarlo"
        );
        let _ = std::fs::remove_file(&ruta);
    }

    #[test]
    fn un_vocabulario_real_no_cambia_la_cuenta() {
        // 151.936 tokens (el vocabulario de Qwen) y una plantilla de chat larga, que no se guardan.
        let mut tokens = 8u32.to_le_bytes().to_vec();
        tokens.extend_from_slice(&151_936u64.to_le_bytes());
        for i in 0..151_936u32 {
            tokens.extend(texto(&format!("tok{i}")));
        }
        let mut pares = vec![
            ("general.architecture", 8, texto("qwen35")),
            ("tokenizer.ggml.tokens", 9, tokens),
            ("tokenizer.chat_template", 8, texto(&"x".repeat(1 << 20))),
        ];
        pares.extend(pares_hibridos());
        let ruta = escribir("vocabulario.gguf", &gguf(&pares));
        assert_eq!(
            kv_por_token_de("nuevo", Some(&ruta)),
            Some((32, "cabecera"))
        );
        let _ = std::fs::remove_file(&ruta);
    }

    #[test]
    fn lo_que_se_guarda_tiene_tope() {
        // Un texto de 17 MiB en una clave que se usa pasa del presupuesto: declina.
        let ruta = escribir(
            "texto-grande.gguf",
            &gguf(&[
                ("general.architecture", 8, texto("qwen35")),
                ("qwen35.block_count", 8, texto(&"9".repeat(17 << 20))),
            ]),
        );
        assert_eq!(kv_por_token_de("nuevo", Some(&ruta)), None);
        let _ = std::fs::remove_file(&ruta);
    }
}
