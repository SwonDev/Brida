//! `settings.json` de Gentle Shell: modelo por defecto, niveles de razonamiento y reservas de
//! compactación de los modelos locales (antes `asegurar_settings` del original).

use std::path::Path;

use brida_nucleo::json_py;
use brida_nucleo::modelo_omision::{self, Uso};
use serde_json::{Map, Value, json};

use crate::harness_config::{Lectura, entero, lee_json, reserva};

use super::models::razonamiento_de;
use super::{Estado, Rutas, escribir_json, lee_objeto};

/// El proveedor local.
const PROVEEDOR: &str = "local";
/// La compactación que el original usa cuando el catálogo no trae la suya.
const COMPACTAR_DEFECTO: i64 = 98304;

/// Quita las entradas de los modelos locales que ya no están en el catálogo.
fn quitar_huerfanos(entradas: &mut Map<String, Value>, catalogo: &Map<String, Value>) {
    entradas.retain(|clave, _| {
        clave
            .split_once('/')
            .is_none_or(|(proveedor, ident)| proveedor != PROVEEDOR || catalogo.contains_key(ident))
    });
}

/// Escribe `settings.json` conservando lo que el usuario eliga, en el mismo orden de claves que el
/// original.
///
/// # Errors
///
/// Los de la lectura de `settings.json` y del [`escribir_json`] subyacente.
pub(crate) fn asegurar_settings(
    estado: &mut Estado,
    rutas: &Rutas,
    catalogo: &Map<String, Value>,
) -> Result<(), std::io::Error> {
    let ruta = format!("{}/settings.json", rutas.agente);
    let mut s = lee_objeto(&ruta)?;
    // Pi corta a los 5 min sin datos; una hora evita cortar las respuestas largas.
    // Se respeta cualquier valor elegido manualmente.
    s.entry("httpIdleTimeoutMs".to_owned())
        .or_insert(json!(3_600_000));

    // Modelo por defecto: solo si falta o apunta a un modelo local que ya no existe.
    let quitar = s.get("defaultProvider").and_then(Value::as_str) == Some(PROVEEDOR)
        && s.get("defaultModel")
            .is_none_or(|modelo| !es_clave(catalogo, modelo));
    if quitar {
        s.shift_remove("defaultModel");
    }
    if (!json_py::verdadero(s.get("defaultProvider")) || !json_py::verdadero(s.get("defaultModel")))
        && let Some(elegido) = modelo_omision::elegir(modelo_omision::fichas(catalogo), Uso::Chat)
    {
        s.insert(
            "defaultProvider".to_owned(),
            Value::String(PROVEEDOR.to_owned()),
        );
        s.insert("defaultModel".to_owned(), Value::String(elegido.to_owned()));
    }

    // Nivel de arranque de cada modelo; lo que guardes con Ctrl+S en /thinking se respeta.
    let niveles = s
        .entry("modelThinkingLevels".to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Some(niveles) = niveles.as_object_mut() else {
        return Err(std::io::Error::other("modelThinkingLevels no es un objeto"));
    };
    quitar_huerfanos(niveles, catalogo);
    for (ident, valor) in catalogo {
        // INFALIBLE: la precomprobación garantiza que cada entrada es un objeto.
        let Some(spec) = valor.as_object() else {
            continue;
        };
        let nivel = razonamiento_de(ident, spec)
            .get("nivel")
            .cloned()
            .unwrap_or(Value::Null);
        niveles
            .entry(format!("{PROVEEDOR}/{ident}"))
            .or_insert(nivel);
    }

    // Compactación: la misma reserva para todos los locales; se respeta lo que fije el usuario.
    let compaction = s
        .entry("compaction".to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Some(compaction) = compaction.as_object_mut() else {
        return Err(std::io::Error::other("compaction no es un objeto"));
    };
    let overrides = compaction
        .entry("modelOverrides".to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Some(overrides) = overrides.as_object_mut() else {
        return Err(std::io::Error::other("modelOverrides no es un objeto"));
    };
    quitar_huerfanos(overrides, catalogo);
    for (ident, valor) in catalogo {
        // INFALIBLE: la precomprobación garantiza que cada entrada es un objeto.
        let Some(spec) = valor.as_object() else {
            continue;
        };
        if json_py::verdadero(spec.get("ambiguo")) {
            continue;
        }
        let clave = format!("{PROVEEDOR}/{ident}");
        let compactar = spec
            .get("compactar_en")
            .map_or(Some(COMPACTAR_DEFECTO), entero);
        // INFALIBLE: la precomprobación garantiza que el número cabe en un entero de 64 bits.
        let Some(compactar) = compactar else {
            continue;
        };
        let Some(reserva) = reserva(spec, compactar) else {
            continue;
        };
        if reserva > 0 {
            let previos = match overrides.get(&clave) {
                Some(previo) if json_py::verdadero(Some(previo)) => previo.as_object().cloned(),
                _ => None,
            };
            let mut nuevo = Map::new();
            if let Some(previos) = previos {
                for (campo, valor) in previos {
                    nuevo.insert(campo, valor);
                }
            }
            nuevo.insert("reserveTokens".to_owned(), json!(reserva));
            overrides.insert(clave, Value::Object(nuevo));
        }
    }
    escribir_json(estado, &ruta, &Value::Object(s), None).map(|_| ())
}

/// Falso si `settings.json` se puede leer y usar como el original lo usa.
pub(crate) fn declina(ruta: &Path) -> bool {
    match lee_json(ruta) {
        Lectura::Ausente => false,
        Lectura::Error(_) | Lectura::Declina => true,
        Lectura::Datos(valor) => !valor.as_object().is_some_and(forma_fiel),
    }
}

/// La forma que el original exige sin que le quede traza: provider/modelo de texto, niveles y overrides de la forma esperada.
fn forma_fiel(s: &Map<String, Value>) -> bool {
    s.get("defaultProvider").is_none_or(Value::is_string)
        && s.get("defaultModel").is_none_or(Value::is_string)
        && s.get("modelThinkingLevels").is_none_or(Value::is_object)
        && s.get("compaction").is_none_or(|compaction| {
            compaction.as_object().is_some_and(|compaction| {
                compaction.get("modelOverrides").is_none_or(|overrides| {
                    overrides.as_object().is_some_and(|overrides| {
                        overrides
                            .values()
                            .all(|valor| valor.is_object() || !json_py::verdadero(Some(valor)))
                    })
                })
            })
        })
}

fn es_clave(catalogo: &Map<String, Value>, valor: &Value) -> bool {
    valor
        .as_str()
        .is_some_and(|clave| catalogo.contains_key(clave))
}

#[cfg(test)]
mod pruebas {
    use super::asegurar_settings;
    use serde_json::{Map, Value, json};
    use std::fs;
    use std::path::{Path, PathBuf};

    fn carpeta(nombre: &str) -> PathBuf {
        let carpeta = std::env::temp_dir().join(format!(
            "brida-gentle-settings-{}-{nombre}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&carpeta);
        fs::create_dir_all(&carpeta).expect("la carpeta de la prueba");
        carpeta
    }

    fn rutas_de(home: &str) -> super::super::Rutas {
        let entorno =
            brida_nucleo::Entorno::nuevo(std::collections::BTreeMap::new(), home.to_owned());
        super::super::Rutas::nuevas(&entorno)
    }

    fn ejecutar(carpeta: &Path, inicial: &Value, catalogo: &Map<String, Value>) -> Value {
        let rutas = rutas_de(&carpeta.to_string_lossy());
        fs::create_dir_all(&rutas.agente).expect("la carpeta del agente");
        let ruta = Path::new(&rutas.agente).join("settings.json");
        fs::write(&ruta, serde_json::to_string(inicial).expect("serializar"))
            .expect("escribir settings");
        let mut estado = super::super::Estado::nuevo(&rutas.home, super::super::Modo::Escribir);
        asegurar_settings(&mut estado, &rutas, catalogo).expect("actualizar settings");
        serde_json::from_str(&fs::read_to_string(ruta).expect("leer settings"))
            .expect("settings válido")
    }

    #[test]
    fn el_timeout_usa_una_hora_y_conserva_el_valor_explicito() {
        let carpeta = carpeta("timeout");
        let por_defecto = ejecutar(&carpeta, &json!({}), &Map::new());
        assert_eq!(
            por_defecto.get("httpIdleTimeoutMs"),
            Some(&json!(3_600_000))
        );
        for valor in [json!(12345), json!(0), Value::Null] {
            let explicito = ejecutar(&carpeta, &json!({"httpIdleTimeoutMs": valor}), &Map::new());
            assert_eq!(explicito.get("httpIdleTimeoutMs"), Some(&valor));
        }
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn se_limpian_solo_los_huerfanos_locales_de_niveles_y_overrides() {
        let carpeta = carpeta("huerfanos");
        let catalogo = Map::from_iter([(
            "actual".to_owned(),
            json!({"contexto": 65536, "ventana_harness": 65536, "compactar_en": 49152}),
        )]);
        let inicial = json!({
            "defaultProvider": "local",
            "defaultModel": "actual",
            "modelThinkingLevels": {
                "local/retirado": "high",
                "local/actual": "low",
                "otro/retirado": "high"
            },
            "compaction": {"modelOverrides": {
                "local/retirado": {"reserveTokens": 1},
                "local/actual": {"reserveTokens": 2}
            }}
        });
        let ajustes = ejecutar(&carpeta, &inicial, &catalogo);
        let niveles = ajustes
            .get("modelThinkingLevels")
            .and_then(Value::as_object)
            .expect("niveles objeto");
        assert!(!niveles.contains_key("local/retirado"));
        assert_eq!(niveles.get("local/actual"), Some(&json!("low")));
        assert_eq!(niveles.get("otro/retirado"), Some(&json!("high")));
        let overrides = ajustes
            .get("compaction")
            .and_then(|compaction| compaction.get("modelOverrides"))
            .and_then(Value::as_object)
            .expect("overrides objeto");
        assert!(!overrides.contains_key("local/retirado"));
        assert_eq!(
            overrides
                .get("local/actual")
                .and_then(|valor| valor.get("reserveTokens")),
            Some(&json!(16384)),
            "la reserva sigue usando la ventana del harness"
        );
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }
}
