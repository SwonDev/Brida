//! Números de un perfil con la semántica de Python: un entero sigue siendo entero, un flotante
//! sigue siendo flotante y las comparaciones entre ambos son exactas.

use std::cmp::Ordering;

use serde_json::Value;

use super::tablas::Cota;
use crate::json_py::repr_flotante;

/// Un número de Python leído de JSON (un booleano cuenta como el entero 0 o 1).
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) enum Numero {
    Entero(i128),
    Flotante(f64),
}

/// El número de un valor JSON, si lo es (o es un booleano).
pub(super) fn numero(valor: &Value) -> Option<Numero> {
    match valor {
        Value::Bool(b) => Some(Numero::Entero(i128::from(*b))),
        Value::Number(n) => n
            .as_i64()
            .map(|i| Numero::Entero(i128::from(i)))
            .or_else(|| n.as_u64().map(|u| Numero::Entero(i128::from(u))))
            .or_else(|| n.as_f64().map(Numero::Flotante)),
        _ => None,
    }
}

/// Un entero como `f64` sin `as`: el texto decimal da el flotante correctamente redondeado.
fn a_flotante(entero: i128) -> f64 {
    entero.to_string().parse().unwrap_or(f64::NAN)
}

impl Numero {
    fn ordenar(self, otro: Self) -> Ordering {
        match (self, otro) {
            (Self::Entero(a), Self::Entero(b)) => a.cmp(&b),
            (a, b) => a
                .flotante()
                .partial_cmp(&b.flotante())
                .unwrap_or(Ordering::Equal),
        }
    }

    fn flotante(self) -> f64 {
        match self {
            Self::Entero(e) => a_flotante(e),
            Self::Flotante(f) => f,
        }
    }

    pub(super) fn lt(self, cota: Cota) -> bool {
        self.ordenar(cota.numero()).is_lt()
    }

    pub(super) fn gt(self, cota: Cota) -> bool {
        self.ordenar(cota.numero()).is_gt()
    }

    /// `int(valor)`: un flotante se trunca hacia cero (ya está dentro de su rango).
    pub(super) fn a_entero(self) -> Value {
        match self {
            Self::Entero(e) => {
                i64::try_from(e).map_or_else(|_| Value::from(e.to_string()), Value::from)
            }
            Self::Flotante(f) => format!("{:.0}", f.trunc())
                .parse::<i64>()
                .map_or(Value::Null, Value::from),
        }
    }
}

/// Compara un valor del perfil (ya validado como número) con otro número; un valor ausente cuenta
/// como 0, que no se da tras la validación.
pub(super) fn comparar(valor: Option<&Value>, otro: Numero) -> Ordering {
    valor
        .and_then(numero)
        .unwrap_or(Numero::Entero(0))
        .ordenar(otro)
}

/// `str(valor)` de Python para un número o un booleano del archivo.
pub(super) fn texto_py(valor: &Value) -> String {
    match valor {
        Value::Bool(true) => "True".to_owned(),
        Value::Bool(false) => "False".to_owned(),
        Value::Number(n) if n.is_f64() => n.as_f64().map_or_else(String::new, repr_flotante),
        otro => otro.to_string(),
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn enteros_y_flotantes_se_comparan_como_en_python() {
        assert!(comparar(Some(&json!(1)), Numero::Flotante(1.0)).is_eq());
        assert!(comparar(Some(&json!(true)), Numero::Entero(1)).is_eq());
        assert!(comparar(Some(&json!(2_147_483_648_i64)), Numero::Flotante(2.0)).is_gt());
        assert!(Numero::Flotante(0.005).lt(Cota::Flotante(0.01)));
        assert!(!Numero::Entero(512).lt(Cota::Entero(512)));
    }

    #[test]
    fn int_trunca_hacia_cero_y_str_sigue_a_python() {
        assert_eq!(Numero::Flotante(40.9).a_entero(), json!(40));
        assert_eq!(Numero::Flotante(-0.5).a_entero(), json!(0));
        assert_eq!(texto_py(&json!(true)), "True");
        assert_eq!(texto_py(&json!(131_072.5)), "131072.5");
        assert_eq!(texto_py(&json!(2.0)), "2.0");
        assert_eq!(texto_py(&json!(1_048_576)), "1048576");
    }
}
