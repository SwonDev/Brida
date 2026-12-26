//! `brida agentes copia …` y `brida agentes ver …`: lee la línea de órdenes y contesta en JSON.

use std::ffi::OsString;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use brida_nucleo::RutasBrida;
use serde_json::{Map, Value, json};

use crate::copia::{Perdida, Taller};
use crate::fallo::{Fallo, Hecho};
use crate::llevar::Modo;
use crate::registro::Motivo;
use crate::ver::{self, Cuanto, Punto, Que};

/// La versión de lo que se contesta.
const VERSION_CONTRATO: u32 = 1;
/// Los días que se conservan los guardados de una copia descartada.
const DIAS: u32 = 30;
/// Lo largo que puede ser un título.
const TOPE_TITULO: usize = 200;

const USO: &str = "\
brida agentes copia puede --carpeta <ruta>
brida agentes copia crear --carpeta <ruta> [--titulo <texto>] [--copiar <ignorado>]…
brida agentes copia listar [--carpeta <ruta>]
brida agentes copia ficha <id>
brida agentes copia sucesos
brida agentes copia ver <id> [--desde base|<guardado>] [--lineas | --archivo <ruta> [--todo | --entero]]
brida agentes copia guardar <id> [--titulo <texto>]
brida agentes copia volver <id> <guardado>
brida agentes copia llevar <id> [--probar | --esperada <foto>]
brida agentes copia deshacer <id>
brida agentes copia actualizar <id>
brida agentes copia comprobar --carpeta <ruta>
brida agentes copia descartar <id> [--confirmado]
brida agentes copia recuperar <id>
brida agentes copia borrar <id> --confirmado
brida agentes copia limpiar [--dias <n>]
brida agentes ver --carpeta <ruta> [--lineas | --archivo <ruta> [--todo | --entero]]";

/// Ejecuta la orden y escribe la respuesta. Devuelve el código de salida: 0 bien, 1 no se pudo y 2 mal escrita.
pub fn ejecutar(argumentos: &[OsString]) -> u8 {
    contestar(|rutas| atender(rutas, argumentos))
}

/// Hace algo con las rutas de Brida y escribe la respuesta con el sobre común.
pub(crate) fn contestar(hacer: impl FnOnce(RutasBrida) -> Hecho<Value>) -> u8 {
    let rutas = RutasBrida::del_entorno();
    let idioma = rutas
        .as_ref()
        .map_or("es", |r| brida_nucleo::idioma::resolver(r.entorno()));
    let hecho = rutas.map_err(Fallo::from).and_then(hacer);
    let (respuesta, codigo) = match hecho {
        Ok(datos) => (sobre("ok", Value::Null, datos), 0),
        Err(fallo) => {
            let codigo = if fallo.codigo() == "uso" { 2 } else { 1 };
            let error = json!({
                "codigo": fallo.codigo(),
                "mensaje": crate::textos::frase(&fallo, idioma),
                "datos": fallo.datos(),
            });
            (sobre("error", error, json!({})), codigo)
        }
    };
    let escrito = writeln!(std::io::stdout().lock(), "{respuesta}");
    // Quien preguntó ya no escucha: lo que se pidió está hecho.
    if escrito.is_err() { 1 } else { codigo }
}

fn sobre(estado: &str, error: Value, datos: Value) -> Value {
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    respuesta.insert("estado".to_owned(), json!(estado));
    respuesta.insert("error".to_owned(), error);
    if let Value::Object(datos) = datos {
        // El estado de una copia no puede tapar el de la respuesta: va dentro de `copia`.
        respuesta.extend(datos.into_iter().filter(|(clave, _)| clave != "estado"));
    }
    Value::Object(respuesta)
}

/// Lo que se escribió detrás de la orden.
#[derive(Debug, Default)]
struct Opciones {
    sueltos: Vec<String>,
    carpeta: Option<PathBuf>,
    titulo: Option<String>,
    copiar: Vec<String>,
    desde: Option<String>,
    esperada: Option<String>,
    archivo: Option<String>,
    dias: Option<u32>,
    marcas: Vec<String>,
}

fn uso() -> Fallo {
    Fallo::nuevo("uso").con("uso", USO)
}

impl Opciones {
    /// Lee las que valen para esta orden: `con_valor` llevan algo detrás y `marcas`, no.
    fn leer(argumentos: &[String], con_valor: &[&str], marcas: &[&str]) -> Hecho<Self> {
        let mut opciones = Self::default();
        let mut quedan = argumentos.iter();
        while let Some(argumento) = quedan.next() {
            if !argumento.starts_with("--") {
                opciones.sueltos.push(argumento.clone());
                continue;
            }
            // Todo contesta siempre en JSON: se admite pedirlo.
            if argumento == "--json" {
                continue;
            }
            if marcas.contains(&argumento.as_str()) {
                opciones.marcas.push(argumento.clone());
                continue;
            }
            if !con_valor.contains(&argumento.as_str()) {
                return Err(uso());
            }
            let valor = quedan.next().ok_or_else(uso)?.clone();
            match argumento.as_str() {
                "--carpeta" => opciones.carpeta = Some(PathBuf::from(valor)),
                "--titulo" => opciones.titulo = Some(una_linea(&valor)),
                "--copiar" => opciones.copiar.push(valor),
                "--desde" => opciones.desde = Some(valor),
                "--esperada" => opciones.esperada = Some(valor),
                "--archivo" => opciones.archivo = Some(valor),
                "--dias" => opciones.dias = Some(valor.parse().map_err(|_| uso())?),
                _ => return Err(uso()),
            }
        }
        Ok(opciones)
    }

    fn marca(&self, marca: &str) -> bool {
        self.marcas.iter().any(|m| m == marca)
    }

    fn carpeta(&self) -> Hecho<&Path> {
        self.carpeta.as_deref().ok_or_else(uso)
    }

    /// El identificador, que es lo único suelto.
    fn id(&self) -> Hecho<&str> {
        match self.sueltos.as_slice() {
            [id] => Ok(id),
            _ => Err(uso()),
        }
    }

    /// Qué se quiere ver: la lista, la lista con sus líneas o un archivo.
    fn que(&self) -> Hecho<Que<'_>> {
        let marcas = ["--lineas", "--todo", "--entero"].map(|m| self.marca(m));
        match (self.archivo.as_deref(), marcas) {
            (None, [false, false, false]) => Ok(Que::Archivos),
            (None, [true, false, false]) => Ok(Que::ConLineas),
            (Some(ruta), [false, false, false]) => Ok(Que::Uno(ruta, Cuanto::LoPrimero)),
            (Some(ruta), [false, true, false]) => Ok(Que::Uno(ruta, Cuanto::Todo)),
            (Some(ruta), [false, false, true]) => Ok(Que::Uno(ruta, Cuanto::Entero)),
            _ => Err(uso()),
        }
    }
}

/// Un título en una línea, sin caracteres que no se ven y no más largo de la cuenta.
pub(crate) fn una_linea(texto: &str) -> String {
    let limpio: String = texto
        .chars()
        .map(|c| if c.is_whitespace() { ' ' } else { c })
        .filter(|c| !c.is_control())
        .take(TOPE_TITULO)
        .collect();
    limpio.trim().to_owned()
}

fn atender(rutas: RutasBrida, argumentos: &[OsString]) -> Hecho<Value> {
    let argumentos: Vec<String> = argumentos
        .iter()
        .map(|a| a.clone().into_string().map_err(|_| uso()))
        .collect::<Hecho<_>>()?;
    let (grupo, resto) = argumentos.split_first().ok_or_else(uso)?;
    match grupo.as_str() {
        "ver" => {
            let o = Opciones::leer(
                resto,
                &["--carpeta", "--archivo"],
                &["--lineas", "--todo", "--entero"],
            )?;
            if !o.sueltos.is_empty() {
                return Err(uso());
            }
            let (carpeta, que) = (o.carpeta()?, o.que()?);
            Taller::nuevo(rutas)?.ver_carpeta(carpeta, que)
        }
        "copia" => {
            let (orden, resto) = resto.split_first().ok_or_else(uso)?;
            copia(rutas, orden, resto)
        }
        _ => Err(uso()),
    }
}

fn copia(rutas: RutasBrida, orden: &str, resto: &[String]) -> Hecho<Value> {
    let (con_valor, marcas): (&[&str], &[&str]) = match orden {
        "crear" => (&["--carpeta", "--titulo", "--copiar"], &[]),
        "puede" | "listar" | "comprobar" => (&["--carpeta"], &[]),
        "ver" => (
            &["--desde", "--archivo"],
            &["--lineas", "--todo", "--entero"],
        ),
        "guardar" => (&["--titulo"], &[]),
        "llevar" => (&["--esperada"], &["--probar"]),
        "descartar" | "borrar" => (&[], &["--confirmado"]),
        "limpiar" => (&["--dias"], &[]),
        "volver" | "deshacer" | "actualizar" | "recuperar" | "ficha" | "sucesos" => (&[], &[]),
        _ => return Err(uso()),
    };
    let o = Opciones::leer(resto, con_valor, marcas)?;
    let sin_sueltos = matches!(
        orden,
        "crear" | "puede" | "listar" | "comprobar" | "limpiar" | "sucesos"
    );
    if sin_sueltos && !o.sueltos.is_empty() {
        return Err(uso());
    }
    if orden == "borrar" && !o.marca("--confirmado") {
        return Err(uso());
    }
    // Todo lo que está mal escrito se dice antes de buscar git o abrir nada.
    let guardado = match (orden, o.sueltos.as_slice()) {
        ("volver", [_, n]) => Some(n.parse::<u32>().map_err(|_| uso())?),
        ("volver", _) => return Err(uso()),
        _ => None,
    };
    let id = match (orden, sin_sueltos) {
        ("volver", _) => o.sueltos.first().ok_or_else(uso)?.as_str(),
        (_, true) => "",
        _ => o.id()?,
    };
    let que = o.que()?;
    let taller = Taller::nuevo(rutas)?;
    match orden {
        "puede" => {
            let carpeta = taller.carpeta(o.carpeta()?)?;
            Ok(json!({
                "carpeta": carpeta.raiz.to_string_lossy(),
                "subcarpeta": carpeta.subcarpeta,
                "con_git": carpeta.repo.is_some(),
            }))
        }
        "crear" => {
            let copia = taller.crear(
                o.carpeta()?,
                o.titulo.as_deref().unwrap_or_default(),
                &o.copiar,
            )?;
            Ok(json!({ "copia": copia }))
        }
        "listar" => taller.listar(o.carpeta.as_deref()),
        "comprobar" => taller.comprobar(o.carpeta()?),
        "sucesos" => Ok(taller.sucesos()),
        "limpiar" => {
            ver::recoger(&taller)?;
            taller.limpiar(o.dias.unwrap_or(DIAS))
        }
        _ => {
            // Probar solo mira: acabar lo que se cortó escribiría en la carpeta de la persona sin que lo haya pedido.
            let solo_mira = matches!(orden, "ver" | "guardar" | "ficha") || o.marca("--probar");
            let mut abierta = if solo_mira {
                taller.abrir_sin_acabar(id)?
            } else {
                taller.abrir(id)?
            };
            match orden {
                "ficha" => Ok(json!({ "copia": abierta.json() })),
                "ver" => {
                    let punto = match o.desde.as_deref() {
                        None | Some("base") => Punto::Base,
                        Some(n) => Punto::Guardado(n.parse().map_err(|_| uso())?),
                    };
                    abierta.ver(punto, que)
                }
                "guardar" => {
                    let nuevo = abierta.guardar(Motivo::Pedido, o.titulo.as_deref())?;
                    Ok(json!({ "nuevo": nuevo, "copia": abierta.json() }))
                }
                "volver" => {
                    abierta.volver(guardado.ok_or_else(uso)?)?;
                    Ok(json!({ "copia": abierta.json() }))
                }
                "llevar" if o.marca("--probar") => abierta.llevar(Modo::Probar, None),
                "llevar" => abierta.llevar(Modo::Hacer, o.esperada.as_deref()),
                "deshacer" => abierta.deshacer(),
                "actualizar" => abierta.actualizar(),
                "descartar" => abierta.descartar(if o.marca("--confirmado") {
                    Perdida::Aceptada
                } else {
                    Perdida::Preguntar
                }),
                "recuperar" => Ok(json!({ "copia": abierta.recuperar()? })),
                "borrar" => abierta.borrar(),
                _ => Err(uso()),
            }
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::una_linea;

    #[test]
    fn un_titulo_cabe_en_una_linea() {
        assert_eq!(
            una_linea("  Arregla\nel\u{7} carrito "),
            "Arregla el carrito"
        );
        assert_eq!(una_linea(&"a".repeat(500)).len(), 200);
    }
}
