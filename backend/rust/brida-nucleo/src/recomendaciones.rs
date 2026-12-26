//! Las piezas de `recomendaciones.calcular` que no consultan la red: qué repos ya están en el
//! catálogo, qué cuantización GGUF se propone y con qué alternativas, si los pesos son
//! `safetensors` y la puntuación de cada candidato. El cálculo entero vive en `brida-ordenes`
//! (`modelos-recomendar`), junto al catálogo de motores que también publica.

use std::collections::HashSet;
use std::path::Path;

use serde_json::{Map, Value, json};

use crate::ajuste::{self, Config, Modelo, Perfil};
use crate::estado::Fallo;
use crate::hf::{self, Archivo, ErrorHf, Info, Plan, repo_valido};
use crate::{RutasBrida, disco, json_py, modelo_metadatos, montajes};

/// `GIB`.
const GIB: f64 = 1_073_741_824.0;
/// `encaje.KV_GGUF_CONSERVADOR`: los KiB por token que se suponen a un GGUF sin configuración.
const KV_GGUF_CONSERVADOR: f64 = 32.0;
/// `EXT_TORCH`.
const EXT_TORCH: [&str; 4] = [".bin", ".pt", ".pth", ".ckpt"];
/// `_COPIAS_TORCH`: cómo se llaman los mismos pesos en el formato de `PyTorch` y lo que deja un
/// entrenamiento.
const COPIAS_TORCH: [&str; 15] = [
    "pytorch_model",
    "diffusion_pytorch_model",
    "model",
    "consolidated",
    "adapter_model",
    "openvino_",
    "weight.bin",
    "optimizer",
    "scheduler",
    "rng_state",
    "training_args",
    "global_step",
    "mp_rank",
    "zero_pp",
    "bf16_zero_pp",
];

/// `pesos_no_estandar(archivos, bytes_safetensors)`: los pesos de verdad no están en
/// `.safetensors` (capas `.npz`/`.npy` que pesan más, `.bin`/`.pt`/`.pth`/`.ckpt` con unos
/// safetensors de menos del 10 %, o capas en esos formatos que no son una copia y pasan del 10 %
/// de los safetensors: Brida no las descarga). No cuenta el que tiene al lado un `.safetensors`
/// con su mismo nombre: son los mismos pesos.
///
/// # Errors
///
/// [`Fallo::Original`] con sumas que no caben en un `i64` o que `float` no representa exactas.
pub fn pesos_no_estandar(archivos: &[Archivo], bytes_safetensors: i64) -> Result<bool, Fallo> {
    let tamanos: Vec<(String, i64)> = archivos
        .iter()
        .map(|a| (a.ruta.to_lowercase(), a.tam))
        .collect();
    let en_safetensors: HashSet<&str> = tamanos
        .iter()
        .filter_map(|(ruta, _)| ruta.strip_suffix(".safetensors"))
        .collect();
    let suma = |contar: &dyn Fn(&str) -> bool| {
        tamanos
            .iter()
            .filter(|(ruta, _)| contar(ruta))
            .try_fold(0_i64, |total, (_, tam)| total.checked_add(*tam))
            .ok_or(Fallo::Original)
    };
    let sin_pareja = |ruta: &str| {
        EXT_TORCH.iter().any(|e| ruta.ends_with(e))
            && ruta
                .rsplit_once('.')
                .is_none_or(|(nombre, _)| !en_safetensors.contains(nombre))
    };
    let numpy = suma(&|ruta| [".npz", ".npy"].iter().any(|e| ruta.ends_with(e)))?;
    let torch = suma(&sin_pareja)?;
    let aparte = suma(&|ruta| {
        let nombre = ruta.rsplit_once('/').map_or(ruta, |(_, n)| n);
        sin_pareja(ruta) && !COPIAS_TORCH.iter().any(|c| nombre.starts_with(c))
    })?;
    // `bytes_safetensors < 0.1 * torch` compara un entero con un flotante: exacto hasta 2^53.
    let exacto = |n: i64| {
        if n.unsigned_abs() > 1 << 53 {
            Err(Fallo::Original)
        } else {
            ajuste::flotante(n)
        }
    };
    Ok(numpy > bytes_safetensors
        || (torch > 0 && exacto(bytes_safetensors)? < 0.1 * exacto(torch)?)
        || (aparte > 0 && exacto(aparte)? > 0.1 * exacto(bytes_safetensors)?))
}

/// `re.search(r"models--([^/]+?)--([^/]+)", texto)`: `org/nombre` de la ruta de la caché de HF.
fn repo_de_cache(texto: &str) -> Option<String> {
    let mut desde = 0;
    while let Some(k) = texto.get(desde..)?.find("models--") {
        let inicio = desde + k + "models--".len();
        let resto = texto.get(inicio..)?;
        // El nombre de la organización, lo más corto posible (al menos un carácter), sin `/`,
        // seguido de `--` y de al menos un carácter que no sea `/`.
        let tramo = resto.split('/').next().unwrap_or_default();
        let mut encontrado = None;
        for (i, _) in tramo.char_indices().skip(1) {
            if let Some(cola) = tramo.get(i..).and_then(|c| c.strip_prefix("--"))
                && !cola.is_empty()
            {
                encontrado = tramo.get(..i).map(|org| (org, cola));
                break;
            }
        }
        if let Some((org, nombre)) = encontrado {
            return Some(format!("{org}/{nombre}"));
        }
        desde += k + 1;
    }
    None
}

/// `_peso_de(carpeta)`: el primer archivo de pesos de una carpeta, resuelto.
fn peso_de(carpeta: &str, home: &str, cwd: &str) -> Option<String> {
    let mut nombres: Vec<String> = std::fs::read_dir(carpeta)
        .ok()?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| {
            matches!(n.rsplit_once('.'), Some((_, "gguf" | "safetensors")))
                && !n.starts_with("mmproj")
        })
        .collect();
    nombres.sort();
    let peso = nombres.first()?;
    montajes::realpath_seguro(&format!("{carpeta}/{peso}"), home, cwd)
}

/// `repo_de(spec)`: el repositorio de Hugging Face del que salen los pesos principales de una
/// ficha del catálogo: el declarado, el de la ruta de los pesos o el del archivo al que apunta.
#[must_use]
pub fn repo_de(spec: &Map<String, Value>, home: &str, cwd: &str) -> Option<String> {
    let texto = |v: Option<&Value>| v.and_then(Value::as_str).map(str::to_owned);
    let origen = spec.get("origen_descarga").and_then(|o| o.get("repo"));
    if let Some(repo) = [texto(spec.get("repo")), texto(origen)]
        .into_iter()
        .flatten()
        .find(|r| repo_valido(r))
    {
        return Some(repo);
    }
    let mut subs = vec![spec];
    if let Some(Value::Object(motores)) = spec.get("motores") {
        let elegido = spec.get("motor_elegido").and_then(Value::as_str);
        let mut orden: Vec<_> = motores.iter().collect();
        orden.sort_by_key(|(motor, _)| (Some(motor.as_str()) != elegido, motor.as_str()));
        subs.extend(orden.into_iter().filter_map(|(_, sub)| sub.as_object()));
    }
    if let Some(repo) = subs
        .iter()
        .filter_map(|sub| sub.get("modelo_hf")?.as_str()?.split(':').next())
        .find(|r| repo_valido(r))
    {
        return Some(repo.to_owned());
    }
    let locales: Vec<&str> = subs
        .iter()
        .flat_map(|sub| ["ruta", "modelo_dir", "pesos"].map(|clave| sub.get(clave)))
        .filter_map(|v| v?.as_str())
        .filter(|r| r.starts_with('/') || r.starts_with("~/"))
        .collect();
    locales.iter().find_map(|r| repo_de_cache(r)).or_else(|| {
        locales.iter().find_map(|ruta| {
            let ruta = match ruta.strip_prefix("~/") {
                Some(resto) => format!("{home}/{resto}"),
                None => (*ruta).to_owned(),
            };
            let real = montajes::realpath_seguro(&ruta, home, cwd)?;
            repo_de_cache(&real).or_else(|| repo_de_cache(&peso_de(&real, home, cwd)?))
        })
    })
}

/// `str(sub.get(clave) or "")` de una ruta del catálogo: un texto, o vacío si es falso; lo
/// demás (su `repr`) lo resuelve el original.
fn ruta_de(sub: &Map<String, Value>, clave: &str) -> Result<String, Fallo> {
    match sub.get(clave) {
        Some(Value::String(s)) => Ok(s.clone()),
        otro if !json_py::verdadero(otro) => Ok(String::new()),
        Some(otro) => json_py::str_py(Some(otro)).ok_or(Fallo::Original),
        None => Ok(String::new()),
    }
}

/// `util.leer_json(rutas.CATALOGO, {}) or {}` y `cat.get("modelos", cat)`: las fichas del
/// catálogo, o un error donde el original lanzaría al recorrerlas.
///
/// # Errors
///
/// [`Fallo::Original`] si el catálogo no tiene la forma de un diccionario de fichas.
pub fn fichas_catalogo(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let catalogo = match json_py::leer_archivo(Path::new(rutas.catalogo()))? {
        Some(Value::Object(m)) => m,
        otro if !json_py::verdadero(otro.as_ref()) => Map::new(),
        _ => return Err(Fallo::Original),
    };
    match catalogo.get("modelos") {
        None => Ok(catalogo),
        Some(Value::Object(m)) => Ok(m.clone()),
        Some(_) => Err(Fallo::Original),
    }
}

/// `instalados()`: los repos que ya están en el catálogo, por su origen o por la ruta de la
/// caché de HF, en minúsculas.
///
/// # Errors
///
/// [`Fallo::Original`] con fichas que el original no recorre (no son objetos, rutas que no son
/// texto…).
pub fn instalados(fichas: &Map<String, Value>) -> Result<HashSet<String>, Fallo> {
    let mut res = HashSet::new();
    for spec in fichas.values() {
        let spec = spec.as_object().ok_or(Fallo::Original)?;
        match spec.get("origen_descarga") {
            Some(Value::Object(o)) => match o.get("repo") {
                Some(Value::String(r)) if !r.is_empty() => {
                    res.insert(r.to_lowercase());
                }
                r if !json_py::verdadero(r) => {}
                _ => return Err(Fallo::Original),
            },
            o if !json_py::verdadero(o) => {}
            _ => return Err(Fallo::Original),
        }
        let mut subs = vec![spec];
        match spec.get("motores") {
            Some(Value::Object(m)) => {
                for sub in m.values() {
                    subs.push(sub.as_object().ok_or(Fallo::Original)?);
                }
            }
            m if !json_py::verdadero(m) => {}
            _ => return Err(Fallo::Original),
        }
        for sub in subs {
            for clave in ["ruta", "pesos"] {
                if let Some(repo) = repo_de_cache(&ruta_de(sub, clave)?) {
                    res.insert(repo.to_lowercase());
                }
            }
        }
    }
    Ok(res)
}

/// Lo que comparten la elección GGUF y sus alternativas: el repo y cómo se evalúa en este Mac.
#[derive(Debug, Clone, Copy)]
pub struct Evaluado<'a> {
    /// El repo (`info_modelo`).
    pub info: &'a Info,
    /// `config or None`.
    pub config: Option<&'a Config>,
    /// `ctx_modelo`.
    pub contexto_modelo: i64,
    /// El motor elegido.
    pub motor: &'a str,
    /// El perfil con el margen del sistema ya descontado.
    pub perfil: Perfil<'a>,
    /// `ajuste.calibracion()`.
    pub calibra: Option<&'a Map<String, Value>>,
}

impl Evaluado<'_> {
    /// `encaje.cuenta_chat(config, {"context_length": contexto}, bytes / GIB, motor, evaluar)`: la
    /// cuenta con la configuración del repo y, en un GGUF al que le falta, con la cota de su KV.
    ///
    /// # Errors
    ///
    /// [`Fallo::Original`] si el ajuste lo devuelve al original.
    pub fn evaluar(&self, bytes: i64, contexto: i64) -> Result<ajuste::Evaluacion, Fallo> {
        let del_config = modelo_metadatos::parametros_del_config(&self.info.crudo, self.config)?;
        let total = del_config.map_or_else(
            || self.info.crudo.get("safetensors_total").cloned(),
            |t| Some(Value::from(t)),
        );
        let modelo = Modelo {
            config: self.config,
            pesos_gib: ajuste::flotante(bytes)? / GIB,
            contexto_modelo: contexto,
            motor: self.motor,
            total_params: total.as_ref(),
            kv_kib: None,
        };
        let cuenta = ajuste::evaluar(&modelo, self.perfil, self.calibra)?;
        if !cuenta.kv_fuente.starts_with(ajuste::SIN_DATOS) {
            return Ok(cuenta);
        }
        let con_cota = Modelo {
            config: None,
            kv_kib: Some(KV_GGUF_CONSERVADOR),
            ..modelo
        };
        ajuste::evaluar(&con_cota, self.perfil, self.calibra)
    }

    /// Si cabe esa cuantización, con la misma cuenta que la juzga.
    fn cabe(&self, bytes: i64) -> Result<bool, Fallo> {
        Ok(self.evaluar(bytes, self.contexto_modelo)?.cabe())
    }
}

/// `elegir_gguf(...)`: la cuantización de más calidad que llega al objetivo a la profundidad
/// de referencia y, si ninguna llega, la de más calidad que cabe; con la política que la
/// eligió («objetivo» o «cabe»). Con menos contexto del que hace falta para trabajar
/// ([`ajuste::comodo`]), solo si no hay otra.
///
/// # Errors
///
/// [`ErrorHf::NoCabe`] si no cabe ninguna, y los de `elegir_archivos`.
pub fn elegir_gguf(e: &Evaluado<'_>) -> Result<(Plan, &'static str), ErrorHf> {
    let mut rapida = |bytes: i64| -> Result<bool, ErrorHf> {
        let ev = e.evaluar(bytes, e.contexto_modelo)?;
        Ok(ajuste::comodo(&ev, e.contexto_modelo) && ajuste::nivel(ev.tok_s_ref) == "objetivo")
    };
    match hf::elegir_archivos(e.info, "gguf", Some(&mut rapida), None) {
        Err(ErrorHf::NoCabe(_)) => {}
        otro => return Ok((otro?, "objetivo")),
    }
    let mut comoda = |bytes: i64| -> Result<bool, ErrorHf> {
        Ok(ajuste::comodo(
            &e.evaluar(bytes, e.contexto_modelo)?,
            e.contexto_modelo,
        ))
    };
    match hf::elegir_archivos(e.info, "gguf", Some(&mut comoda), None) {
        Err(ErrorHf::NoCabe(_)) => {}
        otro => return Ok((otro?, "cabe")),
    }
    let mut cabe = |bytes: i64| -> Result<bool, ErrorHf> { Ok(e.cabe(bytes)?) };
    Ok((
        hf::elegir_archivos(e.info, "gguf", Some(&mut cabe), None)?,
        "cabe",
    ))
}

/// `alternativa_menor(...)`: la cuantización GGUF más pequeña que cabe, si no es la
/// elegida ni pesa más: `{cuantizacion, bytes, tok_s_ref, nivel, carga_s}` o `None`. Su
/// `carga_s` vuelve a leer la medida del disco, como el original.
///
/// # Errors
///
/// Los de `_grupos_gguf` y el ajuste.
pub fn alternativa_menor(
    rutas: &RutasBrida,
    e: &Evaluado<'_>,
    plan: &Plan,
) -> Result<Option<Value>, ErrorHf> {
    let mut menor: Option<hf::Grupo> = None;
    for g in hf::grupos_gguf(&e.info.archivos)? {
        if g.cuant != plan.cuantizacion
            && e.cabe(g.bytes)?
            && menor.as_ref().is_none_or(|m| g.bytes < m.bytes)
        {
            menor = Some(g);
        }
    }
    let Some(g) = menor else {
        return Ok(None);
    };
    if g.bytes >= plan.bytes {
        return Ok(None);
    }
    let ev = e.evaluar(g.bytes, e.contexto_modelo)?;
    Ok(Some(json!({
        "cuantizacion": g.cuant,
        "bytes": g.bytes,
        "tok_s_ref": ev.tok_s_ref,
        "nivel": ajuste::nivel(ev.tok_s_ref),
        "carga_s": carga_s(rutas, g.bytes, None)?,
    })))
}

/// `disco.carga_s(bytes, disco)` de un tamaño en bytes: sin `disco`, vuelve a leer la medida
/// guardada, como el original.
///
/// # Errors
///
/// [`Fallo::Original`] con un tamaño que `float` no representa exacto o una medida que solo el
/// original lee.
pub fn carga_s(
    rutas: &RutasBrida,
    bytes: i64,
    disco: Option<&Map<String, Value>>,
) -> Result<Option<f64>, Fallo> {
    let pesos = Some(ajuste::flotante(bytes)?);
    Ok(match disco {
        Some(d) => disco::carga_s(pesos, Some(d)),
        None => disco::carga_s(pesos, disco::leer(rutas)?.as_ref()),
    })
}

/// `comparar_cuantizaciones(...)`: cada variante GGUF del Hub, en el orden de preferencia, con
/// su tamaño (y el del proyector de visión), memoria, contexto, velocidad y carga.
///
/// # Errors
///
/// Los de `_grupos_gguf`, `_elegir_mmproj` y el ajuste.
pub fn comparar_cuantizaciones(
    rutas: &RutasBrida,
    e: &Evaluado<'_>,
    plan: &Plan,
    disco_medido: Option<&Map<String, Value>>,
) -> Result<Vec<Value>, ErrorHf> {
    let mut grupos = hf::grupos_gguf(&e.info.archivos)?;
    grupos.sort_by(hf::clave_preferencia);
    let mut salida = Vec::new();
    for grupo in grupos {
        let primera = grupo.partes.first().ok_or(ErrorHf::Original)?;
        let carpeta = primera.ruta.rsplit_once('/').map_or("", |(c, _)| c);
        let mmproj = hf::elegir_mmproj(&e.info.archivos, carpeta)?.map_or(0, |a| a.tam);
        let total = grupo.bytes.checked_add(mmproj).ok_or(ErrorHf::Original)?;
        let ev = e.evaluar(total, e.contexto_modelo)?;
        salida.push(json!({
            "cuantizacion": grupo.cuant,
            "bytes": total,
            "partes": grupo.partes.iter().map(|p| p.ruta.clone()).collect::<Vec<_>>(),
            "contexto": ev.contexto,
            "memoria_gib": json_py::redondear(ev.memoria_gib, 1),
            "tok_s_ref": ev.tok_s_ref,
            "nivel": ajuste::nivel(ev.tok_s_ref),
            "cabe": ev.cabe(),
            "carga_s": carga_s(rutas, total, disco_medido)?,
            "seleccionada": grupo.partes.iter().any(|p| plan.archivos.contains(&p.ruta)),
        }));
    }
    Ok(salida)
}

/// `float(x)` de un número o booleano de JSON (`x or defecto` ya resuelto por el llamante).
fn numero(valor: &Value) -> Result<f64, Fallo> {
    match valor {
        Value::Number(n) => n.as_f64().ok_or(Fallo::Original),
        Value::Bool(b) => Ok(if *b { 1.0 } else { 0.0 }),
        _ => Err(Fallo::Original),
    }
}

/// `x or defecto` de un número de JSON, como flotante.
///
/// # Errors
///
/// [`Fallo::Original`] con algo verdadero que no es un número (el original lanza al operar).
pub fn numero_o(valor: Option<&Value>, defecto: f64) -> Result<f64, Fallo> {
    match valor {
        v if !json_py::verdadero(v) => Ok(defecto),
        Some(v) => numero(v),
        None => Ok(defecto),
    }
}

/// `math.log10(x)`: el original lanza fuera de su dominio.
fn log10(x: f64) -> Result<f64, Fallo> {
    if x > 0.0 {
        Ok(x.log10())
    } else {
        Err(Fallo::Original)
    }
}

/// `max(a, b)` de Python: `b` solo si es mayor.
fn mayor(a: f64, b: f64) -> f64 {
    if b > a { b } else { a }
}

/// `_peso_util(c)`: lo que pesa un modelo, a la mitad si está sin cuantizar, y nunca menos de 1 GB.
///
/// # Errors
///
/// [`Fallo::Original`] con valores que no son números.
pub fn peso_util(c: &Map<String, Value>) -> Result<f64, Fallo> {
    let pesa = numero_o(c.get("bytes"), 0.0)?;
    let parametros = numero_o(c.get("parametros"), 0.0)?;
    let sin_cuantizar = parametros > 0.0 && (1.9..=2.1).contains(&(pesa / parametros));
    Ok(mayor(if sin_cuantizar { pesa / 2.0 } else { pesa }, 1e9))
}

/// `_puntuar(c, maximos)`: 45 % calidad (lo que pesa, contra lo más grande que cabe), 25 % velocidad, 20 % popularidad
/// y 10 % visión, con cuatro decimales. `maximos` son el mayor `_peso_util` y el mayor `descargas or 0` de los
/// candidatos.
///
/// # Errors
///
/// [`Fallo::Original`] con valores que no son números o fuera del dominio del logaritmo.
pub fn puntuar(c: &Map<String, Value>, max_peso: f64, max_descargas: f64) -> Result<f64, Fallo> {
    let calidad = log10(peso_util(c)? / 1e9)? / log10(mayor(max_peso / 1e9, 2.0))?;
    let tok_s = numero_o(c.get("tok_s"), 0.0)?;
    let velocidad = (if 100.0 < tok_s { 100.0 } else { tok_s }) / 100.0;
    let popular =
        log10(1.0 + numero_o(c.get("descargas"), 0.0)?)? / log10(1.0 + mayor(max_descargas, 10.0))?;
    let vision = if json_py::verdadero(c.get("vision")) {
        1.0
    } else {
        0.0
    };
    Ok(json_py::redondear(
        0.45 * calidad + 0.25 * velocidad + 0.2 * popular + 0.1 * vision,
        4,
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_cache_de_hf_da_el_repo() {
        assert_eq!(
            repo_de_cache("/x/hub/models--org--Nombre-1/snapshots/a"),
            Some("org/Nombre-1".to_owned())
        );
        assert_eq!(repo_de_cache("models--a--b--c"), Some("a/b--c".to_owned()));
        assert_eq!(repo_de_cache("models----x"), None);
        assert_eq!(repo_de_cache("models---a--b"), Some("-a/b".to_owned()));
        assert_eq!(
            repo_de_cache("models--a--/models--c--d"),
            Some("c/d".to_owned())
        );
        assert_eq!(repo_de_cache("models--ñ--é"), Some("ñ/é".to_owned()));
        assert_eq!(repo_de_cache("sin nada"), None);
    }

    #[test]
    fn el_repo_sale_de_lo_declarado_o_de_los_pesos_y_nunca_del_proyector() {
        let base = std::env::temp_dir().join(format!("brida-repo-{}", std::process::id()));
        let snapshot = base.join("hub/models--org--Montado/snapshots/a");
        let montaje = base.join("montaje");
        std::fs::create_dir_all(&snapshot).expect("se crea la caché");
        std::fs::create_dir_all(&montaje).expect("se crea el montaje");
        std::fs::write(snapshot.join("m.gguf"), b"x").expect("se escribe el peso");
        std::os::unix::fs::symlink(snapshot.join("m.gguf"), montaje.join("m.gguf"))
            .expect("se enlaza");
        let repo = |ficha: Value| repo_de(ficha.as_object().expect("objeto"), "/nadie", "/");
        let vision = "/x/models--otra--Vision/snapshots/b/mmproj.gguf";
        let casos = [
            (
                json!({"modelo_hf": "org/Hf:Q4", "pesos": vision}),
                Some("org/Hf"),
            ),
            (
                json!({"ruta": "/x/models--org--Ruta/snapshots/c"}),
                Some("org/Ruta"),
            ),
            (
                json!({"motor_elegido": "b", "motores": {
                    "a": {"pesos": "/x/models--org--A/snapshots/d/a.gguf"},
                    "b": {"pesos": "/x/models--org--B/snapshots/e/b.gguf"}}}),
                Some("org/B"),
            ),
            (json!({"ruta": montaje}), Some("org/Montado")),
            (
                json!({"ruta": "/no/esta", "mmproj": vision, "draft": "org/borrador"}),
                None,
            ),
        ];
        for (ficha, esperado) in casos {
            assert_eq!(repo(ficha.clone()).as_deref(), esperado, "{ficha}");
        }
        std::fs::remove_dir_all(&base).expect("se borra el temporal");
    }

    #[test]
    fn los_pesos_en_npz_no_son_estandar() {
        let a = |ruta: &str, tam| Archivo {
            ruta: ruta.into(),
            tam,
            sha256: None,
        };
        assert_eq!(pesos_no_estandar(&[a("capas.NPZ", 10)], 5), Ok(true));
        assert_eq!(
            pesos_no_estandar(&[a("pytorch_model.bin", 100)], 10),
            Ok(false)
        );
        assert_eq!(
            pesos_no_estandar(&[a("pytorch_model.bin", 100)], 9),
            Ok(true)
        );
        assert_eq!(pesos_no_estandar(&[], 0), Ok(false));
        // Capas en `.bin` que no son una copia de los safetensors: el modelo no arrancaría sin ellas.
        assert_eq!(
            pesos_no_estandar(&[a("capas/layer_00_cold.bin", 11)], 100),
            Ok(true)
        );
        assert_eq!(
            pesos_no_estandar(&[a("tokenizer.bin", 10), a("x/optimizer.pt", 500)], 100),
            Ok(false)
        );
        // Los mismos pesos en los dos formatos, archivo por archivo (`Kokoro-82M-4bit`).
        let kokoro = [
            a("kokoro-v1_0.safetensors", 290),
            a("kokoro-v1_0.pth", 330),
            a("voices/af_heart.safetensors", 21),
            a("voices/AF_heart.pt", 25),
        ];
        assert_eq!(pesos_no_estandar(&kokoro, 311), Ok(false));
        // En otra carpeta no es su pareja.
        assert_eq!(
            pesos_no_estandar(&[a("a/w.safetensors", 100), a("b/w.pt", 90)], 100),
            Ok(true)
        );
    }
}
