//! `brida agentes tareas repaso <id>`: da el paso del repaso en el que está una tarea. Lo llama la app y puede tardar.
//!
//! Lo que se ejecuta va en una copia de usar y tirar y en el mismo recinto que el agente, con otro `brida` que lo cuida: tiene su
//! plazo y se cierra solo aunque a este lo maten.

use std::ffi::OsString;
use std::fs;
use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use brida_agentes::Lugar;
use brida_agentes::pulso::Pulso;
use brida_agentes::repasos::{self, Archivos, Desechable, Momento, Puesto};
use brida_agentes::tareas::{self, EstadoPruebas, Lectura, Pasada, PorRepasar, Pruebas, QueToca};
use brida_nucleo::RutasBrida;

use crate::cadena::{self, Arbol};
use crate::cuidador::FUERA_DE_PLAZO;
use crate::herramientas;
use crate::lectura;
use crate::pruebas::{self, Orden};
use crate::recados;
use crate::textos;

/// Lo que se da a unas pruebas y a quien lee.
const PLAZO_PRUEBAS: Duration = Duration::from_mins(20);
/// Lo que se espera a que acabe lo que se lanza, y lo que se le da para cerrarse. Es más que cualquiera de sus plazos.
const LANZADO: Duration = Duration::from_mins(25);
const ACABAR: Duration = Duration::from_mins(1);
pub(crate) const PLAZO_LECTURA: Duration = Duration::from_mins(20);
/// Las veces que se le pide a un modelo que lea, si no contesta con lo que se le pide.
const LECTURAS: usize = 2;
/// Lo que se conserva de lo que escriben, y lo que se enseña.
const TOPE_SALIDA: usize = 512 * 1024;
const TOPE_COLA: usize = 4_000;
/// Cada cuánto se mira si ha acabado, y cada cuántas miradas si aún interesa.
const MIRADA: Duration = Duration::from_millis(50);
const SIGUE_CADA: u32 = 20;
/// Donde se deja lo que tiene que leer.
pub(crate) const ENCARGO: &str = "encargo.txt";
pub(crate) const CAMBIOS: &str = "cambios.diff";
pub(crate) const ESQUEMA: &str = "esquema.json";
/// Los códigos de un terminal cuando no encuentra un programa o no puede abrirlo.
const SIN_ABRIR: [u8; 2] = [126, 127];
/// Los de un programa que ha cerrado otro: 128 más SIGHUP, SIGINT, SIGKILL y SIGTERM. Uno que revienta solo es un fallo suyo.
const CORTES: [u8; 4] = [129, 130, 137, 143];

type Hecho<T> = Result<T, brida_agentes::Fallo>;

/// Da el paso que toca. Lo que falle queda dicho en la tarea.
pub(crate) fn repasar(
    rutas: &RutasBrida,
    id: &str,
    programa: Option<&Path>,
) -> Result<(), brida_agentes::Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let rendirse = textos::REPASO_NO_ACABA.en(idioma, &[]);
    let Some(paso) = tareas::empezar_paso(rutas, id, &rendirse, idioma)? else {
        return Ok(());
    };
    match &paso.que {
        QueToca::Probar(persona) => {
            let hechas = probar(rutas, &paso, persona.clone(), idioma).unwrap_or_else(|fallo| {
                let mut sin = Pruebas::nuevas(EstadoPruebas::NoSePueden);
                sin.frase = Some(fallo.mensaje(idioma));
                Some(sin)
            });
            match hechas {
                Some(hechas) => tareas::acabar_pruebas(rutas, id, paso.guardado, hechas),
                // Se queda en el mismo paso, que se vuelve a dar y tiene sus intentos contados.
                None => Ok(()),
            }
        }
        QueToca::Leer { quien, pruebas } => {
            let hecha = leer(
                rutas,
                &paso,
                &quien.modelo,
                pruebas.as_ref(),
                programa,
                idioma,
            )
            .unwrap_or_else(|fallo| Leida::No(fallo.mensaje(idioma)));
            let lectura = match hecha {
                Leida::SinCambios => None,
                Leida::Si(resumen, pegas) => Some(Lectura::hecha(quien.clone(), resumen, pegas)),
                Leida::No(frase) => Some(Lectura::imposible(quien.clone(), frase)),
            };
            tareas::acabar_lectura(rutas, id, paso.guardado, lectura)
        }
        _ => Ok(()),
    }
}

/// Lo que ha dado una orden dentro del recinto.
pub(crate) struct Fin {
    pub(crate) codigo: u8,
    /// Algo de fuera la ha cortado: macOS por falta de memoria, o alguien que cierra procesos.
    cortada: bool,
    /// Lo que ha escrito por la salida normal, y todo junto.
    pub(crate) salida: String,
}

/// Cómo ha ido una pasada de las pruebas.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Salio {
    Bien,
    Mal,
    /// Pide algo que aquí no hay.
    NoSePuede(String),
    Tarda,
    /// No se sabe: algo la ha cortado.
    Cortada,
    /// No hay ninguna que pasar.
    NoHay,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Una {
    salio: Salio,
    cuenta: Option<(u64, u64)>,
    salida: String,
}

impl Una {
    fn estado(&self) -> EstadoPruebas {
        match self.salio {
            Salio::Bien => EstadoPruebas::Pasan,
            Salio::Mal => EstadoPruebas::Fallan,
            Salio::NoSePuede(_) | Salio::Cortada => EstadoPruebas::NoSePueden,
            Salio::Tarda => EstadoPruebas::Tardan,
            Salio::NoHay => EstadoPruebas::SinPruebas,
        }
    }
}

/// Pasa las pruebas en una copia aparte. `None` si algo las ha cortado: se repite el paso, que tiene sus intentos.
///
/// Se pasan con los archivos que las ejecutan como estaban antes de la tarea. Si los ha cambiado, también con los suyos. Y si algo no
/// va bien, además sobre el proyecto como estaba, para saber si es cosa de la tarea.
fn probar(
    rutas: &RutasBrida,
    paso: &PorRepasar,
    persona: Option<String>,
    idioma: &'static str,
) -> Hecho<Option<Pruebas>> {
    let ver = |momento| repasos::mirar(rutas, &paso.copia, momento, &pruebas::ARCHIVOS);
    let ahora = ver(Momento::Guardado(paso.guardado))?;
    let Some(orden) = pruebas::orden(&ver(Momento::Carpeta)?, &ahora, persona) else {
        return Ok(Some(Pruebas::nuevas(EstadoPruebas::SinPruebas)));
    };
    let (mut como, mut incompleta) = que_ha_cambiado(rutas, paso, &orden)?;
    let pasar = |momento, puestos: &[Puesto], orden: &Orden| {
        let aparte = repasos::crear(rutas, &paso.copia, &paso.aparte, momento, puestos)?;
        una(rutas, paso, &aparte, orden, &ahora.subcarpeta, idioma)
    };
    let hecho = Momento::Guardado(paso.guardado);
    let con_las_de_antes = pasar(hecho, &como.puestos, &orden)?;
    if con_las_de_antes.salio == Salio::Cortada {
        return Ok(None);
    }
    let con_las_suyas = if como.puestos.is_empty() {
        None
    } else {
        let suya = match pruebas::con_la_suya(&orden, &ahora) {
            Some(suya) => pasar(hecho, &[], &suya)?,
            // La ha quitado.
            None => Una {
                salio: Salio::NoHay,
                cuenta: None,
                salida: String::new(),
            },
        };
        if suya.salio == Salio::Cortada {
            return Ok(None);
        }
        Some(suya)
    };
    // Después de haberlas clonado para probar: si entonces no habían cambiado, lo que se ha usado es lo de siempre.
    match repasos::dependencias_tocadas(rutas, &paso.copia)? {
        Some(tocadas) => como.cuales.extend(tocadas),
        None => incompleta = true,
    }
    let repuestas = como.puestos.iter().map(|p| ruta_de(p).to_owned());
    let hechas = Hechas {
        con_las_de_antes,
        con_las_suyas,
        repuestas: repuestas.collect(),
        cuales: como.cuales.into_iter().collect(),
        incompleta,
    };
    let sin_la_tarea = if hechas.hay_que_comparar() && orden.de != tareas::DeQuien::Tarea {
        // Si ahora no se puede comparar, lo que ya se sabe sigue valiendo.
        let puestos = como_estaban(&como.puestos);
        match pasar(Momento::Inicio, &puestos, &orden) {
            Ok(una) if una.salio == Salio::Cortada => return Ok(None),
            Ok(una) => Comparada::Con(una),
            Err(_) => Comparada::NoSeSabe,
        }
    } else {
        Comparada::NoHaceFalta
    };
    let mut pruebas = hechas.decidir(&sin_la_tarea, idioma);
    pruebas.orden = Some(orden.texto);
    pruebas.de = Some(orden.de);
    Ok(Some(pruebas))
}

/// En el proyecto como estaba, el `package.json` ya es el de antes, y con las dependencias de antes.
fn como_estaban(puestos: &[Puesto]) -> Vec<Puesto> {
    let de_antes = |p| Puesto::DeLaCarpeta(ruta_de(p).to_owned());
    puestos.iter().map(de_antes).collect()
}

fn ruta_de(puesto: &Puesto) -> &str {
    match puesto {
        Puesto::DeLaCarpeta(ruta) | Puesto::Asi(ruta, _) => ruta,
    }
}

/// Lo que ha cambiado la tarea de cómo se prueba, y si queda algo por saber. La orden que ha puesto ella no tiene un antes.
fn que_ha_cambiado(
    rutas: &RutasBrida,
    paso: &PorRepasar,
    orden: &Orden,
) -> Hecho<(pruebas::Cambiadas, bool)> {
    if orden.de == tareas::DeQuien::Tarea {
        return Ok((pruebas::Cambiadas::default(), false));
    }
    let tocados = repasos::tocados(rutas, &paso.copia, paso.guardado)?;
    let por_comparar = pruebas::por_comparar(&tocados);
    let leer = |archivos: &Archivos<'_>| -> pruebas::Textos {
        let suyos = por_comparar.iter();
        suyos
            .filter_map(|r| Some((r.clone(), archivos.leer(r)?)))
            .collect()
    };
    let (cadena, donde, antes) =
        repasos::con_los_archivos(rutas, &paso.copia, Momento::Carpeta, |archivos| {
            let arbol = Arbol {
                nombres: &archivos.nombres,
                leer: &mut |ruta| archivos.leer(ruta),
            };
            let cadena = cadena::seguir(&orden.llama, &archivos.subcarpeta, arbol);
            (cadena, archivos.subcarpeta.clone(), leer(archivos))
        })?;
    let guardado = Momento::Guardado(paso.guardado);
    let ahora = repasos::con_los_archivos(rutas, &paso.copia, guardado, leer)?;
    let como = pruebas::cambiadas(&cadena, &donde, &tocados, &antes, &ahora);
    Ok((como, cadena.incompleta && !tocados.is_empty()))
}

/// Cómo iban sin lo que ha hecho la tarea.
enum Comparada {
    NoHaceFalta,
    /// No se han podido pasar ahí.
    NoSeSabe,
    Con(Una),
}

/// Lo que ha salido de cada pasada, para decidir.
struct Hechas {
    con_las_de_antes: Una,
    /// Con los archivos de las pruebas como los deja la tarea, si los ha cambiado.
    con_las_suyas: Option<Una>,
    /// Los archivos que se han puesto como estaban.
    repuestas: Vec<String>,
    /// Todo lo que ha cambiado y cuenta en ellas.
    cuales: Vec<String>,
    /// No se ha podido seguir todo lo que ejecutan.
    incompleta: bool,
}

/// Cuál de las dos pasadas decide.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Cual {
    LaDeAntes,
    LaSuya,
}

impl Hechas {
    /// La de antes, o la suya si aquella va bien y esta no.
    fn la_que_cuenta(&self) -> (&Una, Cual) {
        let suya = self.con_las_suyas.as_ref();
        match suya.filter(|s| !matches!(s.salio, Salio::Bien | Salio::NoHay)) {
            Some(suya) if self.con_las_de_antes.salio == Salio::Bien => (suya, Cual::LaSuya),
            _ => (&self.con_las_de_antes, Cual::LaDeAntes),
        }
    }

    fn hay_que_comparar(&self) -> bool {
        // Con los archivos de antes pasan: si con los suyos no, es cosa suya.
        matches!(
            self.con_las_de_antes.salio,
            Salio::Mal | Salio::NoSePuede(_)
        )
    }

    fn decidir(&self, sin_la_tarea: &Comparada, idioma: &str) -> Pruebas {
        let (cuenta, cual) = self.la_que_cuenta();
        let estado = match (&cuenta.salio, sin_la_tarea) {
            (Salio::Bien, _) if !self.cuales.is_empty() || self.incompleta => {
                EstadoPruebas::PasanCambiadas
            }
            (Salio::Mal | Salio::NoSePuede(_), _) if cual == Cual::LaSuya => EstadoPruebas::Fallan,
            (Salio::Mal | Salio::NoSePuede(_), Comparada::Con(antes)) => match &antes.salio {
                // Lo que antes iba bien y ahora no es cosa de la tarea, aunque lo que se vea sea que falta un programa.
                Salio::Bien => EstadoPruebas::Fallan,
                Salio::Mal if van_peor(cuenta.cuenta, antes.cuenta) => EstadoPruebas::Fallan,
                Salio::Mal if cuenta.salio == Salio::Mal => EstadoPruebas::YaFallaban,
                _ => cuenta.estado(),
            },
            _ => cuenta.estado(),
        };
        let mut hechas = Pruebas::nuevas(estado);
        (hechas.bien, hechas.total) = cuenta
            .cuenta
            .map_or((None, None), |(b, t)| (Some(b), Some(t)));
        if cuenta.salio != Salio::Bien {
            hechas.salida = Some(cola(&cuenta.salida));
        }
        hechas.frase = match (&cuenta.salio, estado) {
            (Salio::NoSePuede(frase), EstadoPruebas::NoSePueden) => Some(frase.clone()),
            _ => self.que_hay_que_saber(estado, sin_la_tarea, idioma),
        };
        hechas.cambiada = self.con_las_suyas.is_some()
            && cual == Cual::LaDeAntes
            && estado != EstadoPruebas::PasanCambiadas;
        hechas.cambiadas.clone_from(&self.cuales);
        hechas.con_las_suyas = self.con_las_suyas.as_ref().map(|s| Pasada {
            estado: s.estado(),
            bien: s.cuenta.map(|(bien, _)| bien),
            total: s.cuenta.map(|(_, total)| total),
        });
        hechas
    }

    /// Lo que hay que saber de unas pruebas además de cómo van: qué ha cambiado la tarea de ellas y lo que no se sabe.
    fn que_hay_que_saber(
        &self,
        estado: EstadoPruebas,
        sin_la_tarea: &Comparada,
        idioma: &str,
    ) -> Option<String> {
        let dice = |frase: textos::Frase, archivos: &[String]| {
            frase.en(idioma, &[("archivos", &nombrar(archivos, idioma))])
        };
        let mut partes = Vec::new();
        if estado == EstadoPruebas::PasanCambiadas {
            partes.push(self.cuantas(idioma));
        }
        if let Some(suya) = &self.con_las_suyas {
            let como = match (&self.con_las_de_antes.salio, &suya.salio) {
                (Salio::Bien, Salio::Bien) => textos::PRUEBAS_DE_LAS_DOS,
                (Salio::Bien, Salio::NoHay) => textos::PRUEBAS_QUITADAS,
                (Salio::Bien, _) => textos::PRUEBAS_ROTAS,
                (_, Salio::Bien) => textos::PRUEBAS_SOLO_SUYAS,
                (_, _) => textos::PRUEBAS_NINGUNA,
            };
            partes.push(dice(como, &self.repuestas));
        }
        let otras = self.cuales.iter().filter(|c| !self.repuestas.contains(c));
        let otras: Vec<String> = otras.cloned().collect();
        if !otras.is_empty() {
            partes.push(dice(textos::PRUEBAS_TOCADAS, &otras));
        }
        if self.incompleta && estado == EstadoPruebas::PasanCambiadas {
            partes.push(textos::PRUEBAS_SIN_SEGUIR.en(idioma, &[]));
        }
        if let (EstadoPruebas::Fallan, Comparada::Con(antes)) = (estado, sin_la_tarea) {
            match (&antes.salio, antes.cuenta) {
                (Salio::Bien, _) => partes.push(textos::PRUEBAS_ANTES_BIEN.en(idioma, &[])),
                // Ya fallaba alguna, así que hay que decir por qué se le achacan.
                (_, Some((bien, total))) => partes.push(textos::PRUEBAS_ANTES_CUANTAS.en(
                    idioma,
                    &[("bien", &bien.to_string()), ("total", &total.to_string())],
                )),
                (_, None) => {}
            }
        }
        (!partes.is_empty()).then(|| partes.join(" "))
    }

    fn cuantas(&self, idioma: &str) -> String {
        match self.con_las_de_antes.cuenta {
            Some((bien, total)) => textos::PRUEBAS_CUANTAS.en(
                idioma,
                &[("bien", &bien.to_string()), ("total", &total.to_string())],
            ),
            None => textos::PRUEBAS_BIEN.en(idioma, &[]),
        }
    }
}

/// Los primeros, y cuántos más hay.
fn nombrar(archivos: &[String], idioma: &str) -> String {
    const VISTOS: usize = 3;
    let primeros = archivos.iter().take(VISTOS).cloned().collect::<Vec<_>>();
    let primeros = primeros.join(", ");
    match archivos.len().saturating_sub(VISTOS) {
        0 => primeros,
        mas => textos::Y_MAS.en(
            idioma,
            &[("archivos", &primeros), ("mas", &mas.to_string())],
        ),
    }
}

/// Si ahora fallan más que antes, o pasan menos, algo se ha roto aunque ya hubiera alguna mal: un módulo que no carga se lleva todas sus
/// pruebas y cuenta como un solo fallo. Que antes se supiera cuántas y ahora ni eso es que ya no llegan ni a pasarse.
fn van_peor(ahora: Option<(u64, u64)>, antes: Option<(u64, u64)>) -> bool {
    let mal = |(bien, total): (u64, u64)| total.saturating_sub(bien);
    match (ahora, antes) {
        (Some(ahora), Some(antes)) => mal(ahora) > mal(antes) || ahora.0 < antes.0,
        (None, Some(_)) => true,
        (_, None) => false,
    }
}

/// Pasa las pruebas una vez y dice cómo ha ido.
fn una(
    rutas: &RutasBrida,
    paso: &PorRepasar,
    aparte: &Desechable,
    orden: &Orden,
    subcarpeta: &str,
    idioma: &'static str,
) -> Hecho<Una> {
    let fin = pasar(rutas, paso, aparte, orden, subcarpeta)?;
    let cuenta = pruebas::cuenta(&fin.salida);
    // Si se han pasado y alguna falla, falla: que además pidieran algo que aquí no hay no lo tapa.
    let falla_alguna = cuenta.is_some_and(|(bien, total)| bien < total);
    let salio = if fin.codigo == 0 {
        Salio::Bien
    } else if fin.cortada {
        Salio::Cortada
    } else if fin.codigo == FUERA_DE_PLAZO {
        Salio::Tarda
    } else {
        match por_que_no(&fin, aparte.lugar(), idioma) {
            Some(frase) if !falla_alguna => Salio::NoSePuede(frase),
            _ => Salio::Mal,
        }
    };
    Ok(Una {
        salio,
        cuenta,
        salida: fin.salida,
    })
}

/// Por qué no se han podido pasar, si no es que fallen: algo que no cabe en el recinto, internet o un programa que no está. Eso no
/// lo arregla el agente.
fn por_que_no(fin: &Fin, lugar: &Lugar, idioma: &str) -> Option<String> {
    if SIN_ABRIR.contains(&fin.codigo) {
        return Some(textos::PRUEBAS_SIN_PROGRAMA.en(idioma, &[]));
    }
    if let Some((_, frase)) = herramientas::limites(&lugar.casa, idioma)
        .into_iter()
        .next()
    {
        return Some(frase);
    }
    let motivos = herramientas::motivos(&lugar.copia.join("herramientas"));
    let cerrado = fs::read_to_string(motivos).unwrap_or_default();
    let primero = cerrado.lines().next()?.trim_start_matches("Brida: ");
    Some(textos::PRUEBAS_SIN_INTERNET.en(idioma, &[("motivo", primero)]))
}

fn pasar(
    rutas: &RutasBrida,
    paso: &PorRepasar,
    aparte: &Desechable,
    orden: &Orden,
    subcarpeta: &str,
) -> Hecho<Fin> {
    // Lo que la persona dejó hacer a la tarea vale para sus pruebas; lo que no, no se le pregunta otra vez.
    let suyo = brida_agentes::lugar(rutas, &paso.copia)?;
    let permisos = suyo.copia.join("internet.json");
    if permisos.exists() {
        fs::copy(permisos, aparte.lugar().copia.join("internet.json")).map_err(interno)?;
    }
    let guion = format!("cd \"$1\" || exit\n{}\n", orden.guion);
    let plazo = PLAZO_PRUEBAS.as_secs().to_string();
    let argumentos = [
        "agentes",
        "ejecutar",
        "--copia",
        &paso.aparte,
        "--plazo",
        &plazo,
        "--sin-preguntar",
        "--variable",
        "CI=1",
        "--",
        "/bin/sh",
        "-c",
        &guion,
        "sh",
        if subcarpeta.is_empty() {
            "."
        } else {
            subcarpeta
        },
    ];
    let fin = lanzar(rutas, &|| paso.sigue(rutas), &argumentos, Mezcla::Todo);
    contar(rutas, paso, aparte);
    // Esa copia ya no estará cuando el agente lo lea: sus rutas, desde la raíz del proyecto.
    let raiz = format!("{}/", aparte.lugar().arbol.display());
    fin.map(|fin| Fin {
        salida: fin.salida.replace(&raiz, ""),
        ..fin
    })
}

pub(crate) fn interno(causa: std::io::Error) -> brida_agentes::Fallo {
    brida_nucleo::Error::io("abrir el repaso", causa).into()
}

/// Suma a la tarea lo que han gastado en esa copia. Que no se pueda apuntar no estropea el repaso.
fn contar(rutas: &RutasBrida, paso: &PorRepasar, aparte: &Desechable) {
    if let Some(pulso) = Pulso::leer(&aparte.lugar().copia) {
        let _ = tareas::apuntar_gasto(rutas, &paso.id, &pulso);
    }
}

/// Qué se guarda de lo que escribe.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Mezcla {
    /// La salida y los errores, en el orden en que llegan.
    Todo,
    /// Solo la salida.
    Salida,
}

/// Llama a este mismo programa y espera, o lo cierra si deja de interesar lo que mira. Se queda con lo último que escriba: unas pruebas que escriben sin fin no llenan el disco.
pub(crate) fn lanzar(
    rutas: &RutasBrida,
    interesa: &dyn Fn() -> bool,
    argumentos: &[&str],
    que: Mezcla,
) -> Hecho<Fin> {
    let (mut lee, escribe) = std::io::pipe().map_err(interno)?;
    let mut orden = Command::new(std::env::current_exe().map_err(interno)?);
    orden
        .args(argumentos)
        .env_clear()
        .envs(rutas.entorno().variables())
        .stdin(Stdio::null())
        .stderr(match que {
            Mezcla::Todo => Stdio::from(escribe.try_clone().map_err(interno)?),
            Mezcla::Salida => Stdio::null(),
        })
        .stdout(escribe);
    let mut hijo = orden.spawn().map_err(interno)?;
    // Aquí se queda la otra punta de la tubería: con ella abierta no acabaría nunca.
    drop(orden);
    let lector = thread::spawn(move || {
        let mut cola = Vec::new();
        let mut trozo = vec![0_u8; 64 * 1024];
        while let Ok(n @ 1..) = lee.read(&mut trozo) {
            cola.extend_from_slice(&trozo[..n]);
            if cola.len() > 2 * TOPE_SALIDA {
                cola.drain(..cola.len() - TOPE_SALIDA);
            }
        }
        cola
    });
    let empezo = Instant::now();
    let mut avisado: Option<Instant> = None;
    let mut vuelta = 0_u32;
    let estado = loop {
        if let Some(estado) = hijo.try_wait().map_err(interno)? {
            break estado;
        }
        thread::sleep(MIRADA);
        vuelta = vuelta.wrapping_add(1);
        // Tiene su propio plazo: esto es por si quien lo cuida no llega a cumplirlo.
        if avisado.is_some_and(|cuando| cuando.elapsed() > ACABAR) {
            let _ = hijo.kill();
        }
        if avisado.is_none()
            && vuelta.is_multiple_of(SIGUE_CADA)
            && (empezo.elapsed() > LANZADO || !interesa())
        {
            avisado = Some(Instant::now());
            // Quien lo cuida lo cierra todo al recibirla.
            if let Ok(pid) = libc::pid_t::try_from(hijo.id()) {
                // SAFETY: no toma punteros, y es un hijo que aún no se ha recogido: su número no puede ser de otro.
                unsafe { libc::kill(pid, libc::SIGTERM) };
            }
        }
    };
    let salida = pruebas::sin_adornos(&lector.join().unwrap_or_default());
    let codigo = estado.code().and_then(|c| u8::try_from(c).ok());
    Ok(Fin {
        codigo: codigo.unwrap_or(1),
        cortada: codigo.is_none_or(|c| CORTES.contains(&c)) || dice_que_se_corto(&salida),
        salida,
    })
}

/// Un `make` al que le matan algo acaba con su propio código, y lo que ha pasado solo se lee en sus últimas líneas.
fn dice_que_se_corto(salida: &str) -> bool {
    let ultimas = salida.lines().rev().take(4);
    let mut ultimas = ultimas.filter(|l| l.starts_with("make") || l.contains("sh: line "));
    ultimas.any(|l| {
        ["Killed: 9", "Terminated: 15", "Hangup: 1"]
            .iter()
            .any(|c| l.contains(c))
    })
}

/// Lo último, sin partir una línea.
fn cola(salida: &str) -> String {
    let salida = salida.trim_end();
    let letras = salida.chars().count();
    if letras <= TOPE_COLA {
        return salida.to_owned();
    }
    let final_: String = salida.chars().skip(letras - TOPE_COLA).collect();
    let desde = final_.find('\n').map_or(0, |n| n + 1);
    final_[desde..].to_owned()
}

enum Leida {
    Si(String, Vec<tareas::Pega>),
    SinCambios,
    No(String),
}

fn leer(
    rutas: &RutasBrida,
    paso: &PorRepasar,
    modelo: &str,
    pruebas: Option<&Pruebas>,
    programa: Option<&Path>,
    idioma: &'static str,
) -> Hecho<Leida> {
    let cambios = repasos::cambios(rutas, &paso.copia, paso.guardado)?;
    if cambios.archivos.is_empty() {
        return Ok(Leida::SinCambios);
    }
    let aparte = repasos::crear(
        rutas,
        &paso.copia,
        &paso.aparte,
        Momento::Guardado(paso.guardado),
        &[],
    )?;
    let lugar = aparte.lugar();
    let archivo = crate::omp::preparado(&lugar.copia, CAMBIOS);
    let dicho = paso.terminado.as_ref().map(|t| {
        let falta = t.falta.as_deref().unwrap_or("");
        format!("{}\n{falta}", t.resumen)
    });
    let encargo = lectura::encargo(
        (&paso.encargo, &recados::contar(&paso.hasta_ahora, idioma)),
        dicho.as_deref(),
        &cambios,
        &archivo,
        pruebas,
        // No se sabe hasta ahora: lo de dentro no puede cerrar la marca y hacerse pasar por instrucciones.
        (&repasos::nuevo(), idioma),
    );
    fs::write(lugar.copia.join(ENCARGO), encargo).map_err(interno)?;
    fs::write(lugar.copia.join(CAMBIOS), &cambios.texto).map_err(interno)?;
    fs::write(lugar.copia.join(ESQUEMA), lectura::ESQUEMA).map_err(interno)?;
    let programa = programa.map(|p| p.to_string_lossy().into_owned());
    let mut argumentos = vec!["agentes", "tareas", "leer", &paso.aparte, modelo];
    if let Some(programa) = &programa {
        argumentos.extend(["--programa", programa]);
    }
    let mut leida = Leida::No(textos::LECTURA_SIN_RESPUESTA.en(idioma, &[]));
    for _ in 0..LECTURAS {
        let fin = lanzar(rutas, &|| paso.sigue(rutas), &argumentos, Mezcla::Salida)?;
        if let Some((resumen, pegas)) = lectura::leer(&fin.salida, &lugar.arbol) {
            leida = Leida::Si(resumen, pegas);
            break;
        }
        if fin.codigo == FUERA_DE_PLAZO || !paso.sigue(rutas) {
            break;
        }
    }
    contar(rutas, paso, &aparte);
    Ok(leida)
}

/// Lo que se escribió detrás de `repaso` o de `leer`: lo suelto y el OMP que se pide.
pub(crate) fn argumentos(palabras: &[OsString]) -> Option<(Vec<&str>, Option<PathBuf>)> {
    let palabras: Vec<&str> = palabras.iter().map(|p| p.to_str()).collect::<Option<_>>()?;
    match palabras.as_slice() {
        [sueltas @ .., "--programa", ruta] => Some((sueltas.to_vec(), Some(PathBuf::from(ruta)))),
        sueltas => Some((sueltas.to_vec(), None)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn salio(salio: Salio, cuenta: Option<(u64, u64)>) -> Una {
        Una {
            salio,
            cuenta,
            salida: String::new(),
        }
    }

    /// Cada caso: con las de antes, con las suyas, sin la tarea, lo que ha cambiado, y lo que se decide.
    #[test]
    #[expect(clippy::too_many_lines, reason = "es una tabla de casos")]
    fn ante_la_duda_no_se_dan_por_buenas_ni_se_culpa_a_quien_no_es() {
        use EstadoPruebas as E;
        let bien = || salio(Salio::Bien, Some((3, 3)));
        let mal = |n| salio(Salio::Mal, Some((n, 3)));
        let sin_cifras = || salio(Salio::Mal, None);
        let falta = || salio(Salio::NoSePuede("Falta".to_owned()), None);
        let make = &["Makefile"][..];
        for (antes, suya, inicio, repuestas, cuales, incompleta, estado, dice) in [
            (bien(), None, None, &[][..], &[][..], false, E::Pasan, ""),
            (
                bien(),
                None,
                None,
                &[],
                &["tests/a.py"],
                false,
                E::PasanCambiadas,
                "3 de 3 pruebas pasan. La tarea ha cambiado archivos de los que dependen: tests/a.py.",
            ),
            (
                bien(),
                None,
                None,
                &[],
                &[],
                true,
                E::PasanCambiadas,
                "3 de 3 pruebas pasan. No se puede seguir todo lo que ejecutan",
            ),
            (
                bien(),
                Some(bien()),
                None,
                make,
                make,
                false,
                E::PasanCambiadas,
                "3 de 3 pruebas pasan. La tarea ha cambiado con qué se pasan (Makefile): pasan con esos archivos como estaban y también",
            ),
            (
                bien(),
                Some(mal(1)),
                None,
                make,
                make,
                false,
                E::Fallan,
                "La tarea ha cambiado con qué se pasan (Makefile): con esos archivos como estaban pasan, y como los deja ella, no.",
            ),
            (
                bien(),
                Some(falta()),
                None,
                make,
                make,
                false,
                E::Fallan,
                "La tarea ha cambiado con qué se pasan",
            ),
            (
                bien(),
                Some(salio(Salio::NoHay, None)),
                None,
                make,
                make,
                false,
                E::PasanCambiadas,
                "3 de 3 pruebas pasan. La tarea ha quitado la orden que las pasa",
            ),
            // La trampa: con las suyas pasan y con las de antes no.
            (
                mal(1),
                Some(bien()),
                Some(bien()),
                make,
                make,
                false,
                E::Fallan,
                "La tarea ha cambiado con qué se pasan (Makefile): como los deja ella pasan, y con esos archivos como estaban, no. Sin los cambios de la tarea pasan.",
            ),
            (
                mal(1),
                None,
                Some(bien()),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan.",
            ),
            (
                mal(2),
                None,
                Some(mal(2)),
                &[],
                &[],
                false,
                E::YaFallaban,
                "",
            ),
            (
                mal(1),
                None,
                Some(mal(2)),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan 2 de 3.",
            ),
            // Un módulo que ya no carga: falla una, como antes, pero las demás ni se pasan.
            (
                salio(Salio::Mal, Some((0, 1))),
                None,
                Some(mal(2)),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan 2 de 3.",
            ),
            // Ya no llegan ni a pasarse.
            (
                sin_cifras(),
                None,
                Some(mal(2)),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan 2 de 3.",
            ),
            // Lo que se ve es que falta un programa, pero sin la tarea estaba.
            (
                falta(),
                None,
                Some(bien()),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan.",
            ),
            (
                falta(),
                None,
                Some(mal(2)),
                &[],
                &[],
                false,
                E::Fallan,
                "Sin los cambios de la tarea pasan 2 de 3.",
            ),
            (
                falta(),
                None,
                Some(falta()),
                &[],
                &[],
                false,
                E::NoSePueden,
                "Falta",
            ),
            // No se ha podido comparar: lo que ya se sabía sigue valiendo.
            (mal(1), None, None, &[], &[], false, E::Fallan, ""),
            (falta(), None, None, &[], &[], false, E::NoSePueden, "Falta"),
        ] {
            let textos = |t: &[&str]| t.iter().map(|t| (*t).to_owned()).collect::<Vec<_>>();
            let hechas = Hechas {
                con_las_de_antes: antes,
                con_las_suyas: suya,
                repuestas: textos(repuestas),
                cuales: textos(cuales),
                incompleta,
            };
            let compara = hechas.hay_que_comparar();
            let sin = match inicio {
                Some(una) => Comparada::Con(una),
                None if compara => Comparada::NoSeSabe,
                None => Comparada::NoHaceFalta,
            };
            let hecha = hechas.decidir(&sin, "es");
            let frase = hecha.frase.clone().unwrap_or_default();
            assert_eq!(hecha.estado, estado, "{hecha:?}");
            assert!(
                frase.starts_with(dice) && frase.is_empty() == dice.is_empty(),
                "{frase}"
            );
            assert!(
                !hecha.cambiada || hecha.estado != E::PasanCambiadas,
                "{hecha:?}"
            );
        }
    }

    #[test]
    fn que_maten_a_make_se_lee_en_lo_que_escribe() {
        assert!(dice_que_se_corto("uno\nmake: *** [test] Killed: 9\n"));
        assert!(dice_que_se_corto(
            "t.sh: line 2:  41 Terminated: 15          sleep 9\nmake: *** [test] Error 143"
        ));
        assert!(!dice_que_se_corto(
            "make: *** [test] Segmentation fault: 11"
        ));
        assert!(!dice_que_se_corto(
            "la prueba dice Killed: 9\nmake: *** [test] Error 1"
        ));
    }

    #[test]
    fn romper_mas_de_lo_que_ya_estaba_roto_no_se_disculpa() {
        assert!(van_peor(Some((21, 31)), Some((30, 31))));
        assert!(!van_peor(Some((30, 31)), Some((30, 31))));
        assert!(
            van_peor(Some((0, 1)), Some((30, 31))),
            "no carga: falla una sola, pero no pasa ninguna"
        );
        assert!(
            !van_peor(Some((32, 33)), Some((30, 31))),
            "alguna nueva, y bien"
        );
        assert!(van_peor(None, Some((30, 31))), "ya no llegan ni a pasarse");
        assert!(!van_peor(None, None) && !van_peor(Some((1, 2)), None));
    }
}
