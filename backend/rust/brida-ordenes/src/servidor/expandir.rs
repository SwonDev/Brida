//! `modalidades._expandir`: cada texto de una entrada del catálogo de modalidades (y la carpeta de
//! `ref_audio`) cambia `$VAR` y `${VAR}` por las variables del almacenamiento de Brida o, si no
//! están, por las del entorno, y después pasa por `expanduser`. Una variable que no está en ninguno
//! de los dos se queda tal cual.

use brida_nucleo::almacenamiento::{self, VariablesAlmacenamiento};
use brida_nucleo::{NVME_NO_MONTADO, RutasBrida};
use serde_json::Value;

/// Las variables de `_variables_almacenamiento()`, leídas una vez, y el entorno del proceso.
pub(super) struct Expansor<'r> {
    rutas: &'r RutasBrida,
    variables: VariablesAlmacenamiento,
}

impl<'r> Expansor<'r> {
    /// `_variables_almacenamiento()`: en una prueba aislada, las de su `NVME` y su `HF_HUB`; si no,
    /// las de la configuración de almacenamiento y, si no da ninguna, las de `NVME` salvo que sea el
    /// marcador de una raíz no montada.
    pub(super) fn nuevo(rutas: &'r RutasBrida) -> Self {
        let de_nvme = || almacenamiento::rutas_entorno_de(rutas.nvme(), Some(rutas.hf_hub()));
        let variables = if rutas.aislado() {
            de_nvme()
        } else {
            let derivadas = almacenamiento::rutas_entorno(rutas.entorno());
            if !derivadas.is_empty() {
                derivadas
            } else if es_marcador_no_montado(rutas, rutas.nvme()) {
                Vec::new()
            } else {
                de_nvme()
            }
        };
        Self { rutas, variables }
    }

    /// `_expandir_texto(texto)`.
    pub(super) fn texto(&self, texto: &str) -> String {
        self.rutas.entorno().expandir(&sustituir(texto, |nombre| {
            self.variables
                .iter()
                .find(|(clave, _)| *clave == nombre)
                .map(|(_, valor)| valor.as_str())
                .or_else(|| self.rutas.entorno().var(nombre))
        }))
    }

    /// `_expandir(valor)`: los textos de `valor`, también en listas y objetos (sus claves no).
    pub(super) fn valor(&self, valor: Value) -> Value {
        match valor {
            Value::String(texto) => Value::String(self.texto(&texto)),
            Value::Array(lista) => Value::Array(lista.into_iter().map(|v| self.valor(v)).collect()),
            Value::Object(mapa) => Value::Object(
                mapa.into_iter()
                    .map(|(clave, v)| (clave, self.valor(v)))
                    .collect(),
            ),
            otro => otro,
        }
    }
}

/// `es_marcador_no_montado(ruta)`: si un tramo de `abspath(ruta)` es el marcador.
fn es_marcador_no_montado(rutas: &RutasBrida, ruta: &str) -> bool {
    rutas
        .entorno()
        .absoluta(ruta)
        .split('/')
        .any(|tramo| tramo == NVME_NO_MONTADO)
}

/// `_RE_VAR_ENTORNO.sub(_sustituir, texto)`: cada `${NOMBRE}` o `$NOMBRE` (con `NOMBRE` de
/// `[A-Za-z_][A-Za-z0-9_]*`) por lo que dé `buscar`, o tal cual si no da nada.
fn sustituir<'v>(texto: &str, buscar: impl Fn(&str) -> Option<&'v str>) -> String {
    let mut salida = String::with_capacity(texto.len());
    let mut resto = texto;
    while let Some(i) = resto.find('$') {
        salida.push_str(&resto[..i]);
        let tras = &resto[i + 1..];
        // `(nombre, bytes que ocupa la variable tras el `$`)`.
        let variable = if let Some(dentro) = tras.strip_prefix('{') {
            let largo = largo_del_nombre(dentro);
            (largo > 0 && dentro[largo..].starts_with('}')).then(|| (&dentro[..largo], largo + 2))
        } else {
            let largo = largo_del_nombre(tras);
            (largo > 0).then(|| (&tras[..largo], largo))
        };
        if let Some((nombre, largo)) = variable {
            salida.push_str(buscar(nombre).unwrap_or(&resto[i..=i + largo]));
            resto = &tras[largo..];
        } else {
            salida.push('$');
            resto = tras;
        }
    }
    salida.push_str(resto);
    salida
}

/// Los bytes del nombre de variable al principio de `texto` (0 si no empieza por uno).
fn largo_del_nombre(texto: &str) -> usize {
    let bytes = texto.as_bytes();
    if !bytes
        .first()
        .is_some_and(|b| b.is_ascii_alphabetic() || *b == b'_')
    {
        return 0;
    }
    bytes
        .iter()
        .take_while(|b| b.is_ascii_alphanumeric() || **b == b'_')
        .count()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn con(variables: &[(&'static str, &'static str)]) -> impl Fn(&str) -> Option<&'static str> {
        let variables = variables.to_vec();
        move |nombre| {
            variables
                .iter()
                .find(|(clave, _)| *clave == nombre)
                .map(|(_, valor)| *valor)
        }
    }

    #[test]
    fn sustituye_como_la_expresion_del_original() {
        let buscar = con(&[("A", "x"), ("_B1", "/y"), ("VACIA", "")]);
        let casos = [
            ("$A/b", "x/b"),
            ("${A}b", "xb"),
            ("$Ab", "$Ab"),
            ("$_B1$A", "/yx"),
            ("$VACIA|", "|"),
            ("$NO_EXISTE/${NO_EXISTE}", "$NO_EXISTE/${NO_EXISTE}"),
            ("$", "$"),
            ("$$A", "$x"),
            ("$1A", "$1A"),
            ("${A", "${A"),
            ("${}", "${}"),
            ("${1}", "${1}"),
            ("${A}}", "x}"),
            ("ñ$A€", "ñx€"),
            ("$ñ", "$ñ"),
            ("sin nada", "sin nada"),
        ];
        for (texto, esperado) in casos {
            assert_eq!(sustituir(texto, &buscar), esperado, "{texto}");
        }
    }
}
