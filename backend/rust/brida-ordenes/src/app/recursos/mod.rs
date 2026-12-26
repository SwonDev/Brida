//! `modelos-control generar-recursos --json` (`generar.recursos_contrato`): lo que el Estudio puede
//! usar ya, con las plantillas versionadas y los motores instalados.
//!
//! El recorrido de recursos es el de `recursos_locales` y lo que se les añade, el de
//! [`enriquecer`]. La pila de `LoRA` de `MFLUX` pregunta a su `mflux-capabilities` ([`mflux`]) y
//! la comparativa STT mira lo instalado de Parakeet y Whisper ([`stt`]). Los requisitos de memoria
//! salen de [`memoria_generar`]. Deriva lo que pregunta a `ComfyUI` y la memoria en vivo con algún
//! chat cargado. El original atrapa cualquier excepción y la publica con su tipo: aquí sale la misma
//! cuando se sabe cuál es, y lo dudoso deriva.

use std::fmt::Write as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::{catalogo, deteccion};
use brida_nucleo::{RutasBrida, cantidades, hardware, json_py};
use serde_json::{Map, Value, json};
use sha2::{Digest as _, Sha256};

use super::recursos_locales::{self, Corte, Inventario};
use super::{Respuesta, arrancar, responder};
use crate::modelos_control::carpeta_paquete;

mod enriquecer;
pub(super) mod memoria_generar;
mod mflux;
mod predeterminados;
mod stt;

/// `generar.VERSION_CONTRATO`.
const VERSION_CONTRATO: i64 = 1;
/// `generar.MOTORES`, en su orden.
const MOTORES: [&str; 10] = [
    "comfyui",
    "mflux",
    "mlx-audio",
    "parakeet-mlx",
    "seed-vc",
    "idol-sdk",
    "trellis-silicon",
    "acemusic",
    "magenta-rt",
    "sculta",
];
/// `generar.MAX_ENTRADA_BYTES`.
const MAX_ENTRADA_BYTES: i64 = 32 * 1024 * 1024;
/// `generar.CONSENTIMIENTOS`.
const CONSENTIMIENTOS: [&str; 2] = ["propia", "autorizada"];
/// Las claves que la plantilla publica tal cual, en su orden.
const CLAVES_TAL_CUAL: [&str; 14] = [
    "id",
    "version",
    "motor",
    "nombre",
    "tipo",
    "modo",
    "familias",
    "descripcion",
    "descripcion_en",
    "descripcion_zh",
    "modelo_recomendado",
    "admite_negativo",
    "parametros",
    "sha256",
];
/// Atiende `generar-recursos --json`; cualquier otra forma la responde el original.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = contrato(&rutas);
    responder(&rutas, respuesta)
}

/// `recursos_contrato()`.
pub(super) fn contrato(rutas: &RutasBrida) -> Respuesta {
    let inv = Inventario::de(rutas)?;
    let mut lista = match recursos_locales::recursos(&inv) {
        Ok(lista) => lista,
        Err(Corte::Excepcion(tipo)) => return Ok(error_de_recursos(tipo)),
        Err(Corte::Derivar) => return Err(Fallo::Original),
    };
    let todas = plantillas()?;
    let tpl = todas.iter().map(publicar).collect::<Result<Vec<_>, _>>()?;
    match enriquecer::completar(&inv, &mut lista, &todas, &tpl) {
        Ok(()) => {}
        Err(Corte::Excepcion(tipo)) => return Ok(error_de_recursos(tipo)),
        Err(Corte::Derivar) => return Err(Fallo::Original),
    }
    let registro = catalogo::registro(rutas).map_err(|_| Fallo::Original)?;
    // Todo lo que puede derivar va antes de la sonda de MFLUX, que crea sus carpetas y escribe
    // su caché: el original no debe encontrar nada hecho.
    let mut instalados = Vec::with_capacity(MOTORES.len());
    for motor in MOTORES {
        let binario = deteccion::binario(rutas, &registro, motor).map_err(|_| Fallo::Original)?;
        let version =
            deteccion::version_instalada(rutas, &registro, motor).map_err(|_| Fallo::Original)?;
        instalados.push((motor, binario, version));
    }
    let comparativa = stt::comparativa(&inv, &registro)?;
    let binario_mflux = instalados
        .iter()
        .find(|(motor, ..)| *motor == "mflux")
        .and_then(|(_, binario, _)| binario.as_deref());
    let sonda = mflux::Sonda::preparar(rutas, &registro, binario_mflux, mflux::lanzar)
        .map_err(|_| Fallo::Original)?;
    let mut motores = Map::new();
    for (motor, binario, version) in instalados {
        let mut ficha = Map::new();
        ficha.insert("instalado".to_owned(), Value::Bool(binario.is_some()));
        ficha.insert("version".to_owned(), json!(version));
        if motor == "mflux" {
            let (aplica, pila) = match sonda.pila_lora(&todas) {
                Ok(pila) => pila,
                Err(Corte::Excepcion(tipo)) => return Ok(error_de_recursos(tipo)),
                Err(Corte::Derivar) => return Err(Fallo::Original),
            };
            ficha.insert("aplica_lora".to_owned(), Value::Bool(aplica));
            ficha.insert("pila_lora".to_owned(), Value::Object(pila));
        } else {
            let aplica = todas.iter().any(|p| {
                json_py::verdadero(p.get("admite_loras")) && p.get("motor") == Some(&json!(motor))
            });
            ficha.insert("aplica_lora".to_owned(), Value::Bool(aplica));
        }
        motores.insert(motor.to_owned(), Value::Object(ficha));
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    salida.insert(
        "recursos".to_owned(),
        Value::Array(lista.into_iter().map(Value::Object).collect()),
    );
    salida.insert("plantillas".to_owned(), Value::Array(tpl));
    salida.insert("motores".to_owned(), Value::Object(motores));
    salida.insert(
        "limites".to_owned(),
        json!({"entrada_bytes_max": MAX_ENTRADA_BYTES, "entradas_raiz": rutas.generaciones()}),
    );
    salida.insert("comparativa_stt".to_owned(), comparativa);
    salida.insert(
        "recomendacion_musica".to_owned(),
        recomendacion_musica(hardware::ram_gib()),
    );
    salida.insert(
        "tiempo_real_magenta".to_owned(),
        tiempo_real_magenta(rutas)?,
    );
    salida.insert("error".to_owned(), Value::Null);
    let elegidos = predeterminados::predeterminados(&salida);
    salida.insert("predeterminados".to_owned(), elegidos);
    Ok(salida)
}

/// `recomendacion_musica(ram_gib)`: ACE Music v1 Flash entero, por etapas o ACE-Step 1.5 según la
/// RAM; sin medida fiable no se recomienda nada.
fn recomendacion_musica(ram_gib: f64) -> Value {
    const STREAMED_GIB: f64 = 25.0;
    const POR_ETAPAS_GIB: f64 = 20.0;
    let (motor, modo, motivo) = if ram_gib <= 0.0 {
        (
            None,
            None,
            "sin medida fiable de RAM; no se recomienda modelo de música".to_owned(),
        )
    } else if ram_gib >= STREAMED_GIB {
        (
            Some("acemusic"),
            Some("streamed"),
            format!(
                "ACE Music v1 Flash cabe en streamed ({} medidos en un M5 Max)",
                cantidades::memoria(STREAMED_GIB, "es")
            ),
        )
    } else if ram_gib >= POR_ETAPAS_GIB {
        (
            Some("acemusic"),
            Some("staged"),
            "ACE Music v1 Flash por etapas: el LM se descarga antes del audio (pico ~17 GB)"
                .to_owned(),
        )
    } else {
        (
            Some("acestep"),
            None,
            format!(
                "ACE Music v1 Flash no cabe con {} de RAM; ACE-Step 1.5 sí",
                cantidades::memoria(ram_gib, "es")
            ),
        )
    };
    json!({"motor": motor, "modo": modo, "motivo": motivo})
}

/// `tiempo_real_medido()`: sin `magenta-rt-tiempo-real.json` en la biblioteca, `None`. Con él, el
/// original compara su `maquina` con `socket.gethostname()` y lo publica tal cual: deriva.
fn tiempo_real_magenta(rutas: &RutasBrida) -> Result<Value, Fallo> {
    let ruta = format!("{}/magenta-rt-tiempo-real.json", rutas.nvme());
    if Path::new(&ruta).is_file() {
        return Err(Fallo::Original);
    }
    Ok(Value::Null)
}

/// El contrato con el que el original responde a una excepción: vacío y con su tipo.
fn error_de_recursos(tipo: &str) -> Map<String, Value> {
    let valor = json!({
        "version_contrato": VERSION_CONTRATO, "recursos": [], "plantillas": [], "motores": {},
        "error": {"codigo": "recursos", "mensaje": format!("no se pudieron leer los recursos ({tipo})")},
    });
    match valor {
        Value::Object(m) => m,
        _ => Map::new(),
    }
}

/// `plantillas()`: las plantillas versionadas del paquete, por nombre de archivo, con el sha256
/// de su archivo. Lo que `json.loads` o el formato de `f"{id}@v{version}.json"` resolverían de otro
/// modo, deriva.
fn plantillas() -> Result<Vec<Map<String, Value>>, Fallo> {
    let paquete = carpeta_paquete().ok_or(Fallo::Original)?;
    plantillas_de(&format!("{paquete}/plantillas_generacion"))
}

/// [`plantillas`] de una carpeta concreta.
fn plantillas_de(carpeta: &str) -> Result<Vec<Map<String, Value>>, Fallo> {
    if !Path::new(carpeta).is_dir() {
        return Ok(Vec::new());
    }
    let mut nombres = Vec::new();
    for entrada in std::fs::read_dir(carpeta).map_err(|_| Fallo::Original)? {
        let entrada = entrada.map_err(|_| Fallo::Original)?;
        nombres.push(
            entrada
                .file_name()
                .into_string()
                .map_err(|_| Fallo::Original)?,
        );
    }
    nombres.sort();
    let mut todas = Vec::new();
    for nombre in nombres {
        if !nombre_de_plantilla(&nombre)? {
            continue;
        }
        let crudo = std::fs::read(format!("{carpeta}/{nombre}")).map_err(|_| Fallo::Original)?;
        let Some(Value::Object(mut p)) = cargar_bytes(&crudo)? else {
            return Err(Fallo::Original);
        };
        if !es_su_archivo(&p, &nombre)?
            || !MOTORES.iter().any(|m| p.get("motor") == Some(&json!(m)))
        {
            continue;
        }
        p.insert("sha256".to_owned(), Value::from(hex_sha256(&crudo)));
        todas.push(p);
    }
    Ok(todas)
}

/// `re.fullmatch(r"[a-z0-9-]+@v\d+\.json", nombre)`; un dígito que no es ASCII (`\d` de Python
/// los admite) deriva.
fn nombre_de_plantilla(nombre: &str) -> Result<bool, Fallo> {
    let Some(base) = nombre.strip_suffix(".json") else {
        return Ok(false);
    };
    let Some((id, version)) = base.split_once("@v") else {
        return Ok(false);
    };
    let id_bien = !id.is_empty()
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
    if !id_bien || version.is_empty() {
        return Ok(false);
    }
    if version.bytes().all(|b| b.is_ascii_digit()) {
        return Ok(true);
    }
    if version.chars().all(char::is_numeric) {
        return Err(Fallo::Original);
    }
    Ok(false)
}

/// `f"{p.get('id')}@v{p.get('version')}.json" == nombre` con un id de texto y una versión entera;
/// un id o una versión que Python formatearía en algo que podría coincidir (un entero, un texto)
/// deriva, y lo que nunca coincide (`None`, booleanos, flotantes, listas) se salta.
fn es_su_archivo(p: &Map<String, Value>, nombre: &str) -> Result<bool, Fallo> {
    match (p.get("id"), p.get("version")) {
        (Some(Value::String(id)), Some(Value::Number(v))) if v.is_i64() || v.is_u64() => {
            Ok(format!("{id}@v{v}.json") == nombre)
        }
        (Some(Value::String(_) | Value::Number(_)), Some(Value::String(_) | Value::Number(_))) => {
            Err(Fallo::Original)
        }
        _ => Ok(false),
    }
}

/// `json.loads(bytes)` de un archivo UTF-8 sin BOM; lo demás (otras codificaciones, BOM, lo que
/// no es JSON: el original lanza) deriva.
fn cargar_bytes(crudo: &[u8]) -> Result<Option<Value>, Fallo> {
    if crudo.starts_with(b"\xef\xbb\xbf") || crudo.contains(&0) {
        return Err(Fallo::Original);
    }
    let texto = std::str::from_utf8(crudo).map_err(|_| Fallo::Original)?;
    match json_py::cargar(texto)? {
        Some(valor) => Ok(Some(valor)),
        None => Err(Fallo::Original),
    }
}

fn hex_sha256(datos: &[u8]) -> String {
    let mut texto = String::with_capacity(64);
    for b in Sha256::digest(datos) {
        let _ = write!(texto, "{b:02x}");
    }
    texto
}

/// La plantilla tal como la publica el contrato (`tpl` de `recursos_contrato`).
fn publicar(p: &Map<String, Value>) -> Result<Value, Fallo> {
    let valor = |clave: &str| p.get(clave).cloned().unwrap_or(Value::Null);
    let si = |clave: &str| Value::Bool(json_py::verdadero(p.get(clave)));
    let mut t = Map::new();
    for clave in CLAVES_TAL_CUAL {
        t.insert(clave.to_owned(), valor(clave));
    }
    t.insert("admite_loras".to_owned(), si("admite_loras"));
    for clave in ["requiere_modelo", "requiere_prompt"] {
        t.insert(
            clave.to_owned(),
            p.get(clave).cloned().unwrap_or(Value::Bool(true)),
        );
    }
    t.insert("carpeta_modelo".to_owned(), valor("carpeta_modelo"));
    for clave in ["loras_obligatorias", "loras_recomendadas"] {
        t.insert(clave.to_owned(), lista_de(p.get(clave), Value::is_object)?);
    }
    t.insert(
        "entradas_requeridas".to_owned(),
        lista_de(p.get("entradas_requeridas"), |_| true)?,
    );
    for clave in [
        "requiere_texto_referencia",
        "admite_instrucciones",
        "requiere_letra",
        "requiere_consentimiento",
    ] {
        t.insert(clave.to_owned(), si(clave));
        if clave == "requiere_letra" {
            let admite =
                json_py::verdadero(p.get("admite_letra")) || json_py::verdadero(p.get(clave));
            t.insert("admite_letra".to_owned(), Value::Bool(admite));
        }
    }
    let consentimientos: &[&str] = if json_py::verdadero(p.get("requiere_consentimiento")) {
        &CONSENTIMIENTOS
    } else {
        &[]
    };
    t.insert("consentimientos".to_owned(), json!(consentimientos));
    t.insert("componentes".to_owned(), componentes(p.get("componentes"))?);
    let lora_clase = if json_py::verdadero(p.get("lora_clase")) {
        valor("lora_clase")
    } else if json_py::verdadero(p.get("admite_loras")) {
        json!("LoraLoader")
    } else {
        Value::Null
    };
    t.insert("lora_clase".to_owned(), lora_clase);
    t.insert(
        "restricciones".to_owned(),
        lista_de(p.get("restricciones"), Value::is_array)?,
    );
    t.insert(
        "lora_modelos".to_owned(),
        lora_modelos(p.get("lora_modelos"))?,
    );
    t.insert("fps".to_owned(), fps(p)?);
    t.insert("flujo_oficial".to_owned(), valor("flujo_oficial"));
    t.insert("controlnet".to_owned(), valor("controlnet"));
    t.insert("modelo_fijo".to_owned(), valor("modelo_fijo"));
    t.insert("modelo_oficial".to_owned(), valor("modelo_oficial"));
    t.insert("medida".to_owned(), valor("medida"));
    Ok(Value::Object(t))
}

/// `[f(x) for x in (valor or [])]` con `f` = `dict`, `list` o la identidad: una lista cuyos
/// elementos cumplen `forma`. Otra forma (un texto daría sus letras, un objeto sus claves) deriva.
fn lista_de(valor: Option<&Value>, forma: fn(&Value) -> bool) -> Result<Value, Fallo> {
    match valor {
        v if !json_py::verdadero(v) => Ok(json!([])),
        Some(Value::Array(lista)) if lista.iter().all(forma) => Ok(Value::Array(lista.clone())),
        _ => Err(Fallo::Original),
    }
}

/// `componentes` de la plantilla: carpeta (obligatoria), familia, contenido, nombres oficiales,
/// codificador y forma de la firma.
fn componentes(valor: Option<&Value>) -> Result<Value, Fallo> {
    let piezas = match valor {
        v if !json_py::verdadero(v) => return Ok(json!({})),
        Some(Value::Object(piezas)) => piezas,
        _ => return Err(Fallo::Original),
    };
    let mut salida = Map::new();
    for (nombre, pieza) in piezas {
        let Value::Object(pieza) = pieza else {
            return Err(Fallo::Original);
        };
        let carpeta = pieza.get("carpeta").ok_or(Fallo::Original)?;
        let campo = |clave: &str| pieza.get(clave).cloned().unwrap_or(Value::Null);
        let mut c = Map::new();
        c.insert("carpeta".to_owned(), carpeta.clone());
        c.insert("familia".to_owned(), campo("familia"));
        c.insert("contiene".to_owned(), campo("contiene"));
        c.insert(
            "oficiales".to_owned(),
            lista_de(pieza.get("oficiales"), |_| true)?,
        );
        c.insert("te_modelo".to_owned(), campo("te_modelo"));
        c.insert("firma_forma".to_owned(), campo("firma_forma"));
        salida.insert(nombre.clone(), Value::Object(c));
    }
    Ok(Value::Object(salida))
}

/// `lora_modelos`: `{destino: {"familias": [...]}}` si la plantilla lo declara, o `None`.
fn lora_modelos(valor: Option<&Value>) -> Result<Value, Fallo> {
    let destinos = match valor {
        v if !json_py::verdadero(v) => return Ok(Value::Null),
        Some(Value::Object(destinos)) => destinos,
        _ => return Err(Fallo::Original),
    };
    let mut salida = Map::new();
    for (destino, conf) in destinos {
        let familias = match conf.get("familias") {
            Some(Value::Array(familias)) => familias.clone(),
            _ => return Err(Fallo::Original),
        };
        salida.insert(destino.clone(), json!({"familias": familias}));
    }
    Ok(Value::Object(salida))
}

/// `fps_de_plantilla(p)`: el `fps` positivo de primer nivel o el del nodo `CreateVideo`, como
/// flotante.
fn fps(p: &Map<String, Value>) -> Result<Value, Fallo> {
    let positivo = |v: Option<&Value>| {
        v.and_then(Value::as_f64)
            .filter(|f| *f > 0.0)
            .map(Value::from)
    };
    if let Some(f) = positivo(p.get("fps")) {
        return Ok(f);
    }
    let nodos = match p.get("grafo") {
        v if !json_py::verdadero(v) => return Ok(Value::Null),
        Some(Value::Object(nodos)) => nodos,
        _ => return Err(Fallo::Original),
    };
    for nodo in nodos.values() {
        let Value::Object(nodo) = nodo else {
            continue;
        };
        if nodo.get("class_type") != Some(&json!("CreateVideo")) {
            continue;
        }
        let fps = match nodo.get("inputs") {
            v if !json_py::verdadero(v) => None,
            Some(Value::Object(entradas)) => entradas.get("fps"),
            _ => return Err(Fallo::Original),
        };
        if let Some(f) = positivo(fps) {
            return Ok(f);
        }
    }
    Ok(Value::Null)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn nombres_de_plantilla_como_el_patron() {
        assert_eq!(nombre_de_plantilla("flux-txt2img@v1.json"), Ok(true));
        assert_eq!(nombre_de_plantilla("a-1@v12.json"), Ok(true));
        assert_eq!(nombre_de_plantilla("A@v1.json"), Ok(false));
        assert_eq!(nombre_de_plantilla("a@v.json"), Ok(false));
        assert_eq!(nombre_de_plantilla("a@v1.json.bak"), Ok(false));
        assert_eq!(nombre_de_plantilla("a@v1x.json"), Ok(false));
        assert_eq!(nombre_de_plantilla("a@v١.json"), Err(Fallo::Original));
    }

    #[test]
    fn solo_las_plantillas_de_un_motor_conocido_con_su_sha() {
        let carpeta = std::env::temp_dir().join(format!("brida-plantillas-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).unwrap();
        let escribir =
            |nombre: &str, texto: &str| std::fs::write(carpeta.join(nombre), texto).unwrap();
        escribir(
            "b@v1.json",
            r#"{"id": "b", "version": 1, "motor": "comfyui", "sha256": "viejo"}"#,
        );
        escribir("a@v1.json", r#"{"id": "a", "version": 1, "motor": "otro"}"#);
        escribir(
            "c@v2.json",
            r#"{"id": "c", "version": 1, "motor": "mflux"}"#,
        );
        escribir("notas.txt", "x");
        let todas = plantillas_de(carpeta.to_str().unwrap()).unwrap();
        std::fs::remove_dir_all(&carpeta).unwrap();
        assert_eq!(todas.len(), 1);
        assert_eq!(todas[0].get("id"), Some(&json!("b")));
        let sha =
            hex_sha256(br#"{"id": "b", "version": 1, "motor": "comfyui", "sha256": "viejo"}"#);
        assert_eq!(todas[0].get("sha256"), Some(&json!(sha)));
        let claves: Vec<&String> = todas[0].keys().collect();
        assert_eq!(claves, ["id", "version", "motor", "sha256"]);
    }

    #[test]
    fn publica_con_los_valores_por_defecto_del_original() {
        let Value::Object(p) = json!({"id": "x", "version": 1, "admite_loras": 1}) else {
            unreachable!()
        };
        let Value::Object(t) = publicar(&p).unwrap() else {
            unreachable!()
        };
        assert_eq!(t.get("admite_loras"), Some(&json!(true)));
        assert_eq!(t.get("requiere_modelo"), Some(&json!(true)));
        assert_eq!(t.get("requiere_prompt"), Some(&json!(true)));
        assert_eq!(t.get("lora_clase"), Some(&json!("LoraLoader")));
        assert_eq!(t.get("consentimientos"), Some(&json!([])));
        assert_eq!(t.get("fps"), Some(&Value::Null));
        let Value::Object(p) = json!({"requiere_modelo": 0, "grafo": {"1": {"class_type": "CreateVideo", "inputs": {"fps": 16}}}})
        else {
            unreachable!()
        };
        let Value::Object(t) = publicar(&p).unwrap() else {
            unreachable!()
        };
        assert_eq!(t.get("requiere_modelo"), Some(&json!(0)));
        assert_eq!(t.get("fps"), Some(&json!(16.0)));
    }

    #[test]
    fn el_archivo_es_el_de_su_id_y_version() {
        let p = |id: Value, v: Value| {
            let mut m = Map::new();
            m.insert("id".to_owned(), id);
            m.insert("version".to_owned(), v);
            m
        };
        assert_eq!(
            es_su_archivo(&p(json!("a"), json!(1)), "a@v1.json"),
            Ok(true)
        );
        assert_eq!(
            es_su_archivo(&p(json!("a"), json!(2)), "a@v1.json"),
            Ok(false)
        );
        assert_eq!(
            es_su_archivo(&p(json!("a"), json!("1")), "a@v1.json"),
            Err(Fallo::Original)
        );
        assert_eq!(
            es_su_archivo(&p(Value::Null, json!(1)), "a@v1.json"),
            Ok(false)
        );
    }
}
