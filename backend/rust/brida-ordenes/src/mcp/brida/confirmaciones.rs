//! `brida_mcp/confirmaciones.py`: acciones pendientes en disco, decididas solo con una firma de la
//! app.
//!
//! Una acción pendiente guarda la huella de sus argumentos y su caducidad firmada (`expira_ms`).
//! La app firma la decisión con su clave privada y aquí solo se verifica con la pública: ningún
//! archivo del directorio de datos sirve para aprobar. El formato en disco, el `flock` sobre
//! `estado.lock` y los permisos son los del original, así que los dos pueden compartir carpeta.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read as _, Write as _};
use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};

use brida_nucleo::Cerrojo;
use brida_nucleo::json_py::{self, texto_py};
use brida_nucleo::util::{MARGEN_RELOJ_S, reciente};
use serde_json::{Map, Value, json};

use super::auditoria::crear_carpeta_privada;
use super::firma::{mensaje_decision, verificar};
use super::redaccion::redactar;
use super::{GeneradorId, Reloj, desde_hex, entero_json};

/// `CADUCIDAD_S`.
pub(super) const CADUCIDAD_S: f64 = 300.0;
/// `ORIGEN_APP`.
pub(super) const ORIGEN_APP: &str = "app";
/// `MAX_ACCIONES_POR_MINUTO`.
const MAX_ACCIONES_POR_MINUTO: usize = 30;
/// `MAX_CONFIRMACIONES_PENDIENTES`.
const MAX_CONFIRMACIONES_PENDIENTES: usize = 1;

/// `CAMPOS_FIRMA_ACCION`.
const CAMPOS_FIRMA_ACCION: [&str; 4] = ["algoritmo", "fecha", "nonce", "valor"];
/// La Brida instalada firma además para qué uso vale (`real`), y una ranura de pruebas, la suya.
const CAMPO_DOMINIO: &str = "dominio";

/// `VARIABLE_SESION`: quién pide, cuando no es el Asistente.
pub(super) const VARIABLE_SESION: &str = "BRIDA_SESION_PERMISOS";

/// Un pendiente en disco con su id.
type Registro = (String, Map<String, Value>);

const SIN_LIMITE_ACCIONES: &str =
    "No se pudo comprobar el límite de acciones; Brida no ejecutó la solicitud.";
const SIN_CONSUMIDOS: &str =
    "No se pudo comprobar el registro de aprobaciones usadas; Brida no ejecutó la solicitud.";

/// Lo que puede salir mal, con la excepción del original que corresponde.
#[derive(Debug)]
pub(super) enum Fallo {
    /// `LimiteSeguridad`: un rechazo esperado, con su mensaje para el modelo.
    Limite(String),
    /// `FirmaInvalida`.
    Firma,
    /// `KeyError`: la acción pendiente caducó o ya no está.
    Caducada,
    /// Cualquier otra excepción (`OSError`, `UnicodeDecodeError`…): el original no la captura.
    Interno(String),
}

impl From<io::Error> for Fallo {
    fn from(error: io::Error) -> Self {
        Self::Interno(error.to_string())
    }
}

/// `EstadoConfirmacion`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum EstadoConfirmacion {
    Pendiente,
    Aprobada,
    Desconocida,
    Caducada,
    NoCoincide,
    Invalida,
}

/// `Consumo`.
#[derive(Debug, Clone, PartialEq)]
pub(super) struct Consumo {
    pub(super) estado: EstadoConfirmacion,
    pub(super) por: Option<&'static str>,
    /// La que exige el backend para ejecutar lo que se preparó.
    pub(super) firma_accion: Option<Value>,
}

impl Consumo {
    const fn solo(estado: EstadoConfirmacion) -> Self {
        Self {
            estado,
            por: None,
            firma_accion: None,
        }
    }
}

/// `firma_accion_valida(firma)`: la forma de la firma de una acción. Su valor lo comprueba el
/// backend, que tiene la clave.
pub(super) fn firma_accion_valida(firma: &Value) -> bool {
    firma.as_object().is_some_and(|campos| {
        CAMPOS_FIRMA_ACCION
            .iter()
            .all(|campo| campos.contains_key(*campo))
            && campos.iter().all(|(campo, valor)| {
                (CAMPOS_FIRMA_ACCION.contains(&campo.as_str()) || campo == CAMPO_DOMINIO)
                    && valor
                        .as_str()
                        .is_some_and(|valor| (1..=512).contains(&valor.chars().count()))
            })
    })
}

/// Lo que se guarda de una acción a la espera de su decisión.
#[derive(Debug)]
pub(super) struct Peticion<'a> {
    pub(super) herramienta: &'a str,
    pub(super) huella: &'a str,
    pub(super) impacto: &'a str,
    pub(super) objetivo: Option<&'a str>,
    pub(super) nivel: &'a str,
    pub(super) argumentos: &'a Value,
    /// La acción del backend que la app firma al decidir.
    pub(super) firma: Option<&'a Value>,
    /// No espera a la persona, así que cede el hueco a la siguiente si nadie la usó.
    pub(super) automatica: bool,
    /// La auditoría de la decisión no guarda el texto que lee la persona.
    pub(super) privada: bool,
}

/// `ID_VALIDO.fullmatch(cid)`: `[A-Za-z0-9_-]{16,64}`.
pub(super) fn id_valido(cid: &str) -> bool {
    (16..=64).contains(&cid.len())
        && cid
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// `Confirmaciones`.
pub(super) struct Confirmaciones {
    dir: PathBuf,
    clave: Option<Vec<u8>>,
    ahora: Reloj,
    nuevo_id: GeneradorId,
    /// Vacía, la del Asistente. Lo que espera en una sesión no impide pedir en otra, ni sirve allí.
    sesion: String,
}

impl std::fmt::Debug for Confirmaciones {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Confirmaciones")
            .field("dir", &self.dir)
            .finish_non_exhaustive()
    }
}

impl Confirmaciones {
    pub(super) fn new(
        dir: PathBuf,
        clave: Option<Vec<u8>>,
        ahora: Reloj,
        nuevo_id: GeneradorId,
    ) -> Self {
        Self {
            dir,
            clave,
            ahora,
            nuevo_id,
            sesion: String::new(),
        }
    }

    /// Las de una sesión que no es la del Asistente.
    pub(super) fn de_sesion(mut self, sesion: String) -> Self {
        self.sesion = sesion;
        self
    }

    fn pendientes(&self) -> PathBuf {
        self.dir.join("pendientes")
    }

    fn decisiones(&self) -> PathBuf {
        self.dir.join("decisiones")
    }

    fn ruta_pendiente(&self, cid: &str) -> PathBuf {
        self.pendientes().join(format!("{cid}.json"))
    }

    fn ruta_decision(&self, cid: &str) -> PathBuf {
        self.decisiones().join(format!("{cid}.json"))
    }

    /// `int(time.time() * 1000)`.
    fn ahora_ms(&self) -> i128 {
        truncar((self.ahora)() * 1000.0)
    }

    /// `_bloquear()`: el `flock` exclusivo de `estado.lock` (`0600`), tras crear las carpetas.
    fn bloquear(&self) -> Result<Cerrojo, Fallo> {
        self.asegurar_directorios()?;
        Cerrojo::tomar(&self.dir.join("estado.lock")).map_err(|e| Fallo::Interno(e.to_string()))
    }

    /// `registrar_accion()`: reserva una acción inmediata dentro del límite de un minuto.
    pub(super) fn registrar_accion(&self) -> Result<(), Fallo> {
        let _cerrojo = self.bloquear()?;
        let marcas = self.acciones_bloqueadas()?;
        self.escribir(&self.dir.join("acciones.json"), &json!({"marcas": marcas}))
    }

    fn acciones_bloqueadas(&self) -> Result<Vec<Value>, Fallo> {
        let limite = || Fallo::Limite(SIN_LIMITE_ACCIONES.to_owned());
        let datos = match fs::read(self.dir.join("acciones.json")) {
            Ok(bytes) => cargar(&bytes).ok_or_else(limite)?,
            Err(e) if e.kind() == io::ErrorKind::NotFound => json!({"marcas": []}),
            Err(_) => return Err(limite()),
        };
        let Some(Value::Array(marcas)) = datos.as_object().and_then(|d| d.get("marcas")) else {
            return Err(limite());
        };
        let numeros: Option<Vec<f64>> = marcas.iter().map(Value::as_f64).collect();
        let numeros = numeros.ok_or_else(limite)?;
        let ahora = (self.ahora)();
        let mut recientes: Vec<Value> = numeros
            .into_iter()
            .filter(|marca| reciente(*marca, 60.0, ahora))
            .map(Value::from)
            .collect();
        if recientes.len() >= MAX_ACCIONES_POR_MINUTO {
            return Err(Fallo::Limite(format!(
                "Límite de seguridad: Brida admite hasta {MAX_ACCIONES_POR_MINUTO} acciones por \
                 minuto. Espera antes de volver a intentarlo."
            )));
        }
        recientes.push(Value::from(ahora));
        Ok(recientes)
    }

    /// `pedir(...)`: crea el pendiente y devuelve su id y la solicitud que verá la app, releída del
    /// archivo recién escrito bajo el mismo `flock`.
    pub(super) fn pedir(
        &self,
        peticion: &Peticion<'_>,
    ) -> Result<(String, Map<String, Value>), Fallo> {
        let _cerrojo = self.bloquear()?;
        self.purgar_caducadas_bloqueadas()?;
        let mut de_personas = 0;
        for (cid, registro) in self.suyos()? {
            if registro.get("automatica") == Some(&Value::Bool(true)) {
                self.borrar(&cid)?;
            } else {
                de_personas += 1;
            }
        }
        if de_personas >= MAX_CONFIRMACIONES_PENDIENTES {
            return Err(Fallo::Limite(
                "Hay otra acción pendiente de confirmación. Resuélvela antes de solicitar otra."
                    .to_owned(),
            ));
        }
        let marcas = self.acciones_bloqueadas()?;
        let cid = (self.nuevo_id)().map_err(|e| Fallo::Interno(e.to_string()))?;
        let ruta = self.ruta_pendiente(&cid);
        let expira_ms = truncar(((self.ahora)() + CADUCIDAD_S) * 1000.0);
        let argumentos = if json_py::verdadero(Some(peticion.argumentos)) {
            redactar(peticion.argumentos)
        } else {
            json!({})
        };
        let mut registro = json!({
            "id": cid, "herramienta": peticion.herramienta, "huella": peticion.huella,
            "impacto": peticion.impacto, "objetivo": peticion.objetivo, "nivel": peticion.nivel,
            "argumentos": argumentos, "expira_ms": expira_ms,
        });
        if let Some(firma) = peticion.firma {
            registro["firma"] = firma.clone();
        }
        if peticion.automatica {
            registro["automatica"] = Value::Bool(true);
        }
        if peticion.privada {
            registro["privada"] = Value::Bool(true);
        }
        if !self.sesion.is_empty() {
            registro["sesion"] = Value::from(self.sesion.as_str());
        }
        self.escribir(&ruta, &registro)?;
        if let Err(fallo) =
            self.escribir(&self.dir.join("acciones.json"), &json!({"marcas": marcas}))
        {
            let _ = fs::remove_file(&ruta);
            return Err(fallo);
        }
        let publicada = self
            .pendiente_bloqueado(&cid)?
            .ok_or(Fallo::Firma)
            .and_then(|r| {
                let (herramienta, huella) = herramienta_y_huella(&r)?;
                Ok((herramienta, huella, expira_ms_de(&r)?))
            });
        match publicada {
            Ok((herramienta, huella, expira_ms)) => {
                let mut solicitud = Map::new();
                solicitud.insert("herramienta".to_owned(), Value::from(herramienta));
                solicitud.insert("huella".to_owned(), Value::from(huella));
                solicitud.insert("expira_ms".to_owned(), json!(expira_ms));
                Ok((cid, solicitud))
            }
            Err(Fallo::Firma) => {
                let _ = fs::remove_file(&ruta);
                Err(Fallo::Limite(
                    "No se pudo registrar la confirmación; Brida no ejecutó la solicitud."
                        .to_owned(),
                ))
            }
            Err(otro) => Err(otro),
        }
    }

    /// `pendiente(cid)`: el pendiente sin bloquear, si el id es válido y se lee.
    pub(super) fn pendiente(&self, cid: &str) -> Result<Option<Map<String, Value>>, Fallo> {
        if !id_valido(cid) {
            return Ok(None);
        }
        leer(&self.ruta_pendiente(cid))
    }

    /// `_suyos()`: lo que espera de esta sesión, con su id. El Asistente es uno solo: también lo que
    /// pidió antes de volver a abrirse.
    fn suyos(&self) -> Result<Vec<Registro>, Fallo> {
        let carpeta = self.pendientes();
        let mut registros = Vec::new();
        for nombre in nombres_json(&carpeta)? {
            if let Some(registro) = leer(&carpeta.join(&nombre))?
                && registro.get("sesion").map_or(Some(""), Value::as_str)
                    == Some(self.sesion.as_str())
            {
                let cid = nombre.strip_suffix(".json").unwrap_or_default();
                registros.push((cid.to_owned(), registro));
            }
        }
        Ok(registros)
    }

    /// `herramienta_en_espera()`: la herramienta cuya aprobación sigue pendiente, también si la
    /// pidió una sesión anterior.
    pub(super) fn herramienta_en_espera(&self) -> Option<String> {
        self.suyos()
            .ok()?
            .into_iter()
            .filter(|(_, registro)| !self.caducada(registro))
            .find_map(|(_, registro)| registro.get("herramienta")?.as_str().map(str::to_owned))
    }

    /// `id_en_espera(herramienta, huella)`: el id de esa misma llamada si ya se pidió, también en una
    /// sesión anterior. Sin firma no sirve de nada.
    pub(super) fn id_en_espera(&self, herramienta: &str, huella: &str) -> Option<String> {
        self.suyos()
            .ok()?
            .into_iter()
            .find(|(_, registro)| {
                !self.caducada(registro)
                    && registro.get("herramienta").and_then(Value::as_str) == Some(herramienta)
                    && registro.get("huella").and_then(Value::as_str) == Some(huella)
            })
            .map(|(cid, _)| cid)
    }

    /// `aprobar(cid, firma, firma_accion)`.
    pub(super) fn aprobar(
        &self,
        cid: &str,
        firma: &[u8],
        firma_accion: Option<&Value>,
    ) -> Result<(), Fallo> {
        self.decidir(cid, "aprobada", firma, firma_accion)
    }

    /// `cancelar(cid, firma)`: borra la confirmación si la firma de «cancelada» es válida.
    pub(super) fn cancelar(&self, cid: &str, firma: &[u8]) -> Result<bool, Fallo> {
        let _cerrojo = self.bloquear()?;
        let Some(registro) = self.pendiente_bloqueado(cid)? else {
            return Ok(false);
        };
        let (herramienta, huella) = herramienta_y_huella(&registro)?;
        self.verificar(
            cid,
            &herramienta,
            &huella,
            expira_ms_de(&registro)?,
            "cancelada",
            firma,
        )?;
        self.borrar(cid)?;
        Ok(true)
    }

    /// `consumir(cid, herramienta, huella)`: solo la primera reclamación prospera.
    pub(super) fn consumir(
        &self,
        cid: &Value,
        herramienta: &str,
        huella: &str,
    ) -> Result<Consumo, Fallo> {
        let _cerrojo = self.bloquear()?;
        self.consumir_bloqueado(cid, herramienta, huella)
    }

    fn consumir_bloqueado(
        &self,
        cid: &Value,
        herramienta: &str,
        huella: &str,
    ) -> Result<Consumo, Fallo> {
        use EstadoConfirmacion as E;
        let Some(cid) = cid.as_str().filter(|c| id_valido(c)) else {
            return Ok(Consumo::solo(E::Desconocida));
        };
        let Some(registro) = leer(&self.ruta_pendiente(cid))? else {
            return Ok(Consumo::solo(E::Desconocida));
        };
        if self.caducada(&registro) {
            self.borrar(cid)?;
            return Ok(Consumo::solo(E::Caducada));
        }
        if registro.get("herramienta").and_then(Value::as_str) != Some(herramienta)
            || registro.get("huella").and_then(Value::as_str) != Some(huella)
        {
            return Ok(Consumo::solo(E::NoCoincide));
        }
        let Some(decision) = leer(&self.ruta_decision(cid))? else {
            return Ok(Consumo::solo(E::Pendiente));
        };
        // La firma se verifica con la herramienta, la huella y la caducidad de la llamada real,
        // nunca con lo que diga el pendiente, que otro proceso puede reescribir.
        let Ok(expira_ms) = expira_ms_de(&registro) else {
            self.borrar(cid)?;
            return Ok(Consumo::solo(E::Invalida));
        };
        if !self.decision_valida(cid, &decision, herramienta, huella, expira_ms) {
            self.borrar(cid)?;
            return Ok(Consumo::solo(E::Invalida));
        }
        if self.consumidos_bloqueados()?.contains_key(cid) {
            self.borrar(cid)?;
            return Ok(Consumo::solo(E::Desconocida));
        }
        match fs::remove_file(self.ruta_pendiente(cid)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                return Ok(Consumo::solo(E::Desconocida));
            }
            otro => otro?,
        }
        self.anotar_consumido_bloqueado(cid, expira_ms)?;
        self.borrar_decision(cid)?;
        Ok(Consumo {
            estado: E::Aprobada,
            por: Some(ORIGEN_APP),
            firma_accion: decision
                .get("firma_accion")
                .filter(|firma| firma_accion_valida(firma))
                .cloned(),
        })
    }

    fn purgar_caducadas_bloqueadas(&self) -> Result<(), Fallo> {
        let carpeta = self.pendientes();
        for nombre in nombres_json(&carpeta)? {
            let registro = leer(&carpeta.join(&nombre))?;
            if registro.is_none_or(|r| self.caducada(&r)) {
                self.borrar(nombre.strip_suffix(".json").unwrap_or_default())?;
            }
        }
        Ok(())
    }

    fn decidir(
        &self,
        cid: &str,
        decision: &str,
        firma: &[u8],
        firma_accion: Option<&Value>,
    ) -> Result<(), Fallo> {
        let _cerrojo = self.bloquear()?;
        let registro = match self.pendiente_bloqueado(cid)? {
            Some(r) if !self.caducada(&r) => r,
            _ => {
                self.borrar(cid)?;
                return Err(Fallo::Caducada);
            }
        };
        // Al decidir solo hay el id: herramienta, huella y caducidad salen del pendiente. Si otro
        // proceso las cambió, la firma de lo que vio el usuario no verifica.
        let (herramienta, huella) = herramienta_y_huella(&registro)?;
        let expira_ms = expira_ms_de(&registro)?;
        self.verificar(cid, &herramienta, &huella, expira_ms, decision, firma)?;
        let firma_hex = super::hex(firma);
        let mut registro = json!({"id": cid, "decision": decision, "firma": firma_hex});
        if let Some(firma) = firma_accion {
            registro["firma_accion"] = firma.clone();
        }
        self.escribir(&self.ruta_decision(cid), &registro)
    }

    fn verificar(
        &self,
        cid: &str,
        herramienta: &str,
        huella: &str,
        expira_ms: i128,
        decision: &str,
        firma: &[u8],
    ) -> Result<(), Fallo> {
        let mensaje = mensaje_decision(cid, herramienta, huella, expira_ms, decision);
        if self
            .clave
            .as_ref()
            .is_some_and(|clave| verificar(clave, &mensaje, firma))
        {
            Ok(())
        } else {
            Err(Fallo::Firma)
        }
    }

    fn decision_valida(
        &self,
        cid: &str,
        decision: &Map<String, Value>,
        herramienta: &str,
        huella: &str,
        expira_ms: i128,
    ) -> bool {
        // `bytes.fromhex(str(decision.get("firma", "")))`.
        let texto = decision.get("firma").map_or_else(String::new, texto_py);
        let Some(firma) = desde_hex(&texto) else {
            return false;
        };
        decision.get("decision").and_then(Value::as_str) == Some("aprobada")
            && self
                .verificar(cid, herramienta, huella, expira_ms, "aprobada", &firma)
                .is_ok()
    }

    /// `_caducada(registro)`: vencida la caducidad firmada, sin un entero que leer, o con más plazo del que tiene
    /// una recién pedida. Eso último se escribió con el reloj adelantado: esperar a alcanzarla la dejaría aprobable
    /// horas o días y ocuparía entretanto el único hueco.
    fn caducada(&self, registro: &Map<String, Value>) -> bool {
        let maximo = truncar((CADUCIDAD_S + MARGEN_RELOJ_S) * 1000.0);
        expira_ms_de(registro)
            .ok()
            .is_none_or(|expira| !(0..=maximo).contains(&expira.saturating_sub(self.ahora_ms())))
    }

    fn consumidos(&self) -> PathBuf {
        self.dir.join("consumidos.json")
    }

    /// `_consumidos_bloqueados()`: los ids consumidos aún vigentes. Un registro que existe y no se
    /// lee falla cerrado.
    fn consumidos_bloqueados(&self) -> Result<Map<String, Value>, Fallo> {
        let bytes = match fs::read(self.consumidos()) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Map::new()),
            Err(_) => return Err(Fallo::Limite(SIN_CONSUMIDOS.to_owned())),
        };
        // `read_text` lanza `UnicodeDecodeError` fuera de su `except`: es un fallo interno.
        let texto = String::from_utf8(bytes).map_err(|e| Fallo::Interno(e.to_string()))?;
        let Some(Value::Object(datos)) = cargar(texto.as_bytes()) else {
            return Err(Fallo::Limite(SIN_CONSUMIDOS.to_owned()));
        };
        let ahora_ms = self.ahora_ms();
        Ok(datos
            .into_iter()
            .filter(|(cid, valor)| {
                id_valido(cid) && entero_json(valor).is_some_and(|v| v >= ahora_ms)
            })
            .collect())
    }

    fn anotar_consumido_bloqueado(&self, cid: &str, expira_ms: i128) -> Result<(), Fallo> {
        let mut consumidos = self.consumidos_bloqueados()?;
        consumidos.insert(cid.to_owned(), json!(expira_ms));
        self.escribir_durable(&self.consumidos(), &Value::Object(consumidos))
    }

    fn asegurar_directorios(&self) -> Result<(), Fallo> {
        for carpeta in [self.dir.clone(), self.pendientes(), self.decisiones()] {
            crear_carpeta_privada(&carpeta)?;
            fs::set_permissions(&carpeta, fs::Permissions::from_mode(0o700))?;
        }
        Ok(())
    }

    fn pendiente_bloqueado(&self, cid: &str) -> Result<Option<Map<String, Value>>, Fallo> {
        self.pendiente(cid)
    }

    /// `_escribir(ruta, datos)`: temporal `0600` junto al destino y `os.replace`.
    fn escribir(&self, ruta: &Path, datos: &Value) -> Result<(), Fallo> {
        self.escribir_con(ruta, datos, Escritura::Simple)
    }

    /// `_escribir_durable`: como `escribir`, con `fsync` del archivo y de su carpeta.
    fn escribir_durable(&self, ruta: &Path, datos: &Value) -> Result<(), Fallo> {
        self.escribir_con(ruta, datos, Escritura::Durable)
    }

    fn escribir_con(&self, ruta: &Path, datos: &Value, modo: Escritura) -> Result<(), Fallo> {
        let durable = modo == Escritura::Durable;
        self.asegurar_directorios()?;
        let carpeta = ruta.parent().unwrap_or_else(|| Path::new("."));
        let (temporal, mut archivo) = temporal_en(carpeta)?;
        let escrito = archivo
            .write_all(json_py::volcar(datos).as_bytes())
            .and_then(|()| if durable { archivo.sync_all() } else { Ok(()) })
            .and_then(|()| {
                drop(archivo);
                fs::rename(&temporal, ruta)
            });
        if let Err(error) = escrito {
            let _ = fs::remove_file(&temporal);
            return Err(error.into());
        }
        if durable && let Ok(dir) = File::open(carpeta) {
            let _ = dir.sync_all();
        }
        Ok(())
    }

    fn borrar(&self, cid: &str) -> Result<(), Fallo> {
        if !id_valido(cid) {
            return Ok(());
        }
        quitar(&self.ruta_pendiente(cid))?;
        self.borrar_decision(cid)
    }

    fn borrar_decision(&self, cid: &str) -> Result<(), Fallo> {
        quitar(&self.ruta_decision(cid))
    }
}

/// Si una escritura espera a que los datos lleguen al disco (`fsync`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Escritura {
    Simple,
    Durable,
}

/// `carpeta.glob("*.json")`: los nombres que acaban en `.json`, también los ocultos.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "glob(\"*.json\") distingue mayúsculas y minúsculas en POSIX"
)]
fn nombres_json(carpeta: &Path) -> Result<Vec<String>, Fallo> {
    let mut nombres = Vec::new();
    for entrada in fs::read_dir(carpeta)? {
        let nombre = entrada?.file_name();
        if let Some(nombre) = nombre.to_str().filter(|n| n.ends_with(".json")) {
            nombres.push(nombre.to_owned());
        }
    }
    Ok(nombres)
}

/// `unlink(missing_ok=True)`.
fn quitar(ruta: &Path) -> Result<(), Fallo> {
    match fs::remove_file(ruta) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e.into()),
        _ => Ok(()),
    }
}

/// `tempfile.mkstemp(dir=carpeta, prefix=".", suffix=".tmp")`: un nombre al azar, creado en
/// exclusiva con `0600`.
pub(super) fn temporal_en(carpeta: &Path) -> io::Result<(PathBuf, File)> {
    loop {
        let mut azar = [0_u8; 6];
        File::open("/dev/urandom")?.read_exact(&mut azar)?;
        let nombre = super::hex(&azar);
        let ruta = carpeta.join(format!(".{nombre}.tmp"));
        match OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&ruta)
        {
            Ok(archivo) => return Ok((ruta, archivo)),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
}

/// `json.loads` de un archivo de estado: `None` si no es UTF-8 o no es JSON. Lo que solo lee
/// Python (`NaN`, enteros de más de 64 bits…) cuenta como ilegible.
fn cargar(bytes: &[u8]) -> Option<Value> {
    let texto = std::str::from_utf8(bytes).ok()?;
    json_py::cargar(texto).ok().flatten()
}

/// `_leer(ruta)`: el objeto JSON del archivo; `None` si falta, no se decodifica o no es un objeto.
/// Los demás errores de lectura (permisos, una carpeta) se propagan, como en el original.
pub(super) fn leer(ruta: &Path) -> Result<Option<Map<String, Value>>, Fallo> {
    match fs::read(ruta) {
        Ok(bytes) => Ok(match cargar(&bytes) {
            Some(Value::Object(mapa)) => Some(mapa),
            _ => None,
        }),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

/// `_herramienta_y_huella(registro)`: los dos textos que firma la app.
fn herramienta_y_huella(registro: &Map<String, Value>) -> Result<(String, String), Fallo> {
    match (registro.get("herramienta"), registro.get("huella")) {
        (Some(Value::String(h)), Some(Value::String(u))) => Ok((h.clone(), u.clone())),
        _ => Err(Fallo::Firma),
    }
}

/// `_expira_ms(registro)`: la caducidad firmada, en milisegundos enteros.
fn expira_ms_de(registro: &Map<String, Value>) -> Result<i128, Fallo> {
    registro
        .get("expira_ms")
        .and_then(entero_json)
        .ok_or(Fallo::Firma)
}

/// `int(x)` de un flotante: truncado hacia cero.
fn truncar(x: f64) -> i128 {
    format!("{:.0}", x.trunc()).parse().unwrap_or_default()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn ids_validos() {
        assert!(id_valido(&"a".repeat(16)));
        assert!(id_valido(&"A-_9".repeat(16)));
        assert!(!id_valido(&"a".repeat(15)));
        assert!(!id_valido(&"a".repeat(65)));
        assert!(!id_valido("aaaaaaaaaaaaaaa."));
        assert!(!id_valido("ñaaaaaaaaaaaaaaa"));
    }

    #[test]
    fn la_firma_de_la_accion_tiene_su_forma_exacta() {
        let firma = json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": "v"});
        assert!(firma_accion_valida(&firma));
        for roto in [
            json!(null),
            json!({"algoritmo": "a", "fecha": "f", "nonce": "n"}),
            json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": ""}),
            json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": 1}),
            json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": "v".repeat(513)}),
            json!({"algoritmo": "a", "fecha": "f", "nonce": "n", "valor": "v", "clave": "x"}),
        ] {
            assert!(!firma_accion_valida(&roto), "{roto}");
        }
    }

    #[test]
    fn una_pedida_con_el_reloj_adelantado_esta_caducada() {
        let con = |ahora: f64| {
            Confirmaciones::new(
                PathBuf::new(),
                None,
                std::sync::Arc::new(move || ahora),
                std::sync::Arc::new(|| Ok(String::new())),
            )
        };
        let registro = |expira: i64| {
            let mut registro = Map::new();
            registro.insert("expira_ms".to_owned(), json!(expira));
            registro
        };
        let ahora = con(1_000.0);
        for vigente in [1_000_000, 1_300_000, 1_305_000] {
            assert!(!ahora.caducada(&registro(vigente)), "{vigente}");
        }
        for caducada in [999_999, 1_305_001, 87_700_000, i64::MAX, i64::MIN] {
            assert!(ahora.caducada(&registro(caducada)), "{caducada}");
        }
        assert!(ahora.caducada(&Map::new()));
    }
}
