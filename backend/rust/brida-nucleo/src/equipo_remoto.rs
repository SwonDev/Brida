//! `equipo_remoto.py`: el segundo equipo que comparte los modelos de este Mac, si la persona ha
//! configurado uno.
//!
//! La primera línea de [`CONFIG`] es su alias de SSH. Se lee en cada llamada: la configuración puede
//! cambiar con Brida abierta.

use std::fs;
use std::path::Path;

use crate::{Entorno, idioma};

/// Archivo con el alias SSH del segundo equipo, relativo a la carpeta personal.
pub const CONFIG: &str = ".config/modelos-locales/sincronizar-remoto";

/// Lo que dice [`CONFIG`]: nada, un alias inválido o un alias que se puede pasar a `ssh`.
#[derive(Debug, Clone, PartialEq, Eq)]
#[expect(
    clippy::exhaustive_enums,
    reason = "quien lo lee trata los tres casos; uno nuevo debe hacer fallar la compilación"
)]
pub enum Remoto {
    /// Sin archivo, ilegible o con la primera línea vacía.
    SinConfigurar,
    /// La primera línea no se puede pasar a `ssh`.
    Invalido,
    /// El alias configurado.
    Alias(String),
}

/// La primera línea de `conf` sin espacios alrededor. Vacía, que empiece por `-` o con algo fuera de
/// `[A-Za-z0-9._-]` no es un alias.
#[must_use]
pub fn leer(conf: &Path) -> Remoto {
    if !conf.is_file() {
        return Remoto::SinConfigurar;
    }
    let Ok(bytes) = fs::read(conf) else {
        return Remoto::SinConfigurar;
    };
    let primera = bytes.split(|b| *b == b'\n').next().unwrap_or_default();
    let espacio = |b: &u8| matches!(b, b' ' | b'\t' | b'\x0B' | b'\x0C' | b'\r');
    let inicio = primera
        .iter()
        .position(|b| !espacio(b))
        .unwrap_or(primera.len());
    let fin = primera
        .iter()
        .rposition(|b| !espacio(b))
        .map_or(inicio, |i| i + 1);
    let alias = &primera[inicio..fin.max(inicio)];
    if alias.is_empty() {
        return Remoto::SinConfigurar;
    }
    let valido = |b: &u8| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-');
    if alias[0] == b'-' || !alias.iter().all(valido) {
        return Remoto::Invalido;
    }
    // Solo ASCII tras la comprobación anterior.
    Remoto::Alias(String::from_utf8_lossy(alias).into_owned())
}

/// `nombre()`: el alias configurado, o `None` si no hay segundo equipo.
#[must_use]
pub fn nombre(entorno: &Entorno) -> Option<String> {
    match leer(&Path::new(&entorno.expandir("~")).join(CONFIG)) {
        Remoto::Alias(alias) => Some(alias),
        Remoto::SinConfigurar | Remoto::Invalido => None,
    }
}

/// `nombre_visible()`: su alias o, sin configurar, un nombre genérico en el idioma de la orden.
#[must_use]
pub fn nombre_visible(entorno: &Entorno) -> String {
    nombre(entorno)
        .unwrap_or_else(|| idioma::texto("equipo_remoto", idioma::resolver(entorno), &[]))
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;

    use super::*;
    use crate::apoyo_pruebas::TempDir;

    #[test]
    fn el_alias_sale_de_la_primera_linea_y_se_valida() {
        let tmp = TempDir::nuevo("remoto");
        let conf = tmp.ruta.join("sincronizar-remoto");
        assert_eq!(leer(&conf), Remoto::SinConfigurar);
        let casos: &[(&[u8], Remoto)] = &[
            (
                b"  equipo-1.local \t\nsegunda\n",
                Remoto::Alias("equipo-1.local".to_owned()),
            ),
            (b" \t \n", Remoto::SinConfigurar),
            (b"-oProxyCommand=x\n", Remoto::Invalido),
            (b"equipo remoto\n", Remoto::Invalido),
            (b"equipo;rm\n", Remoto::Invalido),
            (b"\xc3\xb1u\n", Remoto::Invalido),
        ];
        for (contenido, esperado) in casos {
            fs::write(&conf, contenido).expect("escribir configuración");
            assert_eq!(&leer(&conf), esperado, "{contenido:?}");
        }
    }

    #[test]
    fn el_nombre_visible_es_el_configurado_o_uno_generico_traducido() {
        let tmp = TempDir::nuevo("remoto-nombre");
        let casa = tmp.ruta.to_string_lossy().into_owned();
        let en = |codigo: &str| {
            let variables = BTreeMap::from([
                ("HOME".to_owned(), casa.clone()),
                ("BRIDA_IDIOMA_ORDEN".to_owned(), codigo.to_owned()),
            ]);
            Entorno::nuevo(variables, casa.clone())
        };
        assert_eq!(nombre(&en("es")), None);
        assert_eq!(nombre_visible(&en("es")), "Equipo remoto");
        assert_eq!(nombre_visible(&en("en")), "Remote computer");
        assert_eq!(nombre_visible(&en("zh-Hans")), "远程设备");

        let conf = tmp.ruta.join(CONFIG);
        fs::create_dir_all(conf.parent().expect("tiene carpeta")).expect("crear carpeta");
        fs::write(&conf, "taller\n").expect("escribir configuración");
        assert_eq!(nombre(&en("es")).as_deref(), Some("taller"));
        assert_eq!(nombre_visible(&en("en")), "taller");
    }
}
