//! `identidad.py`: cómo se llama esta Brida y cómo se llamó antes.
//!
//! El identificador base lo sella `empaquetar.sh` en el Info.plist del paquete que lleva dentro el backend; fuera de un
//! paquete vale el del proyecto. Los nombres anteriores salen de `nombres_anteriores.json`, que no se publica: sin él
//! no hay ninguno.

use serde_json::Value;

use crate::{Entorno, posix};

/// `POR_OMISION`.
pub const POR_OMISION: &str = "dev.swon.brida";
/// `CLAVE_PLIST`.
const CLAVE_PLIST: &str = "BridaIdentificador";
/// `VARIABLE_ANTERIORES`.
const VARIABLE_ANTERIORES: &str = "BRIDA_NOMBRES_ANTERIORES";

/// `app_contenedora()`: la Brida.app que lleva dentro el backend de este entorno.
pub(crate) fn app_contenedora(entorno: &Entorno) -> Option<String> {
    let app = entorno
        .real(entorno.backend()?)
        .strip_suffix(".app/Contents/Resources/backend")?
        .to_owned();
    Some(format!("{app}.app"))
}

/// `identificador(app_contenedora())`: el sellado, el del propio paquete si no lo declara o el del proyecto.
pub fn identificador(entorno: &Entorno) -> String {
    identificadores(entorno).swap_remove(0)
}

/// `identificadores(app_contenedora())`: el sellado y, si es otro (una copia de pruebas), el del propio paquete. Nunca vacío.
pub(crate) fn identificadores(entorno: &Entorno) -> Vec<String> {
    let info = app_contenedora(entorno)
        .and_then(|app| {
            plist::Value::from_file(posix::unir(&app, &["Contents", "Info.plist"])).ok()
        })
        .and_then(plist::Value::into_dictionary);
    let mut hallados: Vec<String> = [CLAVE_PLIST, "CFBundleIdentifier"]
        .iter()
        .filter_map(|clave| info.as_ref()?.get(clave)?.as_string())
        .filter(|ident| valido(ident))
        .map(str::to_owned)
        .collect();
    hallados.dedup();
    if hallados.is_empty() {
        hallados.push(POR_OMISION.to_owned());
    }
    hallados
}

/// `_VALIDO`: componentes de letras, números y guiones separados por puntos.
fn valido(identificador: &str) -> bool {
    identificador.contains('.')
        && identificador.split('.').all(|parte| {
            !parte.is_empty()
                && parte
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

/// `anterior(clave)`: el nombre que tuvo en las versiones anteriores, si lo tuvo.
pub fn anterior(entorno: &Entorno, clave: &str) -> Option<String> {
    let ruta = entorno.var_no_vacia(VARIABLE_ANTERIORES).map_or_else(
        || {
            entorno
                .backend()
                .map(|b| posix::unir(b, &["gestor_modelos", "nombres_anteriores.json"]))
        },
        |ruta| Some(ruta.to_owned()),
    )?;
    let datos: Value = serde_json::from_str(&std::fs::read_to_string(ruta).ok()?).ok()?;
    datos
        .get(clave)?
        .as_str()
        .filter(|valor| !valor.is_empty())
        .map(str::to_owned)
}

/// `rutas.etiqueta_heredada(resto)`: la etiqueta de launchd que tuvo `resto` antes del relevo, si la hubo.
pub fn etiqueta_heredada(entorno: &Entorno, resto: &str) -> Option<String> {
    anterior(entorno, "etiquetas").map(|prefijo| format!("{prefijo}.{resto}"))
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;

    use super::*;
    use crate::apoyo_pruebas::TempDir;

    fn entorno(backend: &str) -> Entorno {
        Entorno::nuevo(BTreeMap::new(), "/casa".to_owned()).con_backend(backend)
    }

    fn app(dir: &TempDir, claves: &str) -> String {
        let contenido = dir.ruta.join("Brida.app/Contents");
        std::fs::create_dir_all(contenido.join("Resources/backend")).expect("carpeta");
        let texto = format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>{claves}</dict></plist>"
        );
        std::fs::write(contenido.join("Info.plist"), texto).expect("plist");
        contenido
            .join("Resources/backend")
            .to_string_lossy()
            .into_owned()
    }

    fn clave(nombre: &str, valor: &str) -> String {
        format!("<key>{nombre}</key><string>{valor}</string>")
    }

    #[test]
    fn el_identificador_sale_del_paquete_y_sin_paquete_es_el_del_proyecto() {
        assert_eq!(
            identificador(&entorno("/repo/backend")),
            POR_OMISION,
            "repo"
        );
        let dir = TempDir::nuevo("identidad");
        let copia = clave("CFBundleIdentifier", "org.ejemplo.brida.pruebas.2");
        let sellado = app(
            &dir,
            &format!("{}{copia}", clave(CLAVE_PLIST, "org.ejemplo.brida")),
        );
        assert_eq!(
            identificador(&entorno(&sellado)),
            "org.ejemplo.brida",
            "sellado"
        );
        let sin_sellar = app(&dir, &copia);
        assert_eq!(
            identificador(&entorno(&sin_sellar)),
            "org.ejemplo.brida.pruebas.2",
            "el del paquete"
        );
        let malo = app(&dir, &clave(CLAVE_PLIST, "../otro"));
        assert_eq!(identificador(&entorno(&malo)), POR_OMISION, "no válido");
    }

    #[test]
    fn los_nombres_anteriores_salen_del_archivo_y_sin_el_no_hay_ninguno() {
        let dir = TempDir::nuevo("nombres-anteriores");
        let backend = dir.ruta.to_string_lossy().into_owned();
        assert_eq!(
            etiqueta_heredada(&entorno(&backend), "modelo.x"),
            None,
            "sin archivo"
        );
        std::fs::create_dir_all(dir.ruta.join("gestor_modelos")).expect("carpeta");
        std::fs::write(
            dir.ruta.join("gestor_modelos/nombres_anteriores.json"),
            r#"{"etiquetas": "org.ejemplo", "aplicacion": ""}"#,
        )
        .expect("archivo");
        assert_eq!(
            etiqueta_heredada(&entorno(&backend), "modelo.x").as_deref(),
            Some("org.ejemplo.modelo.x"),
            "con archivo"
        );
        assert_eq!(anterior(&entorno(&backend), "aplicacion"), None, "vacío");
    }
}
