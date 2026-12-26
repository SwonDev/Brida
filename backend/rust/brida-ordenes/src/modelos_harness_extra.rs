//! `modelos-harness-extra`: lleva los modelos locales del catálogo a DSH (proveedor `dsh-local` en los
//! perfiles desktop, tui y headless) y mantiene al día el proveedor `local-herdr` de `OpenCode` si ya
//! estaba: crear su conexión le toca a Brida, desde Harnesses.
//!
//! La pasada se planifica entera antes de escribir nada: el catálogo, `opencode.json` y los perfiles
//! de DSH que el original llegaría a leer. Si alguno haría saltar al original con su traceback (un
//! JSON que no lee o que solo lee Python, una entrada del catálogo que no es objeto, una ventana que
//! `int()` no convierte, un bloque `# >>> locales:modelos` sin su cierre), se declina antes de tocar
//! nada y lo responde el original, con sus escrituras parciales y su error.

use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::Entorno;
use brida_nucleo::argumentos::atender;
use brida_nucleo::json_py::{self, verdadero};
use brida_nucleo::puertos_gestores;
use serde_json::{Map, Value, json};

use crate::{FilaDerivable, lectura, paquete, py};

const NOMBRE: &str = "modelos-harness-extra";
const AYUDA: &str = include_str!("ayudas/modelos-harness-extra.txt");
const OPCIONES: &[&str] = &["--ver"];

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

const INICIO: &str = "# >>> locales:modelos";
const FIN: &str = "# <<< locales:modelos";
const SALIDA_MAX: i64 = 32768;
const PERFILES_DSH: [&str; 3] = ["desktop", "tui", "headless"];
/// Lo que se muestra de cada bloque con `--ver` (el `[:1500]` del original, por caracteres).
const VISTA: usize = 1500;

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let entorno = Entorno::del_proceso().ok()?;
    // El original importa `gestor_modelos.argumentos` antes de mirar nada: sin el paquete, su error.
    let lib = paquete::lib_brida(&entorno);
    if !Path::new(&lib)
        .join("gestor_modelos/argumentos.py")
        .is_file()
    {
        return None;
    }
    if let Some(codigo) = atender(NOMBRE, argumentos, AYUDA, (OPCIONES, &[])) {
        return Some(ExitCode::from(codigo));
    }
    // `"--ver" in sys.argv`: `revisar` ya dejó pasar solo opciones conocidas.
    let modo = if argumentos.iter().any(|a| a == "--ver") {
        Modo::Ver
    } else {
        Modo::Aplicar
    };
    let home = entorno.expandir("~");
    let cat = modelos(&format!("{home}/.minimax/modelos-locales.json"))?;
    if cat.is_empty() {
        let _ = writeln!(
            std::io::stderr().lock(),
            "el catálogo no tiene modelos publicables; no toco nada"
        );
        return Some(ExitCode::FAILURE);
    }
    let opencode = if brida_decide_opencode(&home)? {
        Opencode::NoTocar
    } else {
        planificar_opencode(
            &format!("{home}/.config/opencode/opencode.json"),
            &cat,
            &puertos_gestores::url(Path::new(&home), "mcode"),
        )?
    };
    let rutas_dsh = PERFILES_DSH.map(|p| format!("{home}/.dsh/profiles/{p}/cordis.patch.yml"));
    let dsh = planificar_dsh(
        &rutas_dsh,
        &cat,
        modo,
        &puertos_gestores::url(Path::new(&home), "dsh"),
    )?;
    Some(aplicar(&opencode, &dsh, &cat, modo))
}

/// Mostrar lo que cambiaría (`--ver`) o aplicarlo.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Modo {
    Ver,
    Aplicar,
}

/// Un modelo publicable con lo que de él se anuncia, ya convertido como lo haría `int()`.
struct Modelo {
    ident: String,
    vision: bool,
    ventana: i64,
}

impl Modelo {
    /// `salida(m)`: 32K, o la mitad (división entera de Python) de la ventana si es más pequeña.
    fn salida(&self) -> i64 {
        self.ventana.div_euclid(2).min(SALIDA_MAX)
    }

    /// `nombre(ident, m)`: el nombre visible, con «texto y visión» si el modelo ve.
    fn nombre(&self) -> String {
        let base = match self.ident.as_str() {
            "inkling-2-mini" => "Inkling 2 Mini",
            "hy4-flash" => "Hy4 Flash",
            "sensenova-loop-9b" => "SenseNova Loop 9B",
            otro => otro,
        };
        let extra = if self.vision {
            "texto y visión"
        } else {
            "texto"
        };
        format!("{base} (local · {extra})")
    }

    /// Los niveles de razonamiento que entiende la familia (`ESFUERZOS`, con `["high"]` por defecto).
    fn esfuerzos(&self) -> &'static [&'static str] {
        match self.ident.as_str() {
            "inkling-2-mini" => &["off", "minimal", "low", "medium", "high", "xhigh"],
            "hy4-flash" => &["off", "low", "high"],
            "sensenova-loop-9b" => &["off", "high"],
            _ => &["high"],
        }
    }
}

/// Un JSON como `json.load(open(ruta))`, o `None` si el original no lo lee o solo lo lee él.
fn cargar(ruta: &str) -> Option<Value> {
    let texto = String::from_utf8(std::fs::read(ruta).ok()?).ok()?;
    json_py::cargar(&texto).ok().flatten()
}

/// `modelos()`: el catálogo publicable en orden de identificador y sin los `ambiguo`. `None` cuando
/// el original saltaría: catálogo ilegible, sin forma de objeto o con una entrada que no lo es, o una
/// ventana que `int()` no convierte (que el original encuentra al publicar, antes de escribir).
fn modelos(ruta: &str) -> Option<Vec<Modelo>> {
    let raiz = cargar(ruta)?;
    // `d.get("modelos", d)`: la clave, sea lo que sea, o el propio documento.
    let entradas = match raiz.as_object()?.get("modelos") {
        Some(modelos) => modelos.as_object()?,
        None => raiz.as_object()?,
    };
    let mut ordenadas: Vec<(&String, &Map<String, Value>)> = entradas
        .iter()
        .map(|(ident, m)| m.as_object().map(|m| (ident, m)))
        .collect::<Option<_>>()?;
    ordenadas.sort_unstable_by(|a, b| a.0.cmp(b.0));
    ordenadas
        .into_iter()
        .filter(|(_, m)| !verdadero(m.get("ambiguo")))
        .map(|(ident, m)| {
            Some(Modelo {
                ident: ident.clone(),
                vision: verdadero(m.get("vision")),
                ventana: ventana(m)?,
            })
        })
        .collect()
}

/// `int(m.get("ventana_harness") or m.get("contexto") or 32768)`. `None` donde `int()` lanzaría o
/// daría otra cosa que un entero de 64 bits; un texto también declina (su `int()` tiene reglas propias).
pub(crate) fn ventana(m: &Map<String, Value>) -> Option<i64> {
    let valor = ["ventana_harness", "contexto"]
        .into_iter()
        .filter_map(|clave| m.get(clave))
        .find(|v| verdadero(Some(v)));
    match valor {
        None => Some(32768),
        Some(Value::Bool(true)) => Some(1),
        Some(Value::Number(n)) => n.as_i64().or_else(|| {
            let real = n.as_f64().filter(|f| f.is_finite())?;
            format!("{:.0}", real.trunc()).parse().ok()
        }),
        Some(_) => None,
    }
}

/// La entrada de un modelo en el proveedor `local-herdr`.
fn modelo_opencode(m: &Modelo) -> Value {
    json!({
        "name": m.nombre(),
        "tools": true,
        "reasoning": true,
        "attachment": m.vision,
        "limit": {"context": m.ventana, "output": m.salida()},
        "cost": {"input": 0, "output": 0},
    })
}

/// Lo que `opencode(cat, ver)` haría con `opencode.json`.
enum Opencode {
    /// Lo conecta Brida, o no hay un `local-herdr` que mantener.
    NoTocar,
    Mantener(PlanOpencode),
}

/// El `local-herdr` que ya existía, puesto al día.
struct PlanOpencode {
    ruta: String,
    /// Lo que hay en disco, leído en modo texto (saltos de línea universales).
    actual: String,
    /// El documento entero ya sincronizado, como lo escribe `json.dumps(…, indent=2)` más `\n`.
    nuevo: String,
    /// El proveedor `local-herdr` como lo muestra `--ver` (`indent=1`).
    vista: String,
}

/// `brida_decide_opencode()`: si Brida tiene conectado `OpenCode` o la persona lo desconectó. Un registro
/// ilegible cuenta como que sí. `None` si solo el original sabe leerlo.
fn brida_decide_opencode(home: &str) -> Option<bool> {
    let registros = [
        ("decisiones.json", &["omitidos", "conexiones"][..]),
        ("configuraciones.json", &["registros"][..]),
    ];
    for (archivo, claves) in registros {
        let ruta = format!("{home}/Library/Application Support/Brida/Harnesses/{archivo}");
        let bytes = match std::fs::read(ruta) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(_) => return Some(true),
        };
        let Ok(texto) = String::from_utf8(bytes) else {
            return Some(true);
        };
        let Some(Value::Object(registro)) = json_py::cargar(&texto).ok()? else {
            return Some(true);
        };
        let suyo = claves.iter().any(|clave| match registro.get(*clave) {
            None => false,
            Some(Value::Object(entradas)) => entradas.contains_key("opencode"),
            Some(Value::Array(entradas)) => entradas.iter().any(|e| e == "opencode"),
            Some(_) => true,
        });
        if suyo {
            return Some(true);
        }
    }
    Some(false)
}

/// `opencode(cat, ver)` sin efectos: `None` si el original saltaría, porque el archivo no se lee o su forma no es la esperada.
fn planificar_opencode(ruta: &str, cat: &[Modelo], url: &str) -> Option<Opencode> {
    if !Path::new(ruta).is_file() {
        return Some(Opencode::NoTocar);
    }
    let mut documento = cargar(ruta)?;
    let actual = lectura::lee(Path::new(ruta)).ok()?;
    let raiz = documento.as_object_mut()?;
    if !verdadero(raiz.get("provider")) {
        return Some(Opencode::NoTocar);
    }
    let proveedores = raiz.get_mut("provider")?.as_object_mut()?;
    let Some(prov) = proveedores.get_mut("local-herdr") else {
        return Some(Opencode::NoTocar);
    };
    let prov = prov.as_object_mut()?;
    // `prov.update(...)`: las claves que ya estaban conservan su sitio; las nuevas van al final.
    prov.insert("npm".into(), json!("@ai-sdk/openai-compatible"));
    prov.insert("name".into(), json!("Modelos locales (mcode-servidor)"));
    prov.insert("options".into(), json!({"baseURL": url}));
    let modelos: Map<String, Value> = cat
        .iter()
        .map(|m| (m.ident.clone(), modelo_opencode(m)))
        .collect();
    prov.insert("models".into(), Value::Object(modelos));
    let vista = json_py::volcar_con_sangria(&Value::Object(prov.clone()), 1);
    // `llama-local` apuntaba a un servidor que Brida no lleva: nada escucha en su puerto.
    proveedores.shift_remove("llama-local");
    let mut nuevo = json_py::volcar_con_sangria(&documento, 2);
    nuevo.push('\n');
    Some(Opencode::Mantener(PlanOpencode {
        ruta: ruta.to_owned(),
        actual,
        nuevo,
        vista,
    }))
}

/// Lo que `dsh(cat, ver)` haría con un perfil, en orden.
enum PasoDsh {
    /// Sin `providers:`: el aviso y el perfil se deja como está.
    SinProveedores(String),
    /// Con `--ver`: el bloque que se mostraría (y aquí acaba la pasada de DSH).
    Mostrar(String),
    /// El perfil sincronizado, a escribir si difiere.
    Escribir {
        ruta: String,
        perfil: String,
        actual: String,
        nuevo: String,
    },
}

/// `dsh(cat, ver)` sin efectos, perfil a perfil y solo hasta donde llegaría el original. `None` si
/// saltaría en alguno: no se lee como texto UTF-8, o tiene el marcador de inicio sin el de cierre.
fn planificar_dsh(rutas: &[String], cat: &[Modelo], modo: Modo, url: &str) -> Option<Vec<PasoDsh>> {
    let mut pasos = Vec::new();
    for ruta in rutas {
        if !Path::new(ruta).is_file() {
            continue;
        }
        let actual = lectura::lee(Path::new(ruta)).ok()?;
        let mut lineas: Vec<&str> = actual.split('\n').collect();
        if let Some(i) = lineas.iter().position(|x| empieza(x, INICIO)) {
            // `next(...)` sin el cierre lanza `StopIteration`; con el cierre antes del inicio, la
            // rebanada `[i:j + 1]` está vacía y no se quita nada.
            let j = lineas.iter().position(|x| empieza(x, FIN))?;
            if j >= i {
                lineas.drain(i..=j);
            }
        }
        let Some(p) = lineas
            .iter()
            .position(|x| x.trim_matches(py::espacio) == "providers:")
        else {
            pasos.push(PasoDsh::SinProveedores(ruta.clone()));
            continue;
        };
        let linea = lineas[p];
        let hueco = linea.chars().count() - linea.trim_start_matches(py::espacio).chars().count();
        let bloque = bloque_dsh(cat, &" ".repeat(hueco + 2), url);
        if modo == Modo::Ver {
            pasos.push(PasoDsh::Mostrar(bloque.join("\n")));
            break;
        }
        let mut nuevas: Vec<&str> = lineas[..=p].to_vec();
        nuevas.extend(bloque.iter().map(String::as_str));
        nuevas.extend_from_slice(&lineas[p + 1..]);
        let perfil = Path::new(ruta)
            .parent()
            .and_then(Path::file_name)
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        pasos.push(PasoDsh::Escribir {
            ruta: ruta.clone(),
            perfil,
            nuevo: nuevas.join("\n"),
            actual: actual.clone(),
        });
    }
    Some(pasos)
}

/// `x.strip().startswith(marca)`, con los espacios de `str.strip()`.
fn empieza(linea: &str, marca: &str) -> bool {
    linea.trim_matches(py::espacio).starts_with(marca)
}

/// `bloque_dsh(cat, sangria)`: las líneas del bloque `dsh-local` entre los marcadores.
fn bloque_dsh(cat: &[Modelo], s: &str, url: &str) -> Vec<String> {
    let s2 = format!("{s}  ");
    let s3 = format!("{s}    ");
    // Los campos van DENTRO de `compat` y `reasoningEfforts` (dos niveles más que «- id»): con uno
    // menos quedaban como hermanos y DSH Desktop descartaba los modelos.
    let s4 = format!("{s}        ");
    let mut l = vec![
        format!("{s}{INICIO} (generado por modelos-harness-extra) >>>"),
        format!("{s}dsh-local:"),
        format!("{s2}displayName: Modelos locales · este equipo"),
        format!("{s2}api: openai-completions"),
        format!("{s2}baseURL: {url}"),
        format!("{s2}headers:"),
        format!("{s3}Authorization: Bearer dsh-local-sin-clave"),
        format!("{s2}transport: sse"),
        format!("{s2}timeoutMs: 600000"),
        format!("{s2}streamIdleTimeoutMs: 600000"),
        format!("{s2}retryPolicy:"),
        format!("{s3}mode: normal"),
        format!("{s3}maxRetries: 0"),
        format!("{s2}models:"),
    ];
    for m in cat {
        let entrada = if m.vision { "[text, image]" } else { "[text]" };
        l.extend([
            format!("{s3}- id: {}", m.ident),
            format!("{s3}  name: \"{}\"", m.nombre()),
            format!("{s3}  contextWindow: {}", m.ventana),
            format!("{s3}  maxTokens: {}", m.salida()),
            format!("{s3}  input: {entrada}"),
            format!("{s3}  compat:"),
            format!("{s4}supportsStore: false"),
            format!("{s4}supportsDeveloperRole: false"),
            format!("{s4}supportsUsageInStreaming: true"),
            format!("{s4}supportsStrictMode: false"),
            format!("{s4}maxTokensField: max_tokens"),
            format!("{s4}supportsReasoningEffort: true"),
            format!("{s4}thinkingFormat: openai"),
            format!("{s3}  reasoningEfforts:"),
        ]);
        l.extend(m.esfuerzos().iter().map(|e| format!("{s4}{e}: {e}")));
    }
    l.push(format!("{s}{FIN} <<<"));
    l
}

/// Los `n` primeros caracteres (el `[:n]` de Python cuenta por punto de código).
fn primeros(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}

/// Escribe lo planificado, en el orden del original. Un fallo de escritura, que en el original
/// sería un traceback a mitad de pasada, sale aquí con su mensaje de `OSError` y el código 1.
fn aplicar(opencode: &Opencode, dsh: &[PasoDsh], cat: &[Modelo], modo: Modo) -> ExitCode {
    let mut salida = std::io::stdout().lock();
    match opencode {
        Opencode::NoTocar => {
            let _ = writeln!(
                salida,
                "  OpenCode: lo conecta Brida desde Harnesses; no lo toco"
            );
        }
        Opencode::Mantener(plan) if modo == Modo::Ver => {
            let _ = writeln!(salida, "{}", primeros(&plan.vista, VISTA));
        }
        Opencode::Mantener(plan) if plan.actual == plan.nuevo => {
            let _ = writeln!(salida, "  OpenCode: ya estaba al día");
        }
        Opencode::Mantener(plan) => {
            if let Err(e) = sustituir(&plan.ruta, &plan.nuevo) {
                return fallar(&e);
            }
            let _ = writeln!(salida, "  OpenCode: {} modelos en local-herdr", cat.len());
        }
    }
    for paso in dsh {
        match paso {
            PasoDsh::SinProveedores(ruta) => {
                let _ = salida.flush();
                let _ = writeln!(
                    std::io::stderr().lock(),
                    "  DSH: sin `providers:` en {ruta}; no lo toco"
                );
            }
            PasoDsh::Mostrar(bloque) => {
                let _ = writeln!(salida, "{}", primeros(bloque, VISTA));
            }
            PasoDsh::Escribir {
                ruta,
                perfil,
                actual,
                nuevo,
            } => {
                if actual == nuevo {
                    let _ = writeln!(salida, "  DSH ({perfil}): ya estaba al día");
                    continue;
                }
                if let Err(e) = sustituir(ruta, nuevo) {
                    return fallar(&e);
                }
                let _ = writeln!(
                    salida,
                    "  DSH ({perfil}): {} modelos en dsh-local",
                    cat.len()
                );
            }
        }
    }
    ExitCode::SUCCESS
}

/// `respaldo(ruta)` y `open(ruta, "w").write(nuevo)`: una sola copia `.bak-locales` (la del cambio
/// anterior, con los permisos y las fechas del original, como `shutil.copy2`) y el texto nuevo.
fn sustituir(ruta: &str, nuevo: &str) -> Result<(), String> {
    let origen = Path::new(ruta);
    let destino = format!("{ruta}.bak-locales");
    std::fs::copy(origen, &destino).map_err(|e| lectura::error_so(&e, origen))?;
    let datos = std::fs::metadata(origen).map_err(|e| lectura::error_so(&e, origen))?;
    let fechas = std::fs::FileTimes::new()
        .set_accessed(
            datos
                .accessed()
                .map_err(|e| lectura::error_so(&e, origen))?,
        )
        .set_modified(
            datos
                .modified()
                .map_err(|e| lectura::error_so(&e, origen))?,
        );
    std::fs::File::options()
        .write(true)
        .open(&destino)
        .and_then(|f| f.set_times(fechas))
        .and_then(|()| {
            std::fs::set_permissions(
                &destino,
                std::fs::Permissions::from_mode(datos.permissions().mode()),
            )
        })
        .map_err(|e| lectura::error_so(&e, Path::new(&destino)))?;
    std::fs::write(origen, nuevo).map_err(|e| lectura::error_so(&e, origen))
}

fn fallar(motivo: &str) -> ExitCode {
    let _ = writeln!(std::io::stderr().lock(), "{NOMBRE}: {motivo}");
    ExitCode::FAILURE
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::{Modelo, bloque_dsh, ventana};

    fn mapa(v: &serde_json::Value) -> serde_json::Map<String, serde_json::Value> {
        v.as_object().cloned().unwrap_or_default()
    }

    #[test]
    fn la_ventana_sigue_a_int_de_python() {
        assert_eq!(ventana(&mapa(&json!({}))), Some(32768));
        assert_eq!(
            ventana(&mapa(&json!({"ventana_harness": 0, "contexto": 8192}))),
            Some(8192)
        );
        assert_eq!(ventana(&mapa(&json!({"ventana_harness": 40.9}))), Some(40));
        assert_eq!(ventana(&mapa(&json!({"contexto": true}))), Some(1));
        assert_eq!(ventana(&mapa(&json!({"contexto": false}))), Some(32768));
        assert_eq!(ventana(&mapa(&json!({"contexto": "4096"}))), None);
        assert_eq!(ventana(&mapa(&json!({"contexto": [1]}))), None);
    }

    #[test]
    fn la_salida_redondea_hacia_abajo_como_la_division_entera() {
        let m = |ventana| Modelo {
            ident: "x".into(),
            vision: false,
            ventana,
        };
        assert_eq!(m(-5).salida(), -3);
        assert_eq!(m(9).salida(), 4);
        assert_eq!(m(131_072).salida(), 32768);
    }

    #[test]
    fn el_bloque_anida_compat_y_esfuerzos_dos_niveles_bajo_el_id() {
        let cat = [Modelo {
            ident: "hy4-flash".into(),
            vision: true,
            ventana: 65536,
        }];
        let l = bloque_dsh(&cat, "  ", "http://127.0.0.1:8798/v1");
        assert!(l.contains(&"      - id: hy4-flash".to_owned()));
        assert!(l.contains(&"          supportsStore: false".to_owned()));
        assert!(l.contains(&"          low: low".to_owned()));
        assert!(l.contains(&"        name: \"Hy4 Flash (local · texto y visión)\"".to_owned()));
        assert_eq!(
            l.last().map(String::as_str),
            Some("  # <<< locales:modelos <<<")
        );
    }
}
