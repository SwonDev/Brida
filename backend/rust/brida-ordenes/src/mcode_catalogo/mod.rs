//! `mcode-catalogo`: genera el catálogo de modelos locales que sabe arrancar el gestor
//! (`~/.minimax/modelos-locales.json`) a partir de los perfiles de Hermes, el escaneo de la
//! biblioteca y los overrides a mano.
//!
//! Rust hace la pasada entera cuando el original la haría sin excepciones: escaneos, cabeceras
//! GGUF, overrides, servicios, `--ver` y la escritura solo si cambia. Declina antes de emitir nada
//! (la salida va a un búfer) en lo que no reproduce con exactitud: un JSON con una forma con la que
//! el original falla o con la que solo Python puede (`NaN`, enteros enormes), los avisos con el
//! texto de una excepción de Python y LM Studio cuando su servidor podría estar escuchando (el
//! original le pregunta por HTTP). El único efecto antes de una posible declinación es el enlace
//! de `~/.minimax/modelos-mlx`, idempotente: al repetirlo, el original lo encuentra ya hecho.

pub(crate) mod escaneo;
mod gguf;

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::fs;
use std::io::{ErrorKind, Write as _};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::os::unix::fs::{PermissionsExt as _, symlink};
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::Duration;

use brida_nucleo::argumentos::{Revision, atender, revisar};
use brida_nucleo::json_py::{verdadero, volcar_con_sangria};
use brida_nucleo::motores::desinstalados;
use brida_nucleo::{RutasBrida, almacenamiento, montajes, motores, pesos_estado};
use regex::Regex;
use serde_json::{Map, Value, json};

use crate::{FilaDerivable, paquete};
use escaneo::{contexto_de, elige_pesos, entrada_mtplx, gib, id_desde_carpeta, leer_json};

const NOMBRE: &str = "mcode-catalogo";
const AYUDA: &str = include_str!("../ayudas/mcode-catalogo.txt");
const LLAMA_HOMEBREW: &str = "/opt/homebrew/bin/llama-server";
const CONTEXTO_MLX_SERVE: i64 = 65_536;
const KV_KIB_MLX_SERVE: i64 = 64;
const PRESUPUESTO_RAZONAMIENTO: &str = "16384";
const MENSAJE_PRESUPUESTO: &str =
    "I have reasoned enough. Now I will act on what I have: answer or call the next tool.";
const COMPACTAR_EN: i64 = 98_304;
const VENTANA_HARNESS: i64 = 131_072;
/// Los GGUF principales: `ARGS_VALOR_GGUF` y `RANURAS_GGUF` (3 ranuras), en su orden.
const PRINCIPALES: [&str; 5] = [
    "bonsai2-27b",
    "ornith-1.5-9b",
    "mimo-v2.6-9b",
    "qwen3.6-35b-a3b-uncensored",
    "lfm2.5-8b-a1b",
];
/// `CONTEXTO_MAX_GGUF`.
const CONTEXTO_MAX_GGUF: (&str, i64) = ("bonsai2-27b", 131_072);
/// `ARGS_EXTRA_GGUF`.
const ARGS_EXTRA_GGUF: (&str, [&str; 2]) = ("bonsai2-27b", ["--image-min-tokens", "1024"]);
/// `OCULTOS`.
const OCULTO: &str = "lfm2.5-8b-a1b-mlx";
/// Claves que se copian del perfil de Hermes, en su orden.
const CLAVES_PERFIL: [&str; 14] = [
    "draft_gguf",
    "spec_type",
    "spec_draft_n_max",
    "spec_draft_n_min",
    "draft_cache_type_k",
    "draft_cache_type_v",
    "draft_n_gpu_layers",
    "sampling",
    "n_gpu_layers",
    "threads",
    "cache_type_k",
    "cache_type_v",
    "flash_attn",
    "extra_args",
];
/// LM Studio: `PUERTO_POR_DEFECTO` y `TIEMPO_CONSULTA`.
const PUERTO_LMSTUDIO: u16 = 1234;
const ESPERA_LMSTUDIO: Duration = Duration::from_millis(600);
const APPS_LMSTUDIO: [&str; 4] = [
    "/Applications/LM Studio.app",
    "/Applications/Bionic.app",
    "~/Applications/LM Studio.app",
    "~/Applications/Bionic.app",
];

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

type Entrada = Map<String, Value>;

/// Lo que dice el catálogo que ya hay de los modelos cuyo almacenamiento no responde.
#[derive(Default)]
struct Previas {
    anteriores: Map<String, Value>,
    /// `sin_respuesta`: sus entradas, que se conservan tal cual.
    conservadas: Map<String, Value>,
    /// El catálogo que hay no se puede leer.
    ilegible: bool,
}

/// `--ver` enseña el catálogo; sin él, se escribe si cambia.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Modo {
    Ver,
    Escribir,
}

/// El estado de una pasada: las rutas, la raíz de la biblioteca, lo que no respondió y lo que irá a
/// stderr cuando se sepa que Rust la termina.
struct Contexto<'a> {
    rutas: &'a RutasBrida,
    /// `H`: `os.path.expanduser("~")`.
    h: String,
    /// `MODELOS`: `<biblioteca>/models`.
    modelos: String,
    sin_respuesta: Vec<String>,
    /// `montajes::inaccesible`, que las pruebas sustituyen: aquí no hay ningún volumen que colgar.
    inaccesible: fn(&str, &str, &str) -> bool,
    /// Los pesos y las carpetas que ya anuncia el catálogo que hay.
    publicados: BTreeSet<String>,
    /// Las carpetas de la biblioteca que se pueden mirar, una vez calculadas.
    carpetas: Option<Vec<String>>,
    err: String,
}

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let Some(rutas) = paquete::rutas(NOMBRE) else {
        return Some(ExitCode::FAILURE);
    };
    // Con más de una biblioteca, sus `models/` los recorre el original (`bibliotecas.py`).
    if almacenamiento::hay_otras_bibliotecas(&rutas) {
        return None;
    }
    let entorno = rutas.entorno();
    let nvme = rutas.nvme();
    let modelos = if nvme.ends_with('/') {
        format!("{nvme}models")
    } else {
        format!("{nvme}/models")
    };
    let mut ctx = Contexto {
        rutas: &rutas,
        h: entorno.expandir("~"),
        modelos,
        sin_respuesta: Vec::new(),
        publicados: BTreeSet::new(),
        inaccesible: montajes::inaccesible,
        carpetas: None,
        err: String::new(),
    };
    // El aviso sale al cargarse el original, antes de mirar los argumentos.
    if let Some(del) = entorno.var_no_vacia("MODELOS_LOCALES")
        && entorno.absoluta(&entorno.expandir(del)) != entorno.absoluta(&ctx.modelos)
    {
        let _ = writeln!(
            ctx.err,
            "mcode-catalogo: aviso: MODELOS_LOCALES ({del}) no es la raíz de la biblioteca \
             ({}); se usa la de la biblioteca",
            ctx.modelos
        );
    }
    if revisar(argumentos, &["--ver"], &[]) != Revision::Seguir {
        emitir_err(&ctx.err);
        return atender(NOMBRE, argumentos, AYUDA, (&["--ver"], &[])).map(ExitCode::from);
    }
    let modo = if argumentos.iter().any(|a| a == "--ver") {
        Modo::Ver
    } else {
        Modo::Escribir
    };
    let catalogo = ctx.construir()?;
    let salida = ctx.cerrar(&catalogo, modo)?;
    emitir_err(&ctx.err);
    let mut stdout = std::io::stdout().lock();
    let _ = stdout.write_all(salida.as_bytes());
    let _ = stdout.flush();
    Some(ExitCode::SUCCESS)
}

fn emitir_err(texto: &str) {
    let mut stderr = std::io::stderr().lock();
    let _ = stderr.write_all(texto.as_bytes());
    let _ = stderr.flush();
}

fn es_archivo(ruta: &str) -> bool {
    Path::new(ruta).is_file()
}

/// `list(valor or [])` de un `extra_args`; `None` si es algo que no es una lista (el original lo
/// recorrería por caracteres o por claves, o fallaría).
fn lista(valor: Option<&Value>) -> Option<Vec<Value>> {
    match valor {
        v if !verdadero(v) => Some(Vec::new()),
        Some(Value::Array(a)) => Some(a.clone()),
        _ => None,
    }
}

fn contiene(lista: &[Value], texto: &str) -> bool {
    lista.iter().any(|v| v.as_str() == Some(texto))
}

fn textos(lista: &[&str]) -> Vec<Value> {
    lista.iter().map(|s| Value::from(*s)).collect()
}

/// `type(valor).__name__` de un valor JSON.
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

/// Un JSON de la configuración (overrides o servicios) que el original carga dentro de su `try`:
/// `Some(Ok(mapa))` si es un objeto, `Some(Err(aviso))` con el texto de la excepción si no lo es, y
/// `None` (declinar) si no se lee o no es JSON: el texto de ese error es el de Python.
fn leer_config(ruta: &str) -> Option<Result<Map<String, Value>, String>> {
    match leer_json(ruta)?? {
        Value::Object(m) => Some(Ok(m)),
        otro => Some(Err(format!(
            "'{}' object has no attribute 'items'",
            tipo_py(&otro)
        ))),
    }
}

/// Resuelve la colisión de un identificador MTPLX contra el catálogo: si ya figura, prueba
/// sufijos libres (`-2`, `-3`, …) y devuelve el primero disponible; sin colisión, lo conserva.
fn identificador_sin_colision(ident: &str, catalogo: &Map<String, Value>) -> String {
    if !catalogo.contains_key(ident) {
        return ident.to_owned();
    }
    let mut sufijo = 2;
    loop {
        let candidato = format!("{ident}-{sufijo}");
        if !catalogo.contains_key(&candidato) {
            return candidato;
        }
        sufijo += 1;
    }
}

impl Contexto<'_> {
    fn expandir(&self, ruta: &str) -> String {
        self.rutas.entorno().expandir(ruta)
    }

    fn aviso(&mut self, linea: &str) {
        self.err.push_str(linea);
        self.err.push('\n');
    }

    /// `construir()`: el catálogo, o `None` para declinar.
    fn construir(&mut self) -> Option<Map<String, Value>> {
        let perfiles = self.leer_perfiles()?;
        // `por_ruta` del original: no se usa, pero expande cada `gguf` (falla si no es texto).
        if perfiles
            .values()
            .any(|p| verdadero(p.get("gguf")) && !p.get("gguf").is_some_and(Value::is_string))
        {
            return None;
        }
        self.publicados = self.leer_publicados();
        let gguf = self.escanear_gguf()?;
        let mlx = self.escanear_mlx()?;
        let mut previas = self.previas();
        // Ocupan su nombre desde el principio: si no, una copia del modelo en otro disco se quedaría con él.
        let mut catalogo = previas.conservadas.clone();
        self.entradas_gguf(&mut catalogo, &perfiles, &gguf)?;
        ajustar_gguf(&mut catalogo)?;

        let registro = motores::registro(self.rutas).ok()?;
        // El binario activo de MTPLX del registro (el legado solo si no hay activo), como `binario_mtplx()`.
        let mtplx = match motores::binario_activo(self.rutas, &registro, "mtplx").ok()? {
            Some(b) => Some(b),
            None => motores::binario(self.rutas, &registro, "mtplx").ok()?,
        };
        if let Some(bin) = &mtplx {
            let packs = self.escanear_mtplx(bin)?;
            for (carpeta, datos) in &packs {
                let (ident, entrada) = entrada_mtplx(carpeta, datos, bin)?;
                let final_ident = identificador_sin_colision(&ident, &catalogo);
                if final_ident != ident {
                    self.aviso(&format!(
                        "  ⚠ identificador MTPLX «{ident}» ya existe; la carpeta «{carpeta}» se registra como «{final_ident}»"
                    ));
                }
                catalogo.insert(final_ident, Value::Object(entrada));
            }
        }
        self.entradas_mlx(&mut catalogo, &perfiles, &mlx)?;

        let omlx = motores::binario_activo(self.rutas, &registro, "omlx").ok()?;
        for (carpeta, datos) in &self.escanear_omlx(omlx.as_deref())? {
            let ident = id_desde_carpeta(carpeta);
            let pesos = gib(escaneo::tamano_safetensors(&datos.ruta)?, 1)?;
            let entrada = json!({
                "motor": "omlx", "binario": omlx, "ruta": datos.ruta,
                "contexto": i64::try_from(datos.contexto).ok()?, "vision": datos.vision,
                "origen": "escaneo", "pesos_gib": pesos,
            });
            catalogo.insert(ident, entrada);
        }
        let qwegn = format!("{}/AI/runtimes/qwegn/actual/qwg", self.h);
        let cuantizacion = Regex::new(r"-(s?hq|vq|shvq)\d+g\d+.*$").ok()?;
        for (carpeta, datos) in &self.escanear_qwegn(&qwegn)? {
            let ident = cuantizacion
                .replace(&id_desde_carpeta(carpeta), "")
                .into_owned();
            let entrada = json!({
                "motor": "qwegn", "binario": qwegn, "ruta": datos.ruta,
                "contexto": i64::try_from(datos.contexto).ok()?, "vision": datos.vision,
                "pesos_gib": datos.pesos_gib?, "origen": "escaneo",
            });
            catalogo.insert(ident, entrada);
        }
        catalogo.shift_remove(OCULTO);

        // El original importa `gestor_modelos.lmstudio` si está (copias antiguas no lo traen).
        let lmstudio = self
            .rutas
            .entorno()
            .backend()
            .is_some_and(|lib| Path::new(lib).join("gestor_modelos/lmstudio.py").is_file());
        if lmstudio && !self.lmstudio_apagado()? {
            return None;
        }
        for entrada in catalogo.values_mut() {
            let entrada = entrada.as_object_mut()?;
            let contexto = entrada
                .get("contexto")
                .map_or(Some(32_768), Value::as_i64)?;
            entrada.insert("compactar_en".into(), COMPACTAR_EN.into());
            entrada.insert(
                "ventana_harness".into(),
                contexto.min(VENTANA_HARNESS).into(),
            );
        }
        for (ident, entrada) in self.entradas_sin_motor(&previas.anteriores) {
            catalogo.entry(ident).or_insert(entrada);
        }
        // De los que no responden no se sabe nada nuevo: su entrada es la que tenían, tal cual.
        catalogo.extend(previas.conservadas.clone());
        self.overrides(&mut catalogo, &registro, &mut previas)?;
        tope_de_razonamiento(&mut catalogo, &previas.conservadas)?;
        if previas.ilegible && !self.sin_respuesta.is_empty() {
            // El original no escribe nada y lo dice con el texto de una excepción de Python.
            return None;
        }
        self.servicios(&mut catalogo)?;
        Some(catalogo)
    }

    /// `entradas_sin_motor(anteriores)`: las de los modelos encontrados al escanear cuyo motor
    /// desinstaló la persona. Sin él el escaneo no los vería y desaparecerían de Brida.
    fn entradas_sin_motor(&self, anteriores: &Map<String, Value>) -> Map<String, Value> {
        let quitados = desinstalados::todos(self.rutas);
        let mut suyas = Map::new();
        if quitados.is_empty() {
            return suyas;
        }
        for (ident, valor) in anteriores {
            let Value::Object(entrada) = valor else {
                continue;
            };
            let motor = entrada.get("motor").and_then(Value::as_str);
            if motor.is_some_and(|m| quitados.contains_key(m))
                && entrada.get("origen").and_then(Value::as_str) == Some("escaneo")
                && desinstalados::con_pesos(self.rutas, entrada)
            {
                suyas.insert(ident.clone(), valor.clone());
            }
        }
        suyas
    }

    /// Las entradas de los GGUF sueltos, con su perfil si lo tienen.
    fn entradas_gguf(
        &mut self,
        catalogo: &mut Map<String, Value>,
        perfiles: &BTreeMap<String, Entrada>,
        gguf: &BTreeMap<String, escaneo::Gguf>,
    ) -> Option<()> {
        let fork = format!("{}/AI/runtimes/llamacpp-prism/actual/llama-server", self.h);
        let oficial = format!("{}/AI/runtimes/llamacpp/actual/llama-server", self.h);
        for (carpeta, datos) in gguf {
            // Un salto de línea cambiaría lo que casan las expresiones de `$`.
            let expandidos: Vec<String> = datos.pesos.iter().map(|p| self.expandir(p)).collect();
            if carpeta.contains('\n') || expandidos.iter().any(|p| p.contains('\n')) {
                return None;
            }
            let ident = id_desde_carpeta(carpeta);
            let perfil = perfiles.get(&ident);
            let (pesos, ambiguo) = elige_pesos(&expandidos, perfil, carpeta, |r| self.expandir(r))?;
            if pesos.is_none() && !ambiguo {
                continue;
            }
            // Un enlace a otro almacenamiento: ni se mide ni se lee su cabecera.
            if pesos.as_deref().is_some_and(|ruta| self.no_responde(ruta)) {
                continue;
            }
            let es_bonsai = carpeta.to_lowercase().contains("bonsai");
            let binario = if es_bonsai {
                fork.clone()
            } else if es_archivo(&oficial) {
                oficial.clone()
            } else {
                LLAMA_HOMEBREW.to_owned()
            };
            let mmproj_perfil = perfil.and_then(|p| p.get("mmproj"));
            let mut e = Map::new();
            e.insert("motor".into(), "llamacpp".into());
            e.insert("requiere_fork".into(), es_bonsai.into());
            e.insert("binario".into(), binario.clone().into());
            e.insert("contexto".into(), contexto_de(&ident, perfil)?.into());
            e.insert(
                "vision".into(),
                (datos.mmproj.is_some() || verdadero(mmproj_perfil)).into(),
            );
            e.insert(
                "origen".into(),
                if perfil.is_some() {
                    "perfil"
                } else {
                    "escaneo"
                }
                .into(),
            );
            if let Some(pesos) = &pesos {
                // Un GGUF repartido se carga por el primero, pero ocupa lo que suman todos.
                let bytes = pesos_estado::trozos(pesos)
                    .iter()
                    .filter_map(|t| fs::metadata(t).ok())
                    .map(|m| m.len())
                    .sum();
                let (kv, fuente) = gguf::kv_por_token_de(&ident, Some(pesos))?;
                e.insert("pesos".into(), pesos.as_str().into());
                e.insert("pesos_gib".into(), gib(bytes, 2)?.into());
                e.insert("kv_kib_por_token".into(), kv.into());
                e.insert("kv_fuente".into(), fuente.into());
            }
            if ambiguo {
                e.insert("ambiguo".into(), true.into());
                e.insert("candidatos".into(), json!(datos.pesos));
            }
            let mm = if verdadero(mmproj_perfil) {
                Some(mmproj_perfil?.as_str()?)
            } else {
                datos.mmproj.as_deref()
            };
            if let Some(mm) = mm {
                e.insert("mmproj".into(), self.expandir(mm).into());
            }
            e.insert("parallel_slots".into(), 1.into());
            self.completar(&mut e, &ident, perfil, datos)?;
            if binario == oficial && es_archivo(LLAMA_HOMEBREW) {
                let mut respaldo = e.clone();
                respaldo.insert("binario".into(), LLAMA_HOMEBREW.into());
                e.insert("respaldo".into(), Value::Object(respaldo));
            }
            catalogo.insert(ident, Value::Object(e));
        }
        Some(())
    }

    /// Lo que viene del perfil de Hermes o, sin él, los borradores, el muestreo del fabricante y
    /// los ajustes de la caché KV.
    fn completar(
        &self,
        e: &mut Entrada,
        ident: &str,
        perfil: Option<&Entrada>,
        datos: &escaneo::Gguf,
    ) -> Option<()> {
        if let Some(perfil) = perfil {
            for clave in CLAVES_PERFIL {
                let Some(v) = perfil.get(clave).filter(|v| !v.is_null()) else {
                    continue;
                };
                let v = match clave {
                    "draft_gguf" => self.expandir(v.as_str()?).into(),
                    "extra_args" => {
                        lista(Some(v))?;
                        v.clone()
                    }
                    _ => v.clone(),
                };
                e.insert(clave.into(), v);
            }
        } else {
            if !datos.borradores.is_empty() {
                e.insert("borradores_disponibles".into(), json!(datos.borradores));
            }
            if ident.contains("ornith") {
                e.insert(
                    "sampling".into(),
                    json!({"temperature": 0.6, "top_p": 0.95, "top_k": 20, "min_p": 0.0,
                           "presence_penalty": 0.0, "repetition_penalty": 1.0}),
                );
            } else if ident.contains("mimo") {
                e.insert(
                    "sampling".into(),
                    json!({"temperature": 0.6, "top_p": 0.95, "top_k": 20}),
                );
            }
            if ident == "mimo-v2.6-9b" {
                for (clave, valor) in kv_q8() {
                    e.entry(clave).or_insert(valor.into());
                }
            }
        }
        if ident == "ornith-1.5-9b" {
            for (clave, valor) in kv_q8() {
                e.insert(clave.into(), valor.into());
            }
        }
        Some(())
    }

    /// Los packs MLX: los de `PrismML` como variante `-mlx` con `mlx-serve`, el resto con `mlx_lm`.
    fn entradas_mlx(
        &self,
        catalogo: &mut Map<String, Value>,
        perfiles: &BTreeMap<String, Entrada>,
        mlx: &BTreeMap<String, escaneo::Mlx>,
    ) -> Option<()> {
        for (carpeta, datos) in mlx {
            if carpeta.contains('\n') {
                return None;
            }
            let mut ident = id_desde_carpeta(carpeta);
            if datos.prism {
                let principal = ident.clone();
                ident.push_str("-mlx");
                let Some(mut entrada) = self.entrada_mlx_serve(&ident, &datos.ruta)? else {
                    continue;
                };
                if let Some(p) = catalogo.get(&principal) {
                    let p = p.as_object()?;
                    // El original copia la entrada sin sus objetos anidados: con un respaldo dentro,
                    // los dos compartirían el mismo y lo que se le cambie después saldría dos veces.
                    if p.contains_key("respaldo") {
                        return None;
                    }
                    let mut respaldo = p.clone();
                    respaldo.shift_remove("compartido");
                    let contexto = respaldo
                        .get("contexto")
                        .map_or(Some(CONTEXTO_MLX_SERVE), Value::as_i64)?;
                    respaldo.insert("contexto".into(), contexto.min(CONTEXTO_MLX_SERVE).into());
                    entrada.insert("respaldo".into(), Value::Object(respaldo));
                    let origen = p.get("origen").cloned().unwrap_or_else(|| "escaneo".into());
                    entrada.insert("origen".into(), origen);
                }
                catalogo.insert(ident, Value::Object(entrada));
                continue;
            }
            if catalogo.contains_key(&ident) {
                ident.push_str("-mlx");
            }
            let contexto = contexto_de(&ident, perfiles.get(&ident))?;
            let entrada = json!({"motor": "mlx", "ruta": datos.ruta, "contexto": contexto,
                                 "vision": false, "origen": "escaneo"});
            catalogo.insert(ident, entrada);
        }
        Some(())
    }

    /// `entrada_mlx_serve(ident, ruta)`: `Some(None)` si el original devuelve `None`.
    #[expect(
        clippy::option_option,
        reason = "fuera, declinar; dentro, el `None` del original"
    )]
    fn entrada_mlx_serve(&self, ident: &str, ruta: &str) -> Option<Option<Entrada>> {
        let binario = format!("{}/AI/runtimes/mlx-serve/actual/mlx-serve", self.h);
        if !es_archivo(&binario) || leer_json(&format!("{ruta}/config.json"))?.is_none() {
            return Some(None);
        }
        let enlaces = format!("{}/.minimax/modelos-mlx", self.h);
        fs::create_dir_all(&enlaces).ok()?;
        let enlace = format!("{enlaces}/{ident}");
        let entorno = self.rutas.entorno();
        if entorno.real(&enlace) != entorno.real(ruta) {
            let tmp = format!("{enlace}.tmp");
            if fs::symlink_metadata(&tmp).is_ok() {
                fs::remove_file(&tmp).ok()?;
            }
            symlink(ruta, &tmp).ok()?;
            fs::rename(&tmp, &enlace).ok()?;
        }
        let pesos = escaneo::tamano_safetensors(ruta)?;
        let mut muestreo = Map::new();
        if let Some(Value::Object(g)) = leer_json(&format!("{ruta}/generation_config.json"))? {
            for clave in ["temperature", "top_p", "top_k"] {
                if let Some(v) = g.get(clave) {
                    muestreo.insert(clave.into(), v.clone());
                }
            }
        }
        let entrada = json!({
            "motor": "mlx-serve", "requiere_fork": false, "binario": binario, "ruta": enlace,
            "contexto": CONTEXTO_MLX_SERVE, "vision": false, "origen": "escaneo",
            "pesos_gib": gib(pesos, 2)?, "kv_kib_por_token": KV_KIB_MLX_SERVE,
            "kv_fuente": "tabla", "sampling": muestreo, "medir": false,
            "extra_args": ["--prefix-cache-disk", "8GB"],
        });
        Some(entrada.as_object().cloned())
    }

    /// LM Studio solo aporta modelos con su servidor en marcha. `Some(true)` si el original no
    /// publicaría ninguno (no está instalado o rechaza la conexión), `Some(false)` si podría.
    #[expect(
        clippy::case_sensitive_file_extension_comparisons,
        reason = "`str.endswith` del original distingue mayúsculas"
    )]
    fn lmstudio_apagado(&self) -> Option<bool> {
        let entorno = self.rutas.entorno();
        let valor = entorno
            .var_no_vacia("LMSTUDIO_HOME")
            .unwrap_or("~/.lmstudio");
        let raiz = entorno.absoluta(&self.expandir(valor));
        let en_ubicacion = || {
            let ruta = format!("{raiz}/.internal/app-install-location.json");
            let Some(Value::Object(u)) = leer_json(&ruta)? else {
                return Some(false);
            };
            let Some(Value::String(exe)) = u.get("path") else {
                return Some(false);
            };
            if !exe.starts_with('/') {
                return Some(false);
            }
            let mut actual = dirname(exe);
            while !actual.is_empty() && actual != "/" {
                if actual.ends_with(".app") && Path::new(actual).is_dir() {
                    return Some(true);
                }
                let siguiente = dirname(actual);
                if siguiente == actual {
                    // `//`: el original no sale nunca del bucle.
                    return None;
                }
                actual = siguiente;
            }
            Some(false)
        };
        let instalado = Path::new(&raiz).is_dir()
            || en_ubicacion()?
            || APPS_LMSTUDIO
                .iter()
                .any(|app| Path::new(&self.expandir(app)).is_dir());
        if !instalado {
            return Some(true);
        }
        let config = leer_json(&format!("{raiz}/.internal/http-server-config.json"))?;
        let puerto = match config {
            Some(Value::Object(c)) => match c.get("port") {
                None | Some(Value::Null | Value::Array(_) | Value::Object(_)) => 0,
                Some(Value::Bool(b)) => i64::from(*b),
                Some(Value::Number(n)) => entero_de(n)?,
                // `int("1234")` también vale: lo resuelve el original.
                Some(Value::String(_)) => return None,
            },
            _ => 0,
        };
        let puerto = u16::try_from(puerto)
            .ok()
            .filter(|p| *p >= 1024)
            .unwrap_or(PUERTO_LMSTUDIO);
        // Con un proxy (del entorno o del sistema), `urlopen` no va derecho al puerto.
        if entorno
            .variables()
            .iter()
            .any(|(k, v)| k.to_ascii_lowercase().ends_with("_proxy") && !v.is_empty())
        {
            return Some(false);
        }
        let proxy = Command::new("/usr/sbin/scutil")
            .arg("--proxy")
            .output()
            .ok()?;
        if !proxy.status.success()
            || String::from_utf8_lossy(&proxy.stdout).contains("HTTPEnable : 1")
        {
            return Some(false);
        }
        let direccion = SocketAddr::from((Ipv4Addr::LOCALHOST, puerto));
        Some(matches!(
            TcpStream::connect_timeout(&direccion, ESPERA_LMSTUDIO),
            Err(e) if e.kind() == ErrorKind::ConnectionRefused
        ))
    }

    /// El archivo de overrides: `MODELOS_OVERRIDES` o el que escribe el alta (`rutas.OVERRIDES`).
    fn ruta_overrides(&self) -> &str {
        self.rutas
            .entorno()
            .var_no_vacia("MODELOS_OVERRIDES")
            .unwrap_or_else(|| self.rutas.overrides())
    }

    /// `SALIDA`: el catálogo que se escribe.
    fn ruta_salida(&self) -> String {
        self.rutas
            .entorno()
            .var_no_vacia("MODELOS_CATALOGO_SALIDA")
            .map_or_else(
                || format!("{}/.minimax/modelos-locales.json", self.h),
                str::to_owned,
            )
    }

    /// `_pesos_sin_respuesta(entrada)`.
    fn pesos_sin_respuesta(&mut self, entrada: &Entrada) -> bool {
        let candidatos = entrada.get("candidatos").and_then(Value::as_array);
        let ruta = [entrada.get("pesos"), entrada.get("ruta")]
            .into_iter()
            .find(|v| verdadero(*v))
            .flatten()
            .or_else(|| candidatos.and_then(|c| c.first()))
            .and_then(Value::as_str)
            .map(|ruta| self.expandir(ruta));
        ruta.is_some_and(|ruta| self.no_responde(&ruta) || self.con_enlaces_sin_respuesta(&ruta))
    }

    /// `_publicados()`: los pesos y las carpetas que anuncia el catálogo que ya hay.
    fn leer_publicados(&self) -> BTreeSet<String> {
        let Some(Some(Value::Object(anterior))) = leer_json(&self.ruta_salida()) else {
            return BTreeSet::new();
        };
        let modelos = match anterior.get("modelos") {
            Some(Value::Object(modelos)) => modelos,
            Some(_) => return BTreeSet::new(),
            None => &anterior,
        };
        modelos
            .values()
            .flat_map(|e| [e.get("pesos"), e.get("ruta")])
            .filter_map(|r| r.and_then(Value::as_str).map(str::to_owned))
            .collect()
    }

    /// `catalogo_anterior()` y `entradas_sin_respuesta(…)`. Un ajuste que ya no existe no vuelve.
    fn previas(&mut self) -> Previas {
        let salida = self.ruta_salida();
        if !Path::new(&salida).exists() {
            return Previas::default();
        }
        let ilegible = Previas {
            ilegible: true,
            ..Previas::default()
        };
        let Some(Some(Value::Object(mut anterior))) = leer_json(&salida) else {
            return ilegible;
        };
        let mut anteriores = match anterior.get_mut("modelos").map(Value::take) {
            None => anterior,
            Some(Value::Object(modelos)) => modelos,
            Some(_) => return ilegible,
        };
        anteriores.retain(|_, entrada| entrada.is_object());
        let ajustados = match leer_json(self.ruta_overrides()) {
            Some(Some(Value::Object(ajustes))) => ajustes,
            _ => Map::new(),
        };
        let mut conservadas = Map::new();
        for (ident, valor) in &anteriores {
            let Value::Object(entrada) = valor else {
                continue;
            };
            let suya = entrada.get("origen").and_then(Value::as_str) != Some("override")
                || ajustados.contains_key(ident);
            if suya && !verdadero(entrada.get("proxy_externo")) && self.pesos_sin_respuesta(entrada)
            {
                conservadas.insert(ident.clone(), valor.clone());
            }
        }
        Previas {
            anteriores,
            conservadas,
            ilegible: false,
        }
    }

    /// Los overrides mandan siempre. Con uno cuyo almacenamiento no responde vale la entrada anterior,
    /// aunque el escaneo encuentre el modelo en otro sitio.
    fn overrides(
        &mut self,
        catalogo: &mut Map<String, Value>,
        registro: &Map<String, Value>,
        previas: &mut Previas,
    ) -> Option<()> {
        let ruta = self.ruta_overrides().to_owned();
        if !es_archivo(&ruta) {
            return Some(());
        }
        let todos = match leer_config(&ruta)? {
            Ok(m) => m,
            Err(error) => {
                self.aviso(&format!("  ⚠ overrides ilegibles ({error}); los ignoro"));
                return Some(());
            }
        };
        for (ident, cambios) in todos {
            let Value::Object(cambios) = cambios else {
                return None;
            };
            let mut entrada = match catalogo.get(&ident) {
                Some(e) => e.as_object()?.clone(),
                None => Map::new(),
            };
            entrada.extend(cambios);
            elegir_motor(&mut entrada)?;
            let pesos = ["pesos", "ruta"]
                .iter()
                .find_map(|c| entrada.get(*c).filter(|v| verdadero(Some(v))));
            let pesos = match pesos {
                None => String::new(),
                Some(v) => self.expandir(v.as_str()?),
            };
            if !pesos.is_empty() && self.no_responde(&pesos) {
                self.aviso(&format!(
                    "  ⚠ override «{ident}»: su almacenamiento no responde"
                ));
                if let Some(anterior) = previas.anteriores.get(&ident) {
                    previas.conservadas.insert(ident.clone(), anterior.clone());
                    catalogo.insert(ident, anterior.clone());
                }
                continue;
            }
            if pesos.is_empty() || !Path::new(&pesos).exists() {
                catalogo.shift_remove(&ident);
                self.aviso(&format!(
                    "  · override «{ident}» sin pesos en este Mac; no se publica"
                ));
                continue;
            }
            entrada.insert("origen".into(), "override".into());
            if verdadero(entrada.get("requiere_fork"))
                || entrada.get("motor").and_then(Value::as_str) != Some("llamacpp")
            {
                entrada.shift_remove("respaldo");
            }
            let omlx = motores::binario_activo(self.rutas, registro, "omlx").ok()?;
            if let Some(omlx) = omlx.filter(|r| !r.is_empty()) {
                if entrada.get("motor").and_then(Value::as_str) == Some("omlx") {
                    entrada.insert("binario".into(), omlx.clone().into());
                }
                if let Some(Value::Object(sub)) = entrada
                    .get_mut("motores")
                    .and_then(Value::as_object_mut)
                    .and_then(|m| m.get_mut("omlx"))
                {
                    sub.insert("binario".into(), omlx.into());
                }
            }
            catalogo.insert(ident, Value::Object(entrada));
        }
        Some(())
    }

    /// Servidores compartidos (los genera `modelos-servicios`).
    fn servicios(&mut self, catalogo: &mut Map<String, Value>) -> Option<()> {
        let ruta = self
            .rutas
            .entorno()
            .var_no_vacia("MODELOS_SERVICIOS")
            .map_or_else(
                || format!("{}/.config/modelos-locales/servicios.json", self.h),
                str::to_owned,
            );
        if !es_archivo(&ruta) {
            return Some(());
        }
        match leer_config(&ruta)? {
            Ok(todos) => {
                for (ident, srv) in todos {
                    if let Some(entrada) = catalogo.get_mut(&ident) {
                        entrada.as_object_mut()?.insert("compartido".into(), srv);
                    }
                }
            }
            Err(error) => self.aviso(&format!("  ⚠ servicios ilegibles ({error}); los ignoro")),
        }
        Some(())
    }

    /// `main()` tras `construir()`: lo que sale por stdout, o `None` para declinar.
    fn cerrar(&mut self, catalogo: &Map<String, Value>, modo: Modo) -> Option<String> {
        if !self.sin_respuesta.is_empty() && modo == Modo::Escribir {
            let n = self.sin_respuesta.iter().collect::<BTreeSet<_>>().len();
            self.aviso(&format!(
                "  ⚠ {n} ruta(s) en un almacenamiento que no responde; sus modelos se quedan como \
                 estaban hasta que vuelva"
            ));
        }
        if modo == Modo::Ver || catalogo.is_empty() {
            return self.listado(catalogo);
        }
        let salida = self.ruta_salida();
        fs::create_dir_all(carpeta_de(&salida)?).ok()?;
        let mut texto = volcar_con_sangria(&Value::Object(catalogo.clone()), 2);
        texto.push('\n');
        match fs::read(&salida) {
            Ok(previo) => {
                let previo = String::from_utf8(previo).ok()?;
                // El original lee con saltos universales: un `\r` lo decide él.
                if previo.contains('\r') {
                    return None;
                }
                if previo == texto {
                    return Some(String::new());
                }
            }
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            Err(_) => return None,
        }
        let tmp = format!("{salida}.tmp");
        fs::write(&tmp, &texto).ok()?;
        fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600)).ok()?;
        fs::rename(&tmp, &salida).ok()?;
        Some(format!(
            "  catálogo escrito: {} · {} modelos\n",
            salida.replace(&self.h, "~"),
            catalogo.len()
        ))
    }

    /// `--ver` (o un catálogo vacío): una línea por modelo.
    fn listado(&self, catalogo: &Map<String, Value>) -> Option<String> {
        let ancho = catalogo
            .keys()
            .map(|k| k.chars().count())
            .max()
            .unwrap_or(10);
        let mut texto = String::new();
        let ordenado: BTreeMap<&String, &Value> = catalogo.iter().collect();
        for (ident, d) in &ordenado {
            let d = d.as_object()?;
            let motor = d.get("motor")?.as_str()?;
            let contexto = match d.get("contexto")? {
                Value::String(s) => s.clone(),
                Value::Number(n) if !n.is_f64() => n.to_string(),
                _ => return None,
            };
            let origen = d.get("origen")?.as_str()?;
            let vision = if verdadero(d.get("vision")) {
                "visión"
            } else {
                "      "
            };
            let fork = if verdadero(d.get("requiere_fork")) {
                " [fork]"
            } else {
                ""
            };
            let aviso = if verdadero(d.get("ambiguo")) {
                " ⚠ AMBIGUO"
            } else {
                ""
            };
            let _ = writeln!(
                texto,
                "  {ident:<ancho$}  {motor:<9} ctx={contexto:<7} {vision}  ({origen}){fork}{aviso}"
            );
        }
        let _ = writeln!(texto, "\n  {} modelos", catalogo.len());
        if catalogo
            .values()
            .any(|d| verdadero(d.as_object().and_then(|d| d.get("ambiguo"))))
        {
            let overrides = self.ruta_overrides();
            let _ = writeln!(
                texto,
                "  ⚠ hay modelos ambiguos: elige los pesos en {}",
                overrides.replace(&self.h, "~")
            );
        }
        Some(texto)
    }
}

/// «motores» guarda lo propio de cada motor y `motor_elegido` elige: se vuelca el elegido.
fn elegir_motor(entrada: &mut Entrada) -> Option<()> {
    let Some(Value::Object(motores)) = entrada.get("motores") else {
        return Some(());
    };
    if motores.is_empty() {
        return Some(());
    }
    let pedido = ["motor_elegido", "motor"]
        .iter()
        .find_map(|c| entrada.get(*c).filter(|v| verdadero(Some(v))))
        .or_else(|| entrada.get("motor"));
    let elegido = match pedido {
        Some(Value::String(s)) if motores.contains_key(s) => s.clone(),
        Some(Value::Array(_) | Value::Object(_)) => return None,
        // Elegir otro para un modelo que ve imágenes depende de sus pruebas de visión: lo decide el original.
        _ if verdadero(entrada.get("vision")) => return None,
        _ => mas_rapido(motores)?,
    };
    let Some(Value::Object(sub)) = motores.get(&elegido) else {
        return None;
    };
    // El original copia sus claves sin copiar los objetos: un respaldo que se cambie después
    // saldría cambiado también dentro de «motores».
    if matches!(sub.get("respaldo"), Some(Value::Object(_))) {
        return None;
    }
    let sub = sub.clone();
    entrada.extend(sub);
    entrada.insert("motor_elegido".into(), elegido.into());
    Some(())
}

/// El motor con más `tok_s_medido`; a igualdad, el primero por nombre. `None` si alguna velocidad no es un número: lo
/// resuelve el original.
fn mas_rapido(motores: &Entrada) -> Option<String> {
    let mut mejor: Option<(f64, &String)> = None;
    for (motor, propio) in motores {
        let velocidad = match propio.as_object()?.get("tok_s_medido") {
            None | Some(Value::Null) => 0.0,
            Some(v) => v.as_f64()?,
        };
        if mejor.is_none_or(|(v, nombre)| {
            velocidad
                .total_cmp(&v)
                .then_with(|| nombre.cmp(motor))
                .is_gt()
        }) {
            mejor = Some((velocidad, motor));
        }
    }
    mejor.map(|(_, motor)| motor.clone())
}

/// La caché KV en `q8_0` con flash attention (`AJUSTES_GGUF` y `AJUSTES_GGUF_FORZADOS`).
fn kv_q8() -> [(&'static str, &'static str); 3] {
    [
        ("cache_type_k", "q8_0"),
        ("cache_type_v", "q8_0"),
        ("flash_attn", "on"),
    ]
}

/// Techo de contexto, argumentos con valor, ranuras y argumentos extra de los GGUF principales.
fn ajustar_gguf(catalogo: &mut Map<String, Value>) -> Option<()> {
    let (techo_id, techo) = CONTEXTO_MAX_GGUF;
    if let Some(e) = catalogo.get_mut(techo_id).and_then(Value::as_object_mut)
        && e.get("contexto").map_or(Some(0), Value::as_i64)? > techo
    {
        e.insert("contexto".into(), techo.into());
    }
    let valores = [
        ("--cache-ram", "4096"),
        ("--reasoning-budget", PRESUPUESTO_RAZONAMIENTO),
        ("--reasoning-budget-message", MENSAJE_PRESUPUESTO),
    ];
    for ident in PRINCIPALES {
        let Some(e) = catalogo.get_mut(ident) else {
            continue;
        };
        let e = e.as_object_mut()?;
        let mut extra = lista(e.get("extra_args"))?;
        for (bandera, valor) in valores {
            match extra.iter().position(|v| v.as_str() == Some(bandera)) {
                Some(i) if i + 1 < extra.len() => extra[i + 1] = valor.into(),
                _ => extra.extend(textos(&[bandera, valor])),
            }
        }
        e.insert("extra_args".into(), Value::Array(extra.clone()));
        if let Some(Value::Object(r)) = e.get_mut("respaldo") {
            r.insert("extra_args".into(), Value::Array(extra));
        }
    }
    for ident in PRINCIPALES {
        let Some(e) = catalogo.get_mut(ident) else {
            continue;
        };
        let e = e.as_object_mut()?;
        e.insert("parallel_slots".into(), 3.into());
        let mut extra = lista(e.get("extra_args"))?;
        if !contiene(&extra, "--kv-unified") && !contiene(&extra, "-kvu") {
            extra.push("--kv-unified".into());
            e.insert("extra_args".into(), Value::Array(extra));
        }
    }
    let (ident, args) = ARGS_EXTRA_GGUF;
    if let Some(e) = catalogo.get_mut(ident).and_then(Value::as_object_mut)
        && verdadero(e.get("vision"))
    {
        let mut extra = lista(e.get("extra_args"))?;
        if !contiene(&extra, args[0]) {
            extra.extend(textos(&args));
            e.insert("extra_args".into(), Value::Array(extra));
        }
    }
    Some(())
}

/// Tope global de razonamiento en todo GGUF no ambiguo, y lo mismo en su respaldo.
fn tope_de_razonamiento(
    catalogo: &mut Map<String, Value>,
    conservadas: &Map<String, Value>,
) -> Option<()> {
    for (_, entrada) in catalogo
        .iter_mut()
        .filter(|(ident, _)| !conservadas.contains_key(*ident))
    {
        let entrada = entrada.as_object_mut()?;
        if entrada.get("motor").and_then(Value::as_str) != Some("llamacpp")
            || verdadero(entrada.get("ambiguo"))
        {
            continue;
        }
        let mut extra = lista(entrada.get("extra_args"))?;
        if !contiene(&extra, "--reasoning-budget") {
            extra.extend(textos(&["--reasoning-budget", PRESUPUESTO_RAZONAMIENTO]));
        }
        if !contiene(&extra, "--reasoning-budget-message") {
            extra.extend(textos(&["--reasoning-budget-message", MENSAJE_PRESUPUESTO]));
        }
        entrada.insert("extra_args".into(), Value::Array(extra.clone()));
        if let Some(Value::Object(r)) = entrada.get_mut("respaldo")
            && r.get("motor").and_then(Value::as_str) == Some("llamacpp")
        {
            r.insert("extra_args".into(), Value::Array(extra));
        }
    }
    Some(())
}

/// `int(n)` de un número de JSON (hacia cero); `None` con un infinito.
fn entero_de(n: &serde_json::Number) -> Option<i64> {
    if let Some(i) = n.as_i64() {
        return Some(i);
    }
    let f = n.as_f64()?;
    if !f.is_finite() {
        return None;
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        reason = "solo importa si cae en el rango de puertos"
    )]
    Some(f.trunc().clamp(-1.0, 70_000.0) as i64)
}

/// `os.path.dirname(ruta)`.
fn dirname(ruta: &str) -> &str {
    let cabeza = &ruta[..ruta.rfind('/').map_or(0, |i| i + 1)];
    let sin_barras = cabeza.trim_end_matches('/');
    if sin_barras.is_empty() {
        cabeza
    } else {
        sin_barras
    }
}

/// `os.path.dirname(ruta)`; `None` si queda vacía (`os.makedirs("")` falla).
fn carpeta_de(ruta: &str) -> Option<&str> {
    let i = ruta.rfind('/')?;
    let cabeza = &ruta[..=i];
    let sin_barras = cabeza.trim_end_matches('/');
    Some(if sin_barras.is_empty() {
        cabeza
    } else {
        sin_barras
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_carpeta_es_la_de_dirname() {
        assert_eq!(carpeta_de("/a/b/c.json"), Some("/a/b"));
        assert_eq!(carpeta_de("/c.json"), Some("/"));
        assert_eq!(carpeta_de("a//c.json"), Some("a"));
        assert_eq!(carpeta_de("c.json"), None);
    }

    /// Un GGUF de un tensor, entero de verdad: un modelo es lo que dice su cabecera, no su nombre.
    fn gguf() -> Vec<u8> {
        let texto = |t: &str| {
            [
                &u64::try_from(t.len()).expect("corto").to_le_bytes()[..],
                t.as_bytes(),
            ]
            .concat()
        };
        let mut b = [
            &b"GGUF"[..],
            &3u32.to_le_bytes(),
            &1u64.to_le_bytes(),
            &1u64.to_le_bytes(),
        ]
        .concat();
        b.extend(texto("general.architecture"));
        b.extend(8u32.to_le_bytes());
        b.extend(texto("llama"));
        b.extend(texto("a"));
        b.extend(1u32.to_le_bytes());
        b.extend(8u64.to_le_bytes());
        b.extend([0; 12]);
        b.resize(b.len().div_ceil(32) * 32 + 32, 0);
        b
    }

    /// Lo mismo, en safetensors.
    fn safetensors() -> Vec<u8> {
        let tabla = br#"{"a":{"dtype":"F32","shape":[1],"data_offsets":[0,4]}}"#;
        [
            &u64::try_from(tabla.len()).expect("corto").to_le_bytes()[..],
            tabla,
            &[0; 4],
        ]
        .concat()
    }

    /// El catálogo que deja la orden con `anterior` ya escrito y los `overrides`, en un HOME de usar y
    /// tirar con un GGUF en `aqui` y en `ajustado`. Todo lo que cuelga de `/caido` no responde.
    fn catalogar(nombre: &str, anterior: &Value, overrides: &Value) -> Option<Map<String, Value>> {
        let base =
            std::env::temp_dir().join(format!("brida-catalogo-{}-{nombre}", std::process::id()));
        let casa = base.to_str().expect("ruta UTF-8").to_owned();
        let _ = fs::remove_dir_all(&base);
        for modelo in ["aqui", "ajustado"] {
            let carpeta = base.join("nvme/models").join(modelo);
            fs::create_dir_all(&carpeta).expect("carpeta");
            fs::write(carpeta.join("pesos.gguf"), gguf()).expect("pesos");
        }
        symlink("/caido/lejos", base.join("nvme/models/lejos")).expect("enlace");
        // Una copia MLX de un modelo cuyo GGUF está en el disco caído, y otra con sus archivos enlazados a él.
        for (modelo, enlazado) in [("Foo-MLX", false), ("Bar-MLX", true)] {
            let carpeta = base.join("nvme/models").join(modelo);
            fs::create_dir_all(&carpeta).expect("carpeta");
            let config = br#"{"quantization": {}}"#.to_vec();
            for (archivo, datos) in [("config.json", config), ("a.safetensors", safetensors())] {
                if enlazado {
                    symlink(format!("/caido/{archivo}"), carpeta.join(archivo)).expect("enlace");
                } else {
                    fs::write(carpeta.join(archivo), datos).expect("archivo");
                }
            }
        }
        let escribir = |ruta: &str, datos: &Value| {
            let texto = datos
                .as_str()
                .map_or_else(|| datos.to_string(), str::to_owned);
            fs::write(base.join(ruta), texto).expect("fixture");
        };
        escribir("salida.json", anterior);
        escribir("overrides.json", overrides);
        escribir(
            "servicios.json",
            &json!({"aqui": {"puerto": 8811}, "escaneado": {"puerto": 8812}}),
        );
        let vars = [
            ("HOME", casa.clone()),
            ("BRIDA_TMP", format!("{casa}/btmp")),
            ("GESTOR_PRUEBA", format!("{casa}/btmp/pruebas-gestor/p")),
            (
                "GESTOR_PRUEBA_RAIZ",
                format!("{casa}/btmp/pruebas-gestor/p/datos"),
            ),
            ("MODELOS_CATALOGO_SALIDA", format!("{casa}/salida.json")),
            ("MODELOS_OVERRIDES", format!("{casa}/overrides.json")),
            ("MODELOS_SERVICIOS", format!("{casa}/servicios.json")),
        ]
        .map(|(clave, valor)| (clave.to_owned(), valor));
        fs::create_dir_all(base.join("btmp/pruebas-gestor/p/datos")).expect("datos");
        // El registro de motores de verdad, sin el módulo de LM Studio: su servidor podría estar en marcha.
        fs::create_dir_all(base.join(".local/lib/gestor_modelos")).expect("paquete");
        fs::copy(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../gestor_modelos/motores.json"),
            base.join(".local/lib/gestor_modelos/motores.json"),
        )
        .expect("registro de motores");
        let entorno = brida_nucleo::Entorno::nuevo(BTreeMap::from(vars), casa.clone());
        let rutas = RutasBrida::resolver(&entorno).expect("rutas");
        let mut ctx = Contexto {
            rutas: &rutas,
            h: casa.clone(),
            modelos: format!("{casa}/nvme/models"),
            sin_respuesta: Vec::new(),
            publicados: BTreeSet::new(),
            inaccesible: |ruta, _, _| {
                ruta.starts_with("/caido")
                    || fs::read_link(ruta).is_ok_and(|r| r.starts_with("/caido"))
            },
            carpetas: None,
            err: String::new(),
        };
        let hecho = ctx
            .construir()
            .and_then(|catalogo| ctx.cerrar(&catalogo, Modo::Escribir));
        let salida = leer_json(&format!("{casa}/salida.json")).flatten();
        fs::remove_dir_all(&base).expect("limpieza");
        hecho?;
        salida?.as_object().cloned()
    }

    #[test]
    fn los_modelos_del_disco_caido_conservan_su_entrada_y_los_demas_se_rehacen() {
        let ajustado = json!({"motor": "llamacpp", "pesos": "/caido/ajustado.gguf", "origen": "override", "contexto": 7});
        let escaneado = json!({"motor": "llamacpp", "pesos": "/caido/x.gguf", "origen": "escaneo", "contexto": 8});
        let dudoso = json!({"motor": "llamacpp", "ambiguo": true, "candidatos": ["/caido/a.gguf"], "origen": "escaneo"});
        // Todo modelo ajustado queda con origen «override», aunque sus pesos los encontrara el escaneo.
        let sin_ruta = json!({"motor": "llamacpp", "pesos": "/caido/s.gguf", "origen": "override", "contexto": 9});
        let anterior = json!({
            "ajustado": ajustado, "escaneado": escaneado, "dudoso": dudoso,
            "retirado": {"motor": "llamacpp", "pesos": "/no-existe.gguf", "origen": "escaneo"},
            "ajuste-quitado": {"motor": "mlx", "ruta": "/caido/q", "origen": "override"},
            "ajuste-sin-ruta": sin_ruta,
            "ajeno": {"motor": "lmstudio", "proxy_externo": true, "ruta": "/caido/lm"},
        });
        let overrides = json!({"ajustado": {"pesos": "/caido/ajustado.gguf", "contexto": 7},
                               "sin-descargar": {"motor": "mlx", "ruta": "/caido/nunca"},
                               "ajuste-sin-ruta": {"contexto": 9}, "nunca-estuvo": {"contexto": 1}});
        let mut catalogo = catalogar("caido", &anterior, &overrides).expect("catálogo escrito");
        catalogo.shift_remove("foo").expect("la copia MLX");
        let aqui = catalogo
            .shift_remove("aqui")
            .expect("el del disco que responde");
        assert_eq!(aqui["compartido"], json!({"puerto": 8811}));
        // El puerto es el del registro también en las conservadas.
        let escaneado = json!({"motor": "llamacpp", "pesos": "/caido/x.gguf", "origen": "escaneo", "contexto": 8,
                               "compartido": {"puerto": 8812}});
        assert_eq!(
            Value::Object(catalogo),
            json!({"ajustado": ajustado, "escaneado": escaneado, "dudoso": dudoso, "ajuste-sin-ruta": sin_ruta})
        );
    }

    #[test]
    fn la_copia_de_otro_disco_no_se_queda_con_el_nombre_ni_se_pierde_la_de_archivos_enlazados() {
        let foo = json!({"motor": "llamacpp", "pesos": "/caido/foo.gguf", "origen": "escaneo"});
        let ruta = std::env::temp_dir().join(format!(
            "brida-catalogo-{}-nombres/nvme/models/Bar-MLX",
            std::process::id()
        ));
        let bar = json!({"motor": "mlx", "ruta": ruta, "origen": "escaneo", "contexto": 7});
        let anterior = json!({"foo": foo, "foo-mlx": {"motor": "mlx", "ruta": "/x"}, "bar": bar});
        let catalogo = catalogar("nombres", &anterior, &json!({})).expect("catálogo escrito");
        assert_eq!((&catalogo["foo"], &catalogo["bar"]), (&foo, &bar));
        assert_eq!(catalogo["foo-mlx"]["motor"], "mlx");
        assert_eq!(catalogo.len(), 5, "{:?}", catalogo.keys());
    }

    #[test]
    fn con_un_disco_caido_y_el_catalogo_anterior_roto_lo_decide_el_original() {
        let overrides = json!({"x": {"ruta": "/caido/x"}});
        assert!(catalogar("vacio", &json!({}), &overrides).is_some());
        assert!(catalogar("roto", &json!("{roto"), &overrides).is_none());
    }

    #[test]
    fn el_presupuesto_se_anade_sin_duplicar() {
        let mut catalogo = Map::new();
        catalogo.insert(
            "x".into(),
            json!({"motor": "llamacpp", "extra_args": ["--reasoning-budget", "100"],
                   "respaldo": {"motor": "llamacpp"}}),
        );
        tope_de_razonamiento(&mut catalogo, &Map::new());
        let extra = &catalogo["x"]["extra_args"];
        assert_eq!(extra[1], "100");
        assert_eq!(extra.as_array().map(Vec::len), Some(4));
        assert_eq!(&catalogo["x"]["respaldo"]["extra_args"], extra);
    }

    #[test]
    fn la_colision_mtplx_reserva_sufijos_estables() {
        let mut catalogo = Map::new();
        // Sin colisión: se conserva el identificador tal cual.
        assert_eq!(identificador_sin_colision("libre", &catalogo), "libre");
        // Otro motor ya ocupa el identificador: la primera carpeta MTPLX recibe `-2`.
        catalogo.insert("ocupado".into(), json!({"motor": "llamacpp"}));
        assert_eq!(
            identificador_sin_colision("ocupado", &catalogo),
            "ocupado-2"
        );
        // `-2` también ocupado: la siguiente carpeta recibe `-3`.
        catalogo.insert("ocupado-2".into(), json!({"motor": "mtplx"}));
        assert_eq!(
            identificador_sin_colision("ocupado", &catalogo),
            "ocupado-3"
        );
    }
}
