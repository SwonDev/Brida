//! `modelos-control estado` (y `modelos-control` sin nada): el JSON de cada modelo del catálogo
//! con su estado, su memoria y sus opciones, la memoria del sistema y los servidores sueltos. Es
//! el `estado()` de la barra, que mira los procesos con `ps` y `lsof`.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo::{registro, ruta_registro_json};
use brida_nucleo::motores::decisiones;
use brida_nucleo::motores::deteccion::ruta_registro;
use brida_nucleo::tabla_procesos::OpcionesPs;
use brida_nucleo::{
    Entorno, RutasBrida, equipo_remoto, frases, json_py, memoria, memoria_sistema, montajes,
};
use serde_json::{Map, Value, json};

use super::servidores::{
    Instancia, Servidor, catalogo, dueno, instancias, modelo_de, nombre_bonito, ocupado, propio,
    puerto, salud, servicio_activo, servidores, sin_dueno,
};
use super::{linea, preparar};

/// `TAMANOS`: los contextos que el menú ofrece.
pub(super) const TAMANOS: &[i64] = &[131_072, 262_144, 524_288, 1_048_576];

/// `NOMBRES_HARNESS`: cómo se llama en el menú quien usa cada instancia.
const NOMBRES_HARNESS: &[(&str, &str)] = &[
    ("mcode", "MiniMax Code · OpenCode"),
    ("omp", "OMP"),
    ("gentle-shell", "Gentle Shell"),
    ("programar", "Hermes"),
    ("dsh", "DeepSeek Harness"),
];

/// `nombre_harness()`: cómo se llama en pantalla quien usa cada instancia.
pub(super) fn nombre_harness(nombre: &str) -> String {
    nombre_en(Entorno::del_proceso().ok().as_ref(), nombre)
}

/// `studio` es la instancia que atiende al segundo equipo, que se llama como diga la configuración.
fn nombre_en(entorno: Option<&Entorno>, nombre: &str) -> String {
    if nombre == "studio"
        && let Some(entorno) = entorno
    {
        return equipo_remoto::nombre_visible(entorno);
    }
    NOMBRES_HARNESS
        .iter()
        .find(|(n, _)| *n == nombre)
        .map_or_else(|| nombre.to_owned(), |(_, bonito)| (*bonito).to_owned())
}

/// `ETIQUETAS_RAZONAMIENTO`, en el orden en que se recorren los niveles.
const ETIQUETAS_RAZONAMIENTO: &[(&str, &str)] = &[
    ("off", "Sin razonar"),
    ("minimal", "Mínimo"),
    ("low", "Bajo"),
    ("medium", "Medio"),
    ("high", "Alto"),
    ("xhigh", "Máximo"),
];

/// Responde `modelos-control` sin orden o `modelos-control estado`; cualquier otra orden sin
/// fila propia llega aquí y se declina (`None`), igual que lo que solo el original resuelve.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let estado = vec!["estado".to_owned()];
    let argumentos = if argumentos.is_empty() {
        &estado
    } else {
        argumentos
    };
    if argumentos != estado.as_slice() {
        return None;
    }
    let rutas = preparar(argumentos)?;
    let estado = estado_de(&rutas)?;
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), estado),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// `estado()`. `None` donde el original lanzaría o donde solo él da el mismo resultado.
fn estado_de(rutas: &RutasBrida) -> Option<Value> {
    let catalogo = catalogo(rutas)?;
    let instancias = instancias(rutas)?;
    let servidores = servidores(rutas, &OpcionesPs::default())?;
    let saludes: Vec<Option<Value>> = instancias.iter().map(|i| salud(i.puerto)).collect();
    // `h and h.get(…)` lanza con una respuesta verdadera que no es un objeto.
    let rara = saludes
        .iter()
        .flatten()
        .any(|h| json_py::verdadero(Some(h)) && !h.is_object());
    if rara && !catalogo.is_empty() {
        return None;
    }
    let bloqueados = motores_bloqueados(rutas)?;
    let mut idents: Vec<&String> = catalogo.keys().collect();
    idents.sort();
    let mut modelos = Vec::new();
    for ident in idents {
        let spec = catalogo.get(ident)?.as_object()?;
        let cargado = Cargado::de(ident, spec, &instancias, &saludes, &servidores);
        modelos.push(ficha(rutas, ident, spec, &cargado, &bloqueados)?);
    }
    let sueltos: Vec<Value> = sin_dueno(rutas, &catalogo, &instancias, &saludes, &servidores)
        .map(
            |s| json!({"pid": s.pid, "ram_gib": s.ram_gib, "orden": s.orden, "puertos": s.puertos}),
        )
        .collect();
    let ram = memoria_sistema::ram_total_gib();
    Some(json!({
        "wired_gib": memoria_sistema::wired_gib()?,
        "ram_total_gib": (ram != 0).then_some(ram)?,
        "modelos": modelos,
        "sueltos": sueltos,
    }))
}

/// Lo que un modelo tiene cargado ahora: si está activo, si trabaja, su memoria y quién lo usa.
struct Cargado {
    activo: bool,
    trabajando: bool,
    ram_gib: Option<f64>,
    usuarios: Vec<String>,
}

impl Cargado {
    fn de(
        ident: &str,
        spec: &Map<String, Value>,
        instancias: &[Instancia],
        saludes: &[Option<Value>],
        servidores: &[Servidor],
    ) -> Self {
        let suyas: Vec<(&Instancia, &Value)> = instancias
            .iter()
            .zip(saludes)
            .filter_map(|(i, h)| h.as_ref().map(|h| (i, h)))
            .filter(|(_, h)| modelo_de(Some(h)) == Some(ident))
            .collect();
        let usuarios = suyas
            .iter()
            .map(|(i, _)| nombre_harness(&i.nombre))
            .collect();
        let en_vuelo = suyas
            .iter()
            .any(|(_, h)| json_py::verdadero(h.get("en_vuelo")));
        // Chats a su servidor dedicado, que no cambian el modelo de ninguna instancia.
        let dedicado = saludes
            .iter()
            .any(|h| super::en_vuelo_dedicado(h.as_ref(), ident) > 0);
        if propio(spec) {
            let activo = servicio_activo(spec);
            return Self {
                activo,
                trabajando: activo && (ocupado(spec) || dedicado || en_vuelo),
                ram_gib: puerto(spec)
                    .and_then(|p| dueno(servidores, p))
                    .map(|s| s.ram_gib),
                usuarios,
            };
        }
        let mut ram = 0.0;
        for (instancia, _) in &suyas {
            if let Some(s) = dueno(servidores, instancia.backend) {
                ram += s.ram_gib;
            }
        }
        Self {
            activo: !suyas.is_empty(),
            trabajando: en_vuelo || dedicado,
            ram_gib: (ram != 0.0).then_some(ram),
            usuarios,
        }
    }
}

/// La ficha de un modelo en `estado()["modelos"]`.
fn ficha(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    cargado: &Cargado,
    bloqueados: &Map<String, Value>,
) -> Option<Value> {
    let motores = match spec.get("motores") {
        Some(Value::Object(motores)) => Some(motores),
        valor if !json_py::verdadero(valor) => None,
        // Una lista o un texto se ordenan y se consultan de otra forma: lo resuelve el original.
        _ => return None,
    };
    let mut nombres: Vec<&String> = motores.map_or_else(Vec::new, |m| m.keys().collect());
    nombres.sort();
    let suyos: Map<String, Value> = bloqueados
        .iter()
        .filter(|(motor, _)| motores.is_some_and(|m| m.contains_key(*motor)))
        .map(|(motor, motivo)| (motor.clone(), motivo.clone()))
        .collect();
    let razonamiento = match spec.get("razonamiento_defecto") {
        valor if json_py::verdadero(valor) => valor.cloned(),
        _ => Some(json!("auto")),
    };
    let opciones = memoria::opciones_contexto(rutas, spec, TAMANOS).ok()?;
    let campo = |clave: &str| spec.get(clave).cloned().unwrap_or(Value::Null);
    Some(json!({
        "id": ident,
        "nombre": nombre_bonito(rutas, ident),
        "motor": campo("motor"),
        "servidor_propio": propio(spec),
        "activo": cargado.activo,
        "trabajando": cargado.trabajando,
        "ram_gib": cargado.ram_gib,
        "usuarios": cargado.usuarios,
        "contexto": campo("contexto"),
        "vision": json_py::verdadero(spec.get("vision")),
        "opciones_contexto": opciones,
        "razonamiento": razonamiento,
        "razonamiento_forzar": json_py::verdadero(spec.get("razonamiento_forzar")),
        "niveles_razonamiento": niveles_razonamiento(spec)?,
        "motores": nombres,
        "motor_elegido": campo("motor_elegido"),
        "motores_bloqueados": suyos,
    }))
}

/// `niveles_razonamiento(spec)`: los niveles reales del modelo (valores distintos de su
/// plantilla) como `[clave, etiqueta]`. `None` con una plantilla o un mapa que no son objetos.
pub(super) fn niveles_razonamiento(spec: &Map<String, Value>) -> Option<Vec<[String; 2]>> {
    let vacio = Map::new();
    let plantilla = match spec.get("razonamiento_plantilla") {
        Some(Value::Object(p)) => p,
        valor if !json_py::verdadero(valor) => &vacio,
        _ => return None,
    };
    let mapa = match plantilla.get("mapa") {
        Some(Value::Object(m)) => m,
        valor if !json_py::verdadero(valor) => &vacio,
        _ => return None,
    };
    let mut vistos: Vec<&Value> = Vec::new();
    let mut niveles = Vec::new();
    for (clave, _) in ETIQUETAS_RAZONAMIENTO {
        let Some(valor) = mapa.get(*clave) else {
            continue;
        };
        let mut repetido = false;
        for visto in &vistos {
            repetido |= igual_py(visto, valor)?;
        }
        if repetido {
            continue;
        }
        // La clave que da nombre al nivel: la que coincide con el valor (Hy4: «high»), si existe.
        let nombre = match valor {
            Value::String(texto) if mapa.get(texto) == Some(valor) && etiqueta(texto).is_some() => {
                texto.as_str()
            }
            _ => clave,
        };
        let etiqueta = if valor == &Value::Bool(true) {
            "Activado"
        } else if valor == "none" {
            // Inkling: «Thinking effort level: 0», piensa poco pero no se apaga.
            "Esfuerzo 0 (piensa lo mínimo)"
        } else {
            etiqueta(nombre)?
        };
        vistos.push(valor);
        niveles.push([nombre.to_owned(), etiqueta.to_owned()]);
    }
    Some(niveles)
}

fn etiqueta(nivel: &str) -> Option<&'static str> {
    ETIQUETAS_RAZONAMIENTO
        .iter()
        .find(|(clave, _)| *clave == nivel)
        .map(|(_, etiqueta)| *etiqueta)
}

/// `a == b` de Python entre valores JSON: `True == 1 == 1.0`. `None` si comparar un entero
/// enorme con un flotante no se puede hacer exacto.
#[expect(clippy::float_cmp, reason = "Python compara los flotantes exactos")]
pub(super) fn igual_py(a: &Value, b: &Value) -> Option<bool> {
    let numero = |valor: &Value| match valor {
        Value::Bool(si) => Some(Numero::Entero(i64::from(*si))),
        Value::Number(n) => n
            .as_i64()
            .map(Numero::Entero)
            .or_else(|| n.as_f64().map(Numero::Real)),
        _ => None,
    };
    match (a, b) {
        (Value::Array(primera), Value::Array(segunda)) => {
            if primera.len() != segunda.len() {
                return Some(false);
            }
            let mut iguales = true;
            for (uno, otro) in primera.iter().zip(segunda) {
                iguales &= igual_py(uno, otro)?;
            }
            Some(iguales)
        }
        (Value::Object(primero), Value::Object(segundo)) => {
            if primero.len() != segundo.len() {
                return Some(false);
            }
            let mut iguales = true;
            for (clave, uno) in primero {
                iguales &= match segundo.get(clave) {
                    Some(otro) => igual_py(uno, otro)?,
                    None => false,
                };
            }
            Some(iguales)
        }
        _ => match (numero(a), numero(b)) {
            (Some(Numero::Entero(uno)), Some(Numero::Entero(otro))) => Some(uno == otro),
            (Some(Numero::Real(uno)), Some(Numero::Real(otro))) => Some(uno == otro),
            (Some(Numero::Entero(entero)), Some(Numero::Real(real)))
            | (Some(Numero::Real(real)), Some(Numero::Entero(entero))) => {
                Some(memoria::exacto(entero)? == real)
            }
            _ => Some(a == b),
        },
    }
}

/// Un número de JSON como lo compara Python.
enum Numero {
    Entero(i64),
    Real(f64),
}

/// `_motores_bloqueados()`: `{motor: motivo}` de los motores que aún no se pueden elegir (con un
/// bloqueo en pie que la persona no levantó, con síntomas, sin probar o en un almacenamiento que no
/// responde). `None` donde el original lanzaría.
pub(crate) fn motores_bloqueados(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let Ok(registro) = registro(rutas) else {
        return sin_registro(rutas);
    };
    let entorno = rutas.entorno();
    let raiz_de = |motor: &str, ficha: &Map<String, Value>| -> Option<String> {
        let raiz = match ficha.get("raiz") {
            valor if json_py::verdadero(valor) => json_py::str_py(valor)?,
            _ => format!("~/AI/runtimes/{motor}"),
        };
        Some(ruta_registro(rutas, &raiz))
    };
    let mut sin_acceso = Vec::new();
    for (motor, ficha) in &registro {
        let Some(ficha) = ficha.as_object() else {
            continue;
        };
        let actual = format!("{}/actual", raiz_de(motor, ficha)?);
        if montajes::inaccesible_sin_seguir(&actual, entorno.home_para_expandir(), entorno.cwd()) {
            sin_acceso.push(motor.as_str());
        }
    }
    let mut bloqueados = Map::new();
    for (motor, ficha) in &registro {
        let Some(ficha) = ficha.as_object() else {
            continue;
        };
        if !json_py::verdadero(ficha.get("bloqueo")) || sin_acceso.contains(&motor.as_str()) {
            continue;
        }
        if decisiones::bloqueo_vigente(&registro, motor).is_none()
            || decisiones::activa_autorizada(rutas, &registro, motor).ok()?
        {
            continue;
        }
        let issue = match ficha.get("bloqueo")?.as_object()?.get("issue") {
            Some(issue) => json_py::str_py(Some(issue))?,
            None => "una corrección del fabricante".to_owned(),
        };
        bloqueados.insert(motor.clone(), json!(format!("bloqueado hasta {issue}")));
    }
    for (motor, ficha) in &registro {
        let Some(ficha) = ficha.as_object() else {
            continue;
        };
        if !json_py::verdadero(ficha.get("raiz")) || sin_acceso.contains(&motor.as_str()) {
            continue;
        }
        let raiz = ruta_registro(rutas, &json_py::str_py(ficha.get("raiz"))?);
        if Path::new(&format!("{raiz}/.sintomas.json")).exists() {
            bloqueados.insert(
                motor.clone(),
                json!("bloqueado por síntomas de watchdog/IOGPU (decide el usuario)"),
            );
        } else if !es_enlace(&format!("{raiz}/actual")) {
            bloqueados.insert(motor.clone(), json!("sin probar todavía"));
        }
    }
    // El original los recorre como conjunto, en un orden que varía entre ejecuciones.
    for motor in sin_acceso {
        bloqueados.insert(
            motor.to_owned(),
            json!("no disponible: su almacenamiento no responde"),
        );
    }
    Some(bloqueados)
}

/// Sin registro legible el original no bloquea nada, salvo un JSON válido que no es un objeto
/// (lanza al recorrerlo) o uno que solo él lee.
fn sin_registro(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let texto = std::fs::read(ruta_registro_json(rutas))
        .ok()
        .and_then(|bytes| String::from_utf8(bytes).ok());
    match texto.map(|t| json_py::cargar(&t)) {
        Some(Err(Fallo::Original) | Ok(Some(_))) => None,
        _ => Some(Map::new()),
    }
}

/// `os.path.islink(ruta)`.
fn es_enlace(ruta: &str) -> bool {
    std::fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn niveles(mapa: &Value) -> Option<Vec<[String; 2]>> {
        let spec = json!({"razonamiento_plantilla": {"mapa": mapa}});
        niveles_razonamiento(spec.as_object()?)
    }

    fn par(nombre: &str, etiqueta: &str) -> [String; 2] {
        [nombre.to_owned(), etiqueta.to_owned()]
    }

    #[test]
    fn la_instancia_del_segundo_equipo_se_llama_como_en_la_configuracion() {
        let casa = std::env::temp_dir().join(format!("brida-equipo-{}", std::process::id()));
        let conf = casa.join(equipo_remoto::CONFIG);
        std::fs::create_dir_all(conf.parent().expect("tiene carpeta")).expect("crear carpeta");
        let ruta = casa.to_string_lossy().into_owned();
        let entorno = Entorno::nuevo(
            [
                ("HOME".to_owned(), ruta.clone()),
                ("BRIDA_IDIOMA_ORDEN".to_owned(), "es".to_owned()),
            ]
            .into(),
            ruta,
        );
        assert_eq!(nombre_en(Some(&entorno), "studio"), "Equipo remoto");
        std::fs::write(&conf, "taller\n").expect("escribir configuración");
        assert_eq!(nombre_en(Some(&entorno), "studio"), "taller");
        assert_eq!(nombre_en(Some(&entorno), "omp"), "OMP");
        std::fs::remove_dir_all(&casa).expect("borrar temporal");
    }

    #[test]
    fn los_niveles_repetidos_se_quedan_con_la_clave_que_los_nombra() {
        // Hy4: «medium» y «high» dan el mismo valor, que nombra a «high».
        let hy4 = json!({"off": false, "medium": "high", "high": "high"});
        assert_eq!(
            niveles(&hy4),
            Some(vec![par("off", "Sin razonar"), par("high", "Alto")])
        );
        let inkling = json!({"low": "none", "high": true});
        assert_eq!(
            niveles(&inkling),
            Some(vec![
                par("low", "Esfuerzo 0 (piensa lo mínimo)"),
                par("high", "Activado")
            ])
        );
        // `True == 1 == 1.0` en Python: un solo nivel.
        let numeros = json!({"off": 1, "low": true, "high": 1.0});
        assert_eq!(niveles(&numeros), Some(vec![par("off", "Sin razonar")]));
        assert_eq!(niveles(&json!(["off"])), None, "un mapa que no es objeto");
    }
}
