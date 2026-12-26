//! Resolución de versiones por red de `gestor_modelos/motores.py`: etiquetas y commits de GitHub,
//! releases con digest, ruedas de `PyPI` y el feed de uzu (`ultima_version`, `version_exacta`,
//! `etiqueta_exacta`, `desfase_fijada` y sus auxiliares).
//!
//! Toda consulta pasa por el rasgo [`Red`]: [`RedReal`] usa la sesión de `gh` para la API de
//! GitHub (y la anónima si `gh` no sirve) y HTTPS para lo demás; las pruebas inyectan una red fija.
//! [`Consultas`] guarda, como el original, los listados de etiquetas y releases de cada repo
//! durante [`CACHE_CANAL`].

use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::rc::Rc;
use std::time::{Duration, Instant};

use regex::Regex;
use serde_json::{Map, Value};

use super::error::ErrorMotor;
use super::estado::{pin_revertido, ruta_instalados, version_verificada, versiones_malas, vetada};
use super::instalacion::{
    asset_con_digest, digest_esperado_pypi, info_asset, rueda_pypi, version_anterior_buena,
};
use super::versiones::{
    AdmitePrerelease, CANAL_CONGELADA, CANAL_FIJADA, CANAL_VERIFICADA, ModoCanal,
    VERSIONADO_COMPILACIONES, attestacion_pep740_esperada, base_identidad, canal,
    casa_nombre_seguro, casa_version_estable, clave_version, congelada, es_commit, es_compilacion,
    es_sha256, identidad_version, nombre_etiqueta, notas_release, prefijo_etiqueta,
    release_es_estable, sin_v, ultima_verificada_de, version_de_etiqueta, version_del_canal,
    version_fijada_de,
};
use super::{catalogo, deteccion};
use crate::json_py::verdadero;
use crate::{RutasBrida, idioma};

/// Base de la API de GitHub (`API_GITHUB`).
pub const API_GITHUB: &str = "https://api.github.com/";
/// Vida de los listados de etiquetas y releases de una pasada (`CACHE_CANAL_S`).
pub const CACHE_CANAL: Duration = Duration::from_secs(300);
/// Tope de `latest.json` de uzu (`MAX_LATEST_JSON`).
const MAX_LATEST_JSON: usize = 64 * 1024;
const MOTOR_UZU: &str = "uzu";

/// Una consulta de red: JSON de una URL, o el cuerpo de un archivo pequeño con su URL final.
pub trait Red {
    /// `_get_json(url)`.
    ///
    /// # Errors
    ///
    /// [`ErrorMotor::Red`] con un HTTP de error, sin conexión o si el cuerpo no es JSON.
    fn get_json(&self, url: &str) -> Result<Value, ErrorMotor>;

    /// Hasta `limite` bytes del cuerpo de `url` y la URL final tras las redirecciones.
    ///
    /// # Errors
    ///
    /// [`ErrorMotor::Red`] con un HTTP de error o sin conexión.
    fn get_bytes(&self, url: &str, limite: usize) -> Result<(Vec<u8>, String), ErrorMotor>;

    /// El cuerpo de `url` para leerlo a trozos: la descarga de un artefacto. `plazo` acota la
    /// lectura del cuerpo entero.
    ///
    /// # Errors
    ///
    /// [`ErrorMotor::Red`] con un HTTP de error o sin conexión.
    fn abrir(&self, url: &str, plazo: Duration) -> Result<Box<dyn std::io::Read>, ErrorMotor>;

    /// `_peticion(url, cuerpo=...)`: el JSON de un POST.
    ///
    /// # Errors
    ///
    /// [`ErrorMotor::Red`] con un HTTP de error, sin conexión o si el cuerpo no es JSON.
    fn post_json(&self, url: &str, cuerpo: &Value) -> Result<Value, ErrorMotor>;
}

/// Etiquetas y releases (por etiqueta) de un repo, como `_listados`.
#[derive(Debug, Default)]
struct Listado {
    tags: Vec<Value>,
    releases: Map<String, Value>,
}

/// Listados por (repo, canal) con la hora en que se pidieron.
type CacheListados = HashMap<(String, ModoCanal), (Instant, Rc<Listado>)>;
/// Una release candidata: versión, release y asset con digest.
type Candidata = (String, Map<String, Value>, Map<String, Value>);

/// Las consultas de versión de un registro, con su red y su caché de listados.
pub struct Consultas<'a> {
    rutas: &'a RutasBrida,
    reg: &'a Map<String, Value>,
    red: &'a dyn Red,
    listados: RefCell<CacheListados>,
}

// ── Semántica de Python sobre JSON ─────────────────────────────────────────────────────────────

fn forma(que: &str) -> ErrorMotor {
    ErrorMotor::red(format!("respuesta no válida: {que}"))
}

/// `str(valor or "")`.
fn texto_o_vacio(valor: Option<&Value>) -> String {
    match valor {
        Some(v) if verdadero(Some(v)) => texto(Some(v)),
        _ => String::new(),
    }
}

/// `str(valor)`, con `None` → `"None"`.
fn texto(valor: Option<&Value>) -> String {
    match valor {
        None | Some(Value::Null) => "None".to_owned(),
        Some(Value::String(s)) => s.clone(),
        Some(Value::Bool(true)) => "True".to_owned(),
        Some(Value::Bool(false)) => "False".to_owned(),
        Some(otro) => otro.to_string(),
    }
}

/// `(valor or {})` antes de un `.get`: falso → vacío; un diccionario → él; otra cosa revienta.
fn dict_o_vacio<'v>(
    valor: Option<&'v Value>,
    que: &str,
) -> Result<Option<&'v Map<String, Value>>, ErrorMotor> {
    match valor {
        Some(v) if verdadero(Some(v)) => v.as_object().map(Some).ok_or_else(|| forma(que)),
        _ => Ok(None),
    }
}

/// `(valor or {}).get(clave)`.
fn campo<'v>(
    valor: Option<&'v Value>,
    clave: &str,
    que: &str,
) -> Result<Option<&'v Value>, ErrorMotor> {
    Ok(dict_o_vacio(valor, que)?.and_then(|d| d.get(clave)))
}

/// Un objeto obligatorio (lo que el original usa con `.get` directo).
fn dict<'v>(valor: &'v Value, que: &str) -> Result<&'v Map<String, Value>, ErrorMotor> {
    valor.as_object().ok_or_else(|| forma(que))
}

/// `valor or []` antes de iterar: falso → nada; una lista → sus elementos; otra cosa revienta.
fn lista_o_vacia<'v>(valor: Option<&'v Value>, que: &str) -> Result<&'v [Value], ErrorMotor> {
    match valor {
        Some(v) if verdadero(Some(v)) => v.as_array().map(Vec::as_slice).ok_or_else(|| forma(que)),
        _ => Ok(&[]),
    }
}

/// `m["clave"]` convertido con `str()`; si falta, `KeyError`.
fn obligatorio(m: &Map<String, Value>, clave: &str) -> Result<String, ErrorMotor> {
    m.get(clave)
        .map(|v| texto(Some(v)))
        .ok_or_else(|| ErrorMotor::red(format!("falta «{clave}»")))
}

/// `m.get("nombre", ident)`.
fn nombre_o(m: &Map<String, Value>, ident: &str) -> String {
    m.get("nombre")
        .map_or_else(|| ident.to_owned(), |v| texto(Some(v)))
}

/// `repo.split("/")[1]`.
fn nombre_repo(repo: &str) -> Result<&str, ErrorMotor> {
    repo.split('/')
        .nth(1)
        .ok_or_else(|| ErrorMotor::red(format!("repo sin «/»: {repo}")))
}

/// `re.compile(origen["asset"])` para usar con `fullmatch`.
fn patron_asset(origen: &Map<String, Value>) -> Result<Regex, ErrorMotor> {
    let patron = obligatorio(origen, "asset")?;
    Regex::new(&format!(r"\A(?:{patron})\z"))
        .map_err(|e| ErrorMotor::red(format!("patrón de asset no válido: {e}")))
}

/// El primer elemento de clave máxima (`max(..., key=...)` de Python se queda con el primero).
fn primero_maximo<T, K: Ord>(
    items: impl IntoIterator<Item = T>,
    clave: impl Fn(&T) -> K,
) -> Option<T> {
    let mut mejor: Option<(K, T)> = None;
    for item in items {
        let k = clave(&item);
        if mejor.as_ref().is_none_or(|(km, _)| k > *km) {
            mejor = Some((k, item));
        }
    }
    mejor.map(|(_, item)| item)
}

/// `c-<corto>` o `c-<corto>+sufijo` → `corto`; otra cosa → `""`.
fn commit_corto(version: &str) -> String {
    static RE: std::sync::OnceLock<Option<Regex>> = std::sync::OnceLock::new();
    let casa = RE
        .get_or_init(|| Regex::new(r"\Ac-[0-9a-f]{7,40}(\+[A-Za-z0-9.-]+)?\z").ok())
        .as_ref()
        .is_some_and(|re| re.is_match(version));
    if casa {
        base_identidad(version).get(2..).unwrap_or("").to_owned()
    } else {
        String::new()
    }
}

fn con_campos(mut info: Map<String, Value>, extra: &[(&str, Value)]) -> Map<String, Value> {
    for (k, v) in extra {
        info.insert((*k).to_owned(), v.clone());
    }
    info
}

/// `_bytes_cadena(origen)`: lo que baja un motor que se compila aquí.
fn bytes_cadena(origen: &Map<String, Value>) -> i64 {
    origen
        .get("compilacion")
        .and_then(|c| c.get("cadena"))
        .and_then(|c| c.get("bytes"))
        .and_then(Value::as_i64)
        .unwrap_or(0)
}

fn ficha_commit(
    origen: &Map<String, Value>,
    repo: &str,
    version: &str,
    commit: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let mut f = Map::new();
    f.insert("version".to_owned(), Value::from(version));
    f.insert(
        "asset".to_owned(),
        Value::from(format!("{}-{version}", nombre_repo(repo)?)),
    );
    f.insert("tipo".to_owned(), Value::from("github-commit"));
    f.insert(
        "url".to_owned(),
        Value::from(format!("https://github.com/{repo}/commit/{commit}")),
    );
    f.insert("tam".to_owned(), Value::from(bytes_cadena(origen)));
    f.insert("sha256".to_owned(), Value::Null);
    f.insert("commit".to_owned(), Value::from(commit));
    f.insert("publicada".to_owned(), Value::Null);
    Ok(f)
}

impl std::fmt::Debug for Consultas<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Consultas").finish_non_exhaustive()
    }
}

impl<'a> Consultas<'a> {
    /// Consultas sobre `reg` (el registro ya cargado) con la red `red`.
    pub fn new(rutas: &'a RutasBrida, reg: &'a Map<String, Value>, red: &'a dyn Red) -> Self {
        Self {
            rutas,
            reg,
            red,
            listados: RefCell::new(HashMap::new()),
        }
    }

    /// `limpiar_cache_canal()`: una pasada nueva ve etiquetas y releases recién publicados.
    pub fn limpiar_cache_canal(&self) {
        self.listados.borrow_mut().clear();
    }

    fn sha_de_commit(&self, repo: &str, referencia: &str) -> Result<String, ErrorMotor> {
        let datos = self.red.get_json(&format!(
            "https://api.github.com/repos/{repo}/commits/{referencia}"
        ))?;
        Ok(texto_o_vacio(campo(Some(&datos), "sha", "commit")?).to_lowercase())
    }

    fn malos(&self, ident: &str) -> Result<BTreeSet<String>, ErrorMotor> {
        versiones_malas(self.rutas, ident)
    }

    fn vetada(
        &self,
        version: &str,
        malos: &BTreeSet<String>,
        ident: Option<&str>,
    ) -> Result<bool, ErrorMotor> {
        vetada(self.rutas, self.reg, version, malos, ident)
    }

    fn instalados(&self) -> Option<Value> {
        crate::util::leer_json(Path::new(&ruta_instalados(self.rutas)))
    }

    /// La fila de `ident` en `motores-instalados.json` (`(leer_json(...) or {}).get(ident) or {}`).
    fn fila_instalada(&self, ident: &str) -> Result<Map<String, Value>, ErrorMotor> {
        let todo = self.instalados();
        let fila = campo(todo.as_ref(), ident, "motores-instalados.json")?;
        Ok(dict_o_vacio(fila, "fila de motores-instalados.json")?
            .cloned()
            .unwrap_or_default())
    }

    // ── Etiquetas de GitHub ───────────────────────────────────────────────────────────────────

    fn listados(&self, repo: &str, canal_modo: ModoCanal) -> Result<Rc<Listado>, ErrorMotor> {
        let clave = (repo.to_owned(), canal_modo);
        if let Some((cuando, datos)) = self.listados.borrow().get(&clave)
            && cuando.elapsed() < CACHE_CANAL
        {
            return Ok(Rc::clone(datos));
        }
        let tags = self.red.get_json(&format!(
            "https://api.github.com/repos/{repo}/tags?per_page=100"
        ))?;
        // La lista de releases solo aporta fecha y notas: sin ella, la etiqueta vale.
        let rels = self
            .red
            .get_json(&format!(
                "https://api.github.com/repos/{repo}/releases?per_page=100"
            ))
            .unwrap_or_else(|_| Value::Array(Vec::new()));
        let mut releases = Map::new();
        for rel in rels.as_array().map_or(&[][..], Vec::as_slice) {
            if let Some(obj) = rel.as_object()
                && verdadero(obj.get("tag_name"))
            {
                releases.insert(texto(obj.get("tag_name")), rel.clone());
            }
        }
        let datos = Rc::new(Listado {
            tags: tags.as_array().cloned().unwrap_or_default(),
            releases,
        });
        self.listados
            .borrow_mut()
            .insert(clave, (Instant::now(), Rc::clone(&datos)));
        Ok(datos)
    }

    fn nombre_tag(tag: &Value) -> Result<String, ErrorMotor> {
        Ok(texto_o_vacio(campo(Some(tag), "name", "etiqueta")?))
    }

    fn release_de(listado: &Listado, nombre: &str) -> Map<String, Value> {
        listado
            .releases
            .get(nombre)
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default()
    }

    /// `_etiquetas_utiles`: con el `prefijo_etiqueta` del origen, nombre seguro, del canal y sin
    /// release en borrador (ni pre-release fuera de Beta).
    fn etiquetas_utiles(
        &self,
        origen: &Map<String, Value>,
        canal_modo: ModoCanal,
    ) -> Result<Vec<Value>, ErrorMotor> {
        let prefijo = prefijo_etiqueta(origen);
        let listado = self.listados(&obligatorio(origen, "repo")?, canal_modo)?;
        let mut res = Vec::new();
        for tag in &listado.tags {
            let nombre = Self::nombre_tag(tag)?;
            let version = version_de_etiqueta(Some(origen), &nombre);
            if !nombre.starts_with(prefijo)
                || !casa_nombre_seguro(&nombre)
                || !version_del_canal(&version, canal_modo)
            {
                continue;
            }
            let rel = Self::release_de(&listado, &nombre);
            if !rel.is_empty()
                && (verdadero(rel.get("draft"))
                    || (verdadero(rel.get("prerelease")) && canal_modo == ModoCanal::Estable))
            {
                continue;
            }
            res.push(tag.clone());
        }
        Ok(res)
    }

    /// `_info_etiqueta`: commit verificado (una etiqueta movida falla cerrado), release y notas.
    fn info_etiqueta(
        &self,
        m: &Map<String, Value>,
        repo: &str,
        tag: &Value,
        canal_modo: ModoCanal,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let nombre = texto(dict(tag, "etiqueta")?.get("name"));
        let rel = Self::release_de(&*self.listados(repo, canal_modo)?, &nombre);
        let declarado = texto_o_vacio(campo(
            dict(tag, "etiqueta")?.get("commit"),
            "sha",
            "commit",
        )?)
        .to_lowercase();
        let commit = self.sha_de_commit(repo, &nombre)?;
        let n = obligatorio(m, "nombre")?;
        if !es_commit(&commit) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {nombre}: no se pudo resolver el commit de la etiqueta; no se instala"
            )));
        }
        if !declarado.is_empty() && declarado != commit {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {nombre}: la etiqueta apunta a {} y el commit es {}; se movió, no se instala",
                declarado.chars().take(12).collect::<String>(),
                &commit[..12]
            )));
        }
        let url = if rel.is_empty() {
            format!("https://github.com/{repo}/tree/{nombre}")
        } else {
            format!("https://github.com/{repo}/releases/tag/{nombre}")
        };
        let rel_valor = Value::Object(rel.clone());
        let mut f = Map::new();
        let origen = m.get("origen").and_then(Value::as_object);
        f.insert(
            "version".to_owned(),
            Value::from(version_de_etiqueta(origen, &nombre)),
        );
        f.insert(
            "asset".to_owned(),
            Value::from(format!("{}-{nombre}", nombre_repo(repo)?)),
        );
        f.insert("tipo".to_owned(), Value::from("github-tag"));
        f.insert("url".to_owned(), Value::from(url));
        f.insert("tam".to_owned(), Value::from(0));
        f.insert("sha256".to_owned(), Value::Null);
        f.insert("commit".to_owned(), Value::from(commit));
        f.insert(
            "publicada".to_owned(),
            rel.get("published_at").cloned().unwrap_or(Value::Null),
        );
        f.insert(
            "notas".to_owned(),
            notas_release(&rel_valor).map_or(Value::Null, Value::Object),
        );
        Ok(f)
    }

    /// `_etiqueta_exacta`: la ficha de una etiqueta concreta, tenga release o no.
    fn etiqueta_exacta_de(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        version: &str,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let repo = obligatorio(origen, "repo")?;
        let nombre = nombre_etiqueta(origen, version);
        let version = nombre
            .strip_prefix(prefijo_etiqueta(origen))
            .unwrap_or(&nombre);
        let n = obligatorio(m, "nombre")?;
        if !casa_nombre_seguro(&nombre) || !version_del_canal(version, ModoCanal::ConBeta) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: «{version}» no es una etiqueta válida"
            )));
        }
        let listado = self.listados(&repo, ModoCanal::ConBeta)?;
        let mut tag = None;
        for t in &listado.tags {
            if Self::nombre_tag(t)? == nombre {
                tag = Some(t.clone());
                break;
            }
        }
        let Some(tag) = tag else {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: la etiqueta {nombre} no existe en {repo}"
            )));
        };
        if verdadero(Self::release_de(&listado, &nombre).get("draft")) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {nombre}: la release está en borrador; no se instala"
            )));
        }
        self.info_etiqueta(m, &repo, &tag, ModoCanal::ConBeta)
    }

    fn ficha(&self, ident: &str) -> (String, Map<String, Value>, Map<String, Value>) {
        let ident = catalogo::resolver(self.reg, ident);
        let m = self
            .reg
            .get(&ident)
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        let origen = m
            .get("origen")
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        (ident, m, origen)
    }

    /// `etiqueta_exacta(ident, version)`: una versión concreta de un motor de etiquetas.
    ///
    /// # Errors
    ///
    /// `SinMotor` si el origen no es una etiqueta de GitHub o la etiqueta no vale; `Red` si la
    /// consulta falla.
    pub fn etiqueta_exacta(
        &self,
        ident: &str,
        version: &str,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let (ident, m, origen) = self.ficha(ident);
        if origen.get("tipo").and_then(Value::as_str) != Some("github-tag") {
            return Err(ErrorMotor::sin_motor(format!(
                "{}: su origen no es una etiqueta de GitHub; no admite versión elegida",
                nombre_o(&m, &ident)
            )));
        }
        self.etiqueta_exacta_de(&m, &origen, version)
    }

    /// `version_exacta(ident, version)`: cualquier versión concreta del registro, para la
    /// reprueba de un veto, con la integridad de cada vía.
    ///
    /// # Errors
    ///
    /// `SinMotor` si la versión no vale o la fuente no la confirma; `Red` si la consulta falla.
    pub fn version_exacta(
        &self,
        ident: &str,
        version: &str,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let (ident, m, origen) = self.ficha(ident);
        let nombre = nombre_o(&m, &ident);
        if !casa_nombre_seguro(version) || version.contains("..") {
            return Err(ErrorMotor::sin_motor(format!(
                "{nombre}: «{version}» no es un nombre de versión válido"
            )));
        }
        match origen.get("tipo").and_then(Value::as_str) {
            Some("github-tag") => self.etiqueta_exacta_de(&m, &origen, version),
            Some("github-commit") => {
                let corto = commit_corto(version);
                if corto.is_empty() {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{nombre}: {version} no es un commit corto de este motor"
                    )));
                }
                let repo = obligatorio(&origen, "repo")?;
                let sha = self.sha_de_commit(&repo, &corto)?;
                if !es_commit(&sha) || !sha.starts_with(&corto) {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{nombre} {version}: GitHub no confirma el commit; no se reprueba"
                    )));
                }
                ficha_commit(&origen, &repo, version, &sha)
            }
            Some("github-release") => {
                self.release_exacta(&m, &origen, &patron_asset(&origen)?, version)
            }
            Some("pypi") => {
                let paquete = obligatorio(&origen, "paquete")?;
                let v = sin_v(version.strip_prefix('v').unwrap_or(version));
                if !casa_version_estable(&v) {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{nombre}: {version} no es una versión estable de PyPI"
                    )));
                }
                let datos = self
                    .red
                    .get_json(&format!("https://pypi.org/pypi/{paquete}/{v}/json"))?;
                let datos = dict(&datos, "PyPI")?;
                if texto_o_vacio(campo(datos.get("info"), "version", "PyPI")?) != v {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{nombre}: PyPI no devuelve la versión {v}; no se reprueba"
                    )));
                }
                let mut info =
                    rueda_pypi(&m, &paquete, &v, lista_o_vacia(datos.get("urls"), "PyPI")?)?;
                let sha = digest_esperado_pypi(&m, &origen, &info)?;
                info.insert("sha256".to_owned(), Value::from(sha));
                Ok(info)
            }
            otro => Err(ErrorMotor::sin_motor(format!(
                "{nombre}: origen «{}» sin versión exacta que reprobar",
                otro.map_or_else(|| texto(origen.get("tipo")), str::to_owned)
            ))),
        }
    }

    /// `_ultima_etiqueta`: la última etiqueta estable del canal, también sin release.
    fn ultima_etiqueta(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        malos: &BTreeSet<String>,
        canal_modo: ModoCanal,
        ident: Option<&str>,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let repo = obligatorio(origen, "repo")?;
        let version = |t: &Value| version_de_etiqueta(Some(origen), &texto(t.get("name")));
        let utiles: Vec<Value> = self
            .etiquetas_utiles(origen, canal_modo)?
            .into_iter()
            .filter(|t| {
                let v = version(t);
                !malos.contains(&v) && !malos.contains(&sin_v(&v))
            })
            .collect();
        if let Some(mejor) = primero_maximo(utiles, |t| clave_version(&version(t))) {
            return self.info_etiqueta(m, &repo, &mejor, canal_modo);
        }
        let mut instalada = match ident {
            Some(i) if !i.is_empty() => deteccion::version_instalada(self.rutas, self.reg, i)?,
            _ => None,
        };
        if instalada.is_none()
            && let Some(i) = ident.filter(|i| !i.is_empty())
        {
            // Sin enlace «actual», la memoria del registro es la última que pasó el humo.
            instalada = self
                .fila_instalada(i)?
                .get("version")
                .filter(|v| verdadero(Some(v)))
                .map(|v| texto(Some(v)));
        }
        if let Some(inst) = instalada.filter(|v| !v.is_empty())
            && !self.vetada(&inst, malos, ident)?
        {
            match self.etiqueta_exacta_de(m, origen, &inst) {
                Ok(info) => {
                    return Ok(con_campos(
                        info,
                        &[
                            ("canal", Value::from("instalada")),
                            (
                                "motivo",
                                Value::from(
                                    "no hay etiquetas estables sin vetar; se mantiene la instalada",
                                ),
                            ),
                        ],
                    ));
                }
                Err(ErrorMotor::SinMotor(_)) => {}
                Err(otro) => return Err(otro),
            }
        }
        Err(ErrorMotor::sin_motor(format!(
            "{}: todas las etiquetas estables están anotadas como malas o no valen para el canal; no se instala ninguna",
            obligatorio(m, "nombre")?
        )))
    }

    // ── Commits fijados ───────────────────────────────────────────────────────────────────────

    /// `_commit_de_version`: el commit de 40 hexadecimales de una versión `c-<corto>` instalada.
    fn commit_de_version(
        &self,
        ident: &str,
        repo: &str,
        version: &str,
    ) -> Result<String, ErrorMotor> {
        let fila = self.fila_instalada(ident)?;
        let guardado = texto_o_vacio(fila.get("commit")).to_lowercase();
        if base_identidad(&texto_o_vacio(fila.get("version"))) == base_identidad(version)
            && es_commit(&guardado)
        {
            return Ok(guardado);
        }
        let corto = commit_corto(version);
        if corto.is_empty() {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident}: la versión anterior {version} no tiene un commit que resolver"
            )));
        }
        let resuelto = self.sha_de_commit(repo, &corto)?;
        if !es_commit(&resuelto) || !resuelto.starts_with(&corto) {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident}: GitHub no confirma el commit de la versión anterior {version}; no se ofrece"
            )));
        }
        Ok(resuelto)
    }

    /// `_commit_fijado`: un repo sin etiquetas se instala desde el commit fijado del registro (o
    /// del pin revertido), con la vuelta a la última buena si está vetado.
    fn commit_fijado(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        malos: &BTreeSet<String>,
        ident: Option<&str>,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let repo = obligatorio(origen, "repo")?;
        let vuelta = ident
            .filter(|i| !i.is_empty())
            .and_then(|i| pin_revertido(self.rutas, i));
        let commit = match &vuelta {
            Some(v) if !v.is_empty() => v.to_lowercase(),
            _ => texto_o_vacio(origen.get("commit")).to_lowercase(),
        };
        let n = obligatorio(m, "nombre")?;
        if !es_commit(&commit) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: el registro no fija un commit de 40 hexadecimales"
            )));
        }
        let version = identidad_version(m, &format!("c-{}", &commit[..7]))?;
        if self.vetada(&version, malos, ident)? {
            let propio = ident.unwrap_or("");
            let Some(anterior) =
                version_anterior_buena(self.rutas, self.reg, propio, malos, &version)?
            else {
                let revertido = if vuelta.as_deref().is_some_and(|v| !v.is_empty()) {
                    "; el pin ya se revirtió"
                } else {
                    ""
                };
                return Err(ErrorMotor::sin_motor(format!(
                    "{n} {version} está vetada y no hay una versión anterior buena instalada; no se instala{revertido}"
                )));
            };
            let commit_anterior =
                self.commit_de_version(propio, &repo, base_identidad(&anterior))?;
            return Ok(con_campos(
                ficha_commit(origen, &repo, &anterior, &commit_anterior)?,
                &[
                    ("canal", Value::from("anterior")),
                    (
                        "motivo",
                        Value::from(format!(
                            "{version} está vetada; se ofrece la última versión buena anterior"
                        )),
                    ),
                ],
            ));
        }
        if self.sha_de_commit(&repo, &commit)? != commit {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: GitHub no confirma el commit fijado; no se instala"
            )));
        }
        ficha_commit(origen, &repo, &version, &commit)
    }

    // ── PyPI ──────────────────────────────────────────────────────────────────────────────────

    /// Los datos de una versión exacta de `PyPI`, comprobando que es esa versión.
    fn pypi_exacta(
        &self,
        paquete: &str,
        version: &str,
        error: impl FnOnce() -> String,
    ) -> Result<Value, ErrorMotor> {
        let datos = self
            .red
            .get_json(&format!("https://pypi.org/pypi/{paquete}/{version}/json"))?;
        if texto_o_vacio(campo(dict(&datos, "PyPI")?.get("info"), "version", "PyPI")?) != version {
            return Err(ErrorMotor::sin_motor(error()));
        }
        Ok(datos)
    }

    /// `_rueda_anterior`: la última rueda buena anterior, solo con la integridad ya verificada.
    fn rueda_anterior(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        vetada: &str,
        malos: &BTreeSet<String>,
        ident: Option<&str>,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let paquete = obligatorio(origen, "paquete")?;
        let n = obligatorio(m, "nombre")?;
        let Some(anterior) =
            version_anterior_buena(self.rutas, self.reg, ident.unwrap_or(""), malos, vetada)?
        else {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {vetada}: anotada como mala y sin una versión anterior buena; no se instala"
            )));
        };
        let datos = self.pypi_exacta(&paquete, &anterior, || {
            format!("{n}: PyPI no devuelve la versión anterior {anterior}; no se ofrece")
        })?;
        let info = rueda_pypi(
            m,
            &paquete,
            &anterior,
            lista_o_vacia(dict(&datos, "PyPI")?.get("urls"), "PyPI")?,
        )?;
        let fila = self.fila_instalada(ident.unwrap_or(""))?;
        let esperado = if fila.get("version").and_then(Value::as_str) == Some(anterior.as_str()) {
            texto_o_vacio(fila.get("sha256")).to_lowercase()
        } else {
            String::new()
        };
        if verdadero(origen.get("sha256_rueda")) && esperado.is_empty() {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {anterior}: el pin de la rueda no cubre una versión anterior; no se ofrece"
            )));
        }
        if !esperado.is_empty()
            && info.get("sha256").and_then(Value::as_str) != Some(esperado.as_str())
        {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {anterior}: el sha256 publicado no coincide con el verificado; no se ofrece"
            )));
        }
        Ok(con_campos(
            info,
            &[
                ("canal", Value::from("anterior")),
                (
                    "motivo",
                    Value::from(format!(
                        "{vetada} está vetada; se ofrece la última versión buena anterior"
                    )),
                ),
            ],
        ))
    }

    /// Los archivos de `releases[version]` del JSON general de un paquete.
    fn archivos_de<'v>(
        releases: Option<&'v Map<String, Value>>,
        version: &str,
    ) -> Result<&'v [Value], ErrorMotor> {
        lista_o_vacia(releases.and_then(|r| r.get(version)), "PyPI")
    }

    /// `_ultima_pypi` con canal `fijada` o `congelada`: la release exacta del pin, o la última
    /// buena anterior si el pin está vetado (nunca con una congelación).
    fn pypi_pin(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        malos: &BTreeSet<String>,
        ident: Option<&str>,
        canal_m: &str,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let paquete = obligatorio(origen, "paquete")?;
        let n = obligatorio(m, "nombre")?;
        let Some(fijada) = version_fijada_de(Some(origen), &n)? else {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: el canal {canal_m} exige version_fijada"
            )));
        };
        let version = sin_v(&fijada);
        if !casa_version_estable(&version) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: version_fijada no es una versión estable"
            )));
        }
        if self.vetada(&version, malos, ident)? {
            if canal_m == CANAL_CONGELADA {
                return Err(ErrorMotor::sin_motor(format!(
                    "{n} {version}: anotada como mala"
                )));
            }
            return self.rueda_anterior(m, origen, &version, malos, ident);
        }
        let datos = self.pypi_exacta(&paquete, &version, || {
            format!("{n}: PyPI no devuelve la versión fijada {version}; no se instala")
        })?;
        rueda_pypi(
            m,
            &paquete,
            &version,
            lista_o_vacia(dict(&datos, "PyPI")?.get("urls"), "PyPI")?,
        )
    }

    /// `_ultima_pypi`: la versión de `PyPI` del canal con rueda para este Mac y su sha256.
    fn ultima_pypi(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        malos: &BTreeSet<String>,
        canal_modo: ModoCanal,
        ident: Option<&str>,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let paquete = obligatorio(origen, "paquete")?;
        let n = obligatorio(m, "nombre")?;
        let canal_m = canal(Some(origen))?;
        if canal_m == CANAL_FIJADA || canal_m == CANAL_CONGELADA {
            return self.pypi_pin(m, origen, malos, ident, canal_m);
        }
        let datos = self
            .red
            .get_json(&format!("https://pypi.org/pypi/{paquete}/json"))?;
        let datos = dict(&datos, "PyPI")?;
        let releases = dict_o_vacio(datos.get("releases"), "PyPI")?;
        let claves: Vec<&String> = releases.map_or_else(Vec::new, |r| r.keys().collect());
        if canal_m == CANAL_VERIFICADA {
            let Some(piso) = ultima_verificada_de(Some(origen), &n)? else {
                return Err(ErrorMotor::sin_motor(format!(
                    "{n}: el canal {CANAL_VERIFICADA} exige ultima_verificada"
                )));
            };
            let mut candidatas = Vec::new();
            for v in &claves {
                if version_del_canal(v, canal_modo) && !self.vetada(v, malos, ident)? {
                    candidatas.push((*v).clone());
                }
            }
            let version = primero_maximo(candidatas, |v| clave_version(v)).unwrap_or_default();
            if version.is_empty() || clave_version(&version) < clave_version(&piso) {
                let version = sin_v(&piso);
                if self.vetada(&version, malos, ident)? {
                    return self.rueda_anterior(m, origen, &version, malos, ident);
                }
                let datos = self.pypi_exacta(&paquete, &version, || {
                    format!("{n}: PyPI no devuelve la versión verificada {version}; no se instala")
                })?;
                return rueda_pypi(
                    m,
                    &paquete,
                    &version,
                    lista_o_vacia(dict(&datos, "PyPI")?.get("urls"), "PyPI")?,
                );
            }
            return rueda_pypi(
                m,
                &paquete,
                &version,
                Self::archivos_de(releases, &version)?,
            );
        }
        let version = if canal_modo == ModoCanal::ConBeta {
            let candidatas: Vec<String> = claves
                .iter()
                .filter(|v| version_del_canal(v, ModoCanal::ConBeta) && !malos.contains(**v))
                .map(|v| (*v).clone())
                .collect();
            primero_maximo(candidatas, |v| clave_version(v)).unwrap_or_default()
        } else {
            texto_o_vacio(campo(datos.get("info"), "version", "PyPI")?)
        };
        if !version_del_canal(&version, canal_modo) || self.vetada(&version, malos, ident)? {
            let mostrada = if version.is_empty() {
                "?"
            } else {
                version.as_str()
            };
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: la última versión de PyPI ({mostrada}) no vale para el canal o está anotada como mala"
            )));
        }
        rueda_pypi(
            m,
            &paquete,
            &version,
            Self::archivos_de(releases, &version)?,
        )
    }

    // ── Releases de GitHub ────────────────────────────────────────────────────────────────────

    /// `_release_exacta`: la release de una versión concreta, con su artefacto con digest.
    fn release_exacta(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        patron: &Regex,
        version: &str,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let etiqueta = nombre_etiqueta(origen, version);
        let version = sin_v(version);
        let repo = obligatorio(origen, "repo")?;
        let rel = self.red.get_json(&format!(
            "https://api.github.com/repos/{repo}/releases/tags/{etiqueta}"
        ))?;
        let rel = dict(&rel, "release")?;
        let n = obligatorio(m, "nombre")?;
        if verdadero(rel.get("draft")) {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {version}: la release está en borrador; no se instala"
            )));
        }
        // Quien numera sus compilaciones las publica todas como previas: fijada una por su
        // etiqueta, la marca no dice nada.
        let compilacion = m.get("versionado").and_then(Value::as_str)
            == Some(VERSIONADO_COMPILACIONES)
            && es_compilacion(&version);
        if verdadero(rel.get("prerelease")) && !compilacion {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {version}: la release está marcada como pre-release; no se instala"
            )));
        }
        let Some(a) = asset_con_digest(rel, patron) else {
            return Err(ErrorMotor::sin_motor(format!(
                "{n} {version}: la release no publica el artefacto con hash; no se instala"
            )));
        };
        let info = info_asset(rel, a, &version);
        // Fijada también la huella, manda la del registro: quien pudiera cambiar la release no
        // puede cambiar lo que se instala.
        if let Some(huella) = origen.get("sha256").filter(|h| verdadero(Some(h))) {
            let fijada = origen
                .get("version_fijada")
                .and_then(Value::as_str)
                .is_some_and(|f| sin_v(f) == version);
            if fijada && info.get("sha256") != Some(huella) {
                return Err(ErrorMotor::sin_motor(format!(
                    "{n} {version}: la release no es la que fija el registro; no se instala"
                )));
            }
        }
        Ok(info)
    }

    /// Las releases de un repo (las 20 últimas), cada una como objeto.
    fn releases_recientes(&self, repo: &str) -> Result<Vec<Map<String, Value>>, ErrorMotor> {
        let lista = self.red.get_json(&format!(
            "https://api.github.com/repos/{repo}/releases?per_page=20"
        ))?;
        let items: &[Value] = match &lista {
            Value::Array(a) => a,
            v if !verdadero(Some(v)) => &[],
            _ => return Err(forma("releases")),
        };
        items.iter().map(|r| dict(r, "release").cloned()).collect()
    }

    /// `_ultima_fijada`: la release del canal con pin, congelación o última verificada.
    fn ultima_fijada(
        &self,
        ident: &str,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        patron: &Regex,
        malos: &BTreeSet<String>,
        canal_modo: ModoCanal,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let canal_m = canal(Some(origen))?;
        let n = obligatorio(m, "nombre")?;
        let fijada = version_fijada_de(Some(origen), &n)?;
        let motivo = congelada(Some(origen), idioma::resolver(self.rutas.entorno()))?;
        if canal_m == CANAL_CONGELADA {
            let Some(fijada) = fijada else {
                return Err(ErrorMotor::sin_motor(format!(
                    "{n}: una congelación exige version_fijada"
                )));
            };
            return Ok(con_campos(
                self.release_exacta(m, origen, patron, &fijada)?,
                &[
                    ("canal", Value::from(CANAL_CONGELADA)),
                    ("motivo", motivo.map_or(Value::Null, Value::from)),
                ],
            ));
        }
        if canal_m == CANAL_FIJADA {
            let Some(fijada) = fijada else {
                return Err(ErrorMotor::sin_motor(format!(
                    "{n}: el canal fijado exige version_fijada"
                )));
            };
            if self.vetada(&fijada, malos, Some(ident))? {
                let Some(anterior) =
                    version_anterior_buena(self.rutas, self.reg, ident, malos, &sin_v(&fijada))?
                else {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{n} {fijada}: anotada como mala y sin una versión anterior buena"
                    )));
                };
                return Ok(con_campos(
                    self.release_exacta(m, origen, patron, &anterior)?,
                    &[
                        ("canal", Value::from("anterior")),
                        (
                            "motivo",
                            Value::from(format!(
                                "{fijada} está vetada; se ofrece la última versión buena anterior"
                            )),
                        ),
                    ],
                ));
            }
            return Ok(con_campos(
                self.release_exacta(m, origen, patron, &fijada)?,
                &[
                    ("canal", Value::from(CANAL_FIJADA)),
                    ("fijada", Value::from(fijada.as_str())),
                ],
            ));
        }
        self.fijada_verificada(ident, m, origen, patron, malos, canal_modo)
    }

    /// `_ultima_fijada` con canal `ultima-estable-verificada`: la mejor estable con digest, nunca
    /// por debajo de la última verificada, o la última buena anterior si esa está vetada.
    fn fijada_verificada(
        &self,
        ident: &str,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        patron: &Regex,
        malos: &BTreeSet<String>,
        canal_modo: ModoCanal,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let n = obligatorio(m, "nombre")?;
        let verificada = match version_verificada(self.rutas, self.reg, ident)? {
            Some(v) if !v.is_empty() => Some(v),
            _ => ultima_verificada_de(Some(origen), &n)?,
        };
        let Some(verificada) = verificada else {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: el canal {CANAL_VERIFICADA} exige ultima_verificada"
            )));
        };
        let compilaciones =
            m.get("versionado").and_then(Value::as_str) == Some(VERSIONADO_COMPILACIONES);
        if es_compilacion(&verificada) && !compilaciones {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: {verificada} no es una versión estable y el registro no declara compilaciones"
            )));
        }
        let repo = obligatorio(origen, "repo")?;
        let mut mejor: Option<Candidata> = None;
        for rel in self.releases_recientes(&repo)? {
            let etiqueta = texto_o_vacio(rel.get("tag_name"));
            let version = sin_v(&version_de_etiqueta(Some(origen), &etiqueta));
            if verdadero(rel.get("draft"))
                || malos.contains(&etiqueta)
                || malos.contains(&version)
                || (verdadero(rel.get("prerelease")) && canal_modo == ModoCanal::Estable)
                || !(version_del_canal(&version, canal_modo)
                    || (compilaciones && es_compilacion(&version)))
            {
                continue;
            }
            if let Some(a) = asset_con_digest(&rel, patron).cloned()
                && mejor
                    .as_ref()
                    .is_none_or(|(v, _, _)| clave_version(&version) > clave_version(v))
            {
                mejor = Some((version, rel, a));
            }
        }
        let canal_campos =
            |info: Map<String, Value>, verificada_final: &str, motivo: Option<&str>| {
                let mut extra = vec![
                    ("canal", Value::from(CANAL_VERIFICADA)),
                    ("verificada", Value::from(verificada_final)),
                ];
                if let Some(mo) = motivo {
                    extra.push(("motivo", Value::from(mo)));
                }
                con_campos(info, &extra)
            };
        if let Some((v, rel, a)) = &mejor
            && clave_version(v) >= clave_version(&verificada)
        {
            return Ok(canal_campos(info_asset(rel, a, v), &verificada, None));
        }
        if self.vetada(&verificada, malos, Some(ident))? {
            // La fijada (o la última verificada) está vetada: se ofrece la última buena anterior.
            let motivo_anterior =
                format!("{verificada} está vetada; se ofrece la última versión buena anterior");
            let info = if let Some((v, rel, a)) = &mejor {
                info_asset(rel, a, v)
            } else {
                let Some(anterior) = version_anterior_buena(
                    self.rutas,
                    self.reg,
                    ident,
                    malos,
                    &sin_v(&verificada),
                )?
                else {
                    return Err(ErrorMotor::sin_motor(format!(
                        "{n} {verificada}: está vetada y no hay una versión anterior buena instalada; no se instala"
                    )));
                };
                self.release_exacta(m, origen, patron, &anterior)?
            };
            let final_v = texto(info.get("version"));
            return Ok(canal_campos(info, &final_v, Some(&motivo_anterior)));
        }
        Ok(canal_campos(
            self.release_exacta(m, origen, patron, &verificada)?,
            &verificada,
            None,
        ))
    }

    /// `ultima_version(ident, canal_modo=...)`: la última versión del canal con su integridad.
    ///
    /// # Errors
    ///
    /// `SinMotor` si no hay nada que instalar; `Red` si una consulta falla o el motor no existe.
    pub fn ultima_version(
        &self,
        ident: &str,
        canal_modo: ModoCanal,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let m = self
            .reg
            .get(ident)
            .and_then(Value::as_object)
            .ok_or_else(|| ErrorMotor::red(format!("motor desconocido: {ident}")))?;
        let origen = dict_o_vacio(m.get("origen"), "origen")?
            .cloned()
            .unwrap_or_default();
        if ident == MOTOR_UZU {
            return self.ultima_uzu(m, &origen, canal_modo);
        }
        let tipo = origen.get("tipo").and_then(Value::as_str);
        if matches!(tipo, Some("github-tag" | "github-commit" | "pypi")) {
            let malos = self.malos(ident)?;
            return match tipo {
                Some("github-commit") => self.commit_fijado(m, &origen, &malos, Some(ident)),
                Some("github-tag") => {
                    self.ultima_etiqueta(m, &origen, &malos, canal_modo, Some(ident))
                }
                _ => self.ultima_pypi(m, &origen, &malos, canal_modo, Some(ident)),
            };
        }
        let n = obligatorio(m, "nombre")?;
        if tipo != Some("github-release") {
            return Err(ErrorMotor::sin_motor(format!(
                "{n}: origen «{}» no admite instalación automática",
                texto(origen.get("tipo"))
            )));
        }
        let patron = patron_asset(&origen)?;
        let malos = self.malos(ident)?;
        let canal_m = canal(Some(&origen))?;
        if [CANAL_FIJADA, CANAL_CONGELADA, CANAL_VERIFICADA].contains(&canal_m) {
            return self.ultima_fijada(ident, m, &origen, &patron, &malos, canal_modo);
        }
        for rel in self.releases_recientes(&obligatorio(&origen, "repo")?)? {
            let etiqueta = texto_o_vacio(rel.get("tag_name"));
            let version = version_de_etiqueta(Some(&origen), &etiqueta);
            if verdadero(rel.get("draft")) || malos.contains(&version) {
                continue;
            }
            if canal_modo == ModoCanal::Estable {
                // Un prefijo de etiqueta del registro (Magnitude) se quita antes de juzgar el canal.
                let mut para_canal = rel.clone();
                para_canal.insert("tag_name".to_owned(), Value::from(version));
                if !release_es_estable(&Value::Object(para_canal), AdmitePrerelease::No) {
                    continue;
                }
            }
            if let Some(a) = asset_con_digest(&rel, &patron) {
                return Ok(info_asset(&rel, a, &texto(rel.get("tag_name"))));
            }
        }
        Err(ErrorMotor::sin_motor(format!(
            "{n}: no hay ninguna release estable con hash publicado; no se instala"
        )))
    }

    /// `desfase_fijada(ident)`: para un pin de `PyPI`, la última estable posterior a
    /// `version_fijada` con rueda para este Mac (el aviso de «versión fijada atrasada»).
    ///
    /// # Errors
    ///
    /// `Red` si la consulta falla; `VetosIlegibles` si los vetos no son fiables.
    pub fn desfase_fijada(&self, ident: &str) -> Result<Option<Map<String, Value>>, ErrorMotor> {
        let (_, m, origen) = self.ficha(ident);
        let nombre = match m.get("nombre") {
            Some(v) if verdadero(Some(v)) => texto(Some(v)),
            _ => ident.to_owned(),
        };
        let Ok(canal_m) = canal(Some(&origen)) else {
            return Ok(None);
        };
        if canal_m != CANAL_FIJADA || origen.get("tipo").and_then(Value::as_str) != Some("pypi") {
            return Ok(None);
        }
        let fijada = match version_fijada_de(Some(&origen), &nombre) {
            Ok(Some(f)) => f,
            Ok(None) | Err(ErrorMotor::SinMotor(_)) => return Ok(None),
            Err(otro) => return Err(otro),
        };
        let Some(paquete) = origen
            .get("paquete")
            .and_then(Value::as_str)
            .filter(|p| !p.is_empty())
        else {
            return Ok(None);
        };
        let datos = self
            .red
            .get_json(&format!("https://pypi.org/pypi/{paquete}/json"))?;
        let releases = dict_o_vacio(dict(&datos, "PyPI")?.get("releases"), "PyPI")?;
        let malos = self.malos(ident)?;
        let suelo = clave_version(&sin_v(&fijada));
        let mut candidatas = Vec::new();
        for v in releases.map_or_else(Vec::new, |r| r.keys().collect::<Vec<_>>()) {
            if version_del_canal(v, ModoCanal::Estable)
                && !self.vetada(v, &malos, Some(ident))?
                && clave_version(v) > suelo
            {
                candidatas.push(v.clone());
            }
        }
        candidatas.sort_by_key(|v| std::cmp::Reverse(clave_version(v)));
        for version in candidatas {
            match rueda_pypi(
                &m,
                paquete,
                &version,
                Self::archivos_de(releases, &version)?,
            ) {
                Ok(info) => {
                    let attestacion = attestacion_pep740_esperada(&origen, &nombre)?;
                    return Ok(Some(con_campos(
                        info,
                        &[
                            ("fijada", Value::from(sin_v(&fijada))),
                            (
                                "attestacion",
                                attestacion.map_or(Value::Null, Value::Object),
                            ),
                        ],
                    )));
                }
                Err(ErrorMotor::SinMotor(_)) => {}
                Err(otro) => return Err(otro),
            }
        }
        Ok(None)
    }

    // ── uzu ───────────────────────────────────────────────────────────────────────────────────

    /// `lanzador_uzu.ultima_version`: la CLI solo cuando el feed oficial anuncia una release
    /// estable con ambos artefactos y su digest.
    fn ultima_uzu(
        &self,
        m: &Map<String, Value>,
        origen: &Map<String, Value>,
        canal_modo: ModoCanal,
    ) -> Result<Map<String, Value>, ErrorMotor> {
        let patron = patron_asset(origen)?;
        if canal_modo == ModoCanal::ConBeta {
            let malos = self.malos(MOTOR_UZU)?;
            return self.ultima_fijada(MOTOR_UZU, m, origen, &patron, &malos, ModoCanal::ConBeta);
        }
        let sin = |texto: &str| ErrorMotor::sin_motor(texto);
        let repo = obligatorio(origen, "repo")?;
        let release = self.red.get_json(&format!(
            "https://api.github.com/repos/{repo}/releases/latest"
        ))?;
        let Some(release) = release.as_object() else {
            return Err(sin("uzu: GitHub no devolvió los metadatos de la release"));
        };
        let etiqueta = texto_o_vacio(release.get("tag_name"));
        let version = sin_v(&etiqueta);
        if verdadero(release.get("draft"))
            || verdadero(release.get("prerelease"))
            || !casa_version_estable(&version)
            || !version_del_canal(&version, ModoCanal::Estable)
        {
            return Err(sin(
                "el canal latest.json de uzu no anuncia una versión estable",
            ));
        }
        let activos: Vec<&Map<String, Value>> = release
            .get("assets")
            .and_then(Value::as_array)
            .map_or_else(Vec::new, |a| {
                a.iter().filter_map(Value::as_object).collect()
            });
        let unico = |nombre: &str| -> Result<&Map<String, Value>, ErrorMotor> {
            let encontrados: Vec<_> = activos
                .iter()
                .filter(|a| a.get("name").and_then(Value::as_str) == Some(nombre))
                .collect();
            match encontrados.as_slice() {
                [uno] => Ok(uno),
                _ => Err(ErrorMotor::sin_motor(format!(
                    "uzu: la release no publica un único {nombre}"
                ))),
            }
        };
        let prefijo = format!("https://github.com/{repo}/releases/download/{etiqueta}/");
        let feed_asset = unico("latest.json")?;
        let feed_hash = digest(feed_asset);
        if !es_sha256(&feed_hash)
            || url_de(feed_asset).as_deref() != Some(format!("{prefijo}latest.json").as_str())
        {
            return Err(sin(
                "uzu: latest.json no tiene una URL o SHA-256 publicados válidos",
            ));
        }
        let url_plataforma = self.feed_uzu(&prefijo, &feed_hash, &version)?;
        let nombre_app = format!("mirai-{version}.app.tar.gz");
        let app = unico(&nombre_app)?;
        let url_app = format!("{prefijo}{nombre_app}");
        if url_de(app).as_deref() != Some(url_app.as_str())
            || url_plataforma != url_app
            || !es_sha256(&digest(app))
        {
            return Err(sin(
                "uzu: latest.json no coincide con el paquete firmado de Mirai.app",
            ));
        }
        let cli = cli_uzu(&activos, &patron, &prefijo)?;
        let malos = self.malos(MOTOR_UZU)?;
        if self.vetada(&etiqueta, &malos, Some(MOTOR_UZU))?
            || self.vetada(&version, &malos, Some(MOTOR_UZU))?
        {
            return Err(sin(
                "uzu: latest.json anuncia una versión vetada tras un fallo de humo",
            ));
        }
        let verificada = match version_verificada(self.rutas, self.reg, MOTOR_UZU)? {
            Some(v) if !v.is_empty() => Some(v),
            _ => ultima_verificada_de(Some(origen), &obligatorio(m, "nombre")?)?,
        };
        if let Some(v) = verificada.as_deref().filter(|v| !v.is_empty())
            && clave_version(&version) < clave_version(v)
        {
            return Err(sin(
                "uzu: latest.json está por detrás de la última versión verificada",
            ));
        }
        Ok(con_campos(
            info_asset(release, cli, &version),
            &[
                ("canal", Value::from(CANAL_VERIFICADA)),
                ("verificada", verificada.map_or(Value::Null, Value::from)),
            ],
        ))
    }

    /// La parte de `latest.json` de `lanzador_uzu.ultima_version`: se descarga de GitHub, con su
    /// tope y su SHA-256, y debe anunciar `version` firmada para Apple Silicon. Devuelve la URL
    /// del paquete de la plataforma.
    fn feed_uzu(
        &self,
        prefijo: &str,
        feed_hash: &str,
        version: &str,
    ) -> Result<String, ErrorMotor> {
        let sin = |texto: &str| ErrorMotor::sin_motor(texto);
        let (contenido, url_final) = self
            .red
            .get_bytes(&format!("{prefijo}latest.json"), MAX_LATEST_JSON + 1)?;
        let host_oficial = url_final
            .strip_prefix("https://")
            .map(|resto| resto.split(['/', '?', '#']).next().unwrap_or(""))
            .map(|host| {
                host.rsplit_once(':')
                    .map_or(host, |(h, _)| h)
                    .to_ascii_lowercase()
            })
            .is_some_and(|h| h == "github.com" || h == "release-assets.githubusercontent.com");
        if !host_oficial {
            return Err(sin(
                "uzu: latest.json redirigió fuera de los servidores oficiales de GitHub",
            ));
        }
        let hash = super::paquete::sha256_hex(&contenido);
        if contenido.len() > MAX_LATEST_JSON || hash != feed_hash {
            return Err(sin(
                "uzu: latest.json excede el límite o no coincide con su SHA-256 publicado",
            ));
        }
        let formato = || sin("uzu: latest.json no cumple el formato oficial para Apple Silicon");
        let feed: Value = serde_json::from_slice(&contenido).map_err(|_| formato())?;
        let feed_version = feed
            .get("version")
            .and_then(Value::as_str)
            .ok_or_else(formato)?;
        let plataforma = feed
            .get("platforms")
            .and_then(|p| p.get("darwin-aarch64"))
            .and_then(Value::as_object)
            .ok_or_else(formato)?;
        let firma = plataforma
            .get("signature")
            .and_then(Value::as_str)
            .and_then(base64_estricto)
            .ok_or_else(formato)?;
        let url_plataforma = plataforma.get("url").and_then(Value::as_str);
        match url_plataforma {
            Some(url) if sin_v(feed_version) == version && !firma.is_empty() => Ok(url.to_owned()),
            _ => Err(sin(
                "uzu: la versión del feed no coincide con su release estable",
            )),
        }
    }
}

/// `"sha256:abc…"` → `"abc…"` en minúsculas (`str(a.get("digest") or "").removeprefix(...)`).
fn digest(a: &Map<String, Value>) -> String {
    let d = texto_o_vacio(a.get("digest"));
    d.strip_prefix("sha256:").unwrap_or(&d).to_lowercase()
}

fn url_de(a: &Map<String, Value>) -> Option<String> {
    a.get("browser_download_url")
        .and_then(Value::as_str)
        .map(str::to_owned)
}

/// El único tarball oficial de la CLI de uzu en la release, con URL, digest y tamaño válidos.
fn cli_uzu<'v>(
    activos: &[&'v Map<String, Value>],
    patron: &Regex,
    prefijo: &str,
) -> Result<&'v Map<String, Value>, ErrorMotor> {
    let sin = |texto: &str| ErrorMotor::sin_motor(texto);
    let cli: Vec<&&Map<String, Value>> = activos
        .iter()
        .filter(|a| patron.is_match(a.get("name").and_then(Value::as_str).unwrap_or("")))
        .collect();
    let [cli] = cli.as_slice() else {
        return Err(sin(
            "uzu: la release de latest.json no publica un único tarball de CLI oficial",
        ));
    };
    let url_cli = format!("{prefijo}{}", texto(cli.get("name")));
    if url_de(cli).as_deref() != Some(url_cli.as_str()) {
        return Err(sin(
            "uzu: la release de latest.json no publica un único tarball de CLI oficial",
        ));
    }
    if !es_sha256(&digest(cli)) {
        return Err(sin(
            "uzu: el tarball de CLI no publica un SHA-256 verificable",
        ));
    }
    let tam_valido = cli
        .get("size")
        .filter(|v| !v.is_boolean())
        .and_then(Value::as_i64)
        .is_some_and(|t| 0 < t && t <= 1 << 30);
    if !tam_valido {
        return Err(sin(
            "uzu: el tamaño publicado del tarball de CLI no es válido",
        ));
    }
    Ok(cli)
}

/// `base64.b64decode(texto, validate=True)`: alfabeto estándar con relleno; otra cosa es `None`.
fn base64_estricto(texto: &str) -> Option<Vec<u8>> {
    use base64::Engine as _;
    base64::engine::general_purpose::STANDARD.decode(texto).ok()
}

// ── La red real ────────────────────────────────────────────────────────────────────────────────

/// Rutas donde se busca `gh` además del PATH (`GH_RUTAS`).
const GH_RUTAS: [&str; 2] = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"];

/// La red de verdad: la API de GitHub con la sesión de `gh` (5000 consultas por hora; su token no
/// se lee ni se copia) y, si no sirve, HTTPS anónimo con un agente de usuario genérico.
#[derive(Debug, Default, Clone, Copy)]
pub struct RedReal;

fn agente(espera: Duration) -> ureq::Agent {
    let tls = ureq::tls::TlsConfig::builder()
        .provider(ureq::tls::TlsProvider::NativeTls)
        .root_certs(ureq::tls::RootCerts::PlatformVerifier)
        .build();
    ureq::Agent::config_builder()
        .timeout_global(Some(espera))
        .http_status_as_error(false)
        .tls_config(tls)
        .build()
        .into()
}

fn ruta_gh() -> Option<std::path::PathBuf> {
    super::externo::en_path("gh").or_else(|| {
        GH_RUTAS
            .iter()
            .map(std::path::PathBuf::from)
            .find(|r| crate::util::es_ejecutable(r))
    })
}

/// `_RE_RUTA_API`: una ruta de la API que nunca empieza por «-».
fn ruta_api_valida(ruta: &str) -> bool {
    static RE: std::sync::OnceLock<Option<Regex>> = std::sync::OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"\A[A-Za-z0-9._~][A-Za-z0-9._~/\-]*(\?[A-Za-z0-9._~=&\-]*)?\z").ok()
    })
    .as_ref()
    .is_some_and(|re| re.is_match(ruta))
}

impl RedReal {
    /// `_get_json_gh`: `None` si `gh` no se puede usar; un 404/410/422 es una respuesta de GitHub.
    fn por_gh(url: &str) -> Option<Result<Value, ErrorMotor>> {
        let ruta = url.strip_prefix(API_GITHUB)?;
        let gh = ruta_gh()?;
        if !ruta_api_valida(ruta) {
            return None;
        }
        let mut orden = std::process::Command::new(gh);
        orden
            .args(["api", ruta])
            .env("GH_PROMPT_DISABLED", "1")
            .env("GH_NO_UPDATE_NOTIFIER", "1")
            .stdin(std::process::Stdio::null());
        let salida = crate::procesos::con_espera(&mut orden, Duration::from_secs(30)).ok()?;
        if salida.codigo == Some(0) {
            return serde_json::from_slice(&salida.stdout).ok().map(Ok);
        }
        let errores = String::from_utf8_lossy(&salida.stderr);
        let codigo = errores
            .split("(HTTP ")
            .nth(1)
            .and_then(|r| r.get(..3))
            .and_then(|c| c.parse::<u16>().ok());
        match codigo {
            Some(c @ (404 | 410 | 422)) => {
                Some(Err(ErrorMotor::red(format!("HTTP Error {c}: GitHub (gh)"))))
            }
            _ => None,
        }
    }
}

impl Red for RedReal {
    fn get_json(&self, url: &str) -> Result<Value, ErrorMotor> {
        if url.starts_with(API_GITHUB)
            && let Some(respuesta) = Self::por_gh(url)
        {
            return respuesta;
        }
        let respuesta = agente(Duration::from_secs(30))
            .get(url)
            .header("Accept", "application/vnd.github+json")
            .header(
                "User-Agent",
                "Mozilla/5.0 (compatible; RuntimeMetadata/1.0)",
            )
            .call()
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        let estado = respuesta.status().as_u16();
        if estado >= 400 {
            return Err(ErrorMotor::red(format!("HTTP Error {estado}")));
        }
        let mut cuerpo = respuesta.into_body();
        let bytes = cuerpo
            .with_config()
            .limit(256 * 1024 * 1024)
            .read_to_vec()
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        serde_json::from_slice(&bytes).map_err(|e| ErrorMotor::red(format!("JSON no válido: {e}")))
    }

    fn get_bytes(&self, url: &str, limite: usize) -> Result<(Vec<u8>, String), ErrorMotor> {
        let respuesta = agente(Duration::from_secs(20))
            .get(url)
            .header("Accept", "application/json")
            .header(
                "User-Agent",
                "Mozilla/5.0 (compatible; RuntimeMetadata/1.0)",
            )
            .call()
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        let estado = respuesta.status().as_u16();
        if estado >= 400 {
            return Err(ErrorMotor::red(format!("HTTP Error {estado}")));
        }
        let final_url = ureq::ResponseExt::get_uri(&respuesta).to_string();
        let mut bytes = Vec::new();
        let mut lector = respuesta.into_body().into_reader();
        std::io::Read::read_to_end(
            &mut std::io::Read::take(&mut lector, u64::try_from(limite).unwrap_or(u64::MAX)),
            &mut bytes,
        )
        .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        Ok((bytes, final_url))
    }

    fn abrir(&self, url: &str, plazo: Duration) -> Result<Box<dyn std::io::Read>, ErrorMotor> {
        // `urlopen(timeout=60)` limita cada lectura, no la descarga entera: aquí se acota la
        // conexión y la respuesta a 60 s y el cuerpo a `plazo`, que crece con el tamaño anunciado.
        let tls = ureq::tls::TlsConfig::builder()
            .provider(ureq::tls::TlsProvider::NativeTls)
            .root_certs(ureq::tls::RootCerts::PlatformVerifier)
            .build();
        let agente: ureq::Agent = ureq::Agent::config_builder()
            .timeout_connect(Some(Duration::from_secs(60)))
            .timeout_recv_response(Some(Duration::from_secs(60)))
            .timeout_recv_body(Some(plazo))
            .http_status_as_error(false)
            .tls_config(tls)
            .build()
            .into();
        let respuesta = agente
            .get(url)
            .header(
                "User-Agent",
                "Mozilla/5.0 (compatible; RuntimeDownloader/1.0)",
            )
            .call()
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        let estado = respuesta.status().as_u16();
        if estado >= 400 {
            return Err(ErrorMotor::red(format!("HTTP Error {estado}")));
        }
        Ok(Box::new(respuesta.into_body().into_reader()))
    }

    fn post_json(&self, url: &str, cuerpo: &Value) -> Result<Value, ErrorMotor> {
        let datos = cuerpo.to_string();
        let respuesta = agente(Duration::from_secs(20))
            .post(url)
            .header("User-Agent", "stack-checker/1.0")
            .header("Accept", "application/json")
            .header("Content-Type", "application/json")
            .send(datos.as_bytes())
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        let estado = respuesta.status().as_u16();
        if estado >= 400 {
            return Err(ErrorMotor::red(format!("HTTP Error {estado}")));
        }
        let mut bytes = Vec::new();
        let mut lector = respuesta.into_body().into_reader();
        std::io::Read::read_to_end(&mut lector, &mut bytes)
            .map_err(|e| ErrorMotor::red(format!("<urlopen error {e}>")))?;
        if bytes.len() > 8_000_000 {
            return Err(ErrorMotor::red(
                "la respuesta oficial supera el límite de tamaño",
            ));
        }
        serde_json::from_slice(&bytes).map_err(|e| ErrorMotor::red(format!("JSON no válido: {e}")))
    }
}

/// Una red fija para pruebas: un mapa URL → respuesta. Una URL que falta es un 404;
/// `{"__bytes__": "texto", "__url__": "final"}` sirve un archivo, y `{"__hex__": "1f8b…"}` uno
/// binario.
#[derive(Debug, Default, Clone)]
pub struct RedFija {
    /// Respuestas por URL.
    pub respuestas: Map<String, Value>,
}

/// `bytes.fromhex(texto)`; un par que no es hexadecimal se descarta.
fn desde_hex(texto: &str) -> Vec<u8> {
    texto
        .as_bytes()
        .chunks(2)
        .filter_map(|par| u8::from_str_radix(std::str::from_utf8(par).ok()?, 16).ok())
        .collect()
}

impl Red for RedFija {
    fn get_json(&self, url: &str) -> Result<Value, ErrorMotor> {
        self.respuestas
            .get(url)
            .cloned()
            .ok_or_else(|| ErrorMotor::red("HTTP Error 404: Not Found"))
    }

    fn get_bytes(&self, url: &str, limite: usize) -> Result<(Vec<u8>, String), ErrorMotor> {
        let v = self.get_json(url)?;
        let cuerpo = match v.get("__hex__").and_then(Value::as_str) {
            Some(hex) => desde_hex(hex),
            None => v
                .get("__bytes__")
                .and_then(Value::as_str)
                .unwrap_or("")
                .as_bytes()
                .to_vec(),
        };
        let final_url = v
            .get("__url__")
            .and_then(Value::as_str)
            .unwrap_or(url)
            .to_owned();
        Ok((cuerpo.iter().take(limite).copied().collect(), final_url))
    }

    fn abrir(&self, url: &str, _plazo: Duration) -> Result<Box<dyn std::io::Read>, ErrorMotor> {
        let (cuerpo, _) = self.get_bytes(url, usize::MAX)?;
        Ok(Box::new(std::io::Cursor::new(cuerpo)))
    }

    fn post_json(&self, url: &str, _cuerpo: &Value) -> Result<Value, ErrorMotor> {
        let valor = self.get_json(url)?;
        if let Some(texto) = valor.get("__bytes__").and_then(Value::as_str) {
            return serde_json::from_str(texto)
                .map_err(|e| ErrorMotor::red(format!("JSON no válido: {e}")));
        }
        Ok(valor)
    }
}
