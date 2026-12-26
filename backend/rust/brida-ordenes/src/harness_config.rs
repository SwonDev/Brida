//! Piezas comunes de los dos ejecutables que configuran los harnesses (`gentle-shell-config` y
//! `omp-modelos`): la lectura de un JSON con el mismo criterio que `json.load` de Python y las
//! comprobaciones de que un catálogo se puede usar sin perder nada. No imprime ni lanza procesos:
//! cada ejecutable gobierna desde su módulo.

use std::path::Path;

use serde_json::{Map, Value};

use brida_nucleo::json_py;

/// El contexto que el original usa cuando el catálogo no trae uno.
pub(crate) const CONTEXTO_DEFECTO: i64 = 32768;

/// La compactación que el original usa cuando el catálogo no trae la suya.
pub(crate) const COMPACTAR_DEFECTO: i64 = 98304;

/// La ruta del catálogo compartido: `~/.minimax/modelos-locales.json` (lo escribe
/// `mcode-catalogo`).
pub(crate) fn ruta_catalogo(home: &str) -> String {
    format!("{home}/.minimax/modelos-locales.json")
}

/// Cómo salió la lectura de un JSON frente a `json.load(open(ruta, encoding="utf-8"))`.
pub(crate) enum Lectura {
    /// No existe: Python lanza `FileNotFoundError` (o usa su valor por defecto).
    Ausente,
    /// Se abrió con otro fallo de apertura (permisos…): su texto (`[Errno N] …: '<ruta>'`) se
    /// reproduce con [`crate::lectura::error_so`].
    Error(std::io::Error),
    /// Existe, pero UTF-8, `serde_json` o los enteros de 64 bits no lo leen igual que `json.load`
    /// (`NaN`, `Infinity`, enteros fuera de rango, texto roto): responde el original.
    Declina,
    /// `json.load` devuelve este valor.
    Datos(Value),
}

/// Lee un JSON con el mismo criterio que `json.load`: UTF-8 estricto, analizable por `serde_json`
/// y sin enteros que perderían precisión.
pub(crate) fn lee_json(ruta: &Path) -> Lectura {
    let bytes = match std::fs::read(ruta) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Lectura::Ausente,
        Err(error) => return Lectura::Error(error),
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Lectura::Declina;
    };
    let Ok(valor) = serde_json::from_str::<Value>(texto) else {
        return Lectura::Declina;
    };
    if !json_py::fiel(&valor) {
        return Lectura::Declina;
    }
    Lectura::Datos(valor)
}

/// Falso si alguna entrada del catálogo no se puede usar como la usa esta versión: cada valor es
/// un objeto, los campos numéricos caben en `i64` y `razonamiento_plantilla` es un objeto. Con
/// `NaN` o textos donde Python esperaría números, el original lanza y responde con su propio
/// mensaje.
pub(crate) fn entradas_fieles(catalogo: &Map<String, Value>) -> bool {
    catalogo.values().all(entrada_fiel)
}

fn entrada_fiel(valor: &Value) -> bool {
    let Some(entrada) = valor.as_object() else {
        return false;
    };
    for campo in ["contexto", "ventana_harness", "compactar_en"] {
        if let Some(dato) = entrada.get(campo)
            && entero(dato).is_none()
        {
            return false;
        }
    }
    // La reserva de compactación que el original escribe debe caber en un entero de 64 bits; si no
    // cabe, el original escribiría un entero que `serde_json` no reproduce y la orden declinea.
    let compactar = entrada
        .get("compactar_en")
        .and_then(entero)
        .unwrap_or(COMPACTAR_DEFECTO);
    if reserva(entrada, compactar).is_none() {
        return false;
    }
    // Un `mapa` verdadero que no es objeto el original lo usa como lista o texto (pertenencia o
    // subcadena); esta versión solo reproduce la pertenencia de claves, así que la orden
    // declinea.
    if let Some(plantilla) = entrada.get("razonamiento_plantilla") {
        if !plantilla.is_object() {
            return false;
        }
        let mapa = plantilla.get("mapa");
        if json_py::verdadero(mapa) && !mapa.is_some_and(Value::is_object) {
            return false;
        }
    }
    true
}

/// El valor como entero de Python cuando ya es un entero que cabe en `i64`. `None` para flotantes,
/// textos y booleanos: `int()` de Python los aceptaría, pero `serde_json` no conserva los flotantes
/// grandes y un texto o un booleano donde va un número es una entrada que el original trata a su
/// manera; en esos casos la entrada no es fiel y la orden declinea.
pub(crate) fn entero(valor: &Value) -> Option<i64> {
    valor.as_i64()
}

/// `int(ventana_harness or contexto or 32768)`: la ventana de trabajo que ve el harness (la que
/// sirve el gestor, no la teórica del modelo).
pub(crate) fn ventana_harness(spec: &Map<String, Value>) -> i64 {
    let ventana = spec.get("ventana_harness");
    let elegido = if json_py::verdadero(ventana) {
        ventana.and_then(entero)
    } else {
        match spec.get("contexto") {
            Some(contexto) => entero(contexto),
            None => Some(CONTEXTO_DEFECTO),
        }
    };
    // INFALIBLE: la precomprobación garantiza que el número cabe en un entero de 64 bits.
    elegido.unwrap_or(CONTEXTO_DEFECTO)
}

/// La reserva de compactación `ventana_harness - compactar` hecha en `i128` para que un catálogo
/// con ventana mínima no desborde; `None` si el resultado no cabe en `i64` (el original escribiría
/// un entero que `serde_json` no reproduce, así que la orden declinea en la precomprobación).
pub(crate) fn reserva(spec: &Map<String, Value>, compactar: i64) -> Option<i64> {
    let reserva = i128::from(ventana_harness(spec)) - i128::from(compactar);
    i64::try_from(reserva).ok()
}

#[cfg(test)]
mod pruebas {
    use super::{Lectura, entero, entradas_fieles, lee_json};
    use serde_json::{Map, Value, json};
    use std::fs;

    #[test]
    fn el_ausente_el_roto_y_el_valido_se_distinguen() {
        let carpeta =
            std::env::temp_dir().join(format!("brida-lectura-json-{}", std::process::id()));
        let _ = fs::remove_dir_all(&carpeta);
        fs::create_dir_all(&carpeta).expect("carpeta");
        let ruta = carpeta.join("archivo.json");
        assert!(matches!(lee_json(&ruta), Lectura::Ausente));
        fs::write(&ruta, b"{\"a\": NaN}").expect("escribir");
        assert!(
            matches!(lee_json(&ruta), Lectura::Declina),
            "NaN no se lee igual"
        );
        fs::write(&ruta, b"{\"a\": 1, \"a\": 2}").expect("escribir");
        assert!(
            matches!(lee_json(&ruta), Lectura::Datos(_)),
            "claves duplicadas: gana la última, como json.load"
        );
        fs::write(&ruta, b"{\"a\": 99999999999999999999}").expect("escribir");
        assert!(
            matches!(lee_json(&ruta), Lectura::Declina),
            "entero fuera de 64 bits"
        );
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn las_entradas_raras_hacen_declinar() {
        let fiel: Map<String, Value> =
            Map::from_iter([("m".to_owned(), json!({"contexto": 32768}))]);
        assert!(entradas_fieles(&fiel));
        let con_texto: Map<String, Value> =
            Map::from_iter([("m".to_owned(), json!({"contexto": "32768"}))]);
        assert!(!entradas_fieles(&con_texto), "un texto donde va un número");
        let con_valor_raro: Map<String, Value> = Map::from_iter([("m".to_owned(), json!(5))]);
        assert!(
            !entradas_fieles(&con_valor_raro),
            "una entrada que no es objeto"
        );
        let con_entero_grande: Map<String, Value> =
            Map::from_iter([("m".to_owned(), json!({"contexto": 1i64 << 62}))]);
        assert!(entradas_fieles(&con_entero_grande), "un entero que sí cabe");
    }

    #[test]
    fn solo_los_enteros_caben_en_i64() {
        assert_eq!(entero(&json!(32768)), Some(32768));
        assert_eq!(entero(&json!(-2)), Some(-2));
        assert_eq!(entero(&json!(32768.9)), None, "un flotante no es fiel");
        assert_eq!(entero(&json!("32768")), None);
        assert_eq!(entero(&json!(true)), None);
    }

    #[test]
    fn el_mapa_raro_y_la_reserva_fuera_hacen_declinar() {
        // Un mapa verdadero que no es objeto el original lo usa como lista o texto.
        let con_mapa_lista: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "razonamiento_plantilla": {"clave": "x", "mapa": ["low"]}}),
        )]);
        assert!(
            !entradas_fieles(&con_mapa_lista),
            "un mapa lista no es objeto"
        );
        let con_mapa_texto: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "razonamiento_plantilla": {"clave": "x", "mapa": "low"}}),
        )]);
        assert!(
            !entradas_fieles(&con_mapa_texto),
            "un mapa texto no es objeto"
        );
        // La reserva que el original escribiría no cabe en un entero de 64 bits.
        let con_reserva_fuera: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": i64::MIN, "compactar_en": 1}),
        )]);
        assert!(
            !entradas_fieles(&con_reserva_fuera),
            "la reserva no cabe en i64"
        );
        let con_reserva_fiel: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "compactar_en": 1}),
        )]);
        assert!(entradas_fieles(&con_reserva_fiel), "la reserva cabe");
        // Un mapa falso ([] o "") el original lo deja `{}` y nombra todos los niveles, igual
        // que esta versión: no hace declinar.
        let con_mapa_falso: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "razonamiento_plantilla": {"clave": "x", "mapa": []}}),
        )]);
        assert!(
            entradas_fieles(&con_mapa_falso),
            "un mapa lista falso es como no tenerlo"
        );
        let con_mapa_texto_falso: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "razonamiento_plantilla": {"clave": "x", "mapa": ""}}),
        )]);
        assert!(
            entradas_fieles(&con_mapa_texto_falso),
            "un mapa texto falso es como no tenerlo"
        );
        // Un mapa verdadero que el original no puede usar (booleano) le deja traza: declina.
        let con_mapa_booleano: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": 32768, "razonamiento_plantilla": {"clave": "x", "mapa": true}}),
        )]);
        assert!(
            !entradas_fieles(&con_mapa_booleano),
            "un mapa booleano deja traza"
        );
        // Los límites de la reserva hecha en i128.
        let reserva_en_el_minimo: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": i64::MIN, "compactar_en": 0}),
        )]);
        assert!(
            entradas_fieles(&reserva_en_el_minimo),
            "la reserva en el mínimo de i64 cabe"
        );
        let reserva_positiva_fuera: Map<String, Value> = Map::from_iter([(
            "m".to_owned(),
            json!({"contexto": i64::MAX, "compactar_en": -1}),
        )]);
        assert!(
            !entradas_fieles(&reserva_positiva_fuera),
            "una reserva positiva fuera de i64 no cabe"
        );
        let reserva_pequena: Map<String, Value> =
            Map::from_iter([("m".to_owned(), json!({"contexto": 5, "compactar_en": -5}))]);
        assert!(
            entradas_fieles(&reserva_pequena),
            "una reserva pequeña cabe"
        );
    }
}
