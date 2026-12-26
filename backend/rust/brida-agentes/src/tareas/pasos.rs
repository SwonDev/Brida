//! Los pasos que cuenta el programa de una tarea: qué lee, qué cambia, qué ejecuta y qué pregunta.
//!
//! Salen de la conversación que OMP guarda en la casa de la tarea, no de su pantalla. De cada herramienta que pide se queda
//! un resumen de una línea, sin lo que contesta ni lo que dicen los archivos. Si no hay conversación guardada, se dice: no
//! se inventa nada. Como se pregunta cada pocos segundos, lo leído se apunta y no se repite hasta que cambia.

use std::collections::BTreeSet;
use std::fs::File;
use std::io::{Read as _, Seek as _, SeekFrom};
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use brida_nucleo::util;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::ordenes::sin_claves;
use crate::almacen::Lugar;

/// Lo primero que se lee del final: los pasos de ahora están ahí. Si no bastan, se lee más hasta el tope.
const LECTURA: u64 = 256 * 1024;
const TOPE_LECTURA: u64 = 16 * 1024 * 1024;
/// Los pasos que se enseñan.
const TOPE_PASOS: usize = 24;
/// Lo largo que puede ser el detalle de un paso.
const TOPE_DETALLE: usize = 140;
/// Lo más que se mira en cada carpeta de sesiones.
const TOPE_ENTRADAS: usize = 10_000;
/// Cambia con la forma de contarlos: lo que apuntó otra versión de Brida no vale.
const FORMA: u32 = 1;

/// Con qué se dan los pasos que no lee, cambia, ejecuta ni pregunta nada: apuntes suyos, esperas y avisos a Brida.
const SIN_CONTAR: [&str; 12] = [
    "todo",
    "wait",
    "yield",
    "think",
    "checkpoint",
    "rewind",
    "context_notes",
    "new_context",
    "retain",
    "reflect",
    "recall",
    "learn",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Clase {
    Lee,
    Cambia,
    Ejecuta,
    Pregunta,
    /// Otra herramienta: el detalle es su nombre.
    Usa,
}

/// Un paso que el programa ha contado.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Paso {
    pub(crate) clase: Clase,
    pub(crate) detalle: String,
    /// Le contestaron que no había salido bien.
    pub(crate) mal: bool,
}

/// Lo que se sabe de los pasos de una tarea.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Pasos {
    /// Su programa guarda la conversación donde se puede leer. Si no, no hay nada que contar.
    pub(crate) cuenta: bool,
    pub(crate) lista: Vec<Paso>,
    /// Hubo más antes de los que se enseñan.
    pub(crate) hay_mas: bool,
}

/// Lo que se apunta junto a la copia, fuera del alcance del agente.
#[derive(Debug, Serialize, Deserialize)]
struct Apuntado {
    forma: u32,
    /// De qué archivo, con qué tamaño y de cuándo.
    de: String,
    pasos: Pasos,
}

/// Los pasos de la tarea `id`, que trabaja en esa copia.
pub(crate) fn leer(lugar: &Lugar, id: &str) -> Pasos {
    let Some((archivo, de)) = conversacion(&lugar.casa, id) else {
        return Pasos::default();
    };
    let apuntado = lugar.copia.join("pasos.json");
    if let Some(suyo) = util::leer_json(&apuntado)
        .and_then(|datos| serde_json::from_value::<Apuntado>(datos).ok())
        .filter(|a| a.forma == FORMA && a.de == de)
    {
        return suyo.pasos;
    }
    let Some(pasos) = contar(archivo, &lugar.arbol) else {
        return Pasos::default();
    };
    // Si no se puede apuntar, se vuelve a leer la próxima vez.
    let _ = util::guardar_json(
        &apuntado,
        &json!({ "forma": FORMA, "de": de, "pasos": pasos }),
        None,
    );
    pasos
}

/// La conversación más nueva de la tarea, ya abierta, y cómo reconocerla: `sessions/<carpeta>/<hora>_<tarea>.jsonl`. La casa es
/// del agente, así que no se sigue ningún enlace.
fn conversacion(casa: &Path, id: &str) -> Option<(File, String)> {
    let sesiones = casa.join(".omp/agent/sessions");
    if !std::fs::symlink_metadata(&sesiones).is_ok_and(|m| m.is_dir()) {
        return None;
    }
    let fin = format!("_{id}.jsonl");
    let mut mejor: Option<(SystemTime, PathBuf)> = None;
    for carpeta in std::fs::read_dir(&sesiones)
        .ok()?
        .take(TOPE_ENTRADAS)
        .flatten()
        .filter(|c| c.file_type().is_ok_and(|t| t.is_dir()))
    {
        let hijos = std::fs::read_dir(carpeta.path())
            .into_iter()
            .flatten()
            .take(TOPE_ENTRADAS)
            .flatten();
        for hijo in hijos {
            if !hijo.file_name().to_string_lossy().ends_with(&fin) {
                continue;
            }
            let Some(cuando) = hijo
                .metadata()
                .ok()
                .filter(|m| m.is_file() && m.len() > 0)
                .and_then(|m| m.modified().ok())
            else {
                continue;
            };
            if mejor.as_ref().is_none_or(|(antes, _)| cuando > *antes) {
                mejor = Some((cuando, hijo.path()));
            }
        }
    }
    let (_, ruta) = mejor?;
    // Entre medias ha podido cambiarla por otra cosa: ni un enlace ni una tubería, que dejaría esperando.
    let archivo = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(&ruta)
        .ok()?;
    let datos = archivo.metadata().ok().filter(std::fs::Metadata::is_file)?;
    let de = format!(
        "{}|{}|{}.{}",
        datos.ino(),
        datos.len(),
        datos.mtime(),
        datos.mtime_nsec()
    );
    Some((archivo, de))
}

/// Lee desde el final hasta tener los que se enseñan o llegar al principio.
fn contar(mut archivo: File, arbol: &Path) -> Option<Pasos> {
    let largo = archivo.metadata().ok()?.len();
    let mut cuanto = LECTURA;
    loop {
        let desde = largo.saturating_sub(cuanto);
        archivo.seek(SeekFrom::Start(desde)).ok()?;
        let mut bytes = Vec::new();
        archivo
            .by_ref()
            .take(largo - desde)
            .read_to_end(&mut bytes)
            .ok()?;
        // La primera línea está cortada por arriba.
        let enteras = if desde == 0 {
            &bytes[..]
        } else {
            let salto = bytes.iter().position(|b| *b == b'\n');
            salto.map_or(&[][..], |n| &bytes[n + 1..])
        };
        let mut lista = de_lineas(enteras, arbol);
        if lista.len() >= TOPE_PASOS || desde == 0 || cuanto >= TOPE_LECTURA {
            let sobran = lista.len().saturating_sub(TOPE_PASOS);
            lista.drain(..sobran);
            return Some(Pasos {
                cuenta: true,
                hay_mas: sobran > 0 || desde > 0,
                lista,
            });
        }
        cuanto *= 4;
    }
}

fn de_lineas(bytes: &[u8], arbol: &Path) -> Vec<Paso> {
    let (mut pasos, mut fallidas) = (Vec::<(String, Paso)>::new(), BTreeSet::new());
    for linea in bytes.split(|b| *b == b'\n') {
        // La última puede estar a medio escribir.
        let Ok(dato) = serde_json::from_slice::<Value>(linea) else {
            continue;
        };
        let mensaje = &dato["message"];
        match mensaje["role"].as_str() {
            Some("assistant") => {
                for bloque in mensaje["content"].as_array().into_iter().flatten() {
                    if bloque["type"] == "toolCall" {
                        let llamada = bloque["id"].as_str().unwrap_or("");
                        let suyos = de_llamada(bloque, arbol);
                        pasos.extend(suyos.into_iter().map(|p| (llamada.to_owned(), p)));
                    }
                }
            }
            Some("toolResult") if mensaje["isError"] == true => {
                fallidas.extend(mensaje["toolCallId"].as_str().map(str::to_owned));
            }
            _ => {}
        }
    }
    let mut lista: Vec<Paso> = pasos
        .into_iter()
        .map(|(llamada, paso)| Paso {
            mal: fallidas.contains(&llamada),
            ..paso
        })
        .collect();
    // Leer un archivo por partes es un solo paso.
    lista.dedup();
    lista
}

/// Lo que hace una herramienta. Una edición puede tocar varios archivos: cada uno es un paso.
fn de_llamada(bloque: &Value, arbol: &Path) -> Vec<Paso> {
    let Some(nombre) = bloque["name"].as_str() else {
        return Vec::new();
    };
    let texto = |clave: &str| bloque["arguments"][clave].as_str().unwrap_or("");
    let (clase, detalles) = match nombre {
        "read" | "video_read" => (Clase::Lee, vec![sin_lineas(&ruta(texto("path"), arbol))]),
        "grep" | "glob" | "find" | "ast_grep" => {
            let busca = una_linea(texto("pattern"));
            let donde = Some(ruta(texto("path"), arbol)).filter(|d| !d.is_empty() && d != ".");
            let partes: Vec<String> = [Some(busca).filter(|b| !b.is_empty()), donde]
                .into_iter()
                .flatten()
                .collect();
            (Clase::Lee, vec![partes.join(" · ")])
        }
        "write" | "ast_edit" => (Clase::Cambia, vec![ruta(texto("path"), arbol)]),
        "edit" => {
            let mut suyos: Vec<String> = texto("input")
                .lines()
                .filter_map(|l| l.trim_start().strip_prefix("@@:open "))
                .map(|r| ruta(r, arbol))
                .collect();
            suyos.dedup();
            if suyos.is_empty() {
                suyos.push(ruta(texto("path"), arbol));
            }
            (Clase::Cambia, suyos)
        }
        "bash" => (Clase::Ejecuta, vec![orden(texto("command"), arbol)]),
        "eval" => (Clase::Ejecuta, vec![orden(texto("code"), arbol)]),
        _ if nombre.ends_with("brida_preguntar") => {
            (Clase::Pregunta, vec![una_linea(texto("pregunta"))])
        }
        _ if nombre.ends_with("brida_terminado") || SIN_CONTAR.contains(&nombre) => {
            return Vec::new();
        }
        _ => (Clase::Usa, vec![una_linea(nombre)]),
    };
    detalles
        .into_iter()
        .map(|detalle| Paso {
            clase,
            detalle: recortado(&sin_claves(&detalle)),
            mal: false,
        })
        .collect()
}

/// Una ruta como se ve desde la copia.
fn ruta(texto: &str, arbol: &Path) -> String {
    let texto = una_linea(texto);
    let raiz = arbol.to_string_lossy();
    match texto.strip_prefix(raiz.as_ref()) {
        Some("" | "/") => ".".to_owned(),
        Some(dentro) if dentro.starts_with('/') => dentro[1..].to_owned(),
        _ => texto.strip_prefix("./").unwrap_or(&texto).to_owned(),
    }
}

/// `src/a.ts:10-40` es una parte de `src/a.ts`.
fn sin_lineas(ruta: &str) -> String {
    ruta.rsplit_once(':')
        .filter(|(antes, partes)| {
            !antes.is_empty()
                && partes.starts_with(|c: char| c.is_ascii_digit())
                && partes
                    .chars()
                    .all(|c| c.is_ascii_digit() || matches!(c, '-' | '+' | ','))
        })
        .map_or_else(|| ruta.to_owned(), |(antes, _)| antes.to_owned())
}

/// Una orden en una línea, desde la copia.
fn orden(comando: &str, arbol: &Path) -> String {
    let raiz = arbol.to_string_lossy();
    let comando = una_linea(comando).replace(&format!("{raiz}/"), "");
    let comando = comando.replace(raiz.as_ref(), ".");
    comando
        .strip_prefix("cd . && ")
        .unwrap_or(&comando)
        .to_owned()
}

/// Un texto en una línea y sin caracteres de control.
fn una_linea(texto: &str) -> String {
    texto
        .split(|c: char| c.is_control() || c.is_whitespace())
        .filter(|t| !t.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

fn recortado(texto: &str) -> String {
    match texto.char_indices().nth(TOPE_DETALLE) {
        Some((fin, _)) => format!("{}…", &texto[..fin]),
        None => texto.to_owned(),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::almacen::nuevo_id;

    const ID: &str = "11111111-2222-4333-8444-555555555555";

    /// Una copia de usar y tirar con la conversación que se le ponga.
    struct Sitio {
        lugar: Lugar,
    }

    impl Drop for Sitio {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.lugar.proyecto);
        }
    }

    impl Sitio {
        fn nuevo() -> Self {
            let raiz = std::env::temp_dir().join(format!("brida-pasos-{}", nuevo_id()));
            let lugar = Lugar::en(&raiz, "copia");
            std::fs::create_dir_all(lugar.casa.join(".omp/agent/sessions/-copia-"))
                .expect("sesiones");
            Self { lugar }
        }

        fn archivo(&self) -> PathBuf {
            self.lugar
                .casa
                .join(format!(".omp/agent/sessions/-copia-/2026_{ID}.jsonl"))
        }

        fn dice(&self, lineas: &[Value]) -> Pasos {
            let mut texto = lineas.iter().map(Value::to_string).collect::<Vec<_>>();
            texto.push(String::new());
            std::fs::write(self.archivo(), texto.join("\n")).expect("conversación");
            leer(&self.lugar, ID)
        }
    }

    fn pide(id: &str, nombre: &str, argumentos: &Value) -> Value {
        json!({ "type": "message", "message": { "role": "assistant",
            "content": [{ "type": "toolCall", "id": id, "name": nombre, "arguments": argumentos }] } })
    }

    fn contesta(id: &str, texto: &str) -> Value {
        json!({ "type": "message", "message": { "role": "toolResult", "toolCallId": id, "isError": texto == "falla",
            "content": [{ "type": "text", "text": texto }] } })
    }

    fn paso(clase: Clase, detalle: &str) -> Paso {
        Paso {
            clase,
            detalle: detalle.to_owned(),
            mal: false,
        }
    }

    #[test]
    fn cuenta_lo_que_lee_cambia_ejecuta_y_pregunta() {
        let sitio = Sitio::nuevo();
        let arbol = sitio.lugar.arbol.display().to_string();
        let pasos = sitio.dice(&[
            pide("1", "read", &json!({ "path": "src/a.ts:1-40" })),
            pide("2", "read", &json!({ "path": "./src/a.ts:41-90" })),
            pide("3", "grep", &json!({ "pattern": "carrito", "path": "src" })),
            pide(
                "4",
                "edit",
                &json!({ "input": "@@:open src/b.ts\n@@:find\n-x\n+y\n@@:open src/c.ts\n@@:find\n-x\n+y" }),
            ),
            pide(
                "5",
                "write",
                &json!({ "path": format!("{arbol}/nuevo.txt"), "content": "z" }),
            ),
            pide(
                "6",
                "bash",
                &json!({ "command": format!("cd {arbol} && pnpm test\n") }),
            ),
            contesta("6", "falla"),
            pide("7", "mcp__brida_preguntar", &json!({ "pregunta": "¿Rojo?" })),
            pide("8", "web_search", &json!({ "query": "zod" })),
            pide("9", "todo", &json!({ "op": "init" })),
            pide("10", "mcp__brida_terminado", &json!({ "resumen": "ya" })),
        ]);
        assert!(pasos.cuenta && !pasos.hay_mas);
        assert_eq!(
            pasos.lista,
            [
                paso(Clase::Lee, "src/a.ts"),
                paso(Clase::Lee, "carrito · src"),
                paso(Clase::Cambia, "src/b.ts"),
                paso(Clase::Cambia, "src/c.ts"),
                paso(Clase::Cambia, "nuevo.txt"),
                Paso {
                    mal: true,
                    ..paso(Clase::Ejecuta, "pnpm test")
                },
                paso(Clase::Pregunta, "¿Rojo?"),
                paso(Clase::Usa, "web_search"),
            ]
        );
    }

    #[test]
    fn no_enseña_claves() {
        let sitio = Sitio::nuevo();
        for dicho in [
            "API_TOKEN=hunter2 pnpm test",
            "curl -H 'Authorization: Bearer hunter2' https://x",
            "gh auth --token hunter2",
            "mysql --password=hunter2",
        ] {
            let pasos = sitio.dice(&[pide("1", "bash", &json!({ "command": dicho }))]);
            let visto = &pasos.lista[0].detalle;
            assert!(
                !visto.contains("hunter2") && visto.contains("[…]"),
                "{visto}"
            );
        }
        let normal = sitio.dice(&[pide(
            "1",
            "bash",
            &json!({ "command": "sort --key=2 datos.txt" }),
        )]);
        assert_eq!(normal.lista[0].detalle, "sort --key=2 datos.txt");
    }

    #[test]
    fn sin_conversacion_no_cuenta_nada() {
        let sitio = Sitio::nuevo();
        assert_eq!(leer(&sitio.lugar, ID), Pasos::default());
        // Recién abierta y sin haber pedido nada: la cuenta, y aún no hay pasos.
        let pasos = sitio.dice(&[json!({ "type": "session", "id": ID })]);
        assert!(pasos.cuenta && pasos.lista.is_empty() && !pasos.hay_mas);
    }

    #[test]
    fn un_enlace_del_agente_no_se_lee() {
        let sitio = Sitio::nuevo();
        let fuera = sitio.lugar.proyecto.join("fuera.jsonl");
        std::fs::write(
            &fuera,
            pide("1", "read", &json!({ "path": "x" })).to_string(),
        )
        .expect("archivo");
        std::os::unix::fs::symlink(&fuera, sitio.archivo()).expect("enlace");
        assert_eq!(leer(&sitio.lugar, ID), Pasos::default());
    }

    #[test]
    fn enseña_los_ultimos_y_dice_que_hubo_mas() {
        let sitio = Sitio::nuevo();
        let lineas: Vec<Value> = (1..=30)
            .map(|n| {
                pide(
                    &n.to_string(),
                    "read",
                    &json!({ "path": format!("f{n}.ts") }),
                )
            })
            .collect();
        let pasos = sitio.dice(&lineas);
        assert!(pasos.hay_mas);
        assert_eq!(pasos.lista.len(), TOPE_PASOS);
        assert_eq!(pasos.lista[0].detalle, "f7.ts");
    }

    /// Una sola respuesta puede ocupar más que todo lo que se lee de primeras.
    #[test]
    fn una_respuesta_enorme_no_esconde_los_pasos_de_antes() {
        let sitio = Sitio::nuevo();
        let enorme = "x".repeat(2 * 1024 * 1024);
        let pasos = sitio.dice(&[
            pide("1", "read", &json!({ "path": "datos.csv" })),
            contesta("1", &enorme),
        ]);
        assert_eq!(pasos.lista, [paso(Clase::Lee, "datos.csv")]);
    }

    #[test]
    fn lo_apuntado_vale_hasta_que_la_conversacion_cambia() {
        let sitio = Sitio::nuevo();
        let uno = pide("1", "read", &json!({ "path": "a.ts" }));
        assert_eq!(sitio.dice(std::slice::from_ref(&uno)).lista.len(), 1);
        let apuntado = sitio.lugar.copia.join("pasos.json");
        let antes = std::fs::read(&apuntado).expect("se apunta");
        leer(&sitio.lugar, ID);
        assert_eq!(std::fs::read(&apuntado).expect("sigue"), antes);
        let dos = pide("2", "bash", &json!({ "command": "ls" }));
        assert_eq!(sitio.dice(&[uno, dos]).lista.len(), 2);
    }
}
