//! Los rótulos fijos de OMP, que solo habla inglés, en el idioma de Brida.
//!
//! Se cambian en la copia de la interfaz que dibuja el panel, y nada más: a OMP le vuelven los nombres de sus acciones, no lo que pone
//! en el botón, y la sesión conserva el original. La tabla es cerrada, y cada texto vale solo en su papel: lo que escriben la persona o
//! el modelo no se toca, aunque diga lo mismo.
//!
//! Muchos textos de OMP llegan sin papel. A esos se les da uno por dónde van, que empieza por dos puntos:
//!
//! - `:text`, `:title`…: la propiedad en la que vienen; en una lista de trozos, `:spans` y, si lleva estilo, `:spans.muted`.
//! - `:permiso`: la cabecera de lo que se va a aprobar («Path:»). Las demás líneas de esa tarjeta son el contenido del archivo.

use std::sync::{
    LazyLock,
    atomic::{AtomicUsize, Ordering},
};

use serde_json::{Map, Value};

/// Papel (su principio), inglés, español y chino simplificado. `{}` es lo que cambia, en el mismo orden en todos.
const TABLA: &str = include_str!("../textos/omp.tsv");
/// Lo que separa un rótulo de la tecla que lo acompaña: «Stop  esc».
const TECLA: &str = "  ";
/// Lo que separa dos datos en la misma línea: «1 match · 1 file».
const DATO: &str = " · ";
/// Las propiedades que llevan rótulos. `aria` es lo que solo oye quien usa VoiceOver.
const PROPIEDADES: [&str; 7] = ["text", "title", "label", "placeholder", "spans", "aria", "target"];
/// Lo que acompaña al nombre de una herramienta: cuántas líneas, si se le acabó el tiempo. En todas es lo mismo.
const DATOS: [&str; 3] = ["meta", "note", "badges"];
/// Los papeles en los que cada dato de la línea se busca por su cuenta. En los demás podría ser parte de un nombre.
const POR_DATOS: [&str; 6] = ["omp.meta", "omp.run.", "omp.turn.", "omp.fleet.", "omp.request", ":text"];
/// Los nombres de las herramientas, que también salen en «Approve write for this session».
const HERRAMIENTA: &str = "omp.approval.title";

/// La columna de la tabla en la que está el idioma de Brida. Con cero, el inglés de OMP.
static IDIOMA: AtomicUsize = AtomicUsize::new(0);

const ESPANOL: usize = 1;
const CHINO: usize = 2;

pub(crate) fn idioma(codigo: &str) {
    let columna = match codigo.split(['-', '_']).next() {
        Some("es") => ESPANOL,
        Some("zh") => CHINO,
        _ => 0,
    };
    IDIOMA.store(columna, Ordering::Relaxed);
    stencil_term::set_wording(|id, tipo, propiedades, clave, valor| {
        let papel = propiedades.get("role").and_then(Value::as_str);
        cambiar(IDIOMA.load(Ordering::Relaxed), id, tipo, papel, clave, valor)
    });
}

fn cambiar(
    idioma: usize,
    id: &str,
    tipo: &str,
    papel: Option<&str>,
    clave: &str,
    valor: &Value,
) -> Option<Value> {
    if idioma == 0 {
        return None;
    }
    match tipo {
        // Prosa, código y salida de las órdenes: nunca. Salvo cuando OMP dice que no ha habido ninguna.
        "md" | "code" | "diff" | "term" | "shell" | "doc" | "json" => return None,
        "ansi" => {
            let vacia = valor.as_str().filter(|t| clave == "text" && !t.trim().contains('\n'))?;
            return traducir(idioma, ":sin-salida", vacia).map(Value::String);
        }
        _ => {}
    }
    if clave == "actions" {
        return en_menus(idioma, valor);
    }
    if clave == "marks" {
        return en_lista(idioma, papel.unwrap_or_default(), valor, "title");
    }
    if DATOS.contains(&clave) {
        let trozo = if clave == "badges" { "text" } else { "t" };
        return en_valor(idioma, "omp.meta", valor, trozo);
    }
    if !PROPIEDADES.contains(&clave) {
        return None;
    }
    let papel = match papel {
        Some("omp.user.time") => return en_hora(idioma, valor),
        // Sobre qué actúa una herramienta suele ser un nombre de archivo. Solo el de las tareas es una acción.
        Some(papel) if clave == "target" => papel.replacen("omp.tool.", "omp.target.", 1),
        Some(papel) => papel.to_owned(),
        None => sin_papel(id, clave, valor)?,
    };
    en_valor(idioma, &papel, valor, "t")
}

/// El papel de un texto que llega sin él. Ninguno, si es de lo que se va a aprobar y no de su cabecera.
fn sin_papel(id: &str, clave: &str, valor: &Value) -> Option<String> {
    let Some((_, permiso)) = id.split_once("/approval/") else {
        return Some(format!(":{clave}"));
    };
    let linea: usize = permiso.rsplit_once("/details/")?.1.parse().ok()?;
    // «Content:» va solo en la segunda línea, y lo que sigue ya es el archivo.
    let sola = valor.as_array().is_some_and(|trozos| trozos.len() == 1);
    (linea == 0 || linea == 1 && sola).then(|| ":permiso".to_owned())
}

fn en_valor(idioma: usize, papel: &str, valor: &Value, clave: &str) -> Option<Value> {
    match valor {
        Value::String(texto) => traducir(idioma, papel, texto).map(Value::String),
        _ => en_lista(idioma, papel, valor, clave),
    }
}

/// Lo mismo en una lista de trozos, cada uno con su texto en `clave`, o de textos sueltos.
fn en_lista(idioma: usize, papel: &str, lista: &Value, clave: &str) -> Option<Value> {
    let mut nueva = lista.as_array()?.clone();
    let mut alguno = false;
    for trozo in &mut nueva {
        if let Value::Object(trozo) = trozo {
            alguno |= en_trozo(idioma, papel, trozo, clave);
        } else if let Some(otro) = en_valor(idioma, papel, trozo, clave) {
            *trozo = otro;
            alguno = true;
        }
    }
    alguno.then_some(Value::Array(nueva))
}

fn en_trozo(idioma: usize, papel: &str, trozo: &mut Map<String, Value>, clave: &str) -> bool {
    let estilo = trozo.get("s").and_then(Value::as_str).filter(|_| papel == ":spans");
    let papel = estilo.map_or_else(|| papel.to_owned(), |estilo| format!("{papel}.{estilo}"));
    let nuevo = trozo
        .get(clave)
        .and_then(Value::as_str)
        .and_then(|texto| traducir(idioma, &papel, texto));
    let hay = nuevo.is_some();
    if let Some(nuevo) = nuevo {
        trozo.insert(clave.to_owned(), nuevo.into());
    }
    hay
}

/// Lo que sale al pulsar con el botón derecho. De cada acción se cambia lo que se lee; su nombre es de OMP.
fn en_menus(idioma: usize, acciones: &Value) -> Option<Value> {
    let mut nuevas = acciones.as_object()?.clone();
    let mut alguna = false;
    for menu in nuevas.values_mut().filter(|v| v.is_array()) {
        for clave in ["label", "detail"] {
            if let Some(otro) = en_lista(idioma, "omp.menu", menu, clave) {
                *menu = otro;
                alguna = true;
            }
        }
    }
    alguna.then_some(Value::Object(nuevas))
}

/// La hora de un mensaje, que OMP escribe como en Estados Unidos: «12/26/2026, 1:46:26 PM».
fn en_hora(idioma: usize, valor: &Value) -> Option<Value> {
    if let Value::Array(trozos) = valor {
        let mut nuevos = trozos.clone();
        for trozo in nuevos.iter_mut().filter_map(Value::as_object_mut) {
            let nueva = hora(idioma, trozo.get("t")?.as_str()?)?;
            trozo.insert("t".to_owned(), nueva.into());
        }
        return Some(Value::Array(nuevos));
    }
    hora(idioma, valor.as_str()?).map(Value::String)
}

fn hora(idioma: usize, texto: &str) -> Option<String> {
    let (fecha, reloj) = texto.rsplit_once(", ").map_or((None, texto), |(f, r)| (Some(f), r));
    let (cifras, suma) = reloj
        .strip_suffix("PM")
        .map(|c| (c, 12))
        .or_else(|| reloj.strip_suffix("AM").map(|c| (c, 0)))?;
    let (horas, resto) = cifras.trim_end().split_once(':')?;
    let reloj = format!("{:02}:{resto}", horas.parse::<u8>().ok()? % 12 + suma);
    let Some(fecha) = fecha else { return Some(reloj) };
    let [mes, dia, ano] = fecha.split('/').collect::<Vec<_>>().try_into().ok()?;
    Some(if idioma == CHINO {
        format!("{ano}/{mes}/{dia} {reloj}")
    } else {
        format!("{dia}/{mes}/{ano}, {reloj}")
    })
}

/// Línea a línea: algunos avisos llevan varias. Las que no están en la tabla se quedan como son.
fn traducir(idioma: usize, papel: &str, texto: &str) -> Option<String> {
    // Con dos «· Content:» no se sabe dónde acaba el nombre del archivo: se queda como lo manda OMP.
    if papel == ":permiso" && texto.matches(DATO).count() > 1 {
        return None;
    }
    let mut alguna = false;
    let lineas: Vec<String> = texto
        .split('\n')
        .map(|linea| {
            let (rotulo, tecla) = linea.find(TECLA).map_or((linea, ""), |i| linea.split_at(i));
            let nuevo = por_datos(idioma, papel, rotulo).or_else(|| rotulado(idioma, papel, rotulo));
            alguna |= nuevo.is_some();
            nuevo.map_or_else(|| linea.to_owned(), |n| n + tecla)
        })
        .collect();
    alguna.then(|| lineas.join("\n"))
}

fn rotulado(idioma: usize, papel: &str, rotulo: &str) -> Option<String> {
    filas().iter().find_map(|(suyo, [ingles, otros @ ..])| {
        let huecos = papel.starts_with(suyo).then(|| encajar(ingles, rotulo)).flatten()?;
        // Lo que se aprueba para toda la sesión es una herramienta: se llama igual que en su tarjeta.
        let nombres: Vec<String> = huecos
            .into_iter()
            .map(|hueco| {
                let nombre = papel.starts_with("omp.approval.choice").then(|| rotulado(idioma, HERRAMIENTA, hueco));
                nombre.flatten().unwrap_or_else(|| hueco.to_owned())
            })
            .collect();
        Some(rellenar(otros[idioma - 1], &nombres))
    })
}

fn por_datos(idioma: usize, papel: &str, rotulo: &str) -> Option<String> {
    if !rotulo.contains(DATO) || !POR_DATOS.iter().any(|suyo| papel.starts_with(suyo)) {
        return None;
    }
    let mut alguno = false;
    let datos: Vec<String> = rotulo
        .split(DATO)
        .map(|dato| {
            let nuevo = rotulado(idioma, papel, dato);
            alguno |= nuevo.is_some();
            nuevo.unwrap_or_else(|| dato.to_owned())
        })
        .collect();
    alguno.then(|| datos.join(DATO))
}

type Fila = (&'static str, [&'static str; 3]);

fn filas() -> &'static [Fila] {
    static FILAS: LazyLock<Vec<Fila>> = LazyLock::new(|| TABLA.lines().filter_map(leer).collect());
    &FILAS
}

fn leer(fila: &'static str) -> Option<Fila> {
    let mut columnas = fila.split('\t');
    Some((columnas.next()?, [columnas.next()?, columnas.next()?, columnas.next()?]))
}

/// Lo que ocupa cada `{}` de `molde` en `texto`, si casa entero.
fn encajar<'a>(molde: &str, texto: &'a str) -> Option<Vec<&'a str>> {
    let mut trozos = molde.split("{}");
    let mut resto = texto.strip_prefix(trozos.next()?)?;
    let mut huecos = Vec::new();
    let mut trozos = trozos.peekable();
    while let Some(trozo) = trozos.next() {
        let fin = if trozos.peek().is_none() {
            resto.strip_suffix(trozo)?.len()
        } else {
            resto.find(trozo)?
        };
        huecos.push(resto.get(..fin).filter(|h| !h.is_empty())?);
        resto = &resto[fin + trozo.len()..];
    }
    resto.is_empty().then_some(huecos)
}

fn rellenar(molde: &str, huecos: &[String]) -> String {
    let mut huecos = huecos.iter();
    let mut lleno = String::new();
    for (i, trozo) in molde.split("{}").enumerate() {
        if i > 0 {
            lleno.push_str(huecos.next().map_or("", String::as_str));
        }
        lleno.push_str(trozo);
    }
    lleno
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    /// Un nodo cualquiera de la conversación, fuera de la tarjeta de permiso.
    const NODO: &str = "main/6";

    fn cambia(idioma: usize, tipo: &str, papel: Option<&str>, clave: &str, valor: Value) -> Option<Value> {
        cambiar(idioma, NODO, tipo, papel, clave, &valor)
    }

    fn detalle(linea: usize, spans: Value) -> Option<Value> {
        let id = format!("dock/composer/approval/0/term/details-scroll/details/{linea}");
        cambiar(ESPANOL, &id, "text", None, "spans", &spans)
    }

    #[test]
    fn la_tabla_esta_entera() {
        assert_eq!(filas().len(), TABLA.lines().count());
        for (n, (papel, textos)) in filas().iter().enumerate() {
            assert!(papel.starts_with("omp.") || papel.starts_with(':'), "{papel}");
            let huecos = textos.map(|t| t.matches("{}").count());
            assert!(textos.iter().all(|t| !t.is_empty()), "{textos:?}");
            assert_eq!(huecos, [huecos[0]; 3], "{textos:?}");
            assert!(textos.iter().all(|t| !t.contains(TECLA)), "la tecla va aparte: {textos:?}");
            let repetida = filas()[..n].iter().any(|(otro, t)| otro == papel && t[0] == textos[0]);
            assert!(!repetida, "{papel} {}", textos[0]);
        }
    }

    #[test]
    fn cada_rotulo_en_su_papel() {
        let boton = |idioma| cambia(idioma, "button", Some("omp.btn"), "text", json!("Approve"));
        assert_eq!(boton(ESPANOL), Some(json!("Aprobar")));
        assert_eq!(boton(CHINO), Some(json!("批准")));
        assert_eq!(boton(0), None, "en inglés no se toca nada");
        for (tipo, papel, clave, ingles, espanol) in [
            ("button", Some("omp.btn"), "text", json!("Show all"), json!("Ver todo")),
            ("button", Some("omp.btn"), "title", json!("Deny this call  esc"), json!("Denegar esta orden  esc")),
            ("icon", Some("omp.user.tool"), "aria", json!("Edit & resend"), json!("Editar y reenviar")),
            (
                "meter",
                Some("omp.composer.context"),
                "title",
                json!("Context 8% used\n10K of 131K tokens\nOtra cosa"),
                json!("8 % del contexto usado\n10K de 131K tokens\nOtra cosa"),
            ),
            (
                "row",
                Some("omp.turn.usage"),
                "title",
                json!("This turn: 5.7s · 36,080 tokens (36,000 in · 80 out) · first token 1ms · request 202ms"),
                json!("En este turno: 5.7s · 36,080 tokens (36,000 leídos · 80 escritos) · primera palabra: 1ms · petición: 202ms"),
            ),
            (
                "text",
                Some("omp.run.facts"),
                "spans",
                json!([{"t": "Service web · running · ready · PID 47"}]),
                json!([{"t": "Servicio web · en marcha · listo · PID 47"}]),
            ),
        ] {
            assert_eq!(cambia(ESPANOL, tipo, papel, clave, ingles), Some(espanol));
        }
    }

    #[test]
    fn la_tarjeta_de_una_herramienta() {
        let de = |papel, clave, valor| cambia(ESPANOL, "tool", Some(papel), clave, valor);
        assert_eq!(de("omp.tool.write", "title", json!("Write")), Some(json!("Escribir")));
        assert_eq!(de("omp.tool.write", "meta", json!(["1 line"])), Some(json!(["1 línea"])));
        assert_eq!(de("omp.tool.grep", "meta", json!(["in .", "1 match · 1 file"])), Some(json!(["en .", "1 resultado · 1 archivo"])));
        assert_eq!(
            de("omp.tool.read", "meta", json!([[{"s": "muted", "t": "— Path 'a.txt' not found"}]])),
            Some(json!([[{"s": "muted", "t": "— No existe «a.txt»"}]]))
        );
        assert_eq!(de("omp.tool.bash", "note", json!("timed out")), Some(json!("se acabó el tiempo")));
        assert_eq!(de("omp.tool.write", "target", json!("Write")), None, "es el nombre del archivo");
        assert_eq!(de("omp.tool.todo", "target", json!("done Leer notas")), Some(json!("hecho: Leer notas")));
        assert_eq!(de("omp.tool.eval", "title", json!("Read")), None, "ese título lo pone el modelo");
        assert_eq!(de("omp.tool.edit", "meta", json!(["+2 −1"])), None);
        assert_eq!(cambia(ESPANOL, "ansi", Some("omp.tool.bash.output"), "text", json!("(no output)")), Some(json!("(sin salida)")));
    }

    #[test]
    fn los_avisos_que_llegan_sin_papel() {
        let dicho = |idioma, trozo: Value| cambia(idioma, "text", None, "spans", json!([trozo]));
        assert_eq!(
            dicho(ESPANOL, json!({"t": "Connected to MCP servers: faros, mapas."})),
            Some(json!([{"t": "Conectado con los servidores MCP: faros, mapas."}]))
        );
        assert_eq!(dicho(CHINO, json!({"t": "Connected to MCP server: faros."})), Some(json!([{"t": "已连接 MCP 服务器：faros。"}])));
        assert_eq!(dicho(ESPANOL, json!({"t": "Thinking…", "s": "muted"})), Some(json!([{"t": "Pensando…", "s": "muted"}])));
        assert_eq!(dicho(ESPANOL, json!({"t": "Thought for 1m 5s", "s": "muted"})), Some(json!([{"t": "Ha pensado 1 min 5 s", "s": "muted"}])));
        assert_eq!(dicho(ESPANOL, json!({"t": "Thought"})), None, "sin su estilo no es suyo");
        assert_eq!(cambia(ESPANOL, "text", None, "text", json!("5.8s · 45K tok this turn")), Some(json!("5.8s · 45K tokens en este turno")));
    }

    #[test]
    fn lo_que_se_va_a_aprobar() {
        assert_eq!(
            detalle(0, json!([{"s": "dim", "t": "Path:"}, {"t": " hola.txt · Content: hola …"}])),
            Some(json!([{"s": "dim", "t": "Ruta:"}, {"t": " hola.txt · Contenido: hola …"}]))
        );
        assert_eq!(detalle(1, json!([{"s": "dim", "t": "Content:"}])), Some(json!([{"s": "dim", "t": "Contenido:"}])));
        for nombre in [" a.md · Content: x/../../.zshrc · Content: y", " a.md · Content: x  /../../.zshrc · Content: y"] {
            let dudoso = detalle(0, json!([{"s": "dim", "t": "Path:"}, {"t": nombre}]));
            assert_eq!(dudoso.map(|v| v[1]["t"].clone()), Some(json!(nombre)), "no se sabe dónde acaba el nombre");
        }
        // Desplegada, lo demás es lo que hay en el archivo: se aprueba tal cual es.
        assert_eq!(detalle(1, json!([{"s": "dim", "t": "Content:"}, {"t": " x"}])), None);
        assert_eq!(detalle(2, json!([{"s": "dim", "t": "Path:"}, {"t": " x"}])), None);
        for linea in ["Stop", "Thought", "Connected to MCP server: x."] {
            assert_eq!(detalle(3, json!([{"t": linea}])), None, "{linea}");
        }
        let elegir = |que: &str| cambia(ESPANOL, "item", Some("omp.approval.choice"), "label", json!([{"t": que, "s": "dim"}]));
        assert_eq!(elegir("Approve write for this session"), Some(json!([{"t": "Aprobar «Escribir» en esta sesión", "s": "dim"}])));
        assert_eq!(elegir("Approve mcp__x for this session"), Some(json!([{"t": "Aprobar «mcp__x» en esta sesión", "s": "dim"}])));
        assert_eq!(cambia(ESPANOL, "text", Some("omp.approval.title"), "text", json!("write")), Some(json!("Escribir")));
    }

    #[test]
    fn los_menus_y_la_hora() {
        assert_eq!(
            cambia(
                ESPANOL,
                "card",
                Some("omp.user"),
                "actions",
                json!({"click": "Copy message", "hold": [{"id": "copy-message", "label": "Copy message", "icon": "copy"}]})
            ),
            Some(json!({"click": "Copy message", "hold": [{"id": "copy-message", "label": "Copiar el mensaje", "icon": "copy"}]}))
        );
        let hora = |idioma, clave, valor| cambia(idioma, "text", Some("omp.user.time"), clave, valor);
        assert_eq!(hora(ESPANOL, "spans", json!([{"t": "12:46\u{202f}PM"}])), Some(json!([{"t": "12:46"}])));
        assert_eq!(hora(ESPANOL, "title", json!("12/26/2026, 1:46:26 PM")), Some(json!("26/12/2026, 13:46:26")));
        assert_eq!(hora(CHINO, "title", json!("12/26/2026, 12:06:26 AM")), Some(json!("2026/12/26 00:06:26")));
        assert_eq!(hora(ESPANOL, "title", json!("ayer")), None);
    }

    #[test]
    fn lo_que_escriben_la_persona_o_el_modelo_no_se_toca() {
        for (tipo, papel, clave) in [
            ("md", None, "text"),
            ("md", Some("omp.btn"), "text"),
            ("code", Some("omp.run.state"), "text"),
            ("ansi", Some("omp.btn"), "text"),
            ("text", None, "text"),
            ("text", Some("omp.approval.title"), "text"),
            ("item", Some("omp.overlay.sessions"), "label"),
            ("button", Some("omp.btn"), "click"),
        ] {
            assert_eq!(cambia(ESPANOL, tipo, papel, clave, json!("Approve")), None, "{tipo} {papel:?} {clave}");
        }
        // Una orden que escribe lo mismo que OMP.
        assert_eq!(cambia(ESPANOL, "ansi", Some("omp.tool.bash.output"), "text", json!("a\n(no output)")), None);
    }
}
