//! `eleccion_generacion.predeterminados`: el modelo y la plantilla que se usan en cada modo cuando
//! la persona no elige otra cosa. Es la regla del Estudio y del Asistente.

use std::cmp::Reverse;
use std::collections::HashSet;

use serde_json::{Map, Value, json};

/// `_CALIDADES`: de más a menos precisión; vale la primera que aparezca.
const CALIDADES: [(&str, u8); 15] = [
    ("fp32", 6),
    ("f32", 6),
    ("fp16", 5),
    ("f16", 5),
    ("fp8", 4),
    ("int8", 4),
    ("q8", 4),
    ("8bit", 4),
    ("q6", 3),
    ("6bit", 3),
    ("q5", 2),
    ("5bit", 2),
    ("q4", 1),
    ("int4", 1),
    ("4bit", 1),
];

/// `PREFERENCIA_STT`.
const PREFERENCIA_STT: [&str; 3] = ["voxtral-stt", "whisper-stt", "parakeet-stt"];
/// `FAMILIAS_CON_RELEVO`.
const FAMILIAS_CON_RELEVO: [&str; 3] = ["sd15", "sdxl", "flux"];

/// Un recurso, o ninguno si la plantilla no pide modelo, con una plantilla que lo usa.
type Par<'a> = (Option<&'a Value>, &'a Value);
/// `_orden`: menor es mejor.
type Orden<'a> = (
    bool,
    bool,
    usize,
    u8,
    bool,
    Reverse<u8>,
    bool,
    &'a str,
    &'a str,
);

/// `{"imagen.txt2img": {"modelo", "plantilla", "listo"}}` del contrato ya enriquecido.
pub(super) fn predeterminados(contrato: &Map<String, Value>) -> Value {
    let plantillas = lista(contrato.get("plantillas"));
    let recursos = lista(contrato.get("recursos"));
    let instalados: HashSet<&str> = recursos.iter().map(|r| texto(r, "id")).collect();
    let mut elegidos = Map::new();
    let mut vistos = HashSet::new();
    for plantilla in plantillas {
        let modo = (texto(plantilla, "tipo"), texto(plantilla, "modo"));
        if !vistos.insert(modo) {
            continue;
        }
        let mejor = candidatos(plantillas, recursos, modo)
            .into_iter()
            .min_by_key(|par| orden(*par, contrato, &instalados));
        if let Some((recurso, plantilla)) = mejor {
            let (sin_motor, sin_piezas, ..) = orden((recurso, plantilla), contrato, &instalados);
            elegidos.insert(
                format!("{}.{}", modo.0, modo.1),
                json!({
                    "modelo": recurso.map(|r| &r["id"]),
                    "plantilla": referencia(plantilla),
                    "listo": !sin_motor && !sin_piezas,
                }),
            );
        }
    }
    Value::Object(elegidos)
}

/// `candidatos`, sin ordenar.
fn candidatos<'a>(
    plantillas: &'a [Value],
    recursos: &'a [Value],
    (tipo, modo): (&str, &str),
) -> Vec<Par<'a>> {
    let del_modo: Vec<(String, &Value)> = plantillas
        .iter()
        .filter(|p| texto(p, "tipo") == tipo && texto(p, "modo") == modo)
        .map(|p| (referencia(p), p))
        .collect();
    let mut pares: Vec<Par<'_>> = Vec::new();
    for recurso in recursos {
        if texto(recurso, "carpeta") == "loras" || recurso["verificado"] == false {
            continue;
        }
        for clave in lista(recurso.get("plantillas")) {
            let plantilla = del_modo.iter().find(|(r, _)| clave == r.as_str());
            pares.extend(plantilla.map(|(_, p)| (Some(recurso), *p)));
        }
    }
    let sin_modelo = del_modo
        .iter()
        .filter(|(_, p)| p["requiere_modelo"] == false);
    pares.extend(sin_modelo.map(|(_, p)| (None, *p)));
    pares
}

fn orden<'a>(
    (recurso, plantilla): Par<'a>,
    contrato: &Map<String, Value>,
    instalados: &HashSet<&str>,
) -> Orden<'a> {
    let motor = texto(plantilla, "motor");
    let cabe =
        recurso.map(|r| &r["requisitos_por_plantilla"][texto(plantilla, "id")]["cabe_ahora"]);
    (
        contrato["motores"][motor]["instalado"] != true,
        faltan_piezas(recurso, plantilla, instalados),
        recomendacion(recurso, plantilla, contrato),
        match cabe.and_then(Value::as_bool) {
            Some(true) => 0,
            None => 1,
            Some(false) => 2,
        },
        recurso.is_some_and(|r| FAMILIAS_CON_RELEVO.contains(&texto(r, "familia"))),
        Reverse(recurso.map_or(0, calidad)),
        recurso.is_none(),
        recurso.map_or("", |r| texto(r, "nombre")),
        recurso.map_or("", |r| texto(r, "id")),
    )
}

fn calidad(recurso: &Value) -> u8 {
    let cuantizacion = texto(recurso, "cuantizacion").to_lowercase();
    CALIDADES
        .iter()
        .find(|(clave, _)| cuantizacion.contains(clave))
        .map_or(0, |(_, valor)| *valor)
}

/// Le falta un componente o una `LoRA` obligatoria.
fn faltan_piezas(recurso: Option<&Value>, plantilla: &Value, instalados: &HashSet<&str>) -> bool {
    recurso.is_some_and(|r| r["componentes"][referencia(plantilla)]["estado"] == "faltan")
        || lista(plantilla.get("loras_obligatorias"))
            .iter()
            .any(|lora| !instalados.contains(texto(lora, "id")))
}

/// 0 si es lo que Brida recomienda: la música, por la memoria de este Mac; la transcripción, por el
/// registro de motores.
fn recomendacion(
    recurso: Option<&Value>,
    plantilla: &Value,
    contrato: &Map<String, Value>,
) -> usize {
    if texto(plantilla, "modo") == "stt" {
        let id = texto(plantilla, "id");
        let puesto = PREFERENCIA_STT
            .iter()
            .position(|preferida| *preferida == id);
        return puesto.unwrap_or(PREFERENCIA_STT.len());
    }
    let motor = &contrato["recomendacion_musica"]["motor"];
    let recomendada = texto(plantilla, "tipo") == "musica"
        && !motor.is_null()
        && (plantilla["motor"] == *motor
            || (motor == "acestep"
                && recurso.is_some_and(|r| texto(r, "familia") == "ace_step15")));
    usize::from(!recomendada)
}

fn referencia(plantilla: &Value) -> String {
    format!("{}@v{}", texto(plantilla, "id"), plantilla["version"])
}

fn texto<'a>(valor: &'a Value, clave: &str) -> &'a str {
    valor.get(clave).and_then(Value::as_str).unwrap_or_default()
}

fn lista(valor: Option<&Value>) -> &[Value] {
    valor.and_then(Value::as_array).map_or(&[], Vec::as_slice)
}
