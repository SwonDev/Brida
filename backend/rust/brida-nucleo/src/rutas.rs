//! Raíces y rutas del gestor resueltas como las resuelve `backend/gestor_modelos/rutas.py` al
//! importarse: el modo aislado de pruebas (`GESTOR_PRUEBA`), la biblioteca de modelos (`NVME`), las
//! cinco raíces de `raices.json` con sus valores por defecto, el estado (`ESTADO`), los secretos
//! (`ESTADO_FIRMAS`) y los ajustes del usuario (`AJUSTES`). Todo sale de un [`Entorno`] inyectable.

use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;

use serde_json::{Map, Value};

use crate::Error;
use crate::almacenamiento::{self, Confianza};
use crate::cerrojo::Cerrojo;
use crate::entorno::Entorno;
use crate::identidad;
use crate::json_py;
use crate::montajes::{self, Localidad};
use crate::posix;
use crate::sondas::{self, Sonda};
use crate::util;

/// Nombre que nunca existe: el marcador de una raíz no montada.
pub const NVME_NO_MONTADO: &str = "__nvme_no_montado__";
/// Claves admitidas en `raices.json`.
pub(crate) const CLAVES_RAICES: [&str; 5] =
    ["nvme", "hf_hub", "runtimes", "generaciones", "estado"];
/// Extensiones de secretos (en Python, los sufijos «.key», «.pem», «.p12» y «.token»).
const SUFIJOS_SECRETOS: [&str; 4] = ["key", "pem", "p12", "token"];
const PATRONES_SECRETOS: [&str; 14] = [
    "token",
    "credencial",
    "credenciales",
    "credential",
    "credentials",
    "secret",
    "secrets",
    "secreto",
    "secretos",
    "password",
    "passwd",
    "contrasena",
    "apikey",
    "clave",
];
const REGISTROS_FIRMA_COMPARTIDOS: [&str; 4] = [
    "firma-brida.json",
    "firma-brida-auditoria.jsonl",
    "firma-nonces.json",
    "firma-operador.json",
];
/// Archivos del almacén neutro que se heredan de `~/.minimax` al importar.
const HEREDADOS: [&str; 3] = [
    "modelos-imagen.json",
    "splash-automatico.log",
    "comparativa-motores.log",
];

/// `AJUSTES_DE_MODELOS`: los ajustes por modelo que escribe el alta y aplica el catálogo.
const AJUSTES_DE_MODELOS: &str = "modelos-locales.overrides.json";

/// Ajustes por defecto del gestor (`AJUSTES_DEFECTO`), en su orden.
pub fn ajustes_defecto() -> Map<String, Value> {
    let mut mapa = Map::new();
    mapa.insert("imagen_alta_automatica".to_owned(), Value::Bool(false));
    mapa.insert("reparar_modelos_solo".to_owned(), Value::Bool(true));
    mapa.insert("prometheus_archivo".to_owned(), Value::Bool(false));
    mapa.insert("prometheus_http".to_owned(), Value::Bool(false));
    mapa.insert("descarga_limite_mib_s".to_owned(), Value::from(0));
    mapa.insert("puertos_rango".to_owned(), Value::from(vec![8810, 8889]));
    mapa.insert(
        "hf_endpoint".to_owned(),
        Value::from("https://huggingface.co"),
    );
    mapa.insert("espejo_confiable".to_owned(), Value::Bool(false));
    mapa.insert("proxy_http".to_owned(), Value::from(""));
    mapa.insert("proxy_https".to_owned(), Value::from(""));
    mapa
}

/// Error de `raices.json` (`RaicesInvalidas` y `EstadoPartido` de Python).
#[derive(Debug, Clone, PartialEq, Eq)]
enum ErrorRaices {
    Invalidas(String),
    Partido(String, Box<Raices>),
}

/// Las cinco raíces configurables.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Raices {
    nvme: String,
    hf_hub: String,
    runtimes: String,
    generaciones: String,
    estado: String,
}

/// Lectura de un ajuste (`rutas.ajuste`).
#[derive(Debug, Clone, PartialEq)]
pub struct Ajuste {
    /// El valor: el del archivo, o el por defecto.
    pub valor: Option<Value>,
    /// `gestor.json` existe y es JSON válido pero no es un objeto: Python avisa por el registro
    /// («gestor.json no es un objeto: ignoro sus ajustes») y usa los valores por defecto.
    pub no_es_objeto: bool,
}

/// Raíces y rutas de Brida, resueltas una vez como al importar `rutas.py`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RutasBrida {
    entorno: Entorno,
    home: String,
    config_dir: String,
    raices_config: String,
    brida_tmp: String,
    nvme_pruebas: String,
    prueba: Option<String>,
    nvme: String,
    estado: String,
    runtimes: String,
    runtimes_dedicados: String,
    hf_hub: String,
    generaciones: String,
    catalogo: String,
    overrides: String,
    raices_error: Option<String>,
    estado_partido: Option<String>,
    ajustes: String,
}

/// `identidad_firma(app)["tipo"] in IDENTIDADES_SIN_LLAVERO`: lo que declara el Info.plist que sella la firma.
fn firmada_sin_equipo(app: &str) -> bool {
    let Ok(plist::Value::Dictionary(info)) =
        plist::Value::from_file(posix::unir(app, &["Contents", "Info.plist"]))
    else {
        return false;
    };
    let Some(identidad) = info
        .get("BridaIdentidadFirma")
        .and_then(plist::Value::as_dictionary)
    else {
        return false;
    };
    let campo = |nombre: &str| identidad.get(nombre).and_then(plist::Value::as_string);
    let valor = campo("valor").unwrap_or_default();
    match campo("tipo") {
        Some("adhoc") => valor.is_empty(),
        Some("proyecto") => {
            valor.len() == 40
                && valor
                    .bytes()
                    .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        }
        _ => false,
    }
}

impl RutasBrida {
    /// Resuelve todo desde `entorno`, con los mismos efectos que el import de `rutas.py`: sondas de
    /// escritura de raíces que no existen y la herencia de `~/.minimax` al almacén neutro.
    ///
    /// # Errors
    ///
    /// `Configuracion` donde el import de Python lanza: `BRIDA_TMP` en un volumen de red,
    /// `GESTOR_PRUEBA` vacía, inexistente o fuera del espacio de pruebas, `GESTOR_PRUEBA_RAIZ` mal
    /// puesta, unos `adicionales` que no se pueden recorrer o, en una prueba aislada, un estado
    /// partido (`estado_real` lo relanza al importar). `Io` si no se puede crear el almacén
    /// neutro. `NoPortado` si la resolución exige algo que aún vive solo en Python.
    pub fn resolver(entorno: &Entorno) -> Result<Self, Error> {
        let home = entorno.expandir("~");
        let config_dir = entorno
            .var_no_vacia("BRIDA_CONFIG_DIR")
            .map_or_else(|| posix::unir(&home, &[".config", "brida"]), str::to_owned);
        let raices_config = posix::unir(&config_dir, &["raices.json"]);
        let mut rutas = Self {
            entorno: entorno.clone(),
            home,
            config_dir,
            raices_config,
            brida_tmp: String::new(),
            nvme_pruebas: String::new(),
            prueba: None,
            nvme: String::new(),
            estado: String::new(),
            runtimes: String::new(),
            runtimes_dedicados: String::new(),
            hf_hub: String::new(),
            generaciones: String::new(),
            catalogo: String::new(),
            overrides: String::new(),
            raices_error: None,
            estado_partido: None,
            ajustes: String::new(),
        };
        let detectado = rutas.detectar_nvme()?;
        rutas.brida_tmp = rutas.raiz_tmp_de_desarrollo()?;
        let base_pruebas = posix::unir(&rutas.brida_tmp, &["pruebas-gestor"]);
        rutas.nvme_pruebas = rutas.raiz_pruebas(&base_pruebas);
        rutas.prueba = rutas.prueba_aislada()?;
        rutas.nvme = rutas.nvme_de_prueba()?.unwrap_or(detectado);
        rutas.heredar_almacen_neutro()?;
        if let Some(prueba) = rutas.prueba.clone() {
            let base = posix::unir(
                &rutas.nvme_pruebas,
                &["aislados", &std::process::id().to_string()],
            );
            rutas.estado = posix::unir(&prueba, &["estado"]);
            rutas.runtimes = posix::unir(&base, &["runtimes-locales"]);
            rutas.runtimes_dedicados = posix::unir(&base, &["runtimes"]);
            rutas.hf_hub = posix::unir(&base, &["hub"]);
            rutas.generaciones = posix::unir(&base, &["generaciones"]);
            rutas.catalogo = posix::unir(&prueba, &["catalogo.json"]);
            rutas.overrides = posix::unir(&prueba, &["overrides.json"]);
            rutas.ajustes = posix::unir(&prueba, &["gestor.json"]);
            // `motores_prueba` pide al importarse el estado real (`estado_real`), que relanza un
            // estado partido: con él, ningún ejecutable de Python llega a arrancar.
            let aislar = if rutas.home_ajeno() {
                Aislamiento::Aislar
            } else {
                Aislamiento::Compartir
            };
            if let Err(ErrorRaices::Partido(mensaje, _)) = rutas.raices_efectivas(aislar) {
                return Err(configuracion(mensaje));
            }
        } else {
            let dir_propio = format!("{}/.gestor-modelos-app", rutas.home);
            let dir_heredado = format!("{}/.minimax", rutas.home);
            let cat_propio = posix::unir(&dir_propio, &["modelos-locales.json"]);
            rutas.catalogo = if posix::existe(&cat_propio) {
                cat_propio
            } else {
                posix::unir(&dir_heredado, &["modelos-locales.json"])
            };
            rutas.overrides = posix::unir(&dir_propio, &[AJUSTES_DE_MODELOS]);
            let raices = match rutas.raices_efectivas(if rutas.home_ajeno() {
                Aislamiento::Aislar
            } else {
                Aislamiento::Compartir
            }) {
                Ok(raices) => raices,
                Err(ErrorRaices::Partido(mensaje, raices)) => {
                    let raices = *raices;
                    rutas.raices_error = Some(mensaje.clone());
                    rutas.estado_partido = Some(mensaje);
                    raices
                }
                Err(ErrorRaices::Invalidas(mensaje)) => {
                    rutas.raices_error = Some(mensaje);
                    let nvme = "/Volumes/AI".to_owned();
                    Raices {
                        estado: posix::unir(&rutas.home, &[".local", "state", "modelos-motores"]),
                        runtimes: posix::unir(&nvme, &["runtimes-locales"]),
                        hf_hub: posix::unir(&nvme, &["huggingface", "hub"]),
                        generaciones: posix::unir(&nvme, &["generaciones"]),
                        nvme,
                    }
                }
            };
            rutas.nvme = raices.nvme;
            rutas.estado = raices.estado;
            rutas.runtimes = raices.runtimes;
            rutas.runtimes_dedicados.clone_from(&rutas.runtimes);
            rutas.hf_hub = raices.hf_hub;
            rutas.generaciones = raices.generaciones;
            rutas.ajustes = format!("{}/.config/modelos-locales/gestor.json", rutas.home);
        }
        Ok(rutas)
    }

    /// Resuelve desde el entorno del proceso.
    ///
    /// # Errors
    ///
    /// Los de [`Entorno::del_proceso`] y [`resolver`](Self::resolver).
    pub fn del_entorno() -> Result<Self, Error> {
        Self::resolver(&Entorno::del_proceso()?)
    }

    /// El entorno del que se resolvió.
    pub fn entorno(&self) -> &Entorno {
        &self.entorno
    }

    /// `H`: el home en uso (`os.path.expanduser("~")`).
    pub fn home(&self) -> &str {
        &self.home
    }

    /// Carpeta de la cuenta según la base de cuentas (`H_CANONICO`).
    pub fn home_canonico(&self) -> &str {
        self.entorno.home_canonico()
    }

    /// `BRIDA_TMP`: temporales de desarrollo.
    pub fn tmp(&self) -> &str {
        &self.brida_tmp
    }

    /// Directorio de configuración de Brida (`CONFIG_DIR_RAICES`).
    pub fn config_dir(&self) -> &str {
        &self.config_dir
    }

    /// `raices.json`.
    pub fn raices_config(&self) -> &str {
        &self.raices_config
    }

    /// El `almacenamiento.json` configurado.
    pub fn almacen(&self) -> String {
        almacenamiento::ruta_configuracion(&self.entorno)
    }

    /// `NVME_PRUEBAS`: espacio reservado de las pruebas.
    pub fn nvme_pruebas(&self) -> &str {
        &self.nvme_pruebas
    }

    /// `PRUEBA`: la carpeta de la prueba aislada, si la hay.
    pub fn prueba(&self) -> Option<&str> {
        self.prueba.as_deref()
    }

    /// `NVME`: la biblioteca de modelos.
    pub fn nvme(&self) -> &str {
        &self.nvme
    }

    /// `ESTADO`: la raíz del estado compartido.
    pub fn raiz_estado(&self) -> &str {
        &self.estado
    }

    /// `RUNTIMES`.
    pub fn runtimes(&self) -> &str {
        &self.runtimes
    }

    /// `RUNTIMES_DEDICADOS`: en pruebas `aislados/<pid>/runtimes`; en producción, igual que `RUNTIMES`.
    pub fn runtimes_dedicados(&self) -> &str {
        &self.runtimes_dedicados
    }

    /// `AGENTES`: carpeta de los agentes launchd (`<prueba>/LaunchAgents` en pruebas).
    pub fn agentes(&self) -> String {
        self.prueba.as_deref().map_or_else(
            || format!("{}/Library/LaunchAgents", self.home),
            |prueba| posix::unir(prueba, &["LaunchAgents"]),
        )
    }

    /// `SUSHI_ROOT`: el estado de Sushi en el almacenamiento de datos; en pruebas `<prueba>/sushi`.
    pub fn sushi_raiz(&self) -> String {
        self.prueba.as_deref().map_or_else(
            || posix::unir(&self.nvme, &["sushi"]),
            |prueba| posix::unir(prueba, &["sushi"]),
        )
    }

    /// `SUSHI_HOME`: el HOME con que arranca Sushi (su `.sushi`).
    pub fn sushi_home(&self) -> String {
        posix::unir(&self.sushi_raiz(), &["home"])
    }

    /// `SUSHI_SERVE`: las carpetas que publican cada pack con el id del catálogo.
    pub fn sushi_servir(&self) -> String {
        posix::unir(&self.sushi_raiz(), &["servir"])
    }

    /// `UZU_ROOT`: el estado del runtime de uzu; en pruebas `<prueba>/uzu`.
    pub fn uzu_raiz(&self) -> String {
        self.prueba.as_deref().map_or_else(
            || posix::unir(&self.runtimes_dedicados, &["uzu-run"]),
            |prueba| posix::unir(prueba, &["uzu"]),
        )
    }

    /// `UZU_HOME`: el HOME propio de uzu (su caché y sus registros).
    pub fn uzu_home(&self) -> String {
        posix::unir(&self.uzu_raiz(), &["home"])
    }

    /// `UZU_SERVE`: las carpetas que uzu publica como registro local.
    pub fn uzu_servir(&self) -> String {
        posix::unir(&self.uzu_raiz(), &["servir"])
    }

    /// `CATALOGO`: `modelos-locales.json` (o `catalogo.json` en pruebas).
    pub fn catalogo(&self) -> &str {
        &self.catalogo
    }

    /// `LOGS_SERVICIOS`: registros y cerrojos de los servicios de modelo.
    pub fn logs_servicios(&self) -> String {
        self.de_prueba(".config/modelos-locales/servicios", "servicios-logs")
    }

    /// `SERVICIOS`: el registro de puertos de los servicios de modelo.
    pub fn servicios(&self) -> String {
        self.de_prueba(".config/modelos-locales/servicios.json", "servicios.json")
    }

    /// `PARADAS_DELIBERADAS`: los servicios que el usuario paró a propósito.
    pub fn paradas_deliberadas(&self) -> String {
        self.de_prueba(
            ".config/modelos-locales/paradas-deliberadas.json",
            "modelos-locales/paradas-deliberadas.json",
        )
    }

    /// `marca_acceso_rechazado()`: qué copia de Brida no quiso abrir «Acceso almacenamiento».
    pub fn marca_acceso_rechazado(&self) -> String {
        self.de_prueba(
            ".config/modelos-locales/acceso-rechazado.json",
            "modelos-locales/acceso-rechazado.json",
        )
    }

    /// `INSTANCIAS`: el registro de instancias que escribe cada gestor de `mcode-servidor`.
    pub fn instancias(&self) -> String {
        self.de_prueba(
            ".config/modelos-locales/instancias.json",
            "modelos-locales/instancias.json",
        )
    }

    /// `retencion.RUTA`: los plazos de reposo y las precargas que el usuario fijó por modelo.
    pub fn retencion(&self) -> String {
        self.de_prueba(".config/modelos-locales/retencion.json", "retencion.json")
    }

    /// `CATALOGO_IMAGEN`: el catálogo de los modelos de imagen, aparte del de chat.
    pub fn catalogo_imagen(&self) -> String {
        self.de_prueba(
            ".gestor-modelos-app/modelos-imagen.json",
            "modelos-imagen.json",
        )
    }

    /// `LOG_COMPARATIVA`: el registro de la comparativa de motores, en el almacén neutro.
    pub fn log_comparativa(&self) -> String {
        self.de_prueba(
            ".gestor-modelos-app/comparativa-motores.log",
            "comparativa-motores.log",
        )
    }

    /// `_p(real, prueba)`: `prueba` dentro de la carpeta de pruebas si la hay; si no, `real` bajo
    /// el HOME.
    fn de_prueba(&self, real: &str, prueba: &str) -> String {
        self.prueba.as_deref().map_or_else(
            || posix::unir(&self.home, &[real]),
            |carpeta| posix::unir(carpeta, &[prueba]),
        )
    }

    /// `OVERRIDES`: `modelos-locales.overrides.json` (o `overrides.json` en pruebas).
    pub fn overrides(&self) -> &str {
        &self.overrides
    }

    /// Marca de una transacción de firmas publicada y pendiente de asentar (`TRANSACCION_FIRMAS_PENDIENTE`).
    pub fn transaccion_firmas_pendiente(&self) -> String {
        self.estado_firmas("firma-transaccion-pendiente.json")
    }

    /// `HF_HUB`.
    pub fn hf_hub(&self) -> &str {
        &self.hf_hub
    }

    /// `IMAGEN`: los pesos de imagen; en una prueba aislada, en el espacio propio del proceso.
    pub fn imagen(&self) -> String {
        match self.prueba {
            Some(_) => posix::unir(
                &self.nvme_pruebas,
                &["aislados", &std::process::id().to_string(), "imagen"],
            ),
            None => format!("{}/imagen", self.nvme),
        }
    }

    /// `GENERACIONES`.
    pub fn generaciones(&self) -> &str {
        &self.generaciones
    }

    /// `RAICES_ERROR`: el error legible de `raices.json`, si lo hay.
    pub fn raices_error(&self) -> Option<&str> {
        self.raices_error.as_deref()
    }

    /// `ESTADO_PARTIDO`: el conflicto de estado partido, si lo hay.
    pub fn estado_partido(&self) -> Option<&str> {
        self.estado_partido.as_deref()
    }

    /// `ESTADO_FIRMAS`: la carpeta privada de los secretos.
    pub fn carpeta_firmas(&self) -> String {
        match &self.prueba {
            Some(prueba) => posix::unir(prueba, &["firmas-privadas"]),
            None => posix::unir(&self.home, &[".local", "state", "modelos-motores"]),
        }
    }

    /// `AJUSTES`: el `gestor.json` de ajustes del usuario.
    pub fn ajustes(&self) -> &str {
        &self.ajustes
    }

    /// `aislado()`: si es una prueba aislada.
    pub fn aislado(&self) -> bool {
        self.prueba.is_some()
    }

    /// `estado(nombre)`: los secretos van a la carpeta privada; el resto, a `ESTADO`.
    pub fn estado(&self, nombre: &str) -> String {
        if es_sensible(nombre) || registro_firma_compartido(nombre) {
            return self.estado_firmas(nombre);
        }
        posix::unir(&self.estado, &[nombre])
    }

    /// `estado_firmas(nombre)`: registro público de firma en `ESTADO`; un secreto, en la privada. Sin certificado
    /// (`firma_local`), todo lo de firmas es privado y va aparte.
    pub fn estado_firmas(&self, nombre: &str) -> String {
        if nombre.starts_with("firma-") && self.firma_local() {
            return posix::unir(&self.carpeta_firmas(), &["firma-local", nombre]);
        }
        if registro_firma_compartido(nombre) {
            return posix::unir(&self.estado, &[nombre]);
        }
        posix::unir(&self.carpeta_firmas(), &[nombre])
    }

    /// `firma_local()`: la app que contiene el paquete no lleva un equipo de Apple ni un certificado de quien la usa.
    fn firma_local(&self) -> bool {
        self.prueba.is_none()
            && identidad::app_contenedora(&self.entorno).is_some_and(|app| firmada_sin_equipo(&app))
    }

    /// `ajuste(clave)`: el valor de `gestor.json` sobre los de por defecto.
    pub fn ajuste(&self, clave: &str) -> Ajuste {
        let defecto = || ajustes_defecto().get(clave).cloned();
        let leido = std::fs::read_to_string(&self.ajustes)
            .ok()
            .and_then(|texto| serde_json::from_str::<Value>(&texto).ok());
        match leido {
            None => Ajuste {
                valor: defecto(),
                no_es_objeto: false,
            },
            Some(Value::Object(datos)) => Ajuste {
                valor: datos.get(clave).cloned().or_else(defecto),
                no_es_objeto: false,
            },
            Some(_) => Ajuste {
                valor: defecto(),
                no_es_objeto: true,
            },
        }
    }

    /// `raiz_datos()`: la carpeta de datos persistente de Brida, con la regla de la app.
    /// `None` si el troncal está declarado pero no disponible.
    ///
    /// # Errors
    ///
    /// Los de [`almacenamiento::raiz_troncal`].
    pub fn raiz_datos(&self) -> Result<Option<String>, Error> {
        if let Some(directa) = self.entorno.var("BRIDA_DATA_ROOT").map(str::trim)
            && !directa.is_empty()
        {
            return Ok(Some(self.entorno.absoluta(&self.entorno.expandir(directa))));
        }
        let config = almacenamiento::cargar(&self.entorno);
        let personal = self.entorno.home_canonico();
        if !json_py::verdadero(config.get("troncal")) {
            return Ok(Some(posix::unir(
                personal,
                &["Library", "Application Support", "Brida"],
            )));
        }
        let troncal = almacenamiento::raiz_troncal(&self.entorno)?;
        Ok(almacenamiento::raiz_datos(troncal.as_deref(), personal))
    }

    /// `_limpiar_scratch_aislado`: al salir de una prueba aislada, quita `aislados/` si quedó vacía
    /// (el scratch de este proceso solo existe si algo escribió en él).
    pub fn limpiar_scratch_aislado(&self) {
        if self.prueba.is_none() {
            return;
        }
        let base = posix::unir(&self.nvme_pruebas, &["aislados"]);
        let propio = posix::unir(&base, &[&std::process::id().to_string()]);
        let _ = std::fs::remove_dir_all(propio);
        let _ = std::fs::remove_dir(base);
    }

    // --- Lo que corre al importar ---

    fn responde(&self, ruta: &str) -> bool {
        sondas::responde(ruta, self.entorno.cwd())
    }

    /// Si el volumen de `ruta` está montado y contesta (`volumen_caido` de `rutas.py`, sin la causa). Con `false`
    /// la orden se deja al original, que es quien explica a la persona qué disco falta.
    pub fn volumen_disponible(&self, ruta: &str) -> bool {
        let absoluta = self.entorno.absoluta(ruta);
        !absoluta.split('/').any(|tramo| tramo == NVME_NO_MONTADO)
            && self.responde(ruta)
            && almacenamiento::identidad_raiz(ruta, &self.entorno, None).is_ok_and(|identidad| {
                match identidad.confianza {
                    Confianza::Desconectado | Confianza::Colgado => false,
                    Confianza::Conflicto => !identidad.declarado, // otro disco en el sitio del configurado
                    Confianza::Verificada | Confianza::Local => true,
                }
            })
    }

    fn real(&self, ruta: &str) -> String {
        self.entorno.real(ruta)
    }

    fn absoluta(&self, ruta: &str) -> String {
        self.entorno.absoluta(ruta)
    }

    pub(crate) fn config(&self) -> Map<String, Value> {
        almacenamiento::cargar(&self.entorno)
    }

    fn raiz_tmp_de_desarrollo(&self) -> Result<String, Error> {
        if let Some(en_entorno) = self.entorno.var_no_vacia("BRIDA_TMP") {
            if montajes::localidad(en_entorno) != Localidad::Local {
                return Err(configuracion(format!(
                    "BRIDA_TMP ({en_entorno}) está en un volumen de red o no se pudo comprobar: \
                     los temporales de pruebas tienen que estar en el disco local"
                )));
            }
            return Ok(en_entorno.to_owned());
        }
        let Some(backend) = self.entorno.backend() else {
            return Ok("/private/tmp/brida-pruebas".to_owned());
        };
        let checkout = self.real(&posix::unir(backend, &[".."]));
        // Dentro de `Brida.app` no hay checkout: escribir ahí rompería su firma.
        if checkout.ends_with(".app/Contents/Resources") {
            return Ok(self.entorno.expandir("~/Library/Caches/Brida/tmp"));
        }
        if montajes::localidad(&checkout) == Localidad::Local {
            return Ok(posix::unir(&checkout, &["tmp"]));
        }
        Ok("/private/tmp/brida-pruebas".to_owned())
    }

    fn raiz_pruebas(&self, base_pruebas: &str) -> String {
        let pedida = self
            .entorno
            .var("GESTOR_TMP_PRUEBAS")
            .unwrap_or(base_pruebas);
        let solicitada = self.real(pedida);
        let base = self.real(base_pruebas);
        if posix::cuelga_de(&solicitada, &base) == Some(true) {
            solicitada
        } else {
            base
        }
    }

    fn prueba_aislada(&self) -> Result<Option<String>, Error> {
        let Some(solicitada) = self.entorno.var("GESTOR_PRUEBA") else {
            return Ok(None);
        };
        if solicitada.trim().is_empty() {
            return Err(configuracion(
                "GESTOR_PRUEBA está definida pero vacía: las pruebas no pueden escribir el estado \
                 real; lanzar con una carpeta aislada o sin la variable"
                    .to_owned(),
            ));
        }
        let real = self.real(&self.absoluta(&self.entorno.expandir(solicitada)));
        if !posix::es_directorio(&real) {
            return Err(configuracion(format!(
                "GESTOR_PRUEBA no apunta a una carpeta existente: {real}"
            )));
        }
        if posix::cuelga_de(&real, &self.nvme_pruebas) == Some(true) {
            return Ok(Some(real));
        }
        Err(configuracion(format!(
            "GESTOR_PRUEBA debe estar dentro de {}",
            self.nvme_pruebas
        )))
    }

    fn nvme_de_prueba(&self) -> Result<Option<String>, Error> {
        // El nombre antiguo se sigue leyendo: ignorarlo dejaría a un guion antiguo fuera de su aislamiento.
        let pedida = self
            .entorno
            .var("GESTOR_PRUEBA_RAIZ")
            .or_else(|| self.entorno.var("GESTOR_NVME_PRUEBA"));
        let Some(solicitada) = pedida else {
            return Ok(None);
        };
        let Some(prueba) = &self.prueba else {
            return Err(configuracion(
                "GESTOR_PRUEBA_RAIZ solo se admite con GESTOR_PRUEBA (prueba aislada)".to_owned(),
            ));
        };
        let real = self.real(&self.absoluta(&self.entorno.expandir(solicitada)));
        let sandbox = self.real(prueba);
        if !posix::es_directorio(&real)
            || real == sandbox
            || posix::cuelga_de(&real, &sandbox) != Some(true)
        {
            return Err(configuracion(format!(
                "GESTOR_PRUEBA_RAIZ debe ser una subcarpeta existente de GESTOR_PRUEBA: {real}"
            )));
        }
        Ok(Some(real))
    }

    /// `_heredar` de `ruta_propia` para los archivos que `rutas.py` resuelve al importar.
    fn heredar_almacen_neutro(&self) -> Result<(), Error> {
        self.unir_ajustes_de_modelos();
        self.heredar(AJUSTES_DE_MODELOS)?;
        HEREDADOS.iter().try_for_each(|nombre| self.heredar(nombre))
    }

    /// `_unir_ajustes_de_modelos()`: reúne una sola vez en el almacén neutro los ajustes por modelo que
    /// quedaron repartidos entre él y `~/.minimax`. Lo que tenía el neutro queda en `….antes-de-unir`, que
    /// además indica que ya está hecho. Si algo no se puede leer o escribir, se queda como estaba.
    fn unir_ajustes_de_modelos(&self) {
        let destino = posix::unir(
            &format!("{}/.gestor-modelos-app", self.home),
            &[AJUSTES_DE_MODELOS],
        );
        let origen = posix::unir(&format!("{}/.minimax", self.home), &[AJUSTES_DE_MODELOS]);
        let hecho = format!("{destino}.antes-de-unir");
        if self.prueba.is_some() || posix::existe(&hecho) || !posix::es_archivo(&origen) {
            return;
        }
        let Ok(_turno) = Cerrojo::tomar(Path::new(&format!("{destino}.lock"))) else {
            return;
        };
        if posix::existe(&hecho) {
            return;
        }
        let Some(Value::Object(heredados)) = util::leer_json(Path::new(&origen)) else {
            return;
        };
        let propios = if posix::existe(&destino) {
            let Some(Value::Object(propios)) = util::leer_json(Path::new(&destino)) else {
                return;
            };
            propios
        } else {
            Map::new()
        };
        let copia = format!("{hecho}.tmp");
        // Un intento cortado a medias ya dejó la copia, y esa es la buena.
        let guardado = (posix::existe(&copia)
            || util::guardar_json(Path::new(&copia), &Value::Object(propios.clone()), None)
                .is_ok())
            && util::guardar_json(
                Path::new(&destino),
                &Value::Object(sumar_ajustes(propios, &heredados)),
                None,
            )
            .is_ok();
        if guardado {
            let _ = std::fs::rename(&copia, &hecho);
        }
    }

    /// `rutas._heredar(nombre)`: fuera de una prueba, la primera vez copia (`copy2`) el archivo
    /// de `~/.minimax` al almacén neutro `~/.gestor-modelos-app`, sin borrarlo. Lo hace al
    /// importarse cada módulo que guarda una `ruta_propia` (`estado_sistema`, por ejemplo).
    ///
    /// # Errors
    ///
    /// `Io` si no se puede crear el almacén neutro (`os.makedirs` lanza); la copia que falla se
    /// ignora, como en el original.
    pub fn heredar(&self, nombre: &str) -> Result<(), Error> {
        if self.prueba.is_some() {
            return Ok(());
        }
        let propio = format!("{}/.gestor-modelos-app", self.home);
        let destino = posix::unir(&propio, &[nombre]);
        let origen = posix::unir(&format!("{}/.minimax", self.home), &[nombre]);
        if posix::existe(&destino) || !posix::es_archivo(&origen) {
            return Ok(());
        }
        std::fs::create_dir_all(&propio)
            .map_err(|causa| Error::io("al crear el almacén neutro de Brida", causa))?;
        copiar_con_metadatos(&origen, &destino);
        Ok(())
    }

    pub(crate) fn home_ajeno(&self) -> bool {
        self.real(&self.home) != self.real(self.entorno.home_canonico())
    }

    /// `en_disco_protegido`: si está en el disco del Mac y la persona lo ha protegido. Entonces no
    /// admite raíces de datos (C0).
    pub(crate) fn en_disco_protegido(&self, ruta: &str) -> bool {
        almacenamiento::protege_disco_interno(&self.config()) && self.bajo_disco_interno(ruta)
    }

    /// `rechazo_de_biblioteca`: por qué una carpeta no vale como biblioteca, o `None` si vale. Es la
    /// única regla; pasa los mismos casos que la del original y la de la app (`bibliotecas.json`).
    pub(crate) fn rechazo_de_biblioteca(&self, ruta: &str) -> Option<RechazoBiblioteca> {
        let texto = self.entorno.expandir(ruta.trim());
        if !texto.starts_with('/')
            || texto.split('/').any(|p| p == "..")
            || matches!(
                posix::directorio(&self.absoluta(&texto)).as_str(),
                "/" | "/Volumes"
            )
        {
            return Some(RechazoBiblioteca::RutaInvalida);
        }
        self.en_disco_protegido(&texto)
            .then_some(RechazoBiblioteca::DiscoProtegido)
    }

    fn bajo_disco_interno(&self, ruta: &str) -> bool {
        let texto = self.absoluta(ruta);
        let real = if self.responde(&texto) {
            self.real(&texto)
        } else {
            texto
        };
        if real.split('/').nth(1) == Some("Volumes") {
            return false;
        }
        montajes::montaje_de(&real).is_some_and(|m| {
            !montajes::en_volumen_de_red(&real) && montajes::es_el_disco_del_mac(&m.punto)
        })
    }

    pub(crate) fn bibliotecas_declaradas(
        &self,
        config: &Map<String, Value>,
    ) -> Result<Vec<String>, Error> {
        let mut asignaciones: Vec<&Map<String, Value>> = Vec::new();
        if let Some(Value::Object(troncal)) = config.get("troncal") {
            asignaciones.push(troncal);
        }
        match config.get("adicionales") {
            Some(Value::Array(lista)) => {
                for adicional in lista {
                    // Sin `tipos` no es un destino: su disco solo conserva una biblioteca anterior o los motores.
                    let sin_tipos =
                        matches!(adicional.get("tipos"), Some(Value::Array(t)) if t.is_empty());
                    if let Some(Value::Object(volumen)) = adicional.get("volumen")
                        && !sin_tipos
                    {
                        asignaciones.push(volumen);
                    }
                }
            }
            // Python recorre `x or []`: lo falso, las cadenas y los objetos no aportan nada; un
            // número o `true` no se pueden recorrer y tumban el import.
            Some(valor @ (Value::Number(_) | Value::Bool(true)))
                if json_py::verdadero(Some(valor)) =>
            {
                return Err(configuracion(
                    "«adicionales» de almacenamiento.json no se puede recorrer".to_owned(),
                ));
            }
            _ => {}
        }
        let mut bibliotecas = Vec::new();
        for asignacion in asignaciones {
            let Some(ruta) = asignacion.get("ruta").and_then(Value::as_str) else {
                continue;
            };
            if !ruta.starts_with('/') {
                continue;
            }
            let Some(montaje) = montajes::montaje_de(ruta) else {
                continue;
            };
            let punto = if montaje.punto.is_empty() {
                "/"
            } else {
                &montaje.punto
            };
            if punto == "/" && ruta != "/" {
                continue;
            }
            if let Some(biblioteca) =
                almacenamiento::raiz_modelos(Some(ruta), self.entorno.home_canonico())
            {
                bibliotecas.push(biblioteca);
            }
        }
        Ok(bibliotecas)
    }

    /// `_detectar_nvme`: la carpeta `AI` de la biblioteca, o el marcador no montado.
    pub(crate) fn detectar_nvme(&self) -> Result<String, Error> {
        let raiz_volumenes = self.absoluta(self.entorno.raiz_volumenes());
        let es_configuracion_real = raiz_volumenes == "/Volumes";
        let config = if es_configuracion_real {
            Some(self.config())
        } else {
            None
        };
        self.detectar_nvme_en(&raiz_volumenes, config)
    }

    /// El cuerpo de [`detectar_nvme`](Self::detectar_nvme) con la raíz de volúmenes y la
    /// configuración ya leída: `None` indica que la raíz no es la configuración real.
    fn detectar_nvme_en(
        &self,
        raiz_volumenes: &str,
        config_leida: Option<Map<String, Value>>,
    ) -> Result<String, Error> {
        let no_montado = posix::unir(raiz_volumenes, &[NVME_NO_MONTADO, "AI"]);
        let es_configuracion_real = config_leida.is_some();
        let config = config_leida.unwrap_or_default();
        // El troncal es la decisión explícita del usuario. Si está configurado pero desconectado,
        // suplantado o sin identidad verificable, no se elige un candidato ni un adicional.
        if let Some(troncal) = config.get("troncal") {
            if troncal.is_object() {
                let estado =
                    almacenamiento::verificar_volumen(Some(troncal), &config, &self.entorno)?;
                return Ok(biblioteca_del_troncal(
                    estado,
                    self.entorno.home_canonico(),
                    &no_montado,
                ));
            }
            if !troncal.is_null() {
                return Ok(no_montado);
            }
        }
        let mut declaradas = if es_configuracion_real {
            self.bibliotecas_declaradas(&config)?
        } else {
            Vec::new()
        };
        if !declaradas.is_empty() {
            declaradas.retain(|r| self.rechazo_de_biblioteca(r).is_none());
            if declaradas.len() == 1 {
                return Ok(declaradas.swap_remove(0));
            }
            if declaradas.len() > 1 {
                return Ok(no_montado);
            }
        }
        let mut volumenes: Vec<String> =
            std::fs::read_dir(raiz_volumenes).map_or_default(|entradas| {
                entradas
                    .flatten()
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            });
        volumenes.sort();
        let mut candidatos = Vec::new();
        for volumen in volumenes {
            let raiz_vol = posix::unir(raiz_volumenes, &[&volumen]);
            if !self.responde(&raiz_vol) || !posix::es_montaje(&raiz_vol) {
                continue;
            }
            let biblioteca = posix::unir(&raiz_vol, &["AI"]);
            let marcador = posix::unir(&raiz_vol, &[".brida-volumen"]);
            if (posix::es_directorio(&biblioteca) || posix::existe(&marcador))
                && self.rechazo_de_biblioteca(&biblioteca).is_none()
            {
                candidatos.push(biblioteca);
            }
        }
        if candidatos.len() == 1 {
            return Ok(candidatos.swap_remove(0));
        }
        Ok(no_montado)
    }

    /// `_normalizar_raiz`.
    pub(crate) fn normalizar_raiz(
        &self,
        clave: &str,
        valor: &Value,
        comprobar: Existencia,
    ) -> Result<String, String> {
        let texto = valor
            .as_str()
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .ok_or_else(|| {
                format!("la raíz «{clave}» debe ser una ruta absoluta (texto no vacío)")
            })?;
        let valor = self.entorno.expandir(texto);
        if !valor.starts_with('/') {
            return Err(format!(
                "la raíz «{clave}» debe ser una ruta absoluta: {valor}"
            ));
        }
        if valor.split('/').any(|p| p == "..") {
            return Err(format!("la raíz «{clave}» no puede contener «..»: {valor}"));
        }
        let raiz = self.absoluta(&valor);
        // Una carpeta que ya no se podría elegir se sigue leyendo; con el disco del Mac protegido, no.
        if clave == "nvme"
            && self.rechazo_de_biblioteca(&raiz) == Some(RechazoBiblioteca::DiscoProtegido)
        {
            return Err(format!(
                "la raíz «nvme» ({raiz}) está en el disco del Mac, que está protegido: desactiva la \
                 protección en Ajustes › Almacenamiento o elige otro volumen"
            ));
        }
        if !self.responde(&raiz) {
            return Ok(raiz);
        }
        let partes: Vec<&str> = raiz.split('/').collect();
        if partes.len() >= 3 && partes.get(1) == Some(&"Volumes") {
            let volumen = partes.get(..3).map_or_default(|p| p.join("/"));
            if !posix::existe(&volumen) && !posix::existe_sin_seguir(&volumen) {
                return Ok(raiz);
            }
        }
        if posix::existe(&raiz) {
            if !posix::es_directorio(&raiz) {
                return Err(format!(
                    "la raíz «{clave}» existe pero no es un directorio: {raiz}"
                ));
            }
            return Ok(raiz);
        }
        if comprobar == Existencia::Diferir {
            return Ok(raiz);
        }
        let mut ancestro = raiz.clone();
        while !posix::es_directorio(&ancestro) {
            if posix::existe_sin_seguir(&ancestro) {
                return Err(format!(
                    "la raíz «{clave}» ({raiz}) no puede crearse: «{ancestro}» es un archivo"
                ));
            }
            let padre = posix::directorio(&ancestro);
            if padre == ancestro {
                break;
            }
            ancestro = padre;
        }
        let escritura = if posix::es_directorio(&ancestro) {
            sondas::sonda_escritura(&ancestro, self.entorno.cwd())
        } else {
            Sonda::No
        };
        if escritura == Sonda::No {
            return Err(format!(
                "la raíz «{clave}» ({raiz}) no existe y su ancestro ({ancestro}) no es escribible; \
                 no se puede crear"
            ));
        }
        Ok(raiz)
    }

    /// `_leer_raices_config`.
    pub(crate) fn leer_raices_config(&self) -> Result<Map<String, Value>, String> {
        let texto = match std::fs::read(&self.raices_config) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Map::new()),
            Err(error) => {
                return Err(format!(
                    "no se puede leer o no es un JSON válido: {}",
                    error_os_py(&error, &self.raices_config)
                ));
            }
        };
        let datos: Value = std::str::from_utf8(&texto)
            .map_err(|error| error.to_string())
            .and_then(|t| serde_json::from_str(t).map_err(|error| error.to_string()))
            .map_err(|error| format!("no se puede leer o no es un JSON válido: {error}"))?;
        let Value::Object(datos) = datos else {
            return Err(format!(
                "debe ser un objeto JSON con las raíces: {}",
                CLAVES_RAICES.join(", ")
            ));
        };
        let mut desconocidas: Vec<&str> = datos
            .keys()
            .map(String::as_str)
            .filter(|k| !CLAVES_RAICES.contains(k))
            .collect();
        desconocidas.sort_unstable();
        if !desconocidas.is_empty() {
            return Err(format!(
                "tiene claves desconocidas: {}",
                desconocidas.join(", ")
            ));
        }
        Ok(datos)
    }

    /// `runtimes_por_defecto`.
    pub(crate) fn runtimes_por_defecto(&self, biblioteca: &str) -> String {
        let texto = self.absoluta(biblioteca);
        let real = if self.responde(&texto) {
            self.real(&texto)
        } else {
            texto.clone()
        };
        if texto.split('/').any(|p| p == NVME_NO_MONTADO)
            || montajes::montajes().is_empty()
            || montajes::en_volumen_de_red(&real)
        {
            return posix::unir(&self.home, &["AI", "runtimes"]);
        }
        posix::unir(biblioteca, &["runtimes"])
    }

    /// `estado_por_defecto`: `(ruta, origen)` del estado sin «estado» en `raices.json`.
    pub(crate) fn estado_por_defecto(
        &self,
        nvme: &str,
        aislamiento: Aislamiento,
    ) -> Result<String, String> {
        let volumen = posix::unir(nvme, &["estado", "modelos-motores"]);
        if migracion_hecha(&self.home) {
            return Ok(volumen);
        }
        let heredado = posix::unir(&self.home, &[".local", "state", "modelos-motores"]);
        if self.estado_con_contenido(&heredado) {
            if aislamiento == Aislamiento::Compartir && self.estado_con_contenido(&volumen) {
                return Err(format!(
                    "el estado de Brida está partido: hay estado público en el HOME ({heredado}) y \
                     en el volumen ({volumen}) y ninguno está declarado como raíz. Declara «estado» \
                     en {} con la carpeta que debe usarse, o une los dos con «python3 -m \
                     gestor_modelos.migracion_estado fusionar --origen <la otra> --destino <la \
                     elegida>» (informe en seco; añade --si para aplicar).",
                    self.raices_config
                ));
            }
            return Ok(heredado);
        }
        if aislamiento == Aislamiento::Aislar {
            return Ok(posix::unir(
                &self.home,
                &[".local", "state", "modelos-motores-aislado"],
            ));
        }
        Ok(volumen)
    }

    /// `estado_con_contenido`.
    fn estado_con_contenido(&self, carpeta: &str) -> bool {
        if !self.responde(carpeta) {
            return false;
        }
        if !std::fs::symlink_metadata(carpeta).is_ok_and(|m| m.is_dir()) {
            return false;
        }
        let Ok(entradas) = std::fs::read_dir(carpeta) else {
            return false;
        };
        let Ok(entradas): Result<Vec<_>, _> = entradas.collect() else {
            return false;
        };
        entradas.iter().any(|entrada| {
            let nombre = entrada.file_name().to_string_lossy().into_owned();
            if nombre.starts_with('.') || nombre_opaco(&nombre) {
                return false;
            }
            std::fs::symlink_metadata(entrada.path()).is_ok_and(|m| m.is_file() && m.len() > 0)
        })
    }

    /// `raices_efectivas`.
    fn raices_efectivas(&self, aislar: Aislamiento) -> Result<Raices, ErrorRaices> {
        let envolver = |e: String| {
            ErrorRaices::Invalidas(format!("raices.json ({}): {e}", self.raices_config))
        };
        let cfg = self.leer_raices_config().map_err(envolver)?;
        let nvme_configurado = cfg.contains_key("nvme");
        let nvme_crudo = match cfg.get("nvme") {
            Some(valor) => valor.clone(),
            None => Value::from(self.detectar_nvme().map_err(|e| envolver(e.to_string()))?),
        };
        let nvme = self
            .normalizar_raiz("nvme", &nvme_crudo, Existencia::from(nvme_configurado))
            .map_err(envolver)?;
        let o_defecto = |clave: &str, defecto: String| {
            cfg.get(clave)
                .cloned()
                .unwrap_or_else(|| Value::from(defecto))
        };
        let hf_hub = self
            .normalizar_raiz(
                "hf_hub",
                &o_defecto("hf_hub", posix::unir(&nvme, &["huggingface", "hub"])),
                Existencia::from(cfg.contains_key("hf_hub") || nvme_configurado),
            )
            .map_err(envolver)?;
        let runtimes = self
            .normalizar_raiz(
                "runtimes",
                &o_defecto("runtimes", self.runtimes_por_defecto(&nvme)),
                Existencia::from(cfg.contains_key("runtimes")),
            )
            .map_err(envolver)?;
        let generaciones = self
            .normalizar_raiz(
                "generaciones",
                &o_defecto("generaciones", posix::unir(&nvme, &["generaciones"])),
                Existencia::from(cfg.contains_key("generaciones") || nvme_configurado),
            )
            .map_err(envolver)?;
        let estado_crudo = match cfg.get("estado") {
            Some(valor) => valor.clone(),
            None => match self.estado_por_defecto(
                &nvme,
                if nvme_configurado {
                    Aislamiento::Compartir
                } else {
                    aislar
                },
            ) {
                Ok(ruta) => Value::from(ruta),
                Err(mensaje) => {
                    return Err(ErrorRaices::Partido(
                        mensaje,
                        Box::new(Raices {
                            nvme,
                            hf_hub,
                            runtimes,
                            generaciones,
                            estado: format!("/Volumes/{NVME_NO_MONTADO}/estado-partido"),
                        }),
                    ));
                }
            },
        };
        let estado = self
            .normalizar_raiz(
                "estado",
                &estado_crudo,
                Existencia::from(cfg.contains_key("estado") || nvme_configurado),
            )
            .map_err(envolver)?;
        Ok(Raices {
            nvme,
            hf_hub,
            runtimes,
            generaciones,
            estado,
        })
    }
}

/// Por qué una carpeta no vale como biblioteca (`RUTA_INVALIDA` y `DISCO_PROTEGIDO`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RechazoBiblioteca {
    /// No es una carpeta dentro de un disco.
    RutaInvalida,
    /// Está en el disco del Mac y la persona lo ha protegido.
    DiscoProtegido,
}

/// Si una raíz que no existe se exige (`comprobar_existencia`) o se difiere hasta usarla.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Existencia {
    Exigir,
    Diferir,
}

impl From<bool> for Existencia {
    fn from(declarada: bool) -> Self {
        if declarada {
            Self::Exigir
        } else {
            Self::Diferir
        }
    }
}

/// Si el estado por defecto se aísla bajo un HOME ajeno (`aislar_estado and not nvme_configurado`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Aislamiento {
    Aislar,
    Compartir,
}

/// La decisión del troncal ya verificado: si está conectado, su biblioteca; en cualquier otro
/// estado (desconectado, sin verificar o sin biblioteca), el marcador no montado. Pura, para
/// probar la regla sin tocar discos.
fn biblioteca_del_troncal(
    estado: almacenamiento::Verificacion,
    home: &str,
    no_montado: &str,
) -> String {
    match estado {
        almacenamiento::Verificacion::Conectado { raiz, .. } => {
            almacenamiento::raiz_modelos(Some(&raiz), home).unwrap_or_else(|| no_montado.to_owned())
        }
        _ => no_montado.to_owned(),
    }
}

fn configuracion(mensaje: String) -> Error {
    Error::Configuracion { mensaje }
}

/// `[Errno N] descripción: 'ruta'`, como el texto de un `OSError` de Python.
fn error_os_py(error: &std::io::Error, ruta: &str) -> String {
    let Some(codigo) = error.raw_os_error() else {
        return error.to_string();
    };
    let texto = std::io::Error::from_raw_os_error(codigo).to_string();
    let descripcion = texto
        .split_once(" (os error")
        .map_or(texto.as_str(), |(d, _)| d);
    format!("[Errno {codigo}] {descripcion}: '{ruta}'")
}

/// `_sumar_ajustes`: los ajustes de los dos almacenes, modelo a modelo. Ante un choque vale el heredado, que
/// es el que aplicaba el catálogo.
fn sumar_ajustes(
    propios: Map<String, Value>,
    heredados: &Map<String, Value>,
) -> Map<String, Value> {
    let mut suma = propios;
    for (ident, vigente) in heredados {
        let (Some(Value::Object(entrada)), Value::Object(vigente)) = (suma.get_mut(ident), vigente)
        else {
            suma.insert(ident.clone(), vigente.clone());
            continue;
        };
        let motores_previos = entrada.get("motores").and_then(Value::as_object).cloned();
        for (clave, valor) in vigente {
            entrada.insert(clave.clone(), valor.clone());
        }
        if let (Some(mut motores), Some(Value::Object(propios_del_vigente))) =
            (motores_previos, vigente.get("motores"))
        {
            motores.extend(propios_del_vigente.clone());
            entrada.insert("motores".to_owned(), Value::Object(motores));
        }
        // Sumar el motor elegido del otro almacén cambiaría el motor con el que ya funciona.
        if !vigente.contains_key("motor_elegido") {
            entrada.shift_remove("motor_elegido");
        }
    }
    suma
}

/// `shutil.copy2` sin atributos extendidos: contenido, permisos y fechas. Un fallo se ignora,
/// como en `_heredar`.
fn copiar_con_metadatos(origen: &str, destino: &str) {
    if std::fs::copy(origen, destino).is_err() {
        return;
    }
    if let Ok(datos) = std::fs::metadata(origen) {
        let _ = std::fs::set_permissions(
            destino,
            std::fs::Permissions::from_mode(datos.permissions().mode()),
        );
        if let (Ok(acceso), Ok(cambio), Ok(archivo)) = (
            datos.accessed(),
            datos.modified(),
            std::fs::File::options().write(true).open(destino),
        ) {
            let _ = archivo.set_times(
                std::fs::FileTimes::new()
                    .set_accessed(acceso)
                    .set_modified(cambio),
            );
        }
    }
}

fn migracion_hecha(home: &str) -> bool {
    let ruta = posix::unir(home, &[".local", "state", "brida-migracion.json"]);
    std::fs::read_to_string(ruta)
        .ok()
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .is_some_and(|v| v.get("estado").and_then(Value::as_str) == Some("migrada"))
}

/// `_registro_firma_compartido`.
fn registro_firma_compartido(nombre: &str) -> bool {
    let base = posix::nombre(nombre).to_lowercase();
    let base = base.strip_suffix(".lock").unwrap_or(&base);
    REGISTROS_FIRMA_COMPARTIDOS.contains(&base)
}

/// `es_sensible`: material secreto que permanece en el HOME.
pub fn es_sensible(nombre: &str) -> bool {
    let base = nombre
        .strip_suffix(".lock")
        .unwrap_or(nombre)
        .to_lowercase();
    if registro_firma_compartido(nombre) {
        return false;
    }
    let partes: std::collections::HashSet<&str> = base.split(['.', '_', '-']).collect();
    base.starts_with("firma-")
        || base == "cursor.key"
        || base
            .rsplit_once('.')
            .is_some_and(|(_, extension)| SUFIJOS_SECRETOS.contains(&extension))
        || PATRONES_SECRETOS.iter().any(|p| partes.contains(p))
        || (partes.contains("api") && partes.contains("key"))
}

/// `nombre_opaco`: un nombre del estado que nunca se lee ni se copia como estado público.
pub fn nombre_opaco(nombre: &str) -> bool {
    let base = posix::nombre(nombre).to_lowercase();
    es_sensible(&base)
        || base.starts_with("firma")
        || base
            .rsplit_once('.')
            .is_some_and(|(_, extension)| extension == "lock")
        || base == "cuentas.json"
        || base == ".ds_store"
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::sistema;
    use std::collections::BTreeMap;

    fn base(nombre: &str) -> String {
        let ruta =
            std::env::temp_dir().join(format!("brida-rutas-{nombre}-{}", std::process::id()));
        std::fs::create_dir_all(&ruta).unwrap();
        std::fs::canonicalize(&ruta)
            .unwrap()
            .to_string_lossy()
            .into_owned()
    }

    fn entorno(base: &str, extra: &[(&str, String)]) -> Entorno {
        let mut variables = BTreeMap::new();
        variables.insert("HOME".to_owned(), format!("{base}/home"));
        variables.insert("BRIDA_TMP".to_owned(), base.to_owned());
        for (clave, valor) in extra {
            variables.insert((*clave).to_owned(), valor.clone());
        }
        Entorno::nuevo(variables, format!("{base}/cuenta"))
            .con_raiz_volumenes(format!("{base}/vols"))
    }

    #[test]
    fn dentro_de_la_app_los_temporales_van_a_la_cache_de_la_persona() {
        let base = base("app");
        let variables = BTreeMap::from([("HOME".to_owned(), format!("{base}/home"))]);
        let entorno = Entorno::nuevo(variables, format!("{base}/cuenta"))
            .con_raiz_volumenes(format!("{base}/vols"))
            .con_backend("/Applications/Brida.app/Contents/Resources/backend");
        let rutas = RutasBrida::resolver(&entorno).unwrap();
        assert_eq!(rutas.tmp(), format!("{base}/home/Library/Caches/Brida/tmp"));
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn una_carpeta_vale_como_biblioteca_igual_que_en_la_app_y_en_el_original() {
        let casos: Vec<Value> = serde_json::from_str(include_str!(
            "../../../../App/Tests/GestorModelosTests/Fixtures/bibliotecas.json"
        ))
        .unwrap();
        let base = base("biblioteca");
        let conf = format!("{base}/home/.config/brida");
        std::fs::create_dir_all(&conf).unwrap();
        for (protegido, campo) in [(false, "rechazo"), (true, "rechazo_protegido")] {
            std::fs::write(
                format!("{conf}/almacenamiento.json"),
                format!(r#"{{"version": 1, "protegerDiscoInterno": {protegido}}}"#),
            )
            .unwrap();
            let rutas = RutasBrida::resolver(&entorno(&base, &[])).unwrap();
            for caso in &casos {
                let visto = caso["ruta"]
                    .as_str()
                    .and_then(|r| rutas.rechazo_de_biblioteca(r));
                let codigo = visto.map(|r| match r {
                    RechazoBiblioteca::RutaInvalida => "ruta_invalida",
                    RechazoBiblioteca::DiscoProtegido => "disco_interno_protegido",
                });
                assert_eq!(codigo, caso[campo].as_str(), "{caso}");
            }
        }
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn la_prueba_aislada_manda_sobre_la_configuracion() {
        let base = base("prueba");
        let prueba = format!("{base}/pruebas-gestor/caso/prueba");
        std::fs::create_dir_all(format!("{prueba}/datos")).unwrap();
        let rutas = RutasBrida::resolver(&entorno(
            &base,
            &[
                ("GESTOR_PRUEBA", prueba.clone()),
                ("GESTOR_PRUEBA_RAIZ", format!("{prueba}/datos")),
            ],
        ))
        .unwrap();
        assert_eq!(
            rutas.ajustes(),
            format!("{prueba}/gestor.json"),
            "ajustes en la prueba"
        );
        assert_eq!(
            rutas.estado("metricas.prom"),
            format!("{prueba}/estado/metricas.prom"),
            "estado"
        );
        assert_eq!(
            rutas.estado("api_key.txt"),
            format!("{prueba}/firmas-privadas/api_key.txt"),
            "un secreto va a la carpeta privada"
        );
        assert_eq!(
            rutas.nvme(),
            format!("{prueba}/datos"),
            "GESTOR_PRUEBA_RAIZ"
        );
        let antiguo = RutasBrida::resolver(&entorno(
            &base,
            &[
                ("GESTOR_PRUEBA", prueba.clone()),
                ("GESTOR_NVME_PRUEBA", format!("{prueba}/datos")),
            ],
        ))
        .unwrap();
        assert_eq!(antiguo.nvme(), rutas.nvme(), "el nombre antiguo aún aísla");
        let fuera = RutasBrida::resolver(&entorno(&base, &[("GESTOR_PRUEBA", base.clone())]));
        assert!(
            matches!(fuera, Err(Error::Configuracion { .. })),
            "fuera del espacio de pruebas"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    /// Borra la carpeta de la prueba aunque un `assert` panique, para no dejar residuos.
    struct Limpia(String);

    impl Drop for Limpia {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// Un `almacenamiento.json` en el HOME aislado con un troncal declarado, resuelto con una
    /// raíz de volúmenes temporal (ningún volumen real del host se lee).
    fn almacenamiento_con_troncal(
        base: &str,
        troncal: Value,
        adicionales: Option<Value>,
    ) -> RutasBrida {
        let config_dir = format!("{base}/home/.config/brida");
        std::fs::create_dir_all(&config_dir).unwrap();
        let mut config = Map::new();
        config.insert("version".to_owned(), Value::from(1));
        if !troncal.is_null() {
            config.insert("troncal".to_owned(), troncal);
        }
        if let Some(adicionales) = adicionales {
            config.insert("adicionales".to_owned(), adicionales);
        }
        std::fs::write(
            format!("{config_dir}/almacenamiento.json"),
            serde_json::to_string(&config).unwrap(),
        )
        .unwrap();
        RutasBrida::resolver(&entorno(base, &[])).unwrap()
    }

    /// El fixture de la rama del troncal: un troncal declarado (el que pruebe cada caso) y un
    /// adicional que sí está conectado de verdad, `/` con el UUID real del propio núcleo.
    fn troncal_y_adicional(base: &str, troncal: Value) -> RutasBrida {
        let uuid = sistema::uuid_del_volumen(std::path::Path::new("/"))
            .expect("/ debe tener UUID legible para discriminar la rama en cualquier Mac");
        almacenamiento_con_troncal(
            base,
            troncal,
            Some(serde_json::json!([{"volumen": {
                "ruta": "/", "uuid": uuid}, "tipos": ["modelos"]}])),
        )
    }

    /// La rama del troncal con la configuración cargada: sin la rama, el resultado sale del
    /// barrido de candidatos; con ella, del troncal. Así cada prueba discrimina en cualquier Mac.
    #[test]
    fn el_troncal_desconectado_falla_cerrado_aunque_haya_adicional() {
        let base = base("troncal-cerrado");
        let _limpieza = Limpia(base.clone());
        let rutas = troncal_y_adicional(
            &base,
            serde_json::json!({"ruta": format!("{base}/Troncal"), "uuid": "uuid-troncal"}),
        );
        let vol = format!("{base}/vols");
        assert_eq!(
            rutas.detectar_nvme_en(&vol, Some(rutas.config())).unwrap(),
            format!("{vol}/__nvme_no_montado__/AI"),
            "el troncal desconectado no se sustituye por el adicional"
        );
    }

    #[test]
    fn el_troncal_con_identidad_distinta_falla_cerrado() {
        let base = base("troncal-uuid");
        let _limpieza = Limpia(base.clone());
        // El adicional lleva un uuid distinto para que, sin la rama, salga su biblioteca y no el
        // marcador: así la prueba discrimina en cualquier Mac.
        let rutas = almacenamiento_con_troncal(
            &base,
            serde_json::json!({"ruta": "/", "uuid": "uuid-anterior"}),
            Some(serde_json::json!([{"volumen": {
                "ruta": format!("{base}/Adicional"), "uuid": "uuid-otro"}}])),
        );
        let vol = format!("{base}/vols");
        assert_eq!(
            rutas.detectar_nvme_en(&vol, Some(rutas.config())).unwrap(),
            format!("{vol}/__nvme_no_montado__/AI"),
            "una identidad que no coincide no se sustituye"
        );
    }

    #[test]
    fn un_troncal_de_tipo_invalido_falla_cerrado() {
        let base = base("troncal-invalido");
        let _limpieza = Limpia(base.clone());
        let rutas = troncal_y_adicional(&base, serde_json::json!("texto"));
        let vol = format!("{base}/vols");
        assert_eq!(
            rutas.detectar_nvme_en(&vol, Some(rutas.config())).unwrap(),
            format!("{vol}/__nvme_no_montado__/AI")
        );
    }

    /// Caso contrario: sin troncal el adicional manda, y la rama no interfiere.
    #[test]
    fn el_adicional_solo_da_su_biblioteca() {
        let base = base("adicional-solo");
        let _limpieza = Limpia(base.clone());
        let rutas = troncal_y_adicional(&base, serde_json::json!(null));
        assert_eq!(
            rutas
                .detectar_nvme_en(&format!("{base}/vols"), Some(rutas.config()))
                .unwrap(),
            format!("{base}/cuenta/Brida/AI"),
            "el adicional conectado da su biblioteca"
        );
    }

    /// La rama del troncal barrida con una raíz de volúmenes inyectada: el marcador se
    /// construye desde la raíz inyectada, no desde `/Volumes`.
    #[test]
    fn la_raiz_inyectada_construye_el_marcador() {
        let base = base("candidatos-raiz");
        let _limpieza = Limpia(base.clone());
        let rutas = almacenamiento_con_troncal(
            &base,
            serde_json::json!({"ruta": format!("{base}/vols/Extra"), "uuid": "uuid-otro"}),
            None,
        );
        std::fs::create_dir_all(format!("{base}/vols/Extra")).unwrap();
        assert_eq!(
            rutas
                .detectar_nvme_en(&format!("{base}/vols"), Some(rutas.config()))
                .unwrap(),
            format!("{base}/vols/__nvme_no_montado__/AI"),
            "el marcador sale de la raíz inyectada"
        );
    }

    #[test]
    fn la_decision_del_troncal_elige_biblioteca_o_marcador() {
        let marcador = "/raiz/__nvme_no_montado__/AI".to_owned();
        let home = "/raiz/home";
        let casos = [
            (
                almacenamiento::Verificacion::Conectado {
                    raiz: "/raiz/Troncal".to_owned(),
                    punto: "/raiz/Troncal".to_owned(),
                },
                Some("/raiz/Troncal/AI"),
                "conectado: la biblioteca del troncal",
            ),
            (
                almacenamiento::Verificacion::NoConectado {
                    motivo: "no está montado",
                },
                None,
                "desconectado: marcador",
            ),
            (
                almacenamiento::Verificacion::SinVerificar {
                    punto: "/raiz/Troncal".to_owned(),
                    motivo: "hay otro volumen en su lugar",
                },
                None,
                "sin verificar: marcador",
            ),
        ];
        for (estado, esperado, descripcion) in casos {
            let esperado = esperado.unwrap_or(marcador.as_str());
            assert_eq!(
                biblioteca_del_troncal(estado, home, &marcador),
                esperado,
                "{descripcion}"
            );
        }
        // Sin biblioteca deducible del volumen conectado, el marcador.
        assert_eq!(
            biblioteca_del_troncal(
                almacenamiento::Verificacion::Conectado {
                    raiz: "/".to_owned(),
                    punto: "/".to_owned(),
                },
                "/",
                &marcador,
            ),
            marcador,
            "sin biblioteca: marcador"
        );
    }

    #[test]
    fn sin_prueba_el_estado_sale_de_las_raices() {
        let base = base("raices");
        let rutas = RutasBrida::resolver(&entorno(&base, &[])).unwrap();
        assert_eq!(
            rutas.raiz_estado(),
            format!("{base}/home/.local/state/modelos-motores-aislado"),
            "HOME ajeno y volumen solo autodetectado: estado aislado"
        );
        assert_eq!(
            rutas.ajustes(),
            format!("{base}/home/.config/modelos-locales/gestor.json"),
            "ajustes del HOME"
        );
        std::fs::create_dir_all(format!("{base}/home/.config/brida")).unwrap();
        std::fs::write(
            format!("{base}/home/.config/brida/raices.json"),
            r#"{"estado": "rel"}"#,
        )
        .unwrap();
        let rutas = RutasBrida::resolver(&entorno(&base, &[])).unwrap();
        assert!(
            rutas
                .raices_error()
                .is_some_and(|e| e.contains("debe ser una ruta absoluta")),
            "raíz relativa"
        );
        assert_eq!(
            rutas.raiz_estado(),
            format!("{base}/home/.local/state/modelos-motores"),
            "caída completa"
        );
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn una_brida_sin_certificado_lleva_aparte_sus_registros_de_firma() {
        let base = base("firma-local");
        let contenido = format!("{base}/Brida.app/Contents");
        std::fs::create_dir_all(format!("{contenido}/Resources/backend")).unwrap();
        let hoja = "0123456789abcdef0123456789abcdef01234567";
        for (tipo, valor, local) in [
            ("equipo", "ABCDE12345", false),
            ("certificado", hoja, false),
            ("proyecto", hoja, true),
            ("proyecto", "otra cosa", false),
            ("adhoc", "", true),
        ] {
            std::fs::write(
                format!("{contenido}/Info.plist"),
                format!(
                    r#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
                    <key>BridaIdentidadFirma</key><dict><key>tipo</key><string>{tipo}</string>
                    <key>valor</key><string>{valor}</string></dict></dict></plist>"#
                ),
            )
            .unwrap();
            let entorno = entorno(&base, &[]).con_backend(format!("{contenido}/Resources/backend"));
            let rutas = RutasBrida::resolver(&entorno).unwrap();
            assert_eq!(
                rutas
                    .transaccion_firmas_pendiente()
                    .contains("/firma-local/"),
                local,
                "{tipo}"
            );
            assert!(
                !rutas.estado_firmas("cursor.key").contains("/firma-local/"),
                "lo que no es de firmas no cambia"
            );
        }
        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn clasifica_los_nombres_del_estado() {
        assert!(es_sensible("api_key.txt"), "api + key");
        assert!(es_sensible("hf.token.lock"), "sufijo .token con cerrojo");
        assert!(!es_sensible("firma-brida.json"), "registro compartido");
        assert!(es_sensible("firma-privada.json"), "firma-");
        assert!(!es_sensible("metricas.prom"), "estado público");
        assert!(nombre_opaco("cuentas.json"), "cuentas");
        assert!(nombre_opaco("algo.lock"), "cerrojo");
    }
}
