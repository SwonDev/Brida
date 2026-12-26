//! `modelos-control memoria calibrar --json-stdin` (`memoria.calibrar`): prepara la calibración
//! de la memoria de un modelo apagado. Valida la entrada, decide los contextos que se medirán
//! (los pedidos o, si no, unos que quepan con el techo de la guardia), calcula la huella que la
//! confirmación debe repetir y describe los efectos. Nunca calibra un modelo cargado: su memoria
//! se mide en vivo.
//!
//! Con `confirmacion` en la entrada, lanzar el trabajo (firmas, la cola de trabajos y el servidor
//! de prueba) es del original.

use std::fmt::Write as _;
use std::io::Read as _;
use std::process::ExitCode;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::memoria::{self, CONTEXTO_DEFECTO, ESCALERA, Medido};
use brida_nucleo::{RutasBrida, cantidades, hardware, json_py, memoria_sistema};
use serde_json::{Map, Value, json};
use sha2::{Digest as _, Sha256};

use super::{MAX_ENTRADA_B7, Respuesta, arrancar, entrada_objeto, responder};
use crate::http_local::{self, Peticion};
use crate::modelos_control::menu::estado_menu;
use crate::{otros_programas, py};

/// `CAMPOS_CALIBRAR`: lo único que admite la entrada.
const CAMPOS: [&str; 4] = ["version_contrato", "modelo", "contextos", "confirmacion"];
/// `TIPO`: el tipo del trabajo.
const TIPO: &str = "calibrar_memoria";
/// `LLENADO_TOKENS`: el relleno con que se mide el pico al generar.
const LLENADO_TOKENS: i64 = 4096;
/// Plazo de `/slots` en `_kv_en_uso`.
const ESPERA_SLOTS: Duration = Duration::from_millis(1500);
/// Lo más que se lee de `/slots`.
const TOPE_SLOTS: u64 = 4 * 1024 * 1024;

/// Responde `memoria calibrar --json-stdin` o declina (`None`): otra forma la rechaza el despacho
/// del original.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["calibrar".to_owned(), "--json-stdin".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = calibrar(&rutas);
    responder(&rutas, respuesta)
}

/// `calibrar(datos)`: la preparación, o el original si llega la confirmación de una preparada.
fn calibrar(rutas: &RutasBrida) -> Respuesta {
    let datos = match entrada_objeto(MAX_ENTRADA_B7) {
        Ok(datos) => datos,
        Err(respuesta) => return respuesta,
    };
    let (preparada, salida) = preparar(rutas, &datos)?;
    if preparada && datos.contains_key("confirmacion") {
        return Err(Fallo::Original);
    }
    Ok(salida)
}

/// `preparar_calibracion(datos)`: si quedó preparada y la salida.
fn preparar(
    rutas: &RutasBrida,
    datos: &Map<String, Value>,
) -> Result<(bool, Map<String, Value>), Fallo> {
    let campos_bien = datos.keys().all(|k| CAMPOS.contains(&k.as_str()))
        && json_py::igual_a_uno(datos.get("version_contrato"));
    if !campos_bien {
        let mensaje = "campos: version_contrato, modelo, contextos?, confirmacion?";
        return Ok((false, error(None, "entrada", mensaje)));
    }
    let Some(Value::String(ident)) = datos.get("modelo") else {
        return Ok((false, sin_modelo()));
    };
    let catalogo = catalogo_memoria(rutas)?;
    let spec = match catalogo.get(ident) {
        Some(Value::Object(spec))
            if !spec.is_empty() && spec.get("motor") != Some(&json!("externo")) =>
        {
            spec
        }
        _ => return Ok((false, sin_modelo())),
    };
    let vivo = en_vivo(rutas)?;
    if vivo.modelos.iter().any(|m| m.id == *ident) {
        let mensaje = "está cargado: su memoria se mide en vivo; se calibra cuando no lo esté";
        return Ok((false, no_disponible(ident, "cargado", mensaje)));
    }
    let perfil = hardware::perfil(rutas).ok_or(Fallo::excepcion())?;
    let techo = perfil.get("techo_wired_gib");
    let disponible = match vivo.wired_gib {
        Some(wired) if json_py::verdadero(techo) => Some(memoria::operando(techo)? - wired),
        _ => None,
    };
    let modelo = memoria::modelo(rutas, ident, spec)?;
    let tope = || {
        memoria::entero_o(
            &[spec.get("contexto_max"), spec.get("contexto")],
            CONTEXTO_DEFECTO,
        )
    };
    let contextos = match datos.get("contextos") {
        None | Some(Value::Null) => por_omision(tope()?, modelo.as_ref(), disponible),
        Some(pedidos) => {
            let Some(contextos) = pedidos_validos(pedidos)? else {
                let mensaje = format!("contextos: de 2 a 4 valores de {ESCALERA:?}");
                return Ok((false, error(None, "entrada", &mensaje)));
            };
            contextos
        }
    };
    let tope = tope()?;
    let contextos: Vec<i64> = contextos.into_iter().filter(|c| *c <= tope).collect();
    let Some(&mayor) = contextos.last().filter(|_| contextos.len() >= 2) else {
        let mensaje = "no caben dos contextos distintos ahora sin desplazar a nadie";
        return Ok((false, no_disponible(ident, "no_cabe", mensaje)));
    };
    let motor = match spec.get("motor_elegido") {
        elegido if json_py::verdadero(elegido) => elegido.cloned(),
        _ => spec.get("motor").cloned(),
    }
    .unwrap_or(Value::Null);
    let huella = huella(ident, &motor, &contextos);
    let hasta = match modelo {
        Some(m) => cantidades::memoria(m.gib(memoria::exacto(mayor).ok_or(Fallo::Original)?), "es"),
        None => "?".to_owned(),
    };
    let lista: Vec<String> = contextos.iter().map(i64::to_string).collect();
    let efectos = [
        format!(
            "carga {ident} temporalmente en un servidor de prueba, una vez por contexto ({}); hasta ~{hasta}",
            lista.join(", ")
        ),
        "nunca desplaza ni corta a nadie: si un contexto no cabe, se omite".to_owned(),
        format!(
            "mide la huella del proceso tras cargar y su pico al generar 256 tokens con un relleno de hasta {LLENADO_TOKENS} tokens"
        ),
    ];
    let mut salida = base("preparado", Some(ident));
    salida.insert("motor".to_owned(), motor);
    salida.insert("contextos".to_owned(), json!(contextos));
    salida.insert("efectos".to_owned(), json!(efectos));
    salida.insert(
        "confirmacion".to_owned(),
        json!({"requerida": true, "huella": huella, "confirmado": false}),
    );
    Ok((true, salida))
}

/// `_contextos_por_omision`: 8192, el mayor que cabe y su mitad, los que están en la escalera y no
/// pasan del tope del modelo.
fn por_omision(tope: i64, modelo: Option<&Medido>, disponible: Option<f64>) -> Vec<i64> {
    let maximo = match (modelo, disponible) {
        (Some(m), Some(d)) => memoria::maximo_contexto(m, tope, d).unwrap_or(0),
        _ => 0,
    };
    let mut candidatos: Vec<i64> = [8192, maximo / 2, maximo]
        .into_iter()
        .filter(|c| ESCALERA.contains(c) && *c <= tope)
        .collect();
    candidatos.sort_unstable();
    candidatos.dedup();
    candidatos
}

/// Los contextos pedidos, ordenados y sin repetir, si son de 2 a 4 valores de la escalera; `None`
/// si no. Un flotante entero también está en la escalera para Python, pero acaba en la salida
/// escrito como flotante: lo resuelve el original.
fn pedidos_validos(pedidos: &Value) -> Result<Option<Vec<i64>>, Fallo> {
    let Value::Array(lista) = pedidos else {
        return Ok(None);
    };
    if !(2..=4).contains(&lista.len()) {
        return Ok(None);
    }
    let mut contextos = Vec::new();
    for c in lista {
        let Value::Number(n) = c else {
            return Ok(None);
        };
        match n.as_i64() {
            Some(c) if ESCALERA.contains(&c) => contextos.push(c),
            None if ESCALERA.iter().any(|e| memoria::exacto(*e) == n.as_f64()) => {
                return Err(Fallo::Original);
            }
            _ => return Ok(None),
        }
    }
    contextos.sort_unstable();
    contextos.dedup();
    Ok(Some(contextos))
}

/// `"sha256:" + sha256(json.dumps({accion, modelo, motor, contextos}, sort_keys=True))`.
fn huella(ident: &str, motor: &Value, contextos: &[i64]) -> String {
    let datos = json!({"accion": "memoria.calibrar", "modelo": ident, "motor": motor, "contextos": contextos});
    let texto = json_py::a_ascii(&json_py::volcar(&json_py::ordenar_claves(&datos)));
    let resumen = Sha256::digest(texto.as_bytes());
    let mut texto = "sha256:".to_owned();
    for b in resumen {
        let _ = write!(texto, "{b:02x}");
    }
    texto
}

/// `_salida_cal(estado, …)`: la salida con todos sus campos, en su orden.
fn base(estado: &str, modelo: Option<&str>) -> Map<String, Value> {
    let mut salida = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(1)),
        ("estado", json!(estado)),
        ("tipo", json!(TIPO)),
        ("job_id", Value::Null),
        ("modelo", json!(modelo)),
        ("motor", Value::Null),
        ("contextos", json!([])),
        ("efectos", json!([])),
        ("confirmacion", Value::Null),
        ("red", json!({"usa": false})),
        ("lee_llavero", json!(false)),
        ("error", Value::Null),
    ] {
        salida.insert(clave.to_owned(), valor);
    }
    salida
}

fn error(modelo: Option<&str>, codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut salida = base("error", modelo);
    salida.insert(
        "error".to_owned(),
        json!({"codigo": codigo, "mensaje": mensaje}),
    );
    salida
}

fn sin_modelo() -> Map<String, Value> {
    error(None, "modelo", "ese modelo no está en el catálogo local")
}

fn no_disponible(ident: &str, codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut salida = error(Some(ident), codigo, mensaje);
    salida.insert("estado".to_owned(), json!("no_disponible"));
    salida
}

/// `memoria.catalogo()`: las fichas del catálogo tal cual, solo las que son objetos. Sin catálogo
/// legible, vacío; con unos `modelos` que no son un objeto, el original lanza.
pub(super) fn catalogo_memoria(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let catalogo = match py::leer_json(rutas.catalogo())? {
        Some(Value::Object(raiz)) => match raiz.get("modelos") {
            None => raiz,
            Some(Value::Object(modelos)) => modelos.clone(),
            Some(_) => return Err(Fallo::excepcion()),
        },
        _ => Map::new(),
    };
    let mut modelos = catalogo
        .into_iter()
        .filter(|(_, spec)| spec.is_object())
        .collect();
    brida_nucleo::puertos::poner_vigentes(rutas, &mut modelos);
    Ok(modelos)
}

/// `en_vivo()` sin la RAM total ni la presión, que lee quien las usa: los modelos cargados y la
/// memoria cableada.
pub(super) struct EnVivo {
    pub(super) modelos: Vec<ModeloVivo>,
    /// Lo que ocupan los programas con un modelo que no abrió Brida.
    pub(super) ajenos_gib: f64,
    pub(super) wired_gib: Option<f64>,
}

/// Un modelo cargado de `en_vivo()["modelos"]`.
#[derive(Clone)]
pub(super) struct ModeloVivo {
    pub(super) id: String,
    /// `m.get("nombre") or m["id"]`.
    pub(super) nombre: Value,
    /// `huella_gib` del menú, tal cual.
    pub(super) huella: Value,
    /// `ram_gib or huella_gib`: la huella y los pesos que no cuenta.
    pub(super) ocupa: Value,
    /// `al_usar_gib`: lo que ocupará al contestar.
    pub(super) al_usar: Value,
    pub(super) trabajando: bool,
    pub(super) kv: Option<Kv>,
}

/// `_kv_en_uso(puerto)`: lo que dicen las ranuras de `/slots`.
#[derive(Clone, Copy)]
pub(super) struct Kv {
    tokens: i64,
    pub(super) n_ctx: Option<i64>,
    ranuras: usize,
    pub(super) prefill_tokens: Option<i64>,
}

impl Kv {
    pub(super) fn a_json(self) -> Value {
        json!({"tokens": self.tokens, "n_ctx": self.n_ctx, "ranuras": self.ranuras,
               "prefill_tokens": self.prefill_tokens})
    }
}

/// Con el modelo parado, macOS suelta los pesos que llama.cpp lee del disco y dejan de contar como
/// fijados; al volver a usarlo los necesita todos. Lo ocupado nunca es menos que lo que suman los
/// modelos encendidos, también los de otros programas, y lo que el sistema tiene fijado sin ninguno.
/// Eso último, `reposo`, solo se consulta si hay alguno: leerlo puede guardar el perfil del Mac.
pub(super) fn ocupado(
    wired: f64,
    modelos: &[ModeloVivo],
    ajenos: f64,
    reposo: impl FnOnce() -> Result<f64, Fallo>,
) -> Result<f64, Fallo> {
    let de_modelos = ajenos + memoria::suma(modelos.iter().filter_map(|m| m.ocupa.as_f64()));
    let minimo = if de_modelos == 0.0 {
        0.0
    } else {
        de_modelos + reposo()?
    };
    Ok(json_py::redondear(wired.max(minimo), 1))
}

/// `en_vivo()`: los modelos activos del menú; de los de llama.cpp con servidor compartido se lee
/// además la KV en uso.
pub(super) fn en_vivo(rutas: &RutasBrida) -> Result<EnVivo, Fallo> {
    let menu = estado_menu(rutas)?;
    let wired_gib = memoria_sistema::wired_gib();
    let catalogo = catalogo_memoria(rutas)?;
    let vacio = Map::new();
    let mut modelos = Vec::new();
    for m in menu.modelos.into_iter().filter(|m| m.activo) {
        let spec = catalogo
            .get(&m.id)
            .and_then(Value::as_object)
            .unwrap_or(&vacio);
        let kv = if spec.get("motor") == Some(&json!("llamacpp")) {
            let puerto = match spec.get("compartido") {
                Some(Value::Object(compartido)) => compartido.get("puerto"),
                otro if json_py::verdadero(otro) => return Err(Fallo::excepcion()),
                _ => None,
            };
            kv_en_uso(puerto)?
        } else {
            None
        };
        let nombre = match m.ficha.get("nombre") {
            Some(nombre) if json_py::verdadero(Some(nombre)) => nombre.clone(),
            _ => json!(m.id),
        };
        let huella = m.ficha.get("huella_gib").cloned().unwrap_or(Value::Null);
        modelos.push(ModeloVivo {
            nombre,
            ocupa: match m.ficha.get("ram_gib") {
                Some(ram) if json_py::verdadero(Some(ram)) => ram.clone(),
                _ => huella.clone(),
            },
            huella,
            al_usar: m.ficha.get("al_usar_gib").cloned().unwrap_or(Value::Null),
            trabajando: json_py::verdadero(m.ficha.get("trabajando")),
            kv,
            id: m.id,
        });
    }
    let ajenos = memoria::suma(
        otros_programas::ahora(rutas)?
            .iter()
            .map(|programa| programa.ram_gib),
    );
    Ok(EnVivo {
        wired_gib: wired_con_reposo(rutas, wired_gib, &modelos, ajenos)?,
        ajenos_gib: json_py::redondear(ajenos, 1),
        modelos,
    })
}

/// La memoria fijada con el suelo del sistema: solo cuando algo ocupa memoria se lee el perfil del
/// hardware (que se rehace si falta o caducó); sin ocupantes no se toca, como el original.
fn wired_con_reposo(
    rutas: &RutasBrida,
    wired: Option<f64>,
    modelos: &[ModeloVivo],
    ajenos: f64,
) -> Result<Option<f64>, Fallo> {
    let Some(wired) = wired else {
        return Ok(None);
    };
    Ok(Some(ocupado(wired, modelos, ajenos, || {
        let perfil = hardware::perfil(rutas).ok_or(Fallo::excepcion())?;
        match perfil.get("wired_reposo_gib") {
            valor if json_py::verdadero(valor) => memoria::operando(valor),
            _ => Ok(0.0),
        }
    })?))
}

/// `_kv_en_uso(puerto)`: lee `/slots` del llama-server y suma sus tokens. Sus `int()` van fuera
/// del `try` y pueden lanzar.
fn kv_en_uso(puerto: Option<&Value>) -> Result<Option<Kv>, Fallo> {
    let puerto = match puerto {
        Some(Value::Number(n)) => n.as_i64().ok_or(Fallo::Original)?,
        // `int()` de un texto que sea un número también abre la conexión: lo resuelve el original.
        Some(Value::String(texto)) if !texto.is_empty() => return Err(Fallo::Original),
        // Falso, `True` (el puerto 1) o algo que `int()` no convierte: no hay `/slots` que leer.
        _ => return Ok(None),
    };
    let Ok(puerto) = u16::try_from(puerto) else {
        return Ok(None);
    };
    if puerto == 0 {
        return Ok(None);
    }
    let peticion = Peticion::get("/slots", ESPERA_SLOTS);
    let Some((codigo, cuerpo)) = http_local::abrir(puerto, &peticion) else {
        return Ok(None);
    };
    let mut leido = Vec::new();
    if !(200..300).contains(&codigo) || cuerpo.take(TOPE_SLOTS).read_to_end(&mut leido).is_err() {
        return Ok(None);
    }
    let Some(Value::Array(ranuras)) = cargar_relajado(&leido)? else {
        return Ok(None);
    };
    let (mut tokens, mut n_ctx, mut prefill) = (0_i64, 0_i64, 0_i64);
    for ranura in ranuras.iter().filter_map(Value::as_object) {
        let siguiente = match ranura.get("next_token") {
            Some(Value::Array(lista)) if !lista.is_empty() => lista.first(),
            otro => otro,
        };
        let procesados = memoria::entero_o(&[ranura.get("n_prompt_tokens_cache")], 0)?
            .checked_add(memoria::entero_o(
                &[ranura.get("n_prompt_tokens_processed")],
                0,
            )?)
            .ok_or(Fallo::Original)?;
        let decodificados = match siguiente {
            Some(Value::Object(siguiente)) => memoria::entero_o(&[siguiente.get("n_decoded")], 0)?,
            otro if json_py::verdadero(otro) => return Err(Fallo::excepcion()),
            _ => 0,
        };
        tokens = tokens
            .checked_add(procesados)
            .and_then(|t| t.checked_add(decodificados))
            .ok_or(Fallo::Original)?;
        n_ctx = n_ctx.max(memoria::entero_o(&[ranura.get("n_ctx")], 0)?);
        // Leyendo el prompt: aún no genera.
        if json_py::verdadero(ranura.get("is_processing")) && decodificados == 0 {
            prefill = prefill.max(procesados);
        }
    }
    Ok(Some(Kv {
        tokens,
        n_ctx: (n_ctx != 0).then_some(n_ctx),
        ranuras: ranuras.len(),
        prefill_tokens: (prefill != 0).then_some(prefill),
    }))
}

/// `json.loads(bytes, strict=False)`: `None` si no lo lee. Los bytes en UTF-16 o UTF-32 y los
/// caracteres de control (que `strict=False` admite dentro de un texto) se derivan.
fn cargar_relajado(bytes: &[u8]) -> Result<Option<Value>, Fallo> {
    let ancho = bytes.starts_with(b"\xff\xfe")
        || bytes.starts_with(b"\xfe\xff")
        || (bytes.len() >= 4 || bytes.len() == 2) && (bytes[0] == 0 || bytes[1] == 0);
    if ancho {
        return Err(Fallo::Original);
    }
    let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes);
    let Ok(texto) = std::str::from_utf8(bytes) else {
        // `surrogatepass` lee los sustitutos codificados (que empiezan por 0xED).
        return if bytes.contains(&0xed) {
            Err(Fallo::Original)
        } else {
            Ok(None)
        };
    };
    match json_py::cargar(texto)? {
        None if texto.chars().any(char::is_control) => Err(Fallo::Original),
        valor => Ok(valor),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_contextos_pedidos_se_validan_como_python() {
        assert_eq!(
            pedidos_validos(&json!([16384, 8192])),
            Ok(Some(vec![8192, 16384]))
        );
        assert_eq!(pedidos_validos(&json!([8192, 8192])), Ok(Some(vec![8192])));
        assert_eq!(pedidos_validos(&json!([8192])), Ok(None));
        assert_eq!(pedidos_validos(&json!([8192, 1, 2, 3, 4])), Ok(None));
        assert_eq!(pedidos_validos(&json!([8192, 1000])), Ok(None));
        assert_eq!(pedidos_validos(&json!([8192, true])), Ok(None));
        assert_eq!(pedidos_validos(&json!([8192, 16384.5])), Ok(None));
        assert_eq!(
            pedidos_validos(&json!([8192, 16384.0])),
            Err(Fallo::Original)
        );
        assert_eq!(pedidos_validos(&json!("8192")), Ok(None));
    }

    #[test]
    fn por_omision_sin_memoria_queda_8192() {
        assert_eq!(por_omision(32768, None, Some(100.0)), vec![8192]);
        assert_eq!(por_omision(4096, None, None), Vec::<i64>::new());
    }

    #[test]
    fn por_omision_con_memoria_suma_el_maximo_y_su_mitad() {
        let m = Medido {
            base_gib: 1.0,
            kv_kib_por_token: 32.0,
            pico_generacion_gib: 0.5,
        };
        // A 131072 la KV son 4 GiB: 5,5 GiB caben en 6.
        assert_eq!(
            por_omision(1_048_576, Some(&m), Some(6.0)),
            vec![8192, 65536, 131_072]
        );
        assert_eq!(
            por_omision(32768, Some(&m), Some(1000.0)),
            vec![8192, 16384, 32768]
        );
    }

    #[test]
    fn un_flotante_empatado_se_redondea_como_python() {
        assert_eq!(format!("{:.1}", 12.25_f64), "12.2");
        assert_eq!(format!("{:.1}", 0.35_f64), "0.3");
        assert_eq!(format!("{:.1}", -0.04_f64), "-0.0");
    }

    fn rutas_de_prueba(nombre: &str) -> (RutasBrida, std::path::PathBuf) {
        let base =
            std::env::temp_dir().join(format!("brida-calibrar-{}-{nombre}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let home = base.join("home");
        let btmp = base.join("btmp");
        let prueba = btmp.join("pruebas-gestor").join("p");
        let datos = prueba.join("datos");
        let ordenes = base.join("ordenes");
        std::fs::create_dir_all(&home).expect("crear home");
        std::fs::create_dir_all(&datos).expect("crear datos");
        std::fs::create_dir_all(&ordenes).expect("crear ordenes");
        std::fs::write(ordenes.join("mcode-servidor"), "").expect("sembrar orden");
        let texto = |ruta: &std::path::Path| ruta.to_string_lossy().into_owned();
        let vars = std::collections::BTreeMap::from([
            ("HOME".to_owned(), texto(&home)),
            ("BRIDA_TMP".to_owned(), texto(&btmp)),
            ("GESTOR_PRUEBA".to_owned(), texto(&prueba)),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), texto(&datos)),
            ("GESTOR_BIN".to_owned(), texto(&ordenes)),
        ]);
        let entorno = brida_nucleo::Entorno::nuevo(vars, texto(&home));
        let rutas = RutasBrida::resolver(&entorno).expect("resolver rutas de prueba");
        (rutas, base)
    }

    #[test]
    fn en_vivo_sin_ocupantes_no_rehace_el_perfil_de_hardware() {
        let (rutas, base) = rutas_de_prueba("en-vivo-sin-ocupantes");
        let ruta = rutas.estado("hardware.json");
        std::fs::create_dir_all(
            std::path::Path::new(&ruta)
                .parent()
                .expect("carpeta de estado"),
        )
        .expect("crear estado");
        // Un perfil que hay que rehacer en cuanto se lee: si se mirara sin ocupantes, cambiaría en el disco.
        let estropeado = r#"{"version": 2, "ram_gib": "no es un número"}"#;
        std::fs::write(&ruta, estropeado).expect("sembrar");
        let intacto = || std::fs::read_to_string(&ruta).expect("perfil") == estropeado;
        let sin_ocupantes = wired_con_reposo(&rutas, Some(4.26), &[], 0.0);
        let sin_leer = intacto();
        let con_ajenos = wired_con_reposo(&rutas, Some(4.26), &[], 2.0);
        let leido = !intacto();
        let _ = std::fs::remove_dir_all(&base);
        assert_eq!(
            sin_ocupantes.expect("sin ocupantes no se lee el perfil"),
            Some(4.3)
        );
        assert!(sin_leer);
        assert!(
            con_ajenos.is_ok() && leido,
            "con algo ocupando memoria sí se lee"
        );
    }

    #[test]
    fn slots_relajado_y_sus_derivaciones() {
        assert_eq!(cargar_relajado(b"[1]"), Ok(Some(json!([1]))));
        assert_eq!(cargar_relajado(b"\xef\xbb\xbf[1]"), Ok(Some(json!([1]))));
        assert_eq!(cargar_relajado(b"no"), Ok(None));
        assert_eq!(cargar_relajado(b"\xff"), Ok(None));
        assert_eq!(cargar_relajado(b"[\"a\x01\"]"), Err(Fallo::Original));
        assert_eq!(cargar_relajado(b"\x00[\x001\x00]"), Err(Fallo::Original));
    }
}
