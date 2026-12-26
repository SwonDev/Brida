//! `motores-registro-actualizar` (`backend/bin`): la pasada horaria que mantiene al día los motores
//! del registro.
//!
//! Rust atiende la pasada de todas las horas: el candado compartido con `aplicar`, la adopción de
//! lo legado, la consulta del canal de cada motor y su anotación (al día, congelada, Beta que no
//! retrocede, sin red) y la comprobación de que no hay ningún ausente que restaurar.
//!
//! Lo que instala o prueba sigue en Python: las guardas de ocupado y memoria, la autorización por
//! elemento con firmas, el humo y `aplicar` para los ausentes. Por eso la pasada se planifica sin
//! efectos y, si hace falta cualquiera de esas ramas, suelta el candado y declina al original
//! antes de anotar nada. El único efecto previo es la adopción de lo legado, que es idempotente:
//! sus avisos de adopción se emiten aquí y el original no los repite.

use std::fs::DirBuilder;
use std::io::Write as _;
use std::os::unix::fs::DirBuilderExt as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::motores::barra;
use brida_nucleo::motores::decisiones;
use brida_nucleo::motores::externo::EjecutorReal;
use brida_nucleo::motores::instalar::{Contexto, Plataforma};
use brida_nucleo::motores::legado::adoptar_legados;
use brida_nucleo::motores::red::{Consultas, RedReal};
use brida_nucleo::motores::versiones::OFICIO;
use brida_nucleo::motores::{
    ErrorMotor, ModoCanal, base_identidad, carpeta, clave_version, congelada, etiqueta_estable,
    registro, retrocede_de_previa, sin_v, version_instalada, vetos_vencidos,
};
use brida_nucleo::util;
use brida_nucleo::{Cerrojo, Error, RutasBrida, json_py};
use serde_json::{Map, Value};

use super::reconciliar::estado_con;

/// El orden en que `aplicar` restaura los ausentes (`ORDEN_RESTAURACION`).
const ORDEN_RESTAURACION: [&str; 14] = [
    "llamacpp-prism",
    "sushi",
    "omlx",
    "mlx-vlm",
    "haru-mlx",
    "mflux",
    "mlx-audio",
    "comfyui",
    "seed-vc",
    "idol-sdk",
    "acestep",
    "ollama",
    "mtplx",
    "sd-cpp",
];

const EN_MARCHA: &str =
    "motores del registro: ya hay una actualización en marcha; esta pasada no se repite";

/// Cómo acaba la pasada.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Desenlace {
    /// La atendió Rust con este código de salida.
    Hecha(u8),
    /// Necesita una rama que sigue en Python: responde el original.
    Declina,
}

/// Lo que la pasada hará si no declina, en orden.
enum Paso {
    Linea(String),
    Anotar {
        ident: String,
        campos: Map<String, Value>,
    },
}

/// Punto de entrada: sin argumentos propios, como el original (que no lee `argv`).
pub(crate) fn ejecutar(_argumentos: &[String]) -> Option<ExitCode> {
    // Las rutas como al importar `gestor_modelos` desde `backend/bin`; si no resuelven, el original tampoco importa: sale con error, como los
    // actualizadores.
    let Some(rutas) = crate::paquete::rutas("motores-registro-actualizar") else {
        return Some(ExitCode::FAILURE);
    };
    let reg = registro(&rutas).ok()?;
    let plataforma = Plataforma::actual();
    let ctx = Contexto {
        rutas: &rutas,
        red: &RedReal,
        ejecutor: &EjecutorReal,
        raiz_cache: None,
        al_progreso: None,
        plataforma: &plataforma,
    };
    let mut salida = Vec::new();
    let desenlace = pasada(&ctx, &reg, &mut salida);
    // Lo que ya se decidió emitir (la pasada atendida o los avisos de adopción) sale antes de
    // derivar, para que el original no lo repita ni se pierda.
    let mut stdout = std::io::stdout().lock();
    let _ = stdout.write_all(&salida);
    let _ = stdout.flush();
    match desenlace {
        Desenlace::Hecha(codigo) => Some(ExitCode::from(codigo)),
        Desenlace::Declina => None,
    }
}

/// `ruta_candado()`: el candado de la pasada, el mismo que toma `aplicar`.
pub(crate) fn ruta_candado(rutas: &RutasBrida) -> String {
    let base = rutas.prueba().unwrap_or_else(|| rutas.home());
    Path::new(base)
        .join(".local/state/harness-mantenimiento/locks/motores-registro-actualizar.lock")
        .to_string_lossy()
        .into_owned()
}

/// La pasada entera, con su salida en `salida`. Si declina, el candado ya está suelto y `salida`
/// solo lleva los avisos de adopción.
pub(crate) fn pasada(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    salida: &mut Vec<u8>,
) -> Desenlace {
    let rutas = ctx.rutas;
    let ruta = ruta_candado(rutas);
    if crear_carpeta_candado(Path::new(&ruta)).is_err() {
        return Desenlace::Declina;
    }
    let candado = match Cerrojo::intentar(Path::new(&ruta)) {
        Ok(candado) => candado,
        Err(Error::CerrojoOcupado { .. }) => {
            linea(salida, EN_MARCHA);
            return Desenlace::Hecha(0);
        }
        Err(_) => return Desenlace::Declina,
    };
    let Ok(avisos) = adoptar_legados(ctx, reg) else {
        return Desenlace::Declina;
    };
    let consultas = Consultas::new(rutas, reg, ctx.red);
    consultas.limpiar_cache_canal();
    let plan = planificar(rutas, reg, &consultas).filter(|_| !hay_ausente_restaurable(rutas, reg));
    let Some(pasos) = plan else {
        drop(candado);
        declinar(salida, &avisos);
        return Desenlace::Declina;
    };
    for aviso in &avisos {
        linea(salida, aviso);
    }
    for paso in pasos {
        match paso {
            Paso::Linea(texto) => linea(salida, &texto),
            Paso::Anotar { ident, campos } => {
                // El original no atiende este fallo (sale con su traza): rehace las anotaciones,
                // que son idempotentes, y falla a su manera.
                if barra::anotar(rutas, &ident, campos).is_err() {
                    drop(candado);
                    declinar(salida, &avisos);
                    return Desenlace::Declina;
                }
            }
        }
    }
    drop(candado);
    Desenlace::Hecha(0)
}

/// Deja en `salida` solo las adopciones, ya hechas: los avisos de «no se adopta todavía» y el
/// resto de la pasada los repite el original.
fn declinar(salida: &mut Vec<u8>, avisos: &[String]) {
    salida.clear();
    for aviso in avisos
        .iter()
        .filter(|a| a.ends_with("adoptada como instalación del registro"))
    {
        linea(salida, aviso);
    }
}

/// `os.makedirs(dirname(CANDADO), mode=0o700, exist_ok=True)`: el modo solo en la última carpeta.
fn crear_carpeta_candado(candado: &Path) -> std::io::Result<()> {
    let Some(carpeta) = candado.parent() else {
        return Ok(());
    };
    if let Some(padre) = carpeta.parent() {
        std::fs::create_dir_all(padre)?;
    }
    match DirBuilder::new().mode(0o700).create(carpeta) {
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists && carpeta.is_dir() => {
            Ok(())
        }
        otro => otro,
    }
}

fn linea(salida: &mut Vec<u8>, texto: &str) {
    salida.extend_from_slice(texto.as_bytes());
    salida.push(b'\n');
}

/// El bucle de `_pasada` sin efectos: `None` en cuanto un motor necesita instalar o reprobar, o si
/// algo falla de una forma que el original no atiende (y que reproducirá él).
fn planificar(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    consultas: &Consultas<'_>,
) -> Option<Vec<Paso>> {
    let estado_actual = barra::leer(rutas)?;
    if revision_avisos_pendiente(rutas, reg)? {
        return None;
    }
    let mut pasos = Vec::new();
    for (ident, valor) in reg {
        let m = valor.as_object()?;
        if m.get("gestion").and_then(Value::as_str) != Some("registro") {
            continue;
        }
        let Some(actual) = version_instalada(rutas, reg, ident).ok()? else {
            continue;
        };
        if por_comprobar(rutas, reg, ident)? {
            return None;
        }
        if !decisiones::de(rutas, ident).is_empty() {
            // La persona decidió usar una versión: el original la conserva y avisa, o retira la
            // decisión si ya no tiene ningún veto que suspender.
            return None;
        }
        let nombre = m.get("nombre").and_then(Value::as_str)?;
        let reprobable = json_py::verdadero(m.get("humo")) && !congelado(m)?;
        let nueva = match consultas.ultima_version(ident, ModoCanal::Estable) {
            Ok(nueva) => nueva,
            Err(error) => {
                pasos.push(Paso::Linea(format!(
                    "{nombre}: no se puede consultar su última versión ({error})"
                )));
                if reprobable {
                    pasos.extend(sin_reprueba(rutas, ident, m, &actual, nombre)?);
                }
                continue;
            }
        };
        let version = nueva.get("version").and_then(Value::as_str)?.to_owned();
        let canal = nueva.get("canal").cloned().unwrap_or(Value::Null);
        // `datos.setdefault(motor, {})` debe poder actualizarse; si no, el original falla.
        if estado_actual.get(ident).is_some_and(|f| !f.is_object()) {
            return None;
        }
        let mut campos = Map::new();
        campos.insert("instalada".to_owned(), Value::from(actual.as_str()));
        campos.insert("publicada".to_owned(), Value::from(version.as_str()));
        campos.insert("canal".to_owned(), canal.clone());
        pasos.push(Paso::Anotar {
            ident: ident.clone(),
            campos,
        });
        let congelada_canal = canal.as_str() == Some("congelada");
        if version == actual {
            let estado = if congelada_canal {
                format!("congelada ({})", json_py::str_py(nueva.get("motivo"))?)
            } else {
                "al día".to_owned()
            };
            pasos.push(Paso::Linea(format!("{nombre} {actual} {estado}")));
            if reprobable {
                pasos.extend(sin_reprueba(rutas, ident, m, &actual, nombre)?);
            }
            continue;
        }
        if congelada_canal {
            let motivo = json_py::str_py(nueva.get("motivo"))?;
            pasos.push(Paso::Linea(format!(
                "{nombre}: congelada en {version} ({motivo}); sigo con {actual}"
            )));
            continue;
        }
        if retrocede_de_previa(&actual, &version) {
            pasos.push(Paso::Linea(format!(
                "{nombre}: sigues en la Beta {actual}; la estable {version} es anterior"
            )));
            continue;
        }
        // Hay una versión nueva: autorización, guardas y humo siguen en Python.
        return None;
    }
    Some(pasos)
}

/// Si algún motor con entorno Python instalado no ha revisado sus avisos de seguridad hoy, la
/// pasada la hace Python, que consulta OSV y anota el resultado en `motores-instalados.json`.
fn revision_avisos_pendiente(rutas: &RutasBrida, reg: &Map<String, Value>) -> Option<bool> {
    let mut con_entorno = Vec::new();
    for (ident, valor) in reg {
        let m = valor.as_object()?;
        let Some(gestion) = m.get("gestion").and_then(Value::as_str) else {
            continue;
        };
        if !matches!(gestion, "registro" | "actualizador") {
            continue;
        }
        let base = carpeta(rutas, reg, ident).ok()?;
        if !tiene_entorno_python(&base) {
            continue;
        }
        con_entorno.push(ident.clone());
    }
    if con_entorno.is_empty() {
        return Some(false);
    }
    let archivo = rutas.estado("motores-instalados.json");
    let instalados = match std::fs::read(&archivo) {
        Ok(bytes) => match serde_json::from_slice::<Value>(&bytes) {
            Ok(Value::Object(mapa)) => mapa,
            _ => return Some(false),
        },
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Map::new(),
        Err(_) => return Some(false),
    };
    let ahora = ahora_s();
    for ident in con_entorno {
        match instalados.get(&ident) {
            Some(Value::Object(ficha)) => {
                let marca = ficha.get("avisos_revision_s").and_then(Value::as_u64);
                if marca.is_none_or(|marca| revision_vencida(marca, ahora)) {
                    return Some(true);
                }
            }
            Some(_) => {}
            None => return Some(true),
        }
    }
    Some(false)
}

fn tiene_entorno_python(base: &str) -> bool {
    let actual = Path::new(base).join("actual");
    actual.join("requisitos.lock").is_file() || contiene_site_packages(&actual, 0)
}

/// Las mismas formas de entorno que recorre Python: `site-packages` con `dist-info` a pocos
/// niveles (entorno propio, `venv`, python empaquetado como el de Splash).
fn contiene_site_packages(carpeta: &Path, profundidad: u32) -> bool {
    let Ok(lectura) = std::fs::read_dir(carpeta) else {
        return false;
    };
    let mut hijos: Vec<_> = lectura.filter_map(Result::ok).collect();
    hijos.sort_by_key(std::fs::DirEntry::file_name);
    for hijo in hijos {
        if !hijo.file_type().is_ok_and(|tipo| tipo.is_dir()) {
            continue;
        }
        let nombre = hijo.file_name();
        let nombre = nombre.to_string_lossy();
        if nombre == "site-packages" {
            if tiene_dist_info(&hijo.path()) {
                return true;
            }
            continue;
        }
        if profundidad + 1 >= 5 {
            continue;
        }
        let candidata = profundidad == 0
            || matches!(nombre.as_ref(), "lib" | "lib64" | "venv" | ".venv")
            || nombre.starts_with("python");
        if candidata && contiene_site_packages(&hijo.path(), profundidad + 1) {
            return true;
        }
    }
    false
}

fn tiene_dist_info(carpeta: &Path) -> bool {
    let Ok(lectura) = std::fs::read_dir(carpeta) else {
        return false;
    };
    lectura.filter_map(Result::ok).any(|entrada| {
        entrada
            .file_name()
            .to_string_lossy()
            .ends_with(".dist-info")
            && entrada.path().is_dir()
    })
}

fn ahora_s() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |duracion| duracion.as_secs())
}

fn revision_vencida(marca: u64, ahora: u64) -> bool {
    let segundos = |s| std::time::Duration::from_secs(s).as_secs_f64();
    !util::reciente(segundos(marca), 86_400.0, segundos(ahora))
}

/// `prueba_oficio.por_comprobar(ident)`: un motor de Python del que nadie sabe si hace su trabajo.
/// Lo prueba, y lo rehace si hace falta, el original.
fn por_comprobar(rutas: &RutasBrida, reg: &Map<String, Value>, ident: &str) -> Option<bool> {
    let base = carpeta(rutas, reg, ident).ok()?;
    let activa = Path::new(&base).join("actual");
    Some(activa.join("requisitos.lock").is_file() && !activa.join(OFICIO).is_file())
}

/// `_reprobar_vetos` cuando no hay nada que reprobar: sus líneas (ninguna, o el aviso de vetos
/// ilegibles). `None` si hay un veto vencido que reprobar, porque eso instala.
fn sin_reprueba(
    rutas: &RutasBrida,
    ident: &str,
    m: &Map<String, Value>,
    actual: &str,
    nombre: &str,
) -> Option<Vec<Paso>> {
    let vencidos = match vetos_vencidos(rutas, ident, None) {
        Ok(vencidos) => vencidos,
        Err(error @ ErrorMotor::VetosIlegibles(_)) => {
            return Some(vec![Paso::Linea(format!("{nombre}: {error}"))]);
        }
        Err(_) => return None,
    };
    for veto in &vencidos {
        let causa = veto.get("causa").and_then(Value::as_str);
        if matches!(causa, Some("entorno" | "cve")) {
            continue;
        }
        if veto_reprobable(m, actual, veto)? {
            return None;
        }
    }
    Some(Vec::new())
}

/// `_veto_reprobable`: ¿es la versión vetada la que querría el canal?
fn veto_reprobable(
    m: &Map<String, Value>,
    actual: &str,
    veto: &Map<String, Value>,
) -> Option<bool> {
    let version = veto.get("version").and_then(Value::as_str)?;
    let vacio = Map::new();
    let origen = m.get("origen").and_then(Value::as_object).unwrap_or(&vacio);
    if origen.get("tipo").and_then(Value::as_str) == Some("github-commit") {
        let commit = json_py::str_py(origen.get("commit"))
            .filter(|_| json_py::verdadero(origen.get("commit")));
        let corto: String = commit.unwrap_or_default().chars().take(7).collect();
        return Some(base_identidad(version) == format!("c-{corto}"));
    }
    if json_py::verdadero(origen.get("version_fijada")) {
        let fijada = origen.get("version_fijada").and_then(Value::as_str)?;
        return Some(sin_v(version) == sin_v(fijada));
    }
    Some(etiqueta_estable(version) && clave_version(version) > clave_version(actual))
}

/// `_congelado`: una congelación con motivo manda; un origen ilegible también congela.
fn congelado(m: &Map<String, Value>) -> Option<bool> {
    match congelada(m.get("origen").and_then(Value::as_object), "es") {
        Ok(motivo) => Some(motivo.is_some()),
        Err(ErrorMotor::SinMotor(_)) => Some(true),
        Err(_) => None,
    }
}

/// `_reconciliar_ausentes` sin efectos: ¿hay un motor deseado y ausente que restaurar? También
/// declina (devuelve `true`) si el estado no se puede leer, porque el original lo informa.
fn hay_ausente_restaurable(rutas: &RutasBrida, reg: &Map<String, Value>) -> bool {
    let res = estado_con(rutas, || Ok(reg.clone()));
    if res.get("estado").and_then(Value::as_str) != Some("ok") {
        return true;
    }
    let Some(filas) = res.get("motores").and_then(Value::as_array) else {
        return true;
    };
    ORDEN_RESTAURACION.iter().any(|candidato| {
        filas.iter().filter_map(Value::as_object).any(|f| {
            f.get("id").and_then(Value::as_str) == Some(candidato)
                && json_py::verdadero(f.get("deseado"))
                && matches!(
                    f.get("estado").and_then(Value::as_str),
                    Some("ausente" | "incompleto")
                )
                && json_py::verdadero(f.get("reparable"))
        })
    })
}

/// La pasada con un registro y una red fijos, para el diferencial (`brida-prueba
/// registro-actualizar-json <backend> <registro> <red>`): vuelca `{"rc", "salida"}`, con `rc`
/// `"deriva"` si declina.
pub(crate) fn de_prueba(argumentos: &[String]) -> u8 {
    use brida_nucleo::Entorno;
    use brida_nucleo::motores::red::RedFija;
    use brida_nucleo::motores::registro_desde;

    let (Some(backend), Some(ruta_registro), Some(ruta_red)) =
        (argumentos.first(), argumentos.get(1), argumentos.get(2))
    else {
        return 2;
    };
    let Ok(entorno) = Entorno::del_proceso() else {
        return 2;
    };
    let Ok(rutas) = RutasBrida::resolver(&entorno.con_backend(backend.as_str())) else {
        return 2;
    };
    let Ok(reg) = registro_desde(&rutas, Path::new(ruta_registro)) else {
        return 2;
    };
    let respuestas = std::fs::read(ruta_red)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Map<String, Value>>(&bytes).ok())
        .unwrap_or_default();
    let red = RedFija { respuestas };
    let plataforma = Plataforma::actual();
    let ctx = Contexto {
        rutas: &rutas,
        red: &red,
        ejecutor: &EjecutorReal,
        raiz_cache: None,
        al_progreso: None,
        plataforma: &plataforma,
    };
    let mut salida = Vec::new();
    let rc = match pasada(&ctx, &reg, &mut salida) {
        Desenlace::Hecha(codigo) => Value::from(codigo),
        Desenlace::Declina => Value::from("deriva"),
    };
    let mut volcado = Map::new();
    volcado.insert("rc".to_owned(), rc);
    volcado.insert(
        "salida".to_owned(),
        Value::from(String::from_utf8_lossy(&salida).into_owned()),
    );
    rutas.limpiar_scratch_aislado();
    let mut stdout = std::io::stdout().lock();
    if writeln!(stdout, "{}", json_py::volcar(&Value::Object(volcado))).is_err() {
        return 1;
    }
    0
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::PathBuf;

    use brida_nucleo::Entorno;
    use brida_nucleo::motores::red::RedFija;
    use serde_json::json;

    use super::*;

    /// Carpeta temporal de la prueba, que se borra al soltarla.
    struct Temporal(PathBuf);

    impl Drop for Temporal {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn temporal(etiqueta: &str) -> Temporal {
        let ruta = std::env::temp_dir().join(format!(
            "brida-registro-{etiqueta}-{}-{:x}",
            std::process::id(),
            jiff::Timestamp::now().as_nanosecond()
        ));
        // INFALLIBLE: la carpeta temporal del sistema admite escritura en las pruebas.
        std::fs::create_dir_all(&ruta).expect("crear temporal");
        Temporal(ruta)
    }

    fn rutas(tmp: &Path) -> RutasBrida {
        let texto = |ruta: PathBuf| ruta.to_string_lossy().into_owned();
        let home = tmp.join("home");
        let prueba = tmp.join("btmp/pruebas-gestor/p");
        // INFALLIBLE: carpetas dentro del temporal de la prueba.
        std::fs::create_dir_all(prueba.join("datos")).expect("crear prueba");
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(&home).expect("crear home");
        let vars = BTreeMap::from([
            ("HOME".to_owned(), texto(home.clone())),
            ("BRIDA_TMP".to_owned(), texto(tmp.join("btmp"))),
            ("GESTOR_PRUEBA".to_owned(), texto(prueba.clone())),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), texto(prueba.join("datos"))),
        ]);
        // INFALLIBLE: un entorno de prueba completo siempre resuelve.
        RutasBrida::resolver(&Entorno::nuevo(vars, texto(home))).expect("resolver rutas")
    }

    fn correr(rutas: &RutasBrida, reg: &Map<String, Value>) -> (Desenlace, String) {
        let red = RedFija {
            respuestas: Map::new(),
        };
        let plataforma = Plataforma::actual();
        let ctx = Contexto {
            rutas,
            red: &red,
            ejecutor: &EjecutorReal,
            raiz_cache: None,
            al_progreso: None,
            plataforma: &plataforma,
        };
        let mut salida = Vec::new();
        let desenlace = pasada(&ctx, reg, &mut salida);
        (desenlace, String::from_utf8_lossy(&salida).into_owned())
    }

    fn objeto(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(mapa) => mapa,
            _ => Map::new(),
        }
    }

    #[test]
    fn con_el_candado_de_otra_pasada_no_se_repite() {
        let tmp = temporal("ocupado");
        let rutas = rutas(&tmp.0);
        let ruta = ruta_candado(&rutas);
        // INFALLIBLE: carpeta dentro del temporal.
        crear_carpeta_candado(Path::new(&ruta)).expect("carpeta del candado");
        // INFALLIBLE: nadie más tiene el candado de esta prueba.
        let _otra = Cerrojo::intentar(Path::new(&ruta)).expect("tomar candado");
        let (desenlace, salida) = correr(&rutas, &Map::new());
        assert_eq!(desenlace, Desenlace::Hecha(0));
        assert_eq!(salida, format!("{EN_MARCHA}\n"));
    }

    #[test]
    fn un_entorno_sin_su_trabajo_comprobado_es_del_original() {
        let tmp = temporal("oficio");
        let rutas = rutas(&tmp.0);
        let reg = objeto(json!({"demo": {"gestion": "registro"}}));
        // INFALLIBLE: el identificador es un nombre de carpeta válido.
        let activa = Path::new(&carpeta(&rutas, &reg, "demo").expect("carpeta")).join("actual");
        assert_eq!(por_comprobar(&rutas, &reg, "demo"), Some(false));
        // INFALLIBLE: carpeta dentro del temporal.
        std::fs::create_dir_all(&activa).expect("carpeta de la versión");
        std::fs::write(activa.join("requisitos.lock"), "a==1\n").expect("escribir lock");
        assert_eq!(por_comprobar(&rutas, &reg, "demo"), Some(true));
        std::fs::write(activa.join(OFICIO), "{}").expect("escribir oficio");
        assert_eq!(por_comprobar(&rutas, &reg, "demo"), Some(false));
    }

    #[test]
    fn al_declinar_el_candado_queda_suelto() {
        let tmp = temporal("declina");
        let rutas = rutas(&tmp.0);
        let estado = rutas.estado("estado.json");
        // INFALLIBLE: carpeta dentro del temporal.
        std::fs::create_dir_all(Path::new(&estado).parent().expect("padre")).expect("carpeta");
        // Un estado que es JSON pero no un objeto: el original falla y Rust se lo deja a él.
        std::fs::write(&estado, "[]").expect("escribir estado");
        let (desenlace, salida) = correr(&rutas, &Map::new());
        assert_eq!(desenlace, Desenlace::Declina);
        assert_eq!(salida, "");
        assert!(
            Cerrojo::intentar(Path::new(&ruta_candado(&rutas))).is_ok(),
            "el original debe poder tomar el candado"
        );
    }

    #[test]
    fn la_revision_de_avisos_vuelve_a_tocar_al_cumplir_un_dia() {
        assert!(!revision_vencida(1_000, 87_399));
        assert!(revision_vencida(1_000, 87_400));
        // La marca que otra pasada escribió justo después de leerse la hora cuenta como recién revisada.
        assert!(!revision_vencida(87_401, 87_400));
        assert!(revision_vencida(87_406, 87_400));
    }

    #[test]
    fn la_revision_de_avisos_incluye_splash_y_espera_a_que_venza_el_dia() {
        let tmp = temporal("avisos");
        let rutas = rutas(&tmp.0);
        let reg = objeto(json!({
            "mflux": {"gestion": "registro"},
            "splash": {"gestion": "actualizador"},
            "svc": {"gestion": "servicio"},
        }));
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(false));
        let mflux =
            Path::new(&carpeta(&rutas, &reg, "mflux").expect("carpeta mflux")).join("actual");
        let splash =
            Path::new(&carpeta(&rutas, &reg, "splash").expect("carpeta splash")).join("actual");
        // INFALLIBLE: carpetas dentro del temporal de la prueba.
        std::fs::create_dir_all(&mflux).expect("mflux");
        // INFALLIBLE: ídem.
        std::fs::write(mflux.join("requisitos.lock"), "a==1\n").expect("lock");
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(true));
        // Un servicio con lock no cuenta como entorno de la pasada del registro.
        let svc = Path::new(&carpeta(&rutas, &reg, "svc").expect("carpeta svc")).join("actual");
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(&svc).expect("svc");
        // INFALLIBLE: ídem.
        std::fs::write(svc.join("requisitos.lock"), "a==1\n").expect("lock svc");
        // Splash no tiene lock: su entorno va por los dist-info de site-packages.
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(&splash).expect("splash");
        assert!(!tiene_entorno_python(
            &carpeta(&rutas, &reg, "splash").expect("splash")
        ));
        let sitio = splash.join("splash/python/lib/python3.13/site-packages");
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(&sitio).expect("site-packages");
        assert!(!tiene_entorno_python(
            &carpeta(&rutas, &reg, "splash").expect("splash")
        ));
        // INFALLIBLE: ídem.
        std::fs::create_dir_all(sitio.join("pillow-13.0.0.dist-info")).expect("dist-info");
        assert!(tiene_entorno_python(
            &carpeta(&rutas, &reg, "splash").expect("splash")
        ));
        let archivo = rutas.estado("motores-instalados.json");
        // INFALLIBLE: padre dentro del temporal.
        std::fs::create_dir_all(Path::new(&archivo).parent().expect("padre")).expect("padre");
        let ahora = ahora_s();
        // INFALLIBLE: ídem.
        std::fs::write(
            &archivo,
            json!({
                "mflux": {"avisos_revision_s": ahora},
                "splash": {"avisos_revision_s": ahora},
            })
            .to_string(),
        )
        .expect("instalados");
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(false));
        // Falta la marca de Splash: hay que revisar.
        // INFALLIBLE: ídem.
        std::fs::write(
            &archivo,
            json!({"mflux": {"avisos_revision_s": ahora}}).to_string(),
        )
        .expect("instalados");
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(true));
        // Una ficha que no es objeto no la toca Python: no declina.
        // INFALLIBLE: ídem.
        std::fs::write(
            &archivo,
            json!({"mflux": {"avisos_revision_s": ahora}, "splash": [1]}).to_string(),
        )
        .expect("instalados");
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(false));
        // Un estado ilegible tampoco declina por esta rama.
        // INFALLIBLE: ídem.
        std::fs::write(&archivo, "{roto").expect("instalados");
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(false));
        // El estado ausente vuelve a pedir la revisión.
        let _ = std::fs::remove_file(&archivo);
        assert_eq!(revision_avisos_pendiente(&rutas, &reg), Some(true));
    }

    #[test]
    fn sin_nada_instalado_la_pasada_es_muda_y_suelta_el_candado() {
        let tmp = temporal("vacia");
        let rutas = rutas(&tmp.0);
        let (desenlace, salida) = correr(&rutas, &Map::new());
        assert_eq!(desenlace, Desenlace::Hecha(0));
        assert_eq!(salida, "");
        assert!(Cerrojo::intentar(Path::new(&ruta_candado(&rutas))).is_ok());
    }

    #[test]
    fn la_carpeta_del_candado_es_privada() {
        let tmp = temporal("modo");
        let candado = tmp.0.join("a/b/locks/x.lock");
        // INFALLIBLE: carpeta dentro del temporal.
        crear_carpeta_candado(&candado).expect("crear");
        let modo = std::fs::metadata(tmp.0.join("a/b/locks"))
            .expect("metadatos")
            .permissions()
            .mode();
        assert_eq!(modo & 0o777, 0o700);
        assert!(
            crear_carpeta_candado(&candado).is_ok(),
            "si ya existe, vale"
        );
    }

    #[test]
    fn el_veto_reprobable_es_el_que_querria_el_canal() {
        let veto = |v: &str| objeto(json!({"version": v}));
        let commit = objeto(json!({"origen": {"tipo": "github-commit", "commit": "abcdef0123"}}));
        assert_eq!(
            veto_reprobable(&commit, "c-0000000", &veto("c-abcdef0")),
            Some(true)
        );
        assert_eq!(
            veto_reprobable(&commit, "c-0000000", &veto("c-1234567")),
            Some(false)
        );
        let fijada = objeto(json!({"origen": {"tipo": "pypi", "version_fijada": "v1.2.0"}}));
        assert_eq!(
            veto_reprobable(&fijada, "1.0.0", &veto("1.2.0")),
            Some(true)
        );
        assert_eq!(
            veto_reprobable(&fijada, "1.0.0", &veto("1.3.0")),
            Some(false)
        );
        let libre = objeto(json!({"origen": {"tipo": "pypi"}}));
        assert_eq!(veto_reprobable(&libre, "1.0.0", &veto("1.1.0")), Some(true));
        assert_eq!(
            veto_reprobable(&libre, "1.1.0", &veto("1.0.0")),
            Some(false)
        );
        assert_eq!(
            veto_reprobable(&libre, "1.0.0", &veto("1.1.0rc1")),
            Some(false)
        );
    }
}
