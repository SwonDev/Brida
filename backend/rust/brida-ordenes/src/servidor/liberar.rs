//! `_liberar_para(ident, spec)`: antes de arrancar un servicio, comprueba que el modelo cabe junto a lo cargado y, si
//! no, hace sitio apagando lo que esté ocioso.
//!
//! La decisión ([`evaluar`]) no tiene más efecto que borrar la marca vieja de una prueba de motor
//! ([`cancelar`]), y puede derivar:
//! - con una prueba de motor en curso, que el original cancelaría con una señal;
//! - una modalidad nunca desaloja a nadie: entra solo si quedan 16 GiB disponibles tras cargarla,
//!   según `vm_stat` (`_admitir_modalidad`);
//! - si cabe tal cual «al encender» y sin exclusivos, se arranca sin tocar nada;
//! - si no cabe en el presupuesto que comparten los modelos cargados ([`Asiento`]), también hay que
//!   hacer sitio aunque la guardia lo dejara pasar;
//! - si no, [`Sitio`] lleva todo lo que el original consultará, ya validado, para que hacer sitio
//!   ([`Sitio::hacer`]) no tenga que derivar después de apagar el primer servicio. A quién se apaga lo deciden cuándo se
//!   usó cada uno ([`Usos`]) y si apagándolo cabe ([`los_menos_posibles`]).

use std::collections::{BTreeMap, BTreeSet};
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::LazyLock;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::{
    RutasBrida, cantidades, convivencia, idioma, json_py, libproc, memoria, panel, util,
};
use regex::Regex;
use serde_json::{Map, Value};

use super::ajenos::{self, Peticionada};
use super::apagables::{self, Apagable, Cual, Que, los_menos_posibles};
use super::asiento::Asiento;
use super::cancelar;
use super::comando::Spec;
use super::gestor::Hermana;
use super::motivo;
use super::prever::{self, Deriva, Exclusivos, Mundo, Techos};
use super::probar::estimacion;
use super::simulado::{Entero, int_py};
use super::turno::Respuestas;
use super::usos::{Usos, fecha_de_uso};
use crate::harness::proceso::{self, FalloHijo};
use crate::http_local::{self, Contacto, Peticion};
use crate::modelos_control::retencion;

/// `modalidades.MARGEN_LIBRE_GIB`: lo que debe seguir disponible tras cargar una modalidad.
const MARGEN_LIBRE_GIB: f64 = 16.0;

/// `OCIOSO_PARA_CAMBIAR_S`: lo que se espera en total, antes de cambiar de modelo, a que acaben las respuestas de los que
/// estorban. Quien pidió el modelo está esperando el motivo.
#[cfg(not(test))]
pub(super) const OCIOSO_PARA_CAMBIAR: Duration = Duration::from_secs(10);
#[cfg(test)]
pub(super) const OCIOSO_PARA_CAMBIAR: Duration = Duration::from_secs(1);

/// Lo que tarda macOS en dar por libre la memoria de un modelo que se acaba de apagar.
const ASIENTA: Duration = Duration::from_secs(2);

/// `MOTIVO_SIN_MEDIDA`.
pub(super) const SIN_MEDIDA: &str = "no se puede medir la memoria libre de este Mac, así que no se enciende \
                          ningún modelo: a ciegas podría bloquearse. Vuelve a intentarlo en un momento";

/// `modalidades._TAMANO_PAGINA`.
static TAMANO_PAGINA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"page size of ([0-9]+) bytes").ok());

/// `modalidades._CIFRAS_MEMORIA`, sin ancla: `findall` sobre toda la salida.
static CIFRAS_MEMORIA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"Pages (free|inactive|speculative|purgeable):[ \t\n]+([0-9]+)\.").ok()
});

/// Lo que decide `_liberar_para` antes de cualquier efecto.
pub(super) enum Decision {
    /// Cabe: se arranca sin tocar nada.
    Libre,
    /// No se arranca; el original sale con 75 y este motivo.
    NoCabe(String),
    /// Hay que apagar otros servicios para hacerle sitio.
    Hacer(Box<Sitio>),
}

/// Lo que toca hacer para que quepa.
enum Paso<'s> {
    Cabe,
    /// Apagar estos, por orden.
    Apagar(Vec<Apagable<'s>>),
    /// Nada: ni apagando lo que se puede cabría.
    No(Liberado),
}

/// Cómo acaba [`Sitio::hacer`].
pub(super) enum Liberado {
    /// Ya cabe: se arranca.
    Listo,
    /// No cabe o no se puede apagar lo que estorba: 75 y el motivo.
    NoCabe(String),
    /// Otro modelo está respondiendo (`Ocupado`): 75 y el motivo. Es pasajero y no dice nada de su configuración.
    Ocupado(String),
    /// El original lanzaría a mitad (sale con 1): el motivo es para el registro de errores.
    Fallo(String),
}

/// Con qué cuenta quien pide que se le haga sitio.
pub(super) struct Cuenta<'e> {
    /// `espera(ident, sin, libera)`: por qué no cabe en el presupuesto que comparten los modelos, dando por apagados unos
    /// que dejarían libres esos GiB.
    pub(super) espera: &'e mut dyn FnMut(&[&str], f64) -> Option<String>,
    /// Los GiB del modelo que se va a parar después, que ya no cuentan.
    pub(super) saliente: f64,
    /// Lo que puede esperar aún a que acaben otros modelos, que se va gastando.
    pub(super) queda: &'e mut Duration,
    /// Los demás programas: qué están respondiendo y a quién se le pide su modelo.
    pub(super) programas: &'e [Hermana],
    /// Lo que responde la instancia que lo pide, que se sabe sin preguntar; un servicio no es ninguna.
    pub(super) propias: Option<&'e Respuestas>,
}

/// El registro de la instancia (`log`): una línea con la hora en su archivo y otra en la salida.
pub(super) struct Registro<'a> {
    pub(super) instancia: &'a str,
    pub(super) archivo: PathBuf,
    /// Dónde se avisa a la app y a la barra de que un modelo se ha apagado.
    pub(super) rutas: &'a RutasBrida,
}

impl Registro<'_> {
    /// `log(msg)`: `[HH:MM:SS] msg` al final del archivo (sin fallar) y `[modelos-<instancia>] msg`
    /// en la salida, al momento.
    pub(super) fn log(&self, mensaje: &str) {
        let hora = jiff::ZonedDateTime::now().strftime("%H:%M:%S").to_string();
        if let Ok(mut archivo) = std::fs::OpenOptions::new()
            .append(true)
            .create(true)
            .open(&self.archivo)
        {
            let _ = writeln!(archivo, "[{hora}] {mensaje}");
        }
        let mut salida = std::io::stdout().lock();
        let _ = writeln!(salida, "[modelos-{}] {mensaje}", self.instancia);
        let _ = salida.flush();
    }
}

/// Un servicio compartido de chat del catálogo.
pub(super) struct Compartido {
    pub(super) ident: String,
    servicio: String,
    pub(super) puerto: i64,
    pub(super) ruta: &'static str,
}

/// Un servicio de imagen encendible: su id, su servicio y su puerto.
pub(super) struct Imagen {
    pub(super) ident: String,
    servicio: String,
    pub(super) puerto: i64,
}

/// Lo que hacer sitio necesita, validado antes del primer efecto.
pub(super) struct Sitio {
    ident: String,
    pedira: f64,
    origen: &'static str,
    techos: Option<Techos>,
    exclusivos: Exclusivos,
    /// Los servicios de chat encendidos.
    servicios: Vec<Compartido>,
    imagenes: Vec<Imagen>,
    /// La ficha de cada uno de los demás modelos, para saber cuánto ocupan.
    fichas: BTreeMap<String, Spec>,
    /// Los demás modelos sin servicio: los carga cada programa en su propio backend.
    sin_servicio: BTreeSet<String>,
    /// Los que la persona mantiene encendidos.
    mantenidos: BTreeSet<String>,
    /// Los puertos que la persona protegió.
    protegidos: BTreeSet<i64>,
    home: PathBuf,
}

/// `_liberar_para(ident, spec)` hasta donde no tiene efectos. `Err` deriva.
pub(super) fn evaluar(
    mundo: &Mundo<'_>,
    (ident, spec): (&str, &Spec),
    asiento: &mut Asiento<'_>,
) -> Result<Decision, Deriva> {
    cancelar::prueba_de_motor(mundo.rutas)?;
    if json_py::verdadero(spec.get("modalidad")) {
        return Ok(match admitir_modalidad(ident, spec)? {
            Ok(()) => asiento.espera().map_or(Decision::Libre, Decision::NoCabe),
            Err(motivo) => Decision::NoCabe(motivo),
        });
    }
    let base = prever::wired_gib().ok_or(Deriva)?;
    let (pedira, origen) = estimacion(mundo, ident, spec)?;
    let techos = Techos::de(spec);
    let exclusivos = mundo.exclusivos(ident, spec).ok_or(Deriva)?;
    let cabe = prever::motivo_no_cabe(ident, (base, "al encender"), pedira, origen, techos);
    if cabe.is_none() && asiento.espera().is_none() && !exclusivos.hay() {
        return Ok(Decision::Libre);
    }
    Sitio::buscar(mundo, (ident, spec), (pedira, origen), exclusivos)
        .map(|sitio| Decision::Hacer(Box::new(sitio)))
}

/// `_puertos_de_servicios()`: el modelo de cada puerto con servicio.
pub(super) fn puertos_de_servicios(
    catalogo: &Map<String, Value>,
) -> Result<Vec<(i64, String)>, Deriva> {
    let servicios = compartidos(catalogo, "")?;
    Ok(servicios.into_iter().map(|c| (c.puerto, c.ident)).collect())
}

/// `_puertos_de_servicios(apagables=True)`: sin los que la persona protegió.
pub(super) fn puertos_apagables(mundo: &Mundo<'_>) -> Result<Vec<(i64, String)>, Deriva> {
    let protegidos = protegidos(mundo.home)?;
    let mut puertos = puertos_de_servicios(mundo.catalogo)?;
    puertos.retain(|(puerto, _)| !protegidos.contains(puerto));
    Ok(puertos)
}

/// Los modelos que carga cada programa en su propio backend, sin `ident`.
fn sin_servicio(catalogo: &Map<String, Value>, ident: &str) -> BTreeSet<String> {
    let aparte = |spec: &Value| {
        ["compartido", "servicio", "proxy_externo"]
            .iter()
            .any(|clave| json_py::verdadero(spec.get(*clave)))
            || spec.get("motor").and_then(Value::as_str) == Some("externo")
    };
    catalogo
        .iter()
        .filter(|(otro, spec)| *otro != ident && !aparte(spec))
        .map(|(otro, _)| otro.clone())
        .collect()
}

impl Sitio {
    /// Lo que hay encendido y se podría apagar para que `ident`, que pide `pedira` GiB, quepa.
    pub(super) fn buscar(
        mundo: &Mundo<'_>,
        (ident, spec): (&str, &Spec),
        (pedira, origen): (f64, &'static str),
        exclusivos: Exclusivos,
    ) -> Result<Self, Deriva> {
        let mut servicios = compartidos(mundo.catalogo, ident)?;
        let retencion = retencion::leer(mundo.rutas).ok_or(Deriva)?;
        let mantenido = |ficha: &Value| ficha.get("mantener") == Some(&Value::Bool(true));
        let mut fichas: BTreeMap<String, Spec> = prever::servicios_imagen(mundo.rutas)
            .ok_or(Deriva)?
            .into_iter()
            .collect();
        for (otro, ficha) in mundo.catalogo {
            fichas.insert(otro.clone(), ficha.as_object().ok_or(Deriva)?.clone());
        }
        servicios.retain(|servicio| encendido(servicio.puerto, servicio.ruta));
        let sin_numero = |ident: &str| {
            let pesos = fichas.get(ident).and_then(|ficha| ficha.get("pesos_gib"));
            json_py::verdadero(pesos) && !pesos.is_some_and(Value::is_number)
        };
        if servicios.iter().any(|s| sin_numero(&s.ident)) {
            return Err(Deriva);
        }
        Ok(Self {
            ident: ident.to_owned(),
            pedira,
            origen,
            techos: Techos::de(spec),
            exclusivos,
            servicios,
            imagenes: imagenes(mundo.rutas, ident)?,
            fichas,
            sin_servicio: sin_servicio(mundo.catalogo, ident),
            mantenidos: retencion
                .into_iter()
                .filter(|(_, ficha)| mantenido(ficha))
                .map(|(otro, _)| otro)
                .collect(),
            protegidos: protegidos(mundo.home)?,
            home: mundo.home.to_path_buf(),
        })
    }

    /// El resto de `_liberar_para`: apaga los menos posibles de los que menos falta hacen, hasta que cabe.
    ///
    /// Primero calcula si apagando lo que se puede cabría: si no, no apaga nada y dice qué ocupa la memoria. Prefiere
    /// los ociosos. Antes de apagar el primero espera a que queden ociosos todos los que hacen falta; si no acaban en lo
    /// que queda del plazo, contando lo que se tarda en mirar, dice cuál responde.
    pub(super) fn hacer(self, registro: &Registro<'_>, mut cuenta: Cuenta<'_>) -> Liberado {
        let mut apagados: Vec<Cual> = Vec::new();
        loop {
            let vuelta = Instant::now();
            let Some(base) = cuenta.cableada(registro) else {
                return Liberado::NoCabe(SIN_MEDIDA.to_owned());
            };
            let programas = programas_con_modelo(cuenta.programas, &self.sin_servicio);
            let elegidos = match self.decidir(registro, base, (&programas, &apagados), &mut cuenta)
            {
                Paso::Cabe => return Liberado::Listo,
                Paso::No(rechazo) => return rechazo,
                Paso::Apagar(elegidos) => elegidos,
            };
            // Sin ninguno, mientras se miraba alguno ha dejado sitio.
            let Some(primero) = elegidos.first() else {
                continue;
            };
            cuenta.gastar(vuelta);
            for otro in &elegidos {
                let desde = Instant::now();
                if !self.ocioso(*otro, *cuenta.queda, &cuenta) {
                    return self.ocupado(registro, otro);
                }
                cuenta.gastar(desde);
            }
            // Alguno pudo empezar a contestar mientras se esperaba a otro. El que se apaga se mira el último: es al que se
            // cortaría.
            let desde = Instant::now();
            let contesta = |otro: &&Apagable<'_>| !self.ocioso(**otro, Duration::ZERO, &cuenta);
            if let Some(otro) = elegidos.iter().rev().find(contesta) {
                cuenta.gastar(desde);
                if cuenta.queda.is_zero() {
                    return self.ocupado(registro, otro);
                }
                continue;
            }
            if let Err(rechazo) = self.apagar(registro, *primero, &mut cuenta) {
                return rechazo;
            }
            let (ident, programa) = primero.cual();
            apagados.push((ident.to_owned(), programa.map(str::to_owned)));
            std::thread::sleep(ASIENTA);
        }
    }

    /// `otro` sigue respondiendo y no se le corta.
    fn ocupado(&self, registro: &Registro<'_>, otro: &Apagable<'_>) -> Liberado {
        Liberado::Ocupado(match otro.que {
            Que::Imagen(_) => self.texto(registro, "modelo_ocupado_imagen", ("otro", otro.ident)),
            _ => motivo::ocupado(registro.rutas, &self.ident, Some(otro.ident)),
        })
    }

    /// Qué toca con `base` GiB de wired, sin apagar nada: a quién, por orden, o por qué no serviría. Los que ya se han
    /// `apagados` no se vuelven a elegir.
    fn decidir<'s>(
        &'s self,
        registro: &Registro<'_>,
        base: f64,
        (programas, apagados): (&'s [(&'s Hermana, String)], &[Cual]),
        cuenta: &mut Cuenta<'_>,
    ) -> Paso<'s> {
        let Some(motivo) = self.estorbo(base, &[], cuenta) else {
            return Paso::Cabe;
        };
        let (mut encendidos, nombres) = self.apagables(registro.rutas, programas);
        encendidos.retain(|a| {
            let ya = |(ident, programa): &Cual| (ident.as_str(), programa.as_deref()) == a.cual();
            !apagados.iter().any(ya)
        });
        let usos = Usos::de(&self.home);
        let (reservados, libres): (Vec<_>, Vec<_>) = encendidos
            .into_iter()
            .partition(|a| usos.reservado(a.ident, &self.ident));
        let (ociosos, contestan): (Vec<_>, Vec<_>) = libres
            .into_iter()
            .partition(|a| self.ocioso(*a, Duration::ZERO, cuenta));
        if let Some(elegidos) = self.elegir(&ociosos, base, cuenta) {
            return Paso::Apagar(elegidos);
        }
        let libres = [ociosos, contestan].concat();
        if let Some(elegidos) = self.elegir(&libres, base, cuenta) {
            return Paso::Apagar(elegidos);
        }
        if !apagados.is_empty() {
            let apagados: Vec<&str> = apagados.iter().map(|(ident, _)| ident.as_str()).collect();
            registro.log(&format!(
                "apagar {} no basta para cargar {}",
                apagados.join(", "),
                self.ident
            ));
        }
        let con_reservados = self.elegir(&[libres.as_slice(), &reservados].concat(), base, cuenta);
        let reservado = con_reservados
            .and_then(|elegidos| elegidos.into_iter().find(|a| reservados.contains(a)));
        Paso::No(match reservado {
            Some(otro) => {
                Liberado::Ocupado(self.texto(registro, "modelo_reservado", ("otro", otro.ident)))
            }
            None => Liberado::NoCabe(self.con_lo_que_ocupa(registro, base, &nombres, motivo)),
        })
    }

    /// Los menos `candidatos` posibles con los que cabría.
    fn elegir<'s>(
        &self,
        candidatos: &[Apagable<'s>],
        base: f64,
        cuenta: &mut Cuenta<'_>,
    ) -> Option<Vec<Apagable<'s>>> {
        los_menos_posibles(candidatos, |sin| self.estorbo(base, sin, cuenta).is_none())
    }

    /// `_apagables(ident, …)`: los modelos encendidos que se pueden apagar, primero el que lleva más tiempo sin usarse
    /// y, a igualdad, el que menos cuesta volver a cargar; y los nombres de todos los encendidos. No se tocan los que la
    /// persona protegió o mantiene encendidos.
    fn apagables<'s>(
        &'s self,
        rutas: &RutasBrida,
        programas: &'s [(&'s Hermana, String)],
    ) -> (Vec<Apagable<'s>>, Vec<&'s str>) {
        let cargas = convivencia::en_memoria(rutas);
        let usos = Usos::de(&self.home);
        let vacia = Spec::new();
        let apagable = |ident: &'s str, que: Que<'s>| {
            let ficha = self.fichas.get(ident).unwrap_or(&vacia);
            let carga = cargas.get(ident);
            let de_la_carga = |campo: &str| carga.and_then(|c| c.get(campo)?.as_i64());
            let pesos = apagables::pesos(ficha);
            let (uso, puerto) = match que {
                // Un servicio de imagen escribe en su registro mientras trabaja.
                Que::Imagen(imagen) => (
                    fecha_de_uso(&registro_de_imagen(&self.home, ident)).unwrap_or_default(),
                    Some(imagen.puerto),
                ),
                Que::Servicio(servicio) => (
                    usos.usado_o_encendido(ident, de_la_carga("desde")),
                    Some(servicio.puerto),
                ),
                Que::Programa(_) => (usos.usado_o_encendido(ident, de_la_carga("desde")), None),
            };
            let pid = de_la_carga("pid").or_else(|| {
                let puerto = puerto.filter(|_| carga.is_none() && pesos == 0.0)?;
                libproc::oyentes(u16::try_from(puerto).ok()?)
                    .ok()?
                    .first()
                    .copied()
            });
            Apagable {
                ident,
                gib: apagables::gib_que_libera(ficha, pid),
                pesos,
                uso,
                que,
            }
        };
        let imagenes: Vec<&Imagen> = (self.imagenes.iter())
            .filter(|imagen| encendida(imagen.puerto))
            .collect();
        let servicios: Vec<&Compartido> = (self.servicios.iter())
            .filter(|servicio| encendido(servicio.puerto, servicio.ruta))
            .collect();
        let mut nombres: Vec<&str> = Vec::new();
        for ident in (servicios.iter().map(|s| s.ident.as_str()))
            .chain(imagenes.iter().map(|i| i.ident.as_str()))
            .chain(programas.iter().map(|(_, modelo)| modelo.as_str()))
        {
            if !nombres.contains(&ident) {
                nombres.push(ident);
            }
        }
        let mut lista: Vec<Apagable<'s>> = servicios
            .into_iter()
            .filter(|servicio| !self.protegidos.contains(&servicio.puerto))
            .map(|servicio| apagable(&servicio.ident, Que::Servicio(servicio)))
            .chain(
                imagenes
                    .into_iter()
                    .map(|imagen| apagable(&imagen.ident, Que::Imagen(imagen))),
            )
            .chain(
                programas
                    .iter()
                    .map(|(programa, modelo)| apagable(modelo, Que::Programa(programa))),
            )
            .filter(|a| !self.mantenidos.contains(a.ident))
            .collect();
        lista.sort_by(|a, b| {
            (a.uso.cmp(&b.uso))
                .then(a.pesos.total_cmp(&b.pesos))
                .then(a.ident.cmp(b.ident))
        });
        (lista, nombres)
    }

    /// Si acaba lo que esté respondiendo antes del `plazo`.
    fn ocioso(&self, otro: Apagable<'_>, plazo: Duration, cuenta: &Cuenta<'_>) -> bool {
        match otro.que {
            Que::Servicio(servicio) => {
                esperar_ocioso((servicio.puerto, servicio.ruta), otro.ident, plazo, cuenta)
            }
            Que::Imagen(imagen) => ociosa(&self.home, imagen, plazo),
            Que::Programa(_) => {
                let fin = Instant::now() + plazo;
                while en_vuelo(otro.ident, 0, cuenta) > 0 {
                    if Instant::now() >= fin {
                        return false;
                    }
                    std::thread::sleep(Duration::from_secs(1));
                }
                true
            }
        }
    }

    /// Lo apaga, o dice por qué no se dejó.
    fn apagar(
        &self,
        registro: &Registro<'_>,
        otro: Apagable<'_>,
        cuenta: &mut Cuenta<'_>,
    ) -> Result<(), Liberado> {
        let (ident, para) = (otro.ident, &self.ident);
        match otro.que {
            Que::Servicio(servicio) => {
                let Compartido {
                    servicio,
                    puerto,
                    ruta,
                    ..
                } = servicio;
                registro.log(&format!(
                    "«{ident}» ocioso: lo apago ({servicio}) para cargar «{para}»"
                ));
                detener(servicio, || encendido(*puerto, ruta)).map_err(Liberado::Fallo)?;
                // El original solo avisa al apagar un modelo de texto, no uno de imagen.
                let _ = panel::avisar(registro.rutas, "modelo-descargado");
                Ok(())
            }
            Que::Imagen(imagen) => {
                registro.log(&format!(
                    "«{ident}» (imagen) ocioso: lo apago para cargar «{para}»"
                ));
                detener(&imagen.servicio, || encendida(imagen.puerto)).map_err(Liberado::Fallo)
            }
            Que::Programa(programa) => {
                let ocupado = match ajenos::pedir_que_suelte(registro, programa, para, cuenta.queda)
                {
                    Peticionada::Ocupado(ocupado) => ocupado,
                    Peticionada::Tarda => None,
                    Peticionada::Nadie | Peticionada::Falla => return Ok(()),
                    Peticionada::Suelto(_) => {
                        registro.log(&format!(
                            "{} soltó «{ident}» para cargar «{para}»",
                            programa.nombre
                        ));
                        return Ok(());
                    }
                };
                let otro = ocupado.as_deref().unwrap_or(ident);
                Err(Liberado::Ocupado(motivo::ocupado(
                    registro.rutas,
                    para,
                    Some(otro),
                )))
            }
        }
    }

    /// Por qué no cabe con `base` GiB de wired si se apagan los de `sin`; `None` si cabe.
    fn estorbo(&self, base: f64, sin: &[Apagable<'_>], cuenta: &mut Cuenta<'_>) -> Option<String> {
        let nombres: Vec<&str> = sin.iter().map(|a| a.ident).collect();
        let libera: f64 = sin.iter().map(|a| a.gib).sum();
        self.guardia((base - libera).max(0.0))
            .or_else(|| (cuenta.espera)(&nombres, libera))
            .or_else(|| {
                // Los protegidos no se apagan: un exclusivo no se carga mientras quede alguno encendido.
                self.exclusivos.quedan(&nombres).then(|| {
                    format!(
                        "«{}» es exclusivo y hay un servidor protegido activo; no se carga a la vez",
                        self.ident
                    )
                })
            })
    }

    /// `motivo_no_cabe` con `base` GiB de wired.
    fn guardia(&self, base: f64) -> Option<String> {
        let cuando = (base, "al encender");
        prever::motivo_no_cabe(&self.ident, cuando, self.pedira, self.origen, self.techos)
    }

    /// El `motivo`; si es la memoria cableada, con los `nombres` de los modelos que la ocupan.
    fn con_lo_que_ocupa(
        &self,
        registro: &Registro<'_>,
        base: f64,
        nombres: &[&str],
        motivo: String,
    ) -> String {
        let de_memoria = self.techos.is_some() && self.guardia(base).as_ref() == Some(&motivo);
        if nombres.is_empty() || !de_memoria {
            return motivo;
        }
        let codigo = idioma::resolver(registro.rutas.entorno());
        let otros = convivencia::nombres(nombres.iter().copied(), codigo);
        let gib = cantidades::cifra(self.pedira, codigo);
        let valores = [
            ("modelo", self.ident.as_str()),
            ("gib", &gib),
            ("otros", &otros),
        ];
        idioma::texto("modelo_no_cabe_con", codigo, &valores)
    }

    fn texto(&self, registro: &Registro<'_>, clave: &str, valor: (&str, &str)) -> String {
        let codigo = idioma::resolver(registro.rutas.entorno());
        idioma::texto(clave, codigo, &[("modelo", self.ident.as_str()), valor])
    }
}

impl Cuenta<'_> {
    /// El wired de ahora sin el modelo que se va a parar; `None` si no se puede medir.
    fn cableada(&self, registro: &Registro<'_>) -> Option<f64> {
        wired(registro).map(|gib| (gib - self.saliente).max(0.0))
    }

    /// Descuenta del plazo lo esperado desde `inicio`.
    fn gastar(&mut self, inicio: Instant) {
        *self.queda = self.queda.saturating_sub(inicio.elapsed());
    }
}

/// `_admitir_modalidad(ident, spec)`: `modalidades.admision_modalidad` con la memoria disponible
/// de `vm_stat` y los `pesos_gib`.
fn admitir_modalidad(ident: &str, spec: &Spec) -> Result<Result<(), String>, Deriva> {
    let disponible = disponible_gib()?;
    let pedido = match spec.get("pesos_gib") {
        None | Some(Value::Null) => None,
        // Un booleano o un texto: Python haría aritmética con él o lanzaría.
        Some(valor) => Some(prever::flotante(valor).ok_or(Deriva)?),
    };
    Ok(admision(disponible, pedido).map_err(|motivo| format!("«{ident}»: {motivo}")))
}

/// `modalidades.admision_modalidad(disponible, pedido)`: sin medida o sin tamaño, no se carga.
fn admision(disponible: Option<f64>, pedido: Option<f64>) -> Result<(), String> {
    let Some(disponible) = disponible else {
        return Err(
            "no se puede medir la memoria disponible, así que no se carga el modelo".to_owned(),
        );
    };
    let Some(pedido) = pedido else {
        return Err(
            "el catálogo no declara cuánta memoria pide la modalidad (pesos_gib)".to_owned(),
        );
    };
    let quedan = disponible - pedido;
    if quedan >= MARGEN_LIBRE_GIB {
        return Ok(());
    }
    Err(format!(
        "quedarían {} disponibles tras cargar y se exigen {}; \
         espero a que se libere memoria",
        cantidades::memoria(quedan, "es"),
        cantidades::cifra(MARGEN_LIBRE_GIB, "es")
    ))
}

/// `_disponible_gib()`: `vm_stat` por el PATH con 5 s de plazo. `Ok(None)` si no arranca, vence o
/// su salida no da la medida; `Err` deriva si el original lanzaría o leería otra cosa.
fn disponible_gib() -> Result<Option<f64>, Deriva> {
    let Ok(salida) = proceso::corre(Command::new("vm_stat"), Duration::from_secs(5)) else {
        return Ok(None);
    };
    // `text=True` decodifica las dos salidas (UTF-8 inválido lanzaría) y traduce los `\r`.
    if salida.stderr.contains('\u{fffd}') {
        return Err(Deriva);
    }
    leer_disponible(&salida.stdout)
}

/// `modalidades.disponible_gib(texto)`: libres + inactivas + especulativas + purgables, en GiB y
/// sin redondear; si un nombre se repite, cuenta el último. Fuera del ASCII imprimible (con `\t` y
/// `\n`) deriva: `\d` y `\s` de Python casan más de lo que casan aquí.
fn leer_disponible(texto: &str) -> Result<Option<f64>, Deriva> {
    if !texto
        .bytes()
        .all(|b| matches!(b, b'\t' | b'\n' | 0x20..=0x7e))
    {
        return Err(Deriva);
    }
    let (Some(tamano), Some(cifras)) = (TAMANO_PAGINA.as_ref(), CIFRAS_MEMORIA.as_ref()) else {
        return Err(Deriva);
    };
    let Some(pagina) = tamano.captures(texto).and_then(|c| c.get(1)) else {
        return Ok(None);
    };
    let pagina: i64 = pagina.as_str().parse().map_err(|_| Deriva)?;
    let mut paginas: Vec<(&str, i64)> = Vec::new();
    for c in cifras.captures_iter(texto) {
        let (Some(nombre), Some(n)) = (c.get(1), c.get(2)) else {
            return Err(Deriva);
        };
        let n: i64 = n.as_str().parse().map_err(|_| Deriva)?;
        paginas.retain(|(otro, _)| *otro != nombre.as_str());
        paginas.push((nombre.as_str(), n));
    }
    if paginas.is_empty() {
        return Ok(None);
    }
    let total = paginas
        .iter()
        .try_fold(0_i64, |a, (_, n)| a.checked_add(*n))
        .and_then(|t| t.checked_mul(pagina))
        .ok_or(Deriva)?;
    // Hasta 2^53 la división entre 2^30 es exacta, como la de enteros de Python.
    let bytes = memoria::exacto(total).ok_or(Deriva)?;
    Ok(Some(bytes / 1_073_741_824.0))
}

/// Los servicios compartidos de chat del catálogo, por orden de id (`sorted`), con la ruta que
/// demuestra que atienden (`modalidades.ruta_salud`). `Err` deriva donde el original lanzaría.
pub(super) fn compartidos(
    catalogo: &Map<String, Value>,
    ident: &str,
) -> Result<Vec<Compartido>, Deriva> {
    let mut ids: Vec<&String> = catalogo.keys().collect();
    ids.sort_unstable();
    let mut lista = Vec::new();
    for otro in ids {
        if otro == ident {
            continue;
        }
        let Some(Value::Object(spec)) = catalogo.get(otro) else {
            return Err(Deriva);
        };
        let srv = match spec
            .get("compartido")
            .filter(|c| json_py::verdadero(Some(c)))
        {
            None => &Map::new(),
            Some(Value::Object(srv)) => srv,
            Some(_) => return Err(Deriva),
        };
        let puerto = match primero(&[srv.get("puerto"), spec.get("puerto")]) {
            None => 0,
            Some(Value::Number(n)) => n.as_i64().ok_or(Deriva)?,
            Some(_) => return Err(Deriva),
        };
        let servicio = match primero(&[srv.get("servicio"), spec.get("servicio")]) {
            None => None,
            Some(Value::String(s)) => Some(s.clone()),
            Some(_) => return Err(Deriva),
        };
        let Some(servicio) = servicio.filter(|_| puerto != 0) else {
            continue;
        };
        lista.push(Compartido {
            ident: otro.clone(),
            servicio,
            puerto,
            ruta: ruta_salud(spec.get("motor"))?,
        });
    }
    Ok(lista)
}

/// `a or b or None`: el primer valor verdadero.
pub(super) fn primero<'a>(valores: &[Option<&'a Value>]) -> Option<&'a Value> {
    valores
        .iter()
        .flatten()
        .copied()
        .find(|v| json_py::verdadero(Some(v)))
}

/// `modalidades.ruta_salud(motor)`. Un motor que no se puede usar como clave (lista u objeto) lanzaría: deriva.
pub(super) fn ruta_salud(motor: Option<&Value>) -> Result<&'static str, Deriva> {
    match motor {
        Some(Value::Array(_) | Value::Object(_)) => Err(Deriva),
        otro => Ok(brida_nucleo::motores::ruta_salud(
            otro.and_then(Value::as_str),
        )),
    }
}

/// Si el servidor atiende o al menos está ahí, aunque tarde en contestar: su memoria sigue ocupada.
pub(super) fn encendido(puerto: i64, ruta: &str) -> bool {
    !matches!(contacto(puerto, ruta), Contacto::Nadie)
}

/// Un `GET` de 3 s a un puerto; el que `urlopen` no admite es de nadie.
fn contacto(puerto: i64, ruta: &str) -> Contacto {
    match u16::try_from(puerto) {
        Ok(puerto) if puerto != 0 => http_local::preguntar(puerto, ruta, Duration::from_secs(3)),
        _ => Contacto::Nadie,
    }
}

/// `_imagen_encendida(m)`: `sd-server` no tiene `/health`; `/v1/models` responde en cuanto carga.
pub(super) fn encendida(puerto: i64) -> bool {
    encendido(puerto, "/v1/models")
}

/// El registro de un servicio de imagen, donde escribe mientras trabaja.
fn registro_de_imagen(home: &Path, ident: &str) -> PathBuf {
    home.join(format!(
        ".config/modelos-locales/servicios/imagen-{ident}.log"
    ))
}

/// `_imagen_ociosa(ident, puerto, segundos)`: si el servicio de imagen acaba antes del `plazo`. Está creando una mientras
/// quien la pidió siga conectado o escriba su progreso en el registro.
fn ociosa(home: &Path, imagen: &Imagen, plazo: Duration) -> bool {
    let registro = registro_de_imagen(home, &imagen.ident);
    let fin = Instant::now() + plazo;
    loop {
        let cambio = std::fs::metadata(&registro).and_then(|m| m.modified());
        let segundos = |t: SystemTime| {
            t.duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs_f64()
        };
        let escribe =
            cambio.is_ok_and(|t| util::reciente(segundos(t), 3.0, segundos(SystemTime::now())));
        if !escribe && !con_clientes(imagen.puerto) {
            return true;
        }
        if Instant::now() >= fin {
            return false;
        }
        std::thread::sleep(Duration::from_secs(1));
    }
}

/// `procesos.con_clientes(puerto)`: si algún otro programa tiene una conexión abierta con él.
fn con_clientes(puerto: i64) -> bool {
    u16::try_from(puerto).is_ok_and(libproc::con_clientes)
}

/// `motivo_de_no_soltar(ident, nombre)`: por qué no se le puede pedir a `hermana` que suelte su modelo para que entre
/// `ident`: la persona lo mantiene encendido (`Soltado::No`) o lo está usando un agente (`Soltado::Ocupado`).
pub(super) fn motivo_de_no_soltar(
    rutas: &RutasBrida,
    (home, catalogo): (&Path, &Map<String, Value>),
    ident: &str,
    hermana: &Hermana,
) -> Option<ajenos::Soltado> {
    let hermana = std::slice::from_ref(hermana);
    let (_, otro) = programas_con_modelo(hermana, &sin_servicio(catalogo, ident)).pop()?;
    let motivo = |clave: &str| {
        let codigo = idioma::resolver(rutas.entorno());
        idioma::texto(clave, codigo, &[("modelo", ident), ("otro", &otro)])
    };
    let retencion = retencion::leer(rutas).unwrap_or_default();
    let ficha = retencion.get(&otro);
    if ficha.is_some_and(|f| f.get("mantener") == Some(&Value::Bool(true))) {
        return Some(ajenos::Soltado::No(motivo("modelo_encendido")));
    }
    let reservado = Usos::de(home).reservado(&otro, ident);
    reservado.then(|| ajenos::Soltado::Ocupado(motivo("modelo_reservado")))
}

/// `_programas_con_modelo(ident, propia)`: los `programas` que tienen cargado uno de los modelos `sin_servicio`.
fn programas_con_modelo<'p>(
    programas: &'p [Hermana],
    sin_servicio: &BTreeSet<String>,
) -> Vec<(&'p Hermana, String)> {
    let salud = Peticion::get("/health", Duration::from_secs(3));
    programas
        .iter()
        .filter_map(|programa| {
            let salud = http_local::json(programa.puerto, &salud)?;
            let modelo = salud.get("modelo")?.as_str()?;
            let suyo = sin_servicio.contains(modelo);
            suyo.then(|| (programa, modelo.to_owned()))
        })
        .collect()
}

/// `_servicios_imagen()` sin el pedido: los de imagen con puerto y servicio, validados. El
/// original relee el catálogo de imagen en cada vuelta; aquí se lee una vez, antes de apagar nada.
pub(super) fn imagenes(rutas: &RutasBrida, ident: &str) -> Result<Vec<Imagen>, Deriva> {
    let mut lista = Vec::new();
    for (otro, m) in prever::servicios_imagen(rutas).ok_or(Deriva)? {
        if otro == ident {
            continue;
        }
        let (Some(Value::Number(puerto)), Some(Value::String(servicio))) =
            (m.get("puerto"), m.get("servicio"))
        else {
            return Err(Deriva);
        };
        lista.push(Imagen {
            ident: otro,
            servicio: servicio.clone(),
            puerto: puerto.as_i64().ok_or(Deriva)?,
        });
    }
    Ok(lista)
}

/// `modalidades.puertos_protegidos()`: `_config.puertos_protegidos` de
/// `~/.config/modelos-locales/modalidades.json`; sin ella, ninguno.
pub(super) fn protegidos(home: &Path) -> Result<BTreeSet<i64>, Deriva> {
    let ruta = home.join(".config/modelos-locales/modalidades.json");
    Ok(match std::fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => match serde_json::from_str::<Value>(&texto) {
            Ok(Value::Object(datos)) => match datos.get("_config") {
                Some(Value::Object(config)) => puertos_de(config.get("puertos_protegidos"))?,
                _ => BTreeSet::new(),
            },
            Ok(_) => BTreeSet::new(),
            // Python acepta `NaN` o números enormes que aquí no se leen.
            Err(_) => return Err(Deriva),
        },
        _ => BTreeSet::new(),
    })
}

/// `{int(p) for p in valor}` con el `except (TypeError, ValueError)` del original: lo que no
/// se puede recorrer o convertir deja el conjunto vacío.
fn puertos_de(valor: Option<&Value>) -> Result<BTreeSet<i64>, Deriva> {
    let elementos: Vec<Value> = match valor {
        None => Vec::new(),
        Some(Value::Array(lista)) => lista.clone(),
        // Recorrer un texto da sus caracteres; un objeto, sus claves.
        Some(Value::String(texto)) => texto.chars().map(|c| Value::from(c.to_string())).collect(),
        Some(Value::Object(mapa)) => mapa.keys().map(|k| Value::from(k.as_str())).collect(),
        Some(_) => return Ok(BTreeSet::new()),
    };
    let mut puertos = BTreeSet::new();
    for elemento in &elementos {
        let puerto = match elemento {
            Value::Bool(b) => i64::from(*b),
            // `int()` de un flotante trunca; deriva.
            Value::Number(n) => n.as_i64().ok_or(Deriva)?,
            Value::String(t) => match int_py(t) {
                Entero::Valor(p) => p,
                Entero::Invalido => return Ok(BTreeSet::new()),
                Entero::Deriva => return Err(Deriva),
            },
            _ => return Ok(BTreeSet::new()),
        };
        puertos.insert(puerto);
    }
    Ok(puertos)
}

/// `_esperar_ocioso(puerto, plazo, modelo, ruta)`: si nadie atiende en su ruta de salud o queda sin slots
/// procesando y sin respuestas de `modelo` en ninguna instancia; falso si sigue ocupado al acabar el
/// `plazo`. Uno colgado, que escucha y no contesta, solo está ocupado si alguien sigue conectado a él. Se mira al menos
/// una vez.
fn esperar_ocioso(
    (puerto, ruta): (i64, &str),
    modelo: &str,
    plazo: Duration,
    cuenta: &Cuenta<'_>,
) -> bool {
    let fin = Instant::now() + plazo;
    loop {
        if !encendido(puerto, ruta)
            || (!slots_ocupados(puerto) && en_vuelo(modelo, puerto, cuenta) == 0)
        {
            return true;
        }
        if Instant::now() >= fin {
            return false;
        }
        std::thread::sleep(Duration::from_secs(1));
    }
}

/// `_slots_ocupados(puerto)`: si el servidor dice tener un slot procesando (llama-server y Strata lo hacen). El que no lo
/// dice, o no contesta a tiempo, está ocupado si alguien sigue conectado a él: no todo lo que usa un modelo pasa por un
/// gestor.
fn slots_ocupados(puerto: i64) -> bool {
    if let Contacto::Atiende(cuerpo) = contacto(puerto, "/slots")
        && let Ok(Value::Array(slots)) = serde_json::from_slice::<Value>(&cuerpo)
    {
        return slots.iter().any(|s| {
            s.as_object()
                .is_some_and(|s| json_py::verdadero(s.get("is_processing")))
        });
    }
    con_clientes(puerto)
}

/// `_en_vuelo_de(modelo, servidor)`: lo que las instancias están respondiendo ahora con `modelo`. Una que escucha y no
/// contesta a tiempo puede estar usándolo: cuenta si alguien tiene una conexión abierta con el puerto `servidor` del
/// modelo. Solo pregunta, con `GET`.
fn en_vuelo(modelo: &str, servidor: i64, cuenta: &Cuenta<'_>) -> u64 {
    let mut total = cuenta.propias.map_or(0, |propias| propias.de(modelo));
    for programa in cuenta.programas {
        let cuantas =
            match http_local::preguntar(programa.puerto, "/health", Duration::from_secs(3)) {
                Contacto::Atiende(cuerpo) => match serde_json::from_slice::<Value>(&cuerpo) {
                    Ok(salud) => respuestas_de(&salud, modelo),
                    Err(_) => 0,
                },
                Contacto::Nadie => 0,
                Contacto::Tarda => u64::from(con_clientes(servidor)),
            };
        total = total.saturating_add(cuantas);
    }
    total
}

/// `util.respuestas_de(salud, modelo)`: lo que una instancia está respondiendo ahora con `modelo`, según su `/health`.
///
/// `en_vuelo` cuenta todas sus peticiones, también las que esperan a que se encienda otro modelo: tomarlas por
/// respuestas del que tenía antes hacía que dos gestores se esperasen uno a otro. `respuestas` dice cuántas hay de cada
/// modelo; un gestor anterior no lo trae.
fn respuestas_de(salud: &Value, modelo: &str) -> u64 {
    let cuantas = |campo: Option<&Value>| campo.and_then(Value::as_u64).unwrap_or(0);
    if let Some(respuestas) = salud.get("respuestas").filter(|r| r.is_object()) {
        return cuantas(respuestas.get(modelo));
    }
    if salud.get("modelo").and_then(Value::as_str) == Some(modelo) {
        return cuantas(salud.get("en_vuelo"));
    }
    let suyas = crate::modelos_control::en_vuelo_dedicado(Some(salud), modelo);
    u64::try_from(suyas).unwrap_or(0)
}

/// `launchctl kill TERM gui/<uid>/<servicio>` (no `bootout`: el agente sigue cargado y `kickstart`
/// lo vuelve a encender bajo demanda) y hasta 45 s a que `sigue()` deje de ser cierto, también si `launchctl` no contesta en
/// 30 s: launchd pudo recibirlo. `Err` si no arranca.
fn detener(servicio: &str, sigue: impl Fn() -> bool) -> Result<(), String> {
    // SAFETY: `getuid` no tiene precondiciones.
    let uid = unsafe { libc::getuid() };
    let mut orden = Command::new("launchctl");
    orden.args(["kill", "TERM", &format!("gui/{uid}/{servicio}")]);
    match proceso::corre(orden, Duration::from_secs(30)) {
        Ok(_) | Err(FalloHijo::Tiempo) => {}
        Err(fallo) => return Err(format!("launchctl kill: {fallo:?}")),
    }
    for _ in 0..90 {
        if !sigue() {
            break;
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    Ok(())
}

/// `wired_gib()`: hasta tres lecturas de `vm_stat`, con medio segundo tras una que lanza. Si
/// ninguna da la medida, lo anota y devuelve `None`.
pub(super) fn wired(registro: &Registro<'_>) -> Option<f64> {
    for _ in 0..3 {
        match lectura_wired() {
            Lectura::Valor(gib) => return Some(gib),
            Lectura::SinLinea => {}
            Lectura::Lanza => std::thread::sleep(Duration::from_millis(500)),
        }
    }
    registro.log("AVISO: no pude medir el wired (vm_stat no responde); no se arranca nada");
    None
}

/// `memoria_disponible_mlx_gib()`: la memoria que mlx-serve considera disponible, con su fórmula
/// (`total − (wired + compresor + anónimas − purgables)`). `None` donde el original lanzaría.
pub(super) fn disponible_mlx_gib() -> Option<f64> {
    let mut orden = Command::new("vm_stat");
    orden.env("LC_ALL", "C");
    let salida = proceso::corre(orden, Duration::from_secs(15)).ok()?;
    if salida.stdout.contains('\u{fffd}') || salida.stderr.contains('\u{fffd}') {
        return None;
    }
    let paginas = paginas_vm_stat(&salida.stdout)?;
    let total = proceso::corre(
        {
            let mut orden = Command::new("sysctl");
            orden.args(["-n", "hw.memsize"]);
            orden
        },
        Duration::from_secs(5),
    )
    .ok()?;
    let Entero::Valor(total) = int_py(total.stdout.trim_matches(espacio_py)) else {
        return None;
    };
    let pagina = |clave: &str| paginas.get(clave).copied();
    let anonimas = pagina("Anonymous pages")?;
    let usadas = pagina("Pages wired down")?
        .checked_add(pagina("Pages occupied by compressor")?)?
        .checked_add((anonimas.checked_sub(pagina("Pages purgeable").unwrap_or(0))?).max(0))?;
    let libres = total.checked_sub(usadas.checked_mul(16_384)?)?;
    Some((memoria::exacto(libres)? / 1_073_741_824.0).max(0.0))
}

/// `str.splitlines()`: corta también por los separadores de línea de Unicode.
fn lineas_py(texto: &str) -> Vec<String> {
    let texto = texto.replace("\r\n", "\n").replace('\r', "\n");
    let corte = |c: char| {
        matches!(
            c,
            '\n' | '\u{b}'
                | '\u{c}'
                | '\u{1c}'
                | '\u{1d}'
                | '\u{1e}'
                | '\u{85}'
                | '\u{2028}'
                | '\u{2029}'
        )
    };
    let mut lineas: Vec<String> = texto.split(corte).map(str::to_owned).collect();
    if texto.ends_with(corte) {
        lineas.pop();
    }
    lineas
}

/// Las páginas de `vm_stat` que el original lee: `clave: valor.` con el valor de solo cifras.
/// `None` si alguna no la leería como Python.
fn paginas_vm_stat(texto: &str) -> Option<std::collections::HashMap<String, i64>> {
    let mut paginas = std::collections::HashMap::new();
    for linea in lineas_py(texto) {
        let Some((clave, valor)) = linea.split_once(':') else {
            continue;
        };
        let valor = valor.trim_matches(espacio_py).trim_end_matches('.');
        if valor.is_empty() || !valor.chars().all(char::is_numeric) {
            continue;
        }
        if !valor.chars().all(|c| c.is_ascii_digit()) {
            return None;
        }
        paginas.insert(
            clave.trim_matches(espacio_py).to_owned(),
            valor.parse().ok()?,
        );
    }
    Some(paginas)
}

/// `reserva_macos_gib()`: la reserva que mlx-serve deja a macOS, un octavo de la RAM entre 2 y 8 GiB.
pub(super) fn reserva_macos_gib() -> f64 {
    (prever::ram_gib() / 8.0).clamp(2.0, 8.0)
}

/// Una vuelta de `wired_gib`.
enum Lectura {
    Valor(f64),
    /// Ninguna línea dice «Pages wired».
    SinLinea,
    /// `subprocess.run`, la decodificación o `int()` lanzarían.
    Lanza,
}

/// Una lectura de `vm_stat` (15 s de plazo) con el análisis del original.
fn lectura_wired() -> Lectura {
    let Ok(salida) = proceso::corre(Command::new("vm_stat"), Duration::from_secs(15)) else {
        return Lectura::Lanza;
    };
    // UTF-8 inválido lanza al decodificar; un U+FFFD legítimo no se distingue y cuenta igual.
    if salida.stdout.contains('\u{fffd}') || salida.stderr.contains('\u{fffd}') {
        return Lectura::Lanza;
    }
    analizar_wired(&salida.stdout)
}

/// `for linea in out.splitlines(): if "Pages wired" in linea: n = int(linea.split(":")[1].strip()
/// .rstrip("."))`. Un `int()` que solo Python leería (cifras no ASCII o más de 64 bits) cuenta
/// como si lanzara.
fn analizar_wired(texto: &str) -> Lectura {
    let Some(linea) = lineas_py(texto)
        .into_iter()
        .find(|l| l.contains("Pages wired"))
    else {
        return Lectura::SinLinea;
    };
    let Some(campo) = linea.split(':').nth(1) else {
        return Lectura::Lanza;
    };
    let campo = campo.trim_matches(espacio_py).trim_end_matches('.');
    let Entero::Valor(paginas) = int_py(campo) else {
        return Lectura::Lanza;
    };
    match paginas.checked_mul(16_384).and_then(memoria::exacto) {
        Some(bytes) => Lectura::Valor(bytes / 1_073_741_824.0),
        None => Lectura::Lanza,
    }
}

/// `str.isspace()` de Python: el espacio de Unicode más los separadores `\x1c`–`\x1f`.
fn espacio_py(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

#[cfg(test)]
mod pruebas {
    use super::super::banco::{Banco, Cliente, Contesta, Motor, RUTAS, hasta, pedir, peticion_a};
    use super::super::usos;
    use super::*;

    /// Un servidor que tarda `demora` en contestar 200 a cada conexión con `cuerpo`.
    fn servidor(demora: Duration, cuerpo: &'static str) -> i64 {
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let puerto = escucha.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for conexion in escucha.incoming() {
                let Ok(mut conexion) = conexion else { return };
                std::thread::spawn(move || {
                    let _ = std::io::Read::read(&mut conexion, &mut [0; 1024]);
                    std::thread::sleep(demora);
                    let largo = cuerpo.len();
                    let _ = write!(
                        conexion,
                        "HTTP/1.1 200 OK\r\nContent-Length: {largo}\r\nConnection: close\r\n\r\n{cuerpo}"
                    );
                });
            }
        });
        puerto.into()
    }

    /// Con qué se pregunta a los `programas` durante `queda`.
    fn preguntando<T>(
        (programas, propias): (&[Hermana], Option<&Respuestas>),
        mut queda: Duration,
        que: impl FnOnce(Cuenta<'_>) -> T,
    ) -> T {
        que(Cuenta {
            espera: &mut |_, _| None,
            saliente: 0.0,
            queda: &mut queda,
            programas,
            propias,
        })
    }

    fn ocioso(puerto: impl Into<i64>, modelo: &str, plazo: Duration) -> bool {
        let puerto = puerto.into();
        preguntando((&[], None), plazo, |c| {
            esperar_ocioso((puerto, "/health"), modelo, *c.queda, &c)
        })
    }

    /// Con el Mac cargado, el que está respondiendo pasa del plazo de su salud: con alguien conectado no está libre.
    /// Colgado y sin nadie, o sin escuchar siquiera, sí.
    #[test]
    fn un_servidor_que_no_contesta_solo_esta_ocupado_si_alguien_lo_usa() {
        let lento = servidor(Duration::from_secs(4), "{}");
        assert!(ocioso(lento, "a", Duration::ZERO));
        let _cliente = Cliente::conectado(u16::try_from(lento).unwrap());
        assert!(!ocioso(lento, "a", Duration::ZERO));
        assert!(ocioso(1, "a", Duration::ZERO));
    }

    /// No todo pasa por un gestor: quien habla directamente con un motor sin `/slots` también está esperando su respuesta.
    #[test]
    fn a_quien_habla_directamente_con_el_motor_tampoco_se_le_corta() {
        let motor = Motor::nuevo(Contesta::modelo("a", Duration::ZERO));
        assert!(ocioso(motor.puerto, "a", Duration::ZERO));
        let cliente = Cliente::conectado(motor.puerto);
        assert!(!ocioso(motor.puerto, "a", Duration::ZERO));
        drop(cliente);
        assert!(ocioso(motor.puerto, "a", Duration::from_secs(3)));
    }

    #[test]
    fn uno_que_responde_se_espera_lo_que_quede_del_plazo() {
        let ocupado = servidor(Duration::ZERO, r#"[{"is_processing": true}]"#);
        let desde = Instant::now();
        let plazo = Duration::from_millis(500);
        assert!(!ocioso(ocupado, "a", plazo));
        assert!(desde.elapsed() >= plazo && desde.elapsed() < Duration::from_secs(3));
    }

    /// Un motor sin `/slots`: que está respondiendo solo lo saben los gestores, por cualquier ruta.
    #[test]
    fn a_nadie_se_le_apaga_el_modelo_a_media_respuesta() {
        for ruta in RUTAS {
            let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::from_secs(1)));
            let catalogo =
                json!({"alfa": {"motor": "llamacpp", "compartido": {"puerto": alfa.puerto}}});
            let banco = Banco::nuevo(&catalogo, Vec::new());
            let programa = [banco.escuchar("omp")];
            let libre = |quien: (&[Hermana], Option<&Respuestas>)| {
                preguntando(quien, Duration::ZERO, |c| {
                    esperar_ocioso((alfa.puerto.into(), "/health"), "alfa", Duration::ZERO, &c)
                })
            };
            let desde_otro = || libre((&programa, None));
            let desde_el_mismo = || libre((&[], Some(banco.gestor.respuestas().as_ref())));
            assert!(desde_otro(), "{ruta}");
            std::thread::scope(|hilos| {
                let respuesta =
                    hilos.spawn(|| pedir(programa[0].puerto, ruta, &peticion_a("alfa")));
                alfa.esperar_a_que_responda();
                assert!(!desde_otro(), "{ruta}");
                assert!(!desde_el_mismo(), "{ruta}");
                let (codigo, cuerpo) = respuesta.join().unwrap();
                assert_eq!(codigo, 200, "{ruta}: {cuerpo}");
            });
            hasta(|| banco.gestor.respuestas().de("alfa") == 0);
            assert!(desde_otro(), "{ruta}");
        }
    }

    /// Voz, OCR y las demás modalidades van directas a su servidor, sin turno.
    #[test]
    fn a_una_modalidad_tampoco() {
        let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::from_secs(1)));
        let catalogo = json!({"alfa": {"motor": "llamacpp", "modalidad": "asr", "compartido": {"puerto": alfa.puerto}}});
        let banco = Banco::nuevo(&catalogo, Vec::new());
        let puerto = banco.escuchar("omp").puerto;
        std::thread::scope(|hilos| {
            hilos.spawn(|| pedir(puerto, "/v1/audio/transcriptions", &peticion_a("alfa")));
            alfa.esperar_a_que_responda();
            assert_eq!(banco.gestor.respuestas().de("alfa"), 1);
        });
        assert_eq!(banco.gestor.respuestas().de("alfa"), 0);
    }

    #[test]
    fn las_respuestas_se_leen_por_modelo_y_un_gestor_anterior_se_entiende() {
        let nuevo = json!({"modelo": "a", "en_vuelo": 3, "respuestas": {"b": 2}});
        assert_eq!(respuestas_de(&nuevo, "a"), 0);
        assert_eq!(respuestas_de(&nuevo, "b"), 2);
        let anterior = json!({"modelo": "a", "en_vuelo": 3, "dedicados_en_vuelo": {"b": 1}});
        assert_eq!(respuestas_de(&anterior, "a"), 3);
        assert_eq!(respuestas_de(&anterior, "b"), 1);
        assert_eq!(respuestas_de(&json!([]), "a"), 0);
    }

    /// El sitio que «beta» necesita en un Mac de 128 GiB.
    fn sitio(banco: &Banco, pedira: f64) -> Sitio {
        let (rutas, home) = (banco.gestor.rutas(), banco.gestor.home());
        let catalogo = banco.gestor.catalogo();
        let mundo = Mundo {
            rutas,
            home,
            catalogo: &catalogo,
            instancia: "mcode",
        };
        let spec = catalogo.get("beta").and_then(Value::as_object).unwrap();
        let exclusivos = mundo.exclusivos("beta", spec).unwrap();
        let sitio = Sitio::buscar(&mundo, ("beta", spec), (pedira, "estimado"), exclusivos);
        Sitio {
            techos: Techos::con_ram(128.0).con_los_de(spec),
            ..sitio.unwrap_or_else(|_| panic!("el catálogo del banco se entiende"))
        }
    }

    /// Tres modelos: «alfa» y «gamma» encendidos, con 35 GiB de wired cada uno, y «beta», que pide 36. Caben dos.
    struct Tres {
        banco: Banco,
        alfa: Motor,
        gamma: Motor,
    }

    impl Tres {
        fn nuevos(cambios: &Value) -> Self {
            Self::con(cambios, &json!({}))
        }

        /// Con esos `cambios` en sus fichas y `mas` modelos.
        fn con(cambios: &Value, mas: &Value) -> Self {
            let [alfa, gamma] =
                ["alfa", "gamma"].map(|i| Motor::nuevo(Contesta::modelo(i, Duration::ZERO)));
            let ficha = |motor: &Motor, pesos: u32| {
                json!({"motor": "llamacpp", "contexto": 4096, "pesos_gib": pesos,
                       "compartido": {"puerto": motor.puerto, "servicio": "ai.prueba.x"}})
            };
            let mut catalogo = json!({"alfa": ficha(&alfa, 35), "gamma": ficha(&gamma, 33), "beta": {"motor": "llamacpp"}});
            for (ident, ficha) in mas.as_object().unwrap() {
                catalogo[ident] = ficha.clone();
            }
            for (ident, campos) in cambios.as_object().unwrap() {
                for (campo, valor) in campos.as_object().unwrap() {
                    catalogo[ident][campo] = valor.clone();
                }
            }
            Self {
                banco: Banco::nuevo(&catalogo, Vec::new()),
                alfa,
                gamma,
            }
        }

        fn usos(&self) -> PathBuf {
            let carpeta = usos::carpeta(self.banco.gestor.home());
            std::fs::create_dir_all(&carpeta).unwrap();
            carpeta
        }

        /// `ident` se usó hace esos segundos; `por`, quien lo pidió: un proceso que sigue abierto u otro equipo.
        fn usado(&self, ident: &str, hace: u64, por: Option<&str>) {
            let cuando = SystemTime::now() - Duration::from_secs(hace);
            let marcas = if por == Some("remoto") {
                usos::DE_OTRO_EQUIPO
            } else {
                usos::DE_AQUI
            };
            usos::marcar(&self.usos(), ident, marcas).unwrap();
            for marca in ["ultimo", "remoto"] {
                if let Ok(archivo) = std::fs::File::options()
                    .append(true)
                    .open(self.usos().join(format!("{ident}.{marca}")))
                {
                    archivo.set_modified(cuando).unwrap();
                }
            }
            if let Some(pid) = por.filter(|p| *p != "remoto") {
                let ts = cuando.duration_since(UNIX_EPOCH).unwrap().as_secs();
                let uso = json!({pid: {"instancia": "omp", "ts": ts}});
                std::fs::write(self.usos().join(format!("{ident}.json")), uso.to_string()).unwrap();
            }
        }

        /// A quién se apagaría para que entre «beta», que pide esos GiB, o por qué no.
        fn elige(&self, pedira: f64) -> Result<Vec<String>, Liberado> {
            let sitio = sitio(&self.banco, pedira);
            let registro = self.banco.gestor.registro();
            preguntando((&[], None), Duration::ZERO, |mut cuenta| {
                match sitio.decidir(&registro, 76.0, (&[], &[]), &mut cuenta) {
                    Paso::Cabe => Ok(Vec::new()),
                    Paso::Apagar(elegidos) => {
                        Ok(elegidos.iter().map(|a| a.ident.to_owned()).collect())
                    }
                    Paso::No(rechazo) => Err(rechazo),
                }
            })
        }

        /// Hace sitio con ese plazo cuando hay que apagar a `cuantos`.
        fn hacer(&self, cuantos: usize, plazo: Duration) -> Liberado {
            preguntando((&[], None), plazo, |cuenta| {
                let sitio = Sitio {
                    techos: Some(Techos::con_ram(1e6)),
                    ..sitio(&self.banco, 0.0)
                };
                let cuenta = Cuenta {
                    espera: &mut |sin, _| (sin.len() < cuantos).then(|| "faltan".to_owned()),
                    ..cuenta
                };
                sitio.hacer(&self.banco.gestor.registro(), cuenta)
            })
        }

        fn apaga(&self, esperados: &[&str]) {
            match self.elige(36.0) {
                Ok(elegidos) => assert_eq!(elegidos, esperados),
                Err(Liberado::NoCabe(m) | Liberado::Ocupado(m)) => panic!("{m}"),
                Err(Liberado::Listo | Liberado::Fallo(_)) => panic!("decidir no apaga"),
            }
        }
    }

    #[test]
    fn se_apaga_el_que_lleva_mas_tiempo_sin_usarse() {
        let tres = Tres::nuevos(&json!({}));
        tres.usado("alfa", 400, None);
        tres.usado("gamma", 4000, None);
        tres.apaga(&["gamma"]);
        tres.usado("alfa", 9000, None);
        tres.apaga(&["alfa"]);
    }

    #[test]
    fn a_igualdad_el_que_menos_cuesta_volver_a_cargar() {
        Tres::nuevos(&json!({})).apaga(&["gamma"]);
        Tres::nuevos(&json!({"alfa": {"pesos_gib": 32}})).apaga(&["alfa"]);
    }

    #[test]
    fn nunca_el_que_contesta_el_que_se_mantiene_ni_el_de_un_agente() {
        let tres = Tres::nuevos(&json!({}));
        tres.usado("gamma", 4000, None);
        tres.usado("alfa", 60, None);
        let cliente = Cliente::conectado(tres.gamma.puerto);
        tres.apaga(&["alfa"]);
        drop(cliente);
        hasta(|| tres.elige(36.0).is_ok_and(|e| e == ["gamma"]));
        for quien in [std::process::id().to_string(), "remoto".to_owned()] {
            tres.usado("gamma", 120, Some(&quien));
            tres.apaga(&["alfa"]);
            // Quien después pidió el que entra ha cambiado de modelo.
            tres.usado("beta", 0, Some(&quien));
            tres.usado("alfa", 30, None);
            tres.apaga(&["gamma"]);
            let _ = std::fs::remove_dir_all(tres.usos());
            tres.usado("alfa", 60, None);
        }
        tres.usado("gamma", 4000, Some(&std::process::id().to_string()));
        tres.apaga(&["gamma"]);
        let retencion = PathBuf::from(tres.banco.gestor.rutas().retencion());
        std::fs::create_dir_all(retencion.parent().unwrap()).unwrap();
        std::fs::write(retencion, r#"{"gamma": {"mantener": true}}"#).unwrap();
        tres.apaga(&["alfa"]);
    }

    /// Una marca del futuro se escribió antes de poner el Mac en hora: ni hace a ese modelo el recién usado ni le quita
    /// el suyo a un agente.
    #[test]
    fn con_el_reloj_cambiado_se_elige_igual() {
        let futuro = SystemTime::now() + Duration::from_hours(24);
        let ts = |t: SystemTime| t.duration_since(UNIX_EPOCH).unwrap().as_secs();
        let yo = std::process::id().to_string();
        let tres = Tres::nuevos(&json!({"gamma": {"pesos_gib": 36}}));
        tres.usado("alfa", 60, None);
        let apunta = |ident: &str, uso: &Value| {
            std::fs::write(tres.usos().join(format!("{ident}.json")), uso.to_string()).unwrap();
        };
        usos::marcar(&tres.usos(), "gamma", usos::DE_AQUI).unwrap();
        let marca = std::fs::File::options()
            .append(true)
            .open(tres.usos().join("gamma.ultimo"))
            .unwrap();
        marca.set_modified(futuro).unwrap();
        apunta("gamma", &json!({&yo: {"ts": ts(futuro)}}));
        tres.apaga(&["gamma"]);
        // El agente pidió «beta» con el reloj adelantado y ahora usa «alfa».
        tres.usado("gamma", 30, None);
        apunta("gamma", &json!({}));
        apunta("beta", &json!({&yo: {"ts": ts(futuro)}}));
        let hace_poco = ts(SystemTime::now()) - 60;
        apunta("alfa", &json!({&yo: {"ts": hace_poco}}));
        tres.apaga(&["gamma"]);
        // Tras reiniciar, ese número es de otro proceso.
        apunta("alfa", &json!({&yo: {"ts": hace_poco, "inicio": 1}}));
        tres.apaga(&["alfa"]);
        let inicio = brida_nucleo::memoria_sistema::inicio(std::process::id().into());
        apunta(
            "alfa",
            &json!({&yo: {"ts": hace_poco, "inicio": inicio.ok().flatten()}}),
        );
        tres.apaga(&["gamma"]);
    }

    #[test]
    fn cuando_se_encendio_tambien_cuenta_si_no_es_del_futuro() {
        let banco = Banco::nuevo(&json!({}), Vec::new());
        let usos = Usos::de(banco.gestor.home());
        let ahora = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
        let ahora = i64::try_from(ahora.as_secs()).unwrap();
        assert_eq!(usos.usado_o_encendido("alfa", Some(ahora - 5)), ahora - 5);
        assert_eq!(usos.usado_o_encendido("alfa", Some(ahora + 86_400)), 0);
        assert_eq!(usos.usado_o_encendido("alfa", None), 0);
    }

    #[test]
    fn si_ni_asi_cabe_no_se_apaga_nada_y_se_dice_que_ocupa() {
        let tres = Tres::nuevos(&json!({}));
        assert!(
            matches!(tres.elige(120.0), Err(Liberado::NoCabe(m)) if m.contains("«beta» no cabe") && m.contains("«alfa», «gamma»"))
        );
        // Hacen falta los dos.
        assert!(tres.elige(80.0).is_ok_and(|e| e == ["gamma", "alfa"]));
        // Los dos son de agentes: es pasajero, no un fallo de su configuración.
        for ident in ["alfa", "gamma"] {
            tres.usado(ident, 30, Some("remoto"));
        }
        assert!(
            matches!(tres.elige(36.0), Err(Liberado::Ocupado(m)) if m.contains("un agente está usando «"))
        );
    }

    /// El incidente que lo motivó: hacen falta dos, uno contesta y el otro se apagaba para nada.
    #[test]
    fn si_uno_de_los_que_hacen_falta_contesta_no_se_apaga_el_otro() {
        let tres = Tres::nuevos(&json!({}));
        tres.usado("gamma", 4000, None);
        let _cliente = Cliente::conectado(tres.alfa.puerto);
        let hecho = tres.hacer(2, Duration::ZERO);
        assert!(
            matches!(&hecho, Liberado::Ocupado(m) if m.contains("«alfa» está respondiendo")),
            "se espera a los dos antes de tocar ninguno"
        );
        assert!(tres.gamma.pedidas.lock().unwrap().is_empty());
    }

    #[test]
    fn si_empieza_a_contestar_mientras_se_espera_al_otro_no_se_le_corta() {
        let tres = Tres::nuevos(&json!({}));
        tres.usado("gamma", 4000, None);
        let (alfa, gamma) = (tres.alfa.puerto, tres.gamma.puerto);
        let ocupa_alfa = Cliente::conectado(alfa);
        let hecho = std::thread::scope(|hilos| {
            let ocupa_gamma = hilos.spawn(move || {
                std::thread::sleep(Duration::from_millis(300));
                let cliente = Cliente::conectado(gamma);
                drop(ocupa_alfa);
                cliente
            });
            let hecho = tres.hacer(2, Duration::from_secs(3));
            drop(ocupa_gamma.join());
            hecho
        });
        assert!(matches!(&hecho, Liberado::Ocupado(m) if m.contains("«gamma» está respondiendo")));
    }

    /// Hacen falta tres: mientras se espera al tercero, el segundo empieza a contestar y el primero no cae para nada.
    #[test]
    fn si_el_segundo_empieza_mientras_se_espera_al_tercero_no_cae_el_primero() {
        let delta = Motor::nuevo(Contesta::modelo("delta", Duration::ZERO));
        let ficha = json!({"motor": "llamacpp", "pesos_gib": 1,
                           "compartido": {"puerto": delta.puerto, "servicio": "ai.prueba.x"}});
        let tres = Tres::con(&json!({}), &json!({"delta": ficha}));
        for (ident, hace) in [("gamma", 9000), ("alfa", 8000), ("delta", 7000)] {
            tres.usado(ident, hace, None);
        }
        let (alfa, ocupa_delta) = (tres.alfa.puerto, Cliente::conectado(delta.puerto));
        let hecho = std::thread::scope(|hilos| {
            let ocupa_alfa = hilos.spawn(move || {
                std::thread::sleep(Duration::from_millis(300));
                let cliente = Cliente::conectado(alfa);
                drop(ocupa_delta);
                cliente
            });
            let hecho = tres.hacer(3, Duration::from_secs(3));
            drop(ocupa_alfa.join());
            hecho
        });
        assert!(
            matches!(&hecho, Liberado::Ocupado(m) if m.contains("«alfa» está respondiendo")),
            "se mira otra vez a todos antes de tocar ninguno"
        );
    }

    /// Lo que se tarda en mirar también gasta el plazo de quien pide: si no, uno que contesta a ratos lo tendría dando
    /// vueltas con el turno de cargar cogido.
    #[test]
    fn mirar_gasta_el_plazo() {
        let tres = Tres::nuevos(&json!({}));
        let _cliente = Cliente::conectado(tres.alfa.puerto);
        let mut queda = Duration::from_millis(400);
        let mut espera = |sin: &[&str], _: f64| {
            std::thread::sleep(Duration::from_millis(150));
            (sin.len() < 2).then(|| "faltan".to_owned())
        };
        let sitio = Sitio {
            techos: Some(Techos::con_ram(1e6)),
            ..sitio(&tres.banco, 0.0)
        };
        let desde = Instant::now();
        let cuenta = Cuenta {
            espera: &mut espera,
            saliente: 0.0,
            queda: &mut queda,
            programas: &[],
            propias: None,
        };
        let hecho = sitio.hacer(&tres.banco.gestor.registro(), cuenta);
        assert!(matches!(hecho, Liberado::Ocupado(_)));
        assert!(
            queda.is_zero(),
            "quedan {queda:?} tras {:?}",
            desde.elapsed()
        );
    }

    #[test]
    fn los_techos_de_la_ficha_mandan_sobre_los_generales() {
        let suyo = json!({"beta": {"limites_memoria": {"wired_previo_max_gib": 30}}});
        assert!(
            Tres::nuevos(&suyo)
                .elige(1.0)
                .is_ok_and(|e| e == ["gamma", "alfa"])
        );
        assert!(
            Tres::nuevos(&json!({}))
                .elige(1.0)
                .is_ok_and(|e| e.is_empty())
        );
        let roto = json!({"beta": {"limites_memoria": []}});
        assert!(
            matches!(Tres::nuevos(&roto).elige(1.0), Err(Liberado::NoCabe(m)) if m.contains("malformados"))
        );
    }

    /// El modelo que otro programa carga por su cuenta también estorba: se le pide, y si responde se dice cuál es.
    #[test]
    fn a_los_demas_programas_se_les_pide_su_modelo() {
        let catalogo = json!({"alfa": {"motor": "llamacpp"}, "beta": {"motor": "llamacpp"}});
        let banco = Banco::nuevo(&catalogo, Vec::new());
        let hacer = |modelo: &str, al_post: (u16, Value)| {
            let contesta = Contesta {
                salud: json!({"modelo": modelo}),
                al_post,
                ..Contesta::modelo("", Duration::ZERO)
            };
            let otro = Motor::nuevo(contesta);
            let programas = [Hermana {
                nombre: "omp".into(),
                puerto: otro.puerto,
                backend: 1,
            }];
            let hecho = preguntando((&programas, None), Duration::ZERO, |cuenta| {
                // Cabría sin «alfa», pero sigue ahí aunque diga que lo ha soltado.
                let mut espera =
                    |sin: &[&str], _: f64| sin.is_empty().then(|| "ocupado".to_owned());
                let cuenta = Cuenta {
                    espera: &mut espera,
                    ..cuenta
                };
                sitio(&banco, 0.0).hacer(&banco.gestor.registro(), cuenta)
            });
            let pedidas = otro.pedidas.lock().unwrap().clone();
            (hecho, pedidas)
        };
        let (hecho, pedidas) = hacer("alfa", (409, json!({"ocupado": "alfa"})));
        assert!(
            matches!(&hecho, Liberado::Ocupado(m) if m.contains("«alfa» está respondiendo")),
            "ocupado"
        );
        assert_eq!(pedidas, ["/descargar?si_ocioso=1"]);
        let (hecho, pedidas) = hacer("alfa", (200, json!({"descargado": "alfa"})));
        assert!(matches!(hecho, Liberado::NoCabe(_)), "suelto");
        assert_eq!(pedidas.len(), 1);
        // El que se pide, y uno que Brida no conoce, no se tocan.
        for modelo in ["beta", "desconocido"] {
            assert!(hacer(modelo, (200, json!({}))).1.is_empty(), "{modelo}");
        }
    }

    /// Dos programas cargaron el mismo, cada uno en su motor: se les pide a los dos y se nombra una vez.
    #[test]
    fn el_mismo_modelo_en_dos_programas_son_dos() {
        let catalogo = json!({"alfa": {"motor": "llamacpp"}, "beta": {"motor": "llamacpp"}});
        let banco = Banco::nuevo(&catalogo, Vec::new());
        let motores = [(); 2].map(|()| {
            Motor::nuevo(Contesta {
                salud: json!({"modelo": "alfa"}),
                al_post: (200, json!({"descargado": "alfa"})),
                ..Contesta::modelo("", Duration::ZERO)
            })
        });
        let programas = ["omp", "studio"].map(str::to_owned);
        let programas: Vec<Hermana> = (programas.into_iter().zip(&motores))
            .map(|(nombre, motor)| Hermana {
                nombre,
                puerto: motor.puerto,
                backend: 1,
            })
            .collect();
        let pedidas = || motores.each_ref().map(|m| m.pedidas.lock().unwrap().len());
        let hacer = |cabe: &dyn Fn(&[&str]) -> bool| {
            preguntando((&programas, None), Duration::ZERO, |cuenta| {
                let cuenta = Cuenta {
                    espera: &mut |sin, _| (!cabe(sin)).then(|| "ocupado".to_owned()),
                    ..cuenta
                };
                sitio(&banco, 0.0).hacer(&banco.gestor.registro(), cuenta)
            })
        };
        let hecho = hacer(&|sin| pedidas() == [1, 1] || !sin.is_empty());
        assert!(matches!(hecho, Liberado::Listo), "a los dos");
        assert_eq!(pedidas(), [1, 1]);
        let sitio = Sitio {
            pedira: 1e3,
            ..sitio(&banco, 0.0)
        };
        let hecho = preguntando((&programas, None), Duration::ZERO, |cuenta| {
            sitio.hacer(&banco.gestor.registro(), cuenta)
        });
        assert!(
            matches!(&hecho, Liberado::NoCabe(m) if m.matches("«alfa»").count() == 1),
            "se nombra una vez"
        );
    }

    /// Donde solo cabe un modelo a la vez, al otro programa tampoco se le pide el que la persona mantiene o usa un agente.
    #[test]
    fn a_otro_programa_no_se_le_quita_el_que_alguien_retiene() {
        let catalogo = json!({"alfa": {"motor": "llamacpp"}, "beta": {"motor": "llamacpp"}});
        let banco = Banco::nuevo(&catalogo, Vec::new());
        let motor = Motor::nuevo(Contesta {
            salud: json!({"modelo": "alfa"}),
            ..Contesta::modelo("", Duration::ZERO)
        });
        let hermana = Hermana {
            nombre: "omp".into(),
            puerto: motor.puerto,
            backend: 1,
        };
        let (rutas, home) = (banco.gestor.rutas(), banco.gestor.home());
        let catalogo = banco.gestor.catalogo();
        let motivo = |ident| motivo_de_no_soltar(rutas, (home, &catalogo), ident, &hermana);
        assert!(motivo("beta").is_none(), "ocioso y sin dueño");
        let carpeta = usos::carpeta(home);
        std::fs::create_dir_all(&carpeta).unwrap();
        usos::marcar(&carpeta, "alfa", usos::DE_OTRO_EQUIPO).unwrap();
        assert!(
            matches!(motivo("beta"), Some(ajenos::Soltado::Ocupado(m)) if m.contains("un agente está usando «alfa»"))
        );
        assert!(motivo("alfa").is_none(), "el mismo que entra");
        let retencion = PathBuf::from(rutas.retencion());
        std::fs::create_dir_all(retencion.parent().unwrap()).unwrap();
        std::fs::write(retencion, r#"{"alfa": {"mantener": true}}"#).unwrap();
        assert!(
            matches!(motivo("beta"), Some(ajenos::Soltado::No(m)) if m.contains("«alfa» sigue encendido"))
        );
    }

    #[test]
    fn una_imagen_a_medias_se_espera_y_acabada_no_retiene() {
        let banco = Banco::nuevo(&json!({"beta": {"motor": "llamacpp"}}), Vec::new());
        let motor = Motor::nuevo(Contesta::modelo("flux", Duration::ZERO));
        let imagen = || Imagen {
            ident: "flux".into(),
            servicio: "ai.prueba.flux".into(),
            puerto: motor.puerto.into(),
        };
        let (home, plazo) = (banco.gestor.home(), Duration::from_millis(100));
        assert!(ociosa(home, &imagen(), plazo));
        // Quien la pidió sigue conectado: no se apaga y se dice.
        let cliente = Cliente::conectado(motor.puerto);
        assert!(!ociosa(home, &imagen(), plazo));
        let hecho = preguntando((&[], None), plazo, |cuenta| {
            let mut espera = |sin: &[&str], _: f64| sin.is_empty().then(|| "ocupado".to_owned());
            let cuenta = Cuenta {
                espera: &mut espera,
                ..cuenta
            };
            let sitio = Sitio {
                imagenes: vec![imagen()],
                ..sitio(&banco, 0.0)
            };
            sitio.hacer(&banco.gestor.registro(), cuenta)
        });
        assert!(
            matches!(&hecho, Liberado::Ocupado(m) if m.contains("«flux» está creando una imagen"))
        );
        drop(cliente);
        let registro = home.join(".config/modelos-locales/servicios/imagen-flux.log");
        std::fs::create_dir_all(registro.parent().unwrap()).unwrap();
        std::fs::write(&registro, "paso 3").unwrap();
        assert!(!ociosa(home, &imagen(), Duration::ZERO));
        assert!(ociosa(home, &imagen(), Duration::from_secs(6)));
    }

    #[test]
    fn las_paginas_de_vm_stat_se_leen_como_el_original() {
        let texto = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages wired down:   655360.\n\
                     Anonymous pages:  12.\r\nPages purgeable:\u{2028}Pages occupied by compressor: x.";
        let paginas = paginas_vm_stat(texto).unwrap();
        assert_eq!(paginas.get("Pages wired down"), Some(&655_360), "wired");
        assert_eq!(paginas.get("Anonymous pages"), Some(&12), "anónimas");
        assert!(
            !paginas.contains_key("Pages occupied by compressor"),
            "no es un número"
        );
        assert!(
            paginas_vm_stat("Pages wired down: \u{661}.").is_none(),
            "cifras no ASCII"
        );
    }
    use serde_json::json;

    #[test]
    fn la_memoria_disponible_suma_las_cuatro_clases_sin_redondear() {
        let salida = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
                      Pages free:                               65536.\n\
                      Pages active:                            999999.\n\
                      Pages inactive:                         1048576.\n\
                      Pages speculative:                         6554.\n\
                      Pages purgeable:                              1.\n";
        let esperado = (65_536.0 + 1_048_576.0 + 6_554.0 + 1.0) * 16_384.0 / 1_073_741_824.0;
        assert_eq!(leer_disponible(salida).ok().flatten(), Some(esperado));
    }

    #[test]
    fn sin_ancla_y_el_ultimo_repetido_manda() {
        let salida = "page size of 1073741824 bytes; xPages free:\n 2. Pages free: 3.";
        assert_eq!(leer_disponible(salida).ok().flatten(), Some(3.0));
    }

    #[test]
    fn sin_medida_es_none_y_lo_raro_deriva() {
        assert_eq!(leer_disponible("Pages free: 1.\n").ok().flatten(), None);
        assert_eq!(
            leer_disponible("page size of 4096 bytes\nPages active: 1.\n")
                .ok()
                .flatten(),
            None
        );
        for raro in [
            "page size of 4096 bytes\nPages free: 1.\r\n",
            "page size of 4096 bytes\nPages free: \u{661}.\n",
            "page size of 99999999999999999999 bytes\nPages free: 1.\n",
            "page size of 1073741824 bytes\nPages free: 99999999999.\n",
        ] {
            assert!(leer_disponible(raro).is_err(), "{raro:?}");
        }
    }

    #[test]
    fn la_admision_exige_dieciseis_gib_tras_cargar() {
        assert_eq!(admision(Some(30.0), Some(14.0)), Ok(()));
        assert_eq!(
            admision(Some(30.0), Some(14.05)).err().as_deref(),
            Some(
                "quedarían 15,9 GB disponibles tras cargar y se exigen 16; espero a que se \
                 libere memoria"
            )
        );
        assert!(
            admision(None, Some(1.0))
                .err()
                .is_some_and(|m| m.contains("no se puede medir la memoria disponible"))
        );
        assert!(
            admision(Some(1.0), None)
                .err()
                .is_some_and(|m| m.contains("pesos_gib"))
        );
    }

    #[test]
    fn el_wired_se_lee_como_wired_gib() {
        let gib = |texto: &str| match analizar_wired(texto) {
            Lectura::Valor(g) => Some(g),
            _ => None,
        };
        assert_eq!(
            gib("Pages free: 1.\nPages wired down:   655360.\n"),
            Some(10.0)
        );
        assert_eq!(gib("Pages wired down: 6_5536_0 .."), Some(10.0));
        assert_eq!(gib("Pages wired down: -65536."), Some(-1.0));
        assert!(matches!(
            analizar_wired("Pages free: 1.\n"),
            Lectura::SinLinea
        ));
        // Un separador de línea de Python corta el campo: `int("")` lanza.
        assert!(matches!(
            analizar_wired("Pages wired down:\u{b} 5."),
            Lectura::Lanza
        ));
        assert!(matches!(analizar_wired("Pages wired down"), Lectura::Lanza));
        assert!(matches!(
            analizar_wired("Pages wired: 1:2."),
            Lectura::Valor(_)
        ));
    }

    #[test]
    fn los_puertos_protegidos_como_int_de_cada_elemento() {
        let p = |v: Value| puertos_de(Some(&v)).ok();
        assert_eq!(
            p(json!([8811, "8812", true])),
            Some(BTreeSet::from([1, 8811, 8812]))
        );
        assert_eq!(p(json!("81")), Some(BTreeSet::from([8, 1])));
        assert_eq!(p(json!([8811, "x"])), Some(BTreeSet::new()));
        assert_eq!(p(json!([8811, null])), Some(BTreeSet::new()));
        assert_eq!(p(json!(5)), Some(BTreeSet::new()));
        assert!(p(json!([88.5])).is_none());
    }

    #[test]
    fn la_ruta_de_salud_de_cada_motor() {
        assert_eq!(ruta_salud(Some(&json!("uzu"))).ok(), Some("/v1/models"));
        assert_eq!(ruta_salud(Some(&json!("acemusic"))).ok(), Some("/api/info"));
        assert_eq!(ruta_salud(Some(&json!("llamacpp"))).ok(), Some("/health"));
        assert_eq!(ruta_salud(None).ok(), Some("/health"));
        assert!(ruta_salud(Some(&json!(["uzu"]))).is_err());
    }
}
