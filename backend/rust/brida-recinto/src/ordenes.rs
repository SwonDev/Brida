//! `brida agentes ejecutar …` y `brida agentes internet …`: leen la línea de órdenes y llaman a lo demás.

use std::ffi::OsString;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use brida_agentes::pulso::{Pulso, Salida};
use brida_agentes::tareas::{self, PorAbrir, SinAbrir};
use brida_agentes::{Lugar, encerrados, lugar, lugar_de_repaso};
use brida_nucleo::{Cerrojo, RutasBrida, puertos, puertos_gestores};
use serde_json::{Map, Value, json};

use crate::cuenta;
use crate::cuidador::{self, Reponer, Tarea};
use crate::destino::Destino;
use crate::omp;
use crate::permisos::{Ambito, Permisos, Respuesta};
use crate::propios::{self, Avisos, DeTarea};
use crate::suelta::{self, Suelta};
use crate::{cuentas, herramientas, reparto, repaso, textos};

/// La versión de lo que contesta `internet`.
const VERSION_CONTRATO: u32 = 1;
/// El gestor que atiende a OMP.
const GESTOR: &str = "omp";
/// El tramo en el que Brida pone sus servicios (embeddings, visión, voz) y los modelos que enciende.
const DE_SERVICIOS: std::ops::RangeInclusive<u64> = 8700..=8949;
/// El de Magnitude, que no deja elegirlo.
const DE_MAGNITUDE: u64 = 10_100;
/// Lo que devuelve un terminal cuando no encuentra el programa, y cuando no puede abrirlo.
pub(crate) const NO_ENCONTRADO: u8 = 127;
const NO_ABIERTO: u8 = 126;
/// El código de un programa al que se le cierra el terminal: 128 más SIGHUP.
const CERRADO: u8 = 129;
/// Lo que tarda un cuidador en cerrar su tarea si nadie lo mata, con margen.
const LO_QUE_DURA_UN_CIERRE: Duration = Duration::from_secs(60);

/// Un fallo con su código, para la app, y su frase, para la persona.
pub(crate) struct Fallo {
    pub(crate) codigo: &'static str,
    pub(crate) mensaje: String,
    /// Lo que dijo el sistema, para quien lo tenga que arreglar.
    pub(crate) detalle: Option<String>,
    pub(crate) salida: u8,
}

/// `brida agentes ejecutar --copia <id> … -- <programa>`: devuelve el código del programa.
#[must_use]
pub fn ejecutar(argumentos: &[OsString]) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| abrir(&rutas, argumentos));
    codigo_de(hecho)
}

/// El código del programa o, si no se ha abierto, el del fallo, con su frase.
pub(crate) fn codigo_de(hecho: Result<u8, Fallo>) -> u8 {
    match hecho {
        Ok(codigo) => codigo,
        Err(fallo) => {
            let _ = writeln!(std::io::stderr().lock(), "brida: {}", fallo.mensaje);
            fallo.salida
        }
    }
}

/// `brida agentes internet ver|avisos|permitir|negar <id> …`: contesta en JSON.
#[must_use]
pub fn internet(argumentos: &[OsString]) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| atender(&rutas, argumentos));
    contestar(hecho)
}

/// Escribe la respuesta con el sobre común y devuelve su código.
pub(crate) fn contestar(hecho: Result<Map<String, Value>, Fallo>) -> u8 {
    let (datos, error, codigo) = match hecho {
        Ok(datos) => (datos, Value::Null, 0),
        Err(fallo) => (
            Map::new(),
            json!({"codigo": fallo.codigo, "mensaje": fallo.mensaje, "detalle": fallo.detalle}),
            fallo.salida,
        ),
    };
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    respuesta.insert(
        "estado".to_owned(),
        json!(if codigo == 0 { "ok" } else { "error" }),
    );
    respuesta.insert("error".to_owned(), error);
    respuesta.extend(datos);
    let escrito = writeln!(std::io::stdout().lock(), "{}", Value::Object(respuesta));
    if escrito.is_err() { 1 } else { codigo }
}

fn abrir(rutas: &RutasBrida, argumentos: &[OsString]) -> Result<u8, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    let pedido = Pedido::leer(argumentos).ok_or_else(|| Fallo::uso(idioma))?;
    let lugar = lugar(rutas, &pedido.copia)
        .or_else(|_| lugar_de_repaso(rutas, &pedido.copia))
        .map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let gestor = puertos_gestores::de(Path::new(rutas.home()), &pedido.gestor)
        .ok_or_else(|| Fallo::uso(idioma))?
        .0;
    // Mientras viva, nadie más abre, descarta ni cambia esta copia.
    let _ocupada = ocupar(&lugar).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let permisos = permisos_de(&lugar);
    for destino in &pedido.permitir {
        permisos
            .responder(
                &destino_de(destino, idioma)?,
                Respuesta::Permitir,
                Ambito::Tarea,
            )
            .map_err(|causa| Fallo::sistema(idioma, &causa))?;
    }
    let permisos = if pedido.sin_preguntar {
        permisos.con_plazo(Duration::ZERO)
    } else {
        permisos
    };
    let tarea = Tarea {
        permisos,
        plazo: pedido.plazo,
        puerto_cualquiera: pedido.puerto_cualquiera,
        servidores: pedido.servidores,
        variables: pedido.variables,
        orden: pedido.orden,
        ..tarea(rutas, &lugar, &pedido.gestor, gestor)
    };
    cuidar(rutas, pedido.copia, &tarea)
}

/// `brida agentes tareas abrir <id> [--programa <ruta>]`: abre OMP, o el programa que lleve, en la copia de una tarea a la que le ha tocado. `gestor` pone en
/// marcha el que le da los modelos y `ficha`, su `models.yml` para un modelo, con [`crate::DIRECCION`] donde va la dirección.
#[must_use]
pub fn abrir_tarea(
    argumentos: &[OsString],
    gestor: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| abrir_una(&rutas, argumentos, gestor, ficha));
    codigo_de(hecho)
}

fn abrir_una(
    rutas: &RutasBrida,
    argumentos: &[OsString],
    asegurar: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> Result<u8, Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let palabras: Vec<&str> = argumentos.iter().filter_map(|a| a.to_str()).collect();
    let (id, dado) = match palabras[..] {
        [id] => (id, None),
        [id, "--programa", ruta] => (id, Some(PathBuf::from(ruta))),
        _ => return Err(Fallo::uso(idioma)),
    };
    let pedido = tareas::por_abrir(rutas, id).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let abierta = if pedido.programa.es_de_cuenta() {
        abrir_con_cuenta(rutas, id, &pedido)
    } else {
        abrir_pedido(rutas, (id, dado), &pedido, asegurar, ficha)
    };
    // Con otro programa todavía dentro no es que no se pueda abrir: ya hay uno.
    if let Err(fallo) = &abierta
        && fallo.codigo != "en_uso"
    {
        // Que no arranque el gestor puede ser del momento; lo demás no se arregla volviendo a probar.
        let que = if fallo.codigo == "sin_gestor" {
            SinAbrir::Insistir
        } else {
            SinAbrir::Parar
        };
        let _ = tareas::no_se_abre(rutas, id, fallo.mensaje.clone(), que);
    }
    abierta
}

/// Lo que hace falta para abrir OMP con un modelo.
struct ConQue {
    /// Su `models.yml`.
    ficha: String,
    programa: PathBuf,
    /// El puerto del gestor, ya en marcha.
    gestor: u16,
}

fn con_que_abrir(
    rutas: &RutasBrida,
    modelo: &str,
    dado: Option<PathBuf>,
    asegurar: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> Result<ConQue, Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let no_abierto = |codigo, mensaje| Fallo {
        codigo,
        mensaje,
        detalle: None,
        salida: NO_ABIERTO,
    };
    let ficha = ficha(rutas, modelo).ok_or_else(|| {
        let mensaje = textos::SIN_MODELO.en(idioma, &[("modelo", modelo)]);
        no_abierto("sin_modelo", mensaje)
    })?;
    let programa = dado
        .or_else(|| omp::localizar(rutas))
        .ok_or_else(|| no_abierto("sin_omp", textos::SIN_OMP.en(idioma, &[])))?;
    // Antes de leer su puerto: al ponerse en marcha puede cambiar.
    if !asegurar(rutas) {
        return Err(no_abierto("sin_gestor", textos::SIN_GESTOR.en(idioma, &[])));
    }
    let gestor = puertos_gestores::de(Path::new(rutas.home()), GESTOR)
        .ok_or_else(|| Fallo::uso(idioma))?
        .0;
    Ok(ConQue {
        ficha,
        programa,
        gestor,
    })
}

fn abrir_pedido(
    rutas: &RutasBrida,
    (id, dado): (&str, Option<PathBuf>),
    pedido: &PorAbrir,
    asegurar: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> Result<u8, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    let ConQue {
        ficha,
        programa,
        gestor,
    } = con_que_abrir(rutas, &pedido.modelo, dado, asegurar, ficha)?;
    let lugar = buscar(rutas, &pedido.copia, idioma)?;
    let _ocupada = ocupar(&lugar).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let permitidos = permisos_de(&lugar)
        .recoger_avisos()
        .map_err(|causa| Fallo::sistema(idioma, &causa))?;
    let mut orden = vec![programa.to_string_lossy().into_owned()];
    orden.extend(omp::argumentos(
        id,
        &lugar.copia,
        pedido,
        &permitidos,
        idioma,
    ));
    let persona = Path::new(entorno.home_canonico());
    let tarea = Tarea {
        preparacion: Some(omp::preparacion(
            &programa,
            ficha,
            pedido.con_instrucciones.then_some(persona),
            idioma,
        )),
        orden,
        reponer: Some(reponer(rutas, asegurar)),
        ..tarea(rutas, &lugar, GESTOR, gestor)
    };
    cuidar(rutas, pedido.copia.clone(), &tarea)
}

/// Abre en su copia un programa que trabaja con la cuenta de la persona. No pasa por el gestor de modelos ni por el paso a internet.
fn abrir_con_cuenta(rutas: &RutasBrida, id: &str, pedido: &PorAbrir) -> Result<u8, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    let ruta = cuentas::que_este(pedido.programa, rutas)?;
    let lugar = buscar(rutas, &pedido.copia, idioma)?;
    let _ocupada = ocupar(&lugar).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let brida = std::env::current_exe()
        .map_err(|causa| Fallo::sistema(idioma, &brida_nucleo::Error::io("abrir Brida", causa)))?;
    let legibles = herramientas::de_la_persona(entorno);
    let argumentos = |puerto| {
        propios::argumentos_de_tarea(&DeTarea {
            id,
            pedido,
            avisos: Avisos {
                brida: &brida,
                carpeta: &lugar.copia,
            },
            legibles: &legibles,
            puerto,
            idioma,
        })
    };
    let suelta = Suelta {
        programa: pedido.programa,
        ruta,
        arbol: lugar.arbol.clone(),
        copia: lugar.copia.clone(),
        turnos: turnos(rutas),
        relevo: relevo(&lugar),
        argumentos: &argumentos,
    };
    suelta::ejecutar(&suelta, entorno, al_reposar(rutas, pedido.copia.clone()))
        .map_err(|fallo| de_cuidar(fallo, idioma))
}

/// `brida agentes tareas repartir --json-stdin [--programa <ruta de OMP>]`: pide a un modelo que parta un encargo y contesta con el plan.
/// No crea ninguna tarea.
#[must_use]
pub fn repartir(argumentos: &[OsString]) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| {
            let idioma = textos::idioma_de(rutas.entorno());
            let (sueltas, programa) =
                repaso::argumentos(argumentos).ok_or_else(|| Fallo::uso(idioma))?;
            if sueltas != ["--json-stdin"] {
                return Err(Fallo::uso(idioma));
            }
            reparto::repartir(&rutas, programa.as_deref())
                .map_err(|causa| Fallo::de_copias(&causa, idioma))
        });
    contestar(hecho)
}

/// `brida agentes tareas repaso <id> [--programa <ruta>]`: hace el paso del repaso en el que está una tarea y contesta en
/// JSON al acabar.
#[must_use]
pub fn repasar(argumentos: &[OsString]) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| {
            let idioma = textos::idioma_de(rutas.entorno());
            let (sueltas, programa) =
                repaso::argumentos(argumentos).ok_or_else(|| Fallo::uso(idioma))?;
            let [id] = sueltas[..] else {
                return Err(Fallo::uso(idioma));
            };
            repaso::repasar(&rutas, id, programa.as_deref())
                .map(|()| Map::new())
                .map_err(|causa| Fallo::de_copias(&causa, idioma))
        });
    contestar(hecho)
}

/// `brida agentes tareas leer <copia de repaso> <modelo> [--programa <ruta>]`: abre OMP sin pantalla para que lea unos cambios, y
/// escribe lo que contesta. La llama el repaso.
#[must_use]
pub fn leer(
    argumentos: &[OsString],
    gestor: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> u8 {
    let hecho = RutasBrida::del_entorno()
        .map_err(|causa| Fallo::sistema("es", &causa))
        .and_then(|rutas| leer_cambios(&rutas, argumentos, gestor, ficha));
    codigo_de(hecho)
}

fn leer_cambios(
    rutas: &RutasBrida,
    argumentos: &[OsString],
    asegurar: fn(&RutasBrida) -> bool,
    ficha: impl FnOnce(&RutasBrida, &str) -> Option<String>,
) -> Result<u8, Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let (sueltas, dado) = repaso::argumentos(argumentos).ok_or_else(|| Fallo::uso(idioma))?;
    let [id, modelo] = sueltas[..] else {
        return Err(Fallo::uso(idioma));
    };
    let con_que = con_que_abrir(rutas, modelo, dado, asegurar, ficha)?;
    let lugar = lugar_de_repaso(rutas, id).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let _ocupada = ocupar(&lugar).map_err(|causa| Fallo::de_copias(&causa, idioma))?;
    let dejado = |nombre: &str| {
        std::fs::read_to_string(lugar.copia.join(nombre)).map_err(|causa| {
            Fallo::sistema(idioma, &brida_nucleo::Error::io("leer el encargo", causa))
        })
    };
    let mut orden = vec![con_que.programa.to_string_lossy().into_owned()];
    let encargo = dejado(repaso::ENCARGO)?;
    orden.extend(omp::argumentos_para_leer(modelo, &lugar.copia, &encargo));
    let tarea = Tarea {
        preparacion: Some(omp::preparacion_para_leer(
            &con_que.programa,
            con_que.ficha,
            (dejado(repaso::CAMBIOS)?, dejado(repaso::ESQUEMA)?),
            idioma,
        )),
        orden,
        // Solo necesita el modelo: ni lo que se haya permitido al proyecto.
        permisos: Permisos::nuevos(
            lugar.copia.join("internet.json"),
            lugar.copia.join("internet-de-nadie.json"),
        )
        .con_plazo(Duration::ZERO),
        plazo: Some(repaso::PLAZO_LECTURA),
        reponer: Some(reponer(rutas, asegurar)),
        ..tarea(rutas, &lugar, GESTOR, con_que.gestor)
    };
    cuidar(rutas, id.to_owned(), &tarea)
}

/// La copia, para el cuidador que va a abrir. Si el anterior ya no está y su relevo acaba de cerrar, espera a que termine.
fn ocupar(lugar: &Lugar) -> Result<Cerrojo, brida_agentes::Fallo> {
    let limite = Instant::now() + LO_QUE_DURA_UN_CIERRE;
    loop {
        match lugar.cuidar() {
            Err(_)
                if Instant::now() < limite
                    && Pulso::leer(&lugar.copia).is_some_and(|pulso| !pulso.vive()) =>
            {
                thread::sleep(Duration::from_millis(100));
            }
            hecho => return hecho,
        }
    }
}

/// Lo común a todo lo que se abre en una copia.
fn tarea(rutas: &RutasBrida, lugar: &Lugar, nombre: &str, gestor: u16) -> Tarea {
    // El gestor de OMP tiene al lado de su configuración el socket con el que cuenta quién lo usa.
    let sesion = Path::new(rutas.home()).join(".omp/modelos-servidor.sock");
    Tarea {
        arbol: lugar.arbol.clone(),
        casa: lugar.casa.clone(),
        herramientas: lugar.copia.join("herramientas"),
        pulso: lugar.copia.clone(),
        preparacion: None,
        permisos: permisos_de(lugar),
        turnos: turnos(rutas),
        gestor,
        reponer: None,
        sesion: (nombre == GESTOR).then_some(sesion),
        puerto_cualquiera: false,
        servidores: Vec::new(),
        vedados: de_brida(rutas),
        relevo: relevo(lugar),
        plazo: None,
        variables: Vec::new(),
        orden: Vec::new(),
    }
}

/// Dónde se reparten los puertos entre las tareas.
fn turnos(rutas: &RutasBrida) -> PathBuf {
    PathBuf::from(rutas.estado("agentes")).join("puertos")
}

/// Quien acaba de cerrar una copia si a su cuidador lo matan antes.
fn relevo(lugar: &Lugar) -> Option<(PathBuf, Vec<String>)> {
    std::env::current_exe().ok().map(|brida| {
        let id = lugar.copia.file_name().unwrap_or_default();
        let orden = ["agentes", "recoger", &id.to_string_lossy()].map(str::to_owned);
        (brida, orden.to_vec())
    })
}

/// Guarda la copia. Si no se puede ahora, sigue entera y se vuelve a intentar en el reposo siguiente.
fn al_reposar(rutas: &RutasBrida, id: String) -> impl Fn() + Send + Sync + 'static {
    let rutas = rutas.clone();
    move || {
        let _ = brida_agentes::guardar_en_reposo(&rutas, &id);
    }
}

/// Lo pone en marcha otra vez si se ha cerrado, por ejemplo al actualizar Brida. Puede volver en otro puerto.
fn reponer(rutas: &RutasBrida, asegurar: fn(&RutasBrida) -> bool) -> Reponer {
    let rutas = rutas.clone();
    Reponer(Arc::new(move || {
        asegurar(&rutas).then(|| puertos_gestores::puerto(Path::new(rutas.home()), GESTOR))
    }))
}

/// Abre la tarea y la cuida hasta que acabe.
fn cuidar(rutas: &RutasBrida, id: String, tarea: &Tarea) -> Result<u8, Fallo> {
    let entorno = rutas.entorno();
    let idioma = textos::idioma_de(entorno);
    cuidador::ejecutar(tarea, entorno, al_reposar(rutas, id))
        .map_err(|fallo| de_cuidar(fallo, idioma))
}

fn de_cuidar(fallo: cuidador::Fallo, idioma: &str) -> Fallo {
    match fallo {
        cuidador::Fallo::SinPrograma(programa) => Fallo {
            codigo: "sin_programa",
            mensaje: textos::SIN_PROGRAMA.en(idioma, &[("programa", &programa)]),
            detalle: None,
            salida: NO_ENCONTRADO,
        },
        cuidador::Fallo::Sistema(causa) => Fallo::sistema(idioma, &causa),
    }
}

/// `brida agentes recoger <copia>`: lo llama el cuidador cuando le mandan cerrar. Si lo matan antes de acabar, cierra lo que quede
/// dentro, guarda la copia y apunta que ya no hay nadie. Si otro cuidador llega primero, de eso se ocupa él.
#[must_use]
pub fn recoger(argumentos: &[OsString]) -> u8 {
    let [id] = argumentos else {
        return 2;
    };
    let id = id.to_string_lossy();
    let Ok(rutas) = RutasBrida::del_entorno() else {
        return 1;
    };
    let limite = Instant::now() + LO_QUE_DURA_UN_CIERRE;
    let (lugar, _ocupada) = loop {
        // Se busca cada vez: si entretanto se ha borrado la copia, tomar su cerrojo la volvería a crear.
        let Ok(lugar) = lugar(&rutas, &id).or_else(|_| lugar_de_repaso(&rutas, &id)) else {
            return 0;
        };
        match lugar.cuidar() {
            Ok(turno) => break (lugar, turno),
            Err(_) if Instant::now() < limite => thread::sleep(Duration::from_millis(100)),
            Err(_) => return 1,
        }
    };
    let pulso = Pulso::leer(&lugar.copia).unwrap_or_default();
    // Otro que ya abrió y acabó también lo deja todo cerrado.
    if pulso.salida.is_some() {
        return 0;
    }
    encerrados::cerrar(&lugar.arbol, &lugar.casa);
    suelta::cerrar_lo_de_antes(&lugar.copia, &lugar.arbol);
    cuidador::quitar_temporales(&lugar.arbol);
    let _ = brida_agentes::guardar_en_reposo(&rutas, &id);
    let acabado = Pulso {
        pidiendo: false,
        memoria_gib: 0.0,
        salida: Some(Salida {
            codigo: CERRADO,
            cuando: cuenta::ahora(),
        }),
        ..pulso
    };
    u8::from(acabado.escribir(&lugar.copia).is_err())
}

fn atender(rutas: &RutasBrida, argumentos: &[OsString]) -> Result<Map<String, Value>, Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let mut palabras: Vec<&str> = argumentos
        .iter()
        .map(|a| a.to_str())
        .collect::<Option<_>>()
        .ok_or_else(|| Fallo::uso(idioma))?;
    palabras.retain(|p| *p != "--json");
    let antes = palabras.len();
    palabras.retain(|p| *p != "--proyecto");
    let ambito = if palabras.len() < antes {
        Ambito::Proyecto
    } else {
        Ambito::Tarea
    };
    let (respuesta, id, destino) = match palabras[..] {
        ["ver" | "avisos", id] if ambito == Ambito::Tarea => (None, id, ""),
        ["permitir", id, destino] => (Some(Respuesta::Permitir), id, destino),
        ["negar", id, destino] => (Some(Respuesta::Negar), id, destino),
        _ => return Err(Fallo::uso(idioma)),
    };
    let permisos = permisos_de(&buscar(rutas, id, idioma)?);
    let fallo = |causa| Fallo::sistema(idioma, &causa);
    let datos = match respuesta {
        Some(respuesta) => {
            permisos
                .responder(&destino_de(destino, idioma)?, respuesta, ambito)
                .map_err(fallo)?;
            permisos.ver().map_err(fallo)?
        }
        None if palabras[0] == "avisos" => {
            json!({"avisos": permisos.recoger_avisos().map_err(fallo)?})
        }
        None => permisos.ver().map_err(fallo)?,
    };
    match datos {
        Value::Object(datos) => Ok(datos),
        _ => Ok(Map::new()),
    }
}

/// Lo que se escribió detrás de `ejecutar`.
#[derive(Debug, Default, PartialEq, Eq)]
struct Pedido {
    copia: String,
    gestor: String,
    permitir: Vec<String>,
    servidores: Vec<u16>,
    puerto_cualquiera: bool,
    plazo: Option<Duration>,
    sin_preguntar: bool,
    variables: Vec<(String, String)>,
    orden: Vec<String>,
}

impl Pedido {
    fn leer(argumentos: &[OsString]) -> Option<Self> {
        let mut pedido = Self {
            gestor: GESTOR.to_owned(),
            ..Self::default()
        };
        let mut quedan = argumentos.iter().map(|a| a.to_str());
        while let Some(palabra) = quedan.next() {
            match palabra? {
                "--" => {
                    pedido.orden = quedan
                        .map(|p| p.map(str::to_owned))
                        .collect::<Option<_>>()?;
                    let completo = !pedido.copia.is_empty() && !pedido.orden.is_empty();
                    return completo.then_some(pedido);
                }
                "--puerto-cualquiera" => pedido.puerto_cualquiera = true,
                "--sin-preguntar" => pedido.sin_preguntar = true,
                opcion => {
                    let valor = quedan.next()??.to_owned();
                    match opcion {
                        "--copia" => pedido.copia = valor,
                        "--gestor" => pedido.gestor = valor,
                        "--permitir" => pedido.permitir.push(valor),
                        "--servidor" => {
                            pedido
                                .servidores
                                .push(valor.parse().ok().filter(|p| *p > 0)?);
                        }
                        "--plazo" => {
                            let segundos = valor.parse().ok().filter(|s| *s > 0)?;
                            pedido.plazo = Some(Duration::from_secs(segundos));
                        }
                        "--variable" => {
                            let (nombre, valor) = valor.split_once('=')?;
                            pedido.variables.push((nombre.to_owned(), valor.to_owned()));
                        }
                        _ => return None,
                    }
                }
            }
        }
        None
    }
}

/// Los puertos que Brida da a sus gestores, a sus servicios y a los modelos, estén o no en marcha.
fn de_brida(rutas: &RutasBrida) -> Vec<u16> {
    let registro = puertos::leer(rutas);
    puertos_gestores::reservados(Path::new(rutas.home()))
        .into_iter()
        .chain(puertos::guardados(&registro, None))
        .chain(DE_SERVICIOS)
        .chain([DE_MAGNITUDE])
        .filter_map(|puerto| u16::try_from(puerto).ok())
        .collect()
}

fn permisos_de(lugar: &Lugar) -> Permisos {
    Permisos::nuevos(
        lugar.copia.join("internet.json"),
        lugar.proyecto.join("internet.json"),
    )
}

fn buscar(rutas: &RutasBrida, id: &str, idioma: &str) -> Result<Lugar, Fallo> {
    lugar(rutas, id).map_err(|causa| Fallo::de_copias(&causa, idioma))
}

fn destino_de(texto: &str, idioma: &str) -> Result<Destino, Fallo> {
    texto.parse().map_err(|_| Fallo {
        codigo: "destino",
        mensaje: textos::DESTINO_MAL_ESCRITO.en(idioma, &[("destino", texto)]),
        detalle: None,
        salida: 2,
    })
}

impl Fallo {
    pub(crate) fn uso(idioma: &str) -> Self {
        Self {
            codigo: "uso",
            mensaje: textos::USO.en(idioma, &[]),
            detalle: None,
            salida: 2,
        }
    }

    pub(crate) fn sistema(idioma: &str, causa: &brida_nucleo::Error) -> Self {
        Self {
            codigo: "interno",
            mensaje: textos::FALLO.en(idioma, &[("causa", &de_que(causa, idioma))]),
            detalle: Some(causa.to_string()),
            salida: NO_ABIERTO,
        }
    }

    /// Lo que contestan las copias ya trae su código.
    pub(crate) fn de_copias(causa: &brida_agentes::Fallo, idioma: &str) -> Self {
        Self {
            codigo: causa.codigo(),
            mensaje: causa.mensaje(idioma),
            detalle: None,
            salida: 1,
        }
    }
}

/// La causa que entiende la persona.
fn de_que(causa: &brida_nucleo::Error, idioma: &str) -> String {
    match causa {
        brida_nucleo::Error::Io { causa, .. } => textos::causa(causa, idioma),
        _ => textos::causa(&std::io::Error::other(""), idioma),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn leer(texto: &str) -> Option<Pedido> {
        let palabras: Vec<OsString> = texto.split_whitespace().map(OsString::from).collect();
        Pedido::leer(&palabras)
    }

    #[test]
    fn lo_que_va_detras_de_los_guiones_es_del_programa() {
        let pedido =
            leer("--copia a1 --servidor 5432 -- omp --copia otra -- x").expect("bien escrita");
        assert_eq!(pedido.copia, "a1");
        assert_eq!(pedido.servidores, [5432]);
        assert_eq!(pedido.orden, ["omp", "--copia", "otra", "--", "x"]);
        for mal in [
            "",
            "--copia a1",
            "--copia a1 --",
            "-- omp",
            "--copia a1 --servidor 0 -- omp",
            "--copia a1 --servidor x -- omp",
            "--copia a1 --otra 1 -- omp",
            "--copia a1 omp",
        ] {
            assert_eq!(leer(mal), None, "{mal}");
        }
    }
}
