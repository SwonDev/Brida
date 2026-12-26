//! `brida_mcp/referencias.py`: de cómo se llama algo a su identificador. «Qwen4» es `qwen4-35b-a3b` si
//! solo hay un Qwen4.
//!
//! El catálogo marca los argumentos que nombran algo de Brida (`refiere`) y dice con qué consulta se
//! listan. El servidor lo resuelve antes de comprobar la llamada, así que lo que se prepara, se
//! firma, se ejecuta y se audita es siempre el identificador. Nunca se adivina: si encajan varios o
//! ninguno, se dice cuáles hay.

use std::cell::RefCell;
use std::collections::{BTreeSet, HashMap};
use std::sync::LazyLock;

use brida_nucleo::nombres_modelo;
use regex::Regex;
use serde_json::{Map, Value};
use unicode_normalization::UnicodeNormalization as _;

use super::nucleo::{ErrorHerramienta, valor_valido};

/// `NoSeResuelve`: el mensaje, que cita lo pedido, es solo para el modelo.
#[derive(Debug, PartialEq, Eq)]
pub(super) struct NoSeResuelve {
    pub(super) mensaje: String,
    /// Lo que puede quedar en la auditoría.
    pub(super) argumento: String,
    /// Los que encajan, cuando le toca elegir a la persona.
    pub(super) varios: Vec<String>,
}

impl NoSeResuelve {
    fn nuevo(argumento: &str, mensaje: String) -> Self {
        Self {
            mensaje,
            argumento: argumento.to_owned(),
            varios: Vec::new(),
        }
    }
}

/// Lee todas las filas de una consulta, por su id de operación.
pub(super) type Leer = Box<dyn Fn(&str) -> Result<Vec<Value>, ErrorHerramienta>>;

const MAX_CANDIDATOS: usize = 12;
/// Con menos letras no se distingue un nombre de una medida: «4b» o «v2».
const LETRAS: usize = 3;

static PALABRAS: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"[^\W_]+(?:\.\d+)*").ok());
static MARCAS: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"\p{Mn}").ok());
static VERSION: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^[\d.]+$").ok());
static NOMBRE: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^[^\W\d]{2,}$").ok());
static PRINCIPIO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^[^\W\d]*").ok());
static CIFRAS: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"\d|\.").ok());

/// `Referencias`: la tabla del catálogo y quién lee cada lista.
pub(super) struct Referencias {
    listas: Value,
    leer: Leer,
    /// Un identificador ya visto no se vuelve a buscar: cada lista cuesta una orden del backend.
    vistos: RefCell<HashMap<String, BTreeSet<String>>>,
}

impl std::fmt::Debug for Referencias {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Referencias")
            .field("listas", &self.listas)
            .finish_non_exhaustive()
    }
}

impl Referencias {
    pub(super) fn new(listas: Value, leer: Leer) -> Self {
        Self {
            listas,
            leer,
            vistos: RefCell::default(),
        }
    }

    /// `resolver(esquema, argumentos)`: los argumentos con sus identificadores y, si algún nombre no
    /// está en su lista, los que sí están.
    ///
    /// # Errors
    ///
    /// Si encajan varios, o si ninguno encaja y el valor no vale.
    pub(super) fn resolver(
        &self,
        esquema: &Value,
        argumentos: &Value,
    ) -> Result<(Value, String), NoSeResuelve> {
        let Value::Object(pedidos) = argumentos else {
            return Ok((argumentos.clone(), String::new()));
        };
        let (mut resueltos, mut pista) = (pedidos.clone(), String::new());
        for (nombre, spec) in esquema["properties"].as_object().into_iter().flatten() {
            let (Some(cual), Some(pedido)) = (
                spec["refiere"].as_str(),
                pedidos.get(nombre).and_then(Value::as_str),
            ) else {
                continue;
            };
            let pedido = pedido.trim_matches(crate::py::espacio);
            let maximo = spec["maxLength"].as_u64().unwrap_or(200);
            let letras = pedidos[nombre].as_str().map_or(0, |p| p.chars().count());
            if pedido.is_empty() || u64::try_from(letras).unwrap_or(u64::MAX) > maximo {
                continue;
            }
            match self.uno(spec, cual, nombre, pedido)? {
                Some(valor) => {
                    resueltos.insert(nombre.clone(), Value::from(valor));
                }
                None => pista = self.los_que_hay(cual),
            }
        }
        Ok((Value::Object(resueltos), pista))
    }

    /// El identificador de lo pedido, o `None` si no está en la lista pero el valor podría valer.
    fn uno(
        &self,
        spec: &Value,
        cual: &str,
        nombre: &str,
        pedido: &str,
    ) -> Result<Option<String>, NoSeResuelve> {
        let lista = &self.listas[cual];
        let visto = self
            .vistos
            .borrow()
            .get(cual)
            .is_some_and(|vistos| vistos.contains(pedido));
        let literal = lista["literal"]
            .as_str()
            .and_then(|patron| Regex::new(&format!("^(?:{patron})$")).ok())
            .is_some_and(|patron| patron.is_match(pedido));
        if visto || literal {
            return Ok(Some(pedido.to_owned()));
        }
        let campo = lista["value"].as_str().unwrap_or_default();
        let filas = self.filas(cual, lista, campo);
        let id = lista["id"].as_str().unwrap_or_default();
        let campos: Vec<&str> = std::iter::once(id).chain(textos(&lista["names"])).collect();
        let encajan = encajar(pedido, &filas, &campos);
        let parecen = if encajan.is_empty() {
            parecidas(pedido, &filas, &campos)
        } else {
            Vec::new()
        };
        match encajan.as_slice() {
            [una] => match una[campo].as_str().filter(|valor| !valor.is_empty()) {
                Some(valor) => Ok(Some(valor.to_owned())),
                None => Err(NoSeResuelve::nuevo(
                    nombre,
                    format!(
                        "Brida no sabe de qué repositorio sale «{pedido}»: pregunta a la persona cuál \
                         es y ponlo en «{nombre}» como «autor/modelo»"
                    ),
                )),
            },
            [] if !parecen.is_empty() => {
                let varios = valores(&parecen, campo, id);
                let mensaje = format!(
                    "No hay nada que se llame «{pedido}» tal cual. Lo más parecido: {}. Si la persona \
                     habla de eso, repite la llamada con ese valor en «{nombre}»; si no está claro, \
                     pregúntale",
                    varios.join(", ")
                );
                Err(NoSeResuelve {
                    varios,
                    ..NoSeResuelve::nuevo(nombre, mensaje)
                })
            }
            [] if filas.is_empty() || valor_valido(spec, &Value::from(pedido)) => Ok(None),
            [] => Err(NoSeResuelve::nuevo(
                nombre,
                format!(
                    "«{nombre}»: no hay nada que se llame «{pedido}». {}",
                    self.los_que_hay(cual)
                ),
            )),
            otras => {
                let varios = valores(otras, campo, id);
                let mensaje = format!(
                    "«{pedido}» puede ser más de uno. Si no está claro cuál, pregunta a la persona; \
                     después, repite la llamada con uno de estos en «{nombre}»: {}",
                    varios.join(", ")
                );
                Err(NoSeResuelve {
                    varios,
                    ..NoSeResuelve::nuevo(nombre, mensaje)
                })
            }
        }
    }

    /// Sin la lista manda el valor tal cual: lo comprueba la orden.
    fn filas(&self, cual: &str, lista: &Value, campo: &str) -> Vec<Value> {
        let Ok(filas) = (self.leer)(lista["operation"].as_str().unwrap_or_default()) else {
            return Vec::new();
        };
        let vistos = filas
            .iter()
            .filter_map(|fila| fila[campo].as_str().map(str::to_owned))
            .collect();
        self.vistos.borrow_mut().insert(cual.to_owned(), vistos);
        filas
    }

    fn los_que_hay(&self, cual: &str) -> String {
        let vistos = self.vistos.borrow();
        let cuales: Vec<&str> = vistos
            .get(cual)
            .into_iter()
            .flatten()
            .map(String::as_str)
            .take(MAX_CANDIDATOS)
            .collect();
        if cuales.is_empty() {
            String::new()
        } else {
            format!("Los que hay: {}.", cuales.join(", "))
        }
    }
}

fn textos(lista: &Value) -> impl Iterator<Item = &str> {
    lista
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
}

/// `_valores(filas, lista)`: lo que hay que mandar para decir cada una. La que no tiene ese dato va
/// por su id: al mandarlo se explica qué falta.
fn valores(filas: &[&Value], campo: &str, id: &str) -> Vec<String> {
    let dato = |fila: &Value, cual: &str| {
        fila[cual]
            .as_str()
            .filter(|valor| !valor.is_empty())
            .map(str::to_owned)
    };
    filas
        .iter()
        .take(MAX_CANDIDATOS)
        .filter_map(|fila| dato(fila, campo).or_else(|| dato(fila, id)))
        .collect()
}

/// Las filas con algún nombre que vale.
fn con_nombre<'a>(
    filas: &'a [Value],
    campos: &[&str],
    vale: impl Fn(&str) -> bool,
) -> Vec<&'a Value> {
    filas
        .iter()
        .filter(|fila| {
            campos
                .iter()
                .filter_map(|campo| fila[*campo].as_str())
                .any(|nombre| !nombre.is_empty() && vale(nombre))
        })
        .collect()
}

/// `parecidas(pedido, filas, campos)`: las que solo se distinguen de lo pedido en el autor, el formato
/// o la cuantización. Pueden ser otro modelo: nunca se da por hecho que son esa.
fn parecidas<'a>(pedido: &str, filas: &'a [Value], campos: &[&str]) -> Vec<&'a Value> {
    let dicho = nombres_modelo::visible(pedido);
    con_nombre(filas, campos, |nombre| lleva(&dicho, nombre))
}

/// `encajar(pedido, filas, campos)`: las filas que se llaman así: por su identificador, por su
/// nombre entero o, si no, porque su nombre lleva todas las palabras de lo pedido. Un «autor/modelo»
/// entero es ese o ninguno: el mismo modelo de otro autor son otros archivos.
fn encajar<'a>(pedido: &str, filas: &'a [Value], campos: &[&str]) -> Vec<&'a Value> {
    let clave_pedida = clave(pedido);
    let criterios: [&dyn Fn(&str) -> bool; 3] = [
        &|nombre| nombre == pedido,
        &|nombre| clave(nombre) == clave_pedida,
        &|nombre| !pedido.contains('/') && lleva(pedido, nombre),
    ];
    for vale in criterios {
        let encajan = con_nombre(filas, campos, vale);
        if !encajan.is_empty() {
            return encajan;
        }
    }
    Vec::new()
}

/// `clave(texto)`: solo letras y cifras, sin tildes ni mayúsculas.
pub(super) fn clave(texto: &str) -> String {
    palabras(texto).concat()
}

fn palabras(texto: &str) -> Vec<String> {
    let (Some(palabra), Some(marcas)) = (PALABRAS.as_ref(), MARCAS.as_ref()) else {
        return Vec::new();
    };
    let suelto: String = texto.to_lowercase().nfd().collect();
    let llano = marcas.replace_all(&suelto, "");
    palabra
        .find_iter(&llano)
        .map(|hallada| hallada.as_str().to_owned())
        .collect()
}

/// `_lleva(pedido, nombre)`: «Qwen 4» y «Qwen» están en «qwen4-35b-a3b»; «Qwen3» no, aunque ahí haya
/// un 3.
fn lleva(pedido: &str, nombre: &str) -> bool {
    let (Some(principio), Some(cifras)) = (PRINCIPIO.as_ref(), CIFRAS.as_ref()) else {
        return false;
    };
    let dichas = unidas(palabras(pedido));
    let suyas = palabras(nombre);
    let letras = suyas.iter().filter_map(|palabra| {
        let letras = principio.find(palabra)?.as_str();
        (letras.chars().count() >= LETRAS).then(|| letras.to_owned())
    });
    let conocidas: BTreeSet<String> = letras
        .chain(suyas.iter().cloned())
        .chain(unidas(suyas.clone()))
        .collect();
    !dichas.is_empty()
        && dichas.iter().all(|dicha| conocidas.contains(dicha))
        && dichas
            .iter()
            .any(|dicha| cifras.replace_all(dicha, "").chars().count() >= LETRAS)
}

/// `_unidas(palabras)`: la versión pegada a su nombre. «gemma», «5», «9b» son «gemma5» y «9b».
fn unidas(palabras: Vec<String>) -> Vec<String> {
    let mut juntas: Vec<String> = Vec::with_capacity(palabras.len());
    for palabra in palabras {
        match juntas.last_mut() {
            Some(anterior) if es(&VERSION, &palabra) && es(&NOMBRE, anterior) => {
                anterior.push_str(&palabra);
            }
            _ => juntas.push(palabra),
        }
    }
    juntas
}

fn es(patron: &LazyLock<Option<Regex>>, texto: &str) -> bool {
    patron.as_ref().is_some_and(|patron| patron.is_match(texto))
}

/// `_comprobar_referencias(datos)`: cada nombre que se resuelve sale de una consulta del catálogo.
///
/// # Errors
///
/// Con la tabla ausente, una lista que no es una consulta o un argumento sin lista.
pub(super) fn comprobar(datos: &Value, operaciones: &[Value]) -> Result<(), String> {
    let listas = datos["referencias"]
        .as_object()
        .ok_or_else(|| "el catálogo del backend llegó sin su tabla de referencias".to_owned())?;
    for (cual, lista) in listas {
        let consulta = operaciones.iter().any(|operacion| {
            operacion["id"] == lista["operation"]
                && operacion["risk"] == "lectura"
                && operacion.get("execution").is_some()
        });
        if !consulta {
            return Err(format!("{cual}: se lista con algo que no es una consulta"));
        }
    }
    for operacion in operaciones {
        let propiedades: Option<&Map<String, Value>> =
            operacion["inputSchema"]["properties"].as_object();
        for (nombre, spec) in propiedades.into_iter().flatten() {
            if let Some(cual) = spec.get("refiere")
                && !cual.as_str().is_some_and(|cual| listas.contains_key(cual))
            {
                return Err(format!(
                    "{}: «{nombre}» se refiere a algo sin lista",
                    operacion["id"].as_str().unwrap_or_default()
                ));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use std::rc::Rc;

    use serde_json::json;

    use super::*;

    fn filas() -> Vec<Value> {
        vec![
            json!({"id": "qwen4-35b-a3b", "nombre": "Qwen4 35B-A3B", "recurso": "autor/Qwen4-35B-A3B-GGUF"}),
            json!({"id": "qwen3.5-0.8b", "nombre": "Qwen3.5 0.8B", "recurso": "autor/Qwen3.5-0.8B"}),
            json!({"id": "muse-glimmer-1.5-30b", "nombre": "Explora 2 30B sin censura"}),
        ]
    }

    /// Los mismos casos que `test_referencias.py`.
    #[test]
    fn vale_su_id_su_nombre_o_lo_que_lo_distingue() {
        let filas = filas();
        for (pedido, esperado) in [
            ("qwen4-35b-a3b", vec!["qwen4-35b-a3b"]),
            ("Qwen4", vec!["qwen4-35b-a3b"]),
            ("qwen 4", vec!["qwen4-35b-a3b"]),
            ("Qwen4 35B-A3B", vec!["qwen4-35b-a3b"]),
            ("autor/Qwen4-35B-A3B-GGUF", vec!["qwen4-35b-a3b"]),
            ("Glímmer", vec!["muse-glimmer-1.5-30b"]),
            ("Muse Glimmer 1.5", vec!["muse-glimmer-1.5-30b"]),
            ("Qwen", vec!["qwen4-35b-a3b", "qwen3.5-0.8b"]),
            ("Qwen3", vec![]),
            ("Qwen4 8B", vec![]),
            ("30B", vec![]),
            ("4b", vec![]),
            ("Llama", vec![]),
            ("", vec![]),
        ] {
            let encajan: Vec<&str> = encajar(pedido, &filas, &["id", "nombre", "recurso"])
                .into_iter()
                .filter_map(|fila| fila["id"].as_str())
                .collect();
            assert_eq!(encajan, esperado, "{pedido}");
        }
    }

    #[test]
    fn otra_cuantizacion_otro_formato_u_otro_autor_no_es_el_instalado() {
        let filas = filas();
        let campos = ["id", "nombre", "recurso"];
        for pedido in [
            "Qwen4 Q8",
            "qwen4-35b-a3b-mlx",
            "Qwen4 35B-A3B 8bit",
            "otro-autor/Qwen4-35B-A3B",
        ] {
            let encajan = encajar(pedido, &filas, &campos);
            assert_eq!(encajan.len(), 0, "{pedido}");
            let parecen = parecidas(pedido, &filas, &campos);
            assert_eq!(valores(&parecen, "id", "id"), ["qwen4-35b-a3b"], "{pedido}");
        }
        let ninguna: Vec<&Value> = Vec::new();
        assert_eq!(parecidas("Qwen4 sin censura", &filas, &campos), ninguna);
    }

    #[test]
    fn cada_argumento_recibe_lo_que_espera_su_orden_y_nunca_se_adivina() {
        let veces = Rc::new(RefCell::new(0));
        let contadas = Rc::clone(&veces);
        let listas = json!({
            "modelo": {"operation": "estado", "id": "id", "names": ["nombre", "recurso"], "value": "id"},
            "repositorio": {"operation": "estado", "id": "id", "names": ["nombre"], "value": "recurso",
                            "literal": r"[^\s/]+/[^\s/]+"},
        });
        let referencias = Referencias::new(
            listas,
            Box::new(move |_| {
                *contadas.borrow_mut() += 1;
                Ok(filas())
            }),
        );
        let esquema = json!({"properties": {
            "modelo": {"type": "string", "refiere": "modelo", "pattern": "^[a-z0-9.-]+$"},
            "repo": {"type": "string", "refiere": "repositorio"},
        }});
        let resolver = |argumentos: Value| {
            referencias
                .resolver(&esquema, &argumentos)
                .map_err(|fallo| fallo.mensaje)
        };
        assert_eq!(
            resolver(json!({"modelo": "Glimmer", "repo": "Qwen4"})),
            Ok((
                json!({"modelo": "muse-glimmer-1.5-30b", "repo": "autor/Qwen4-35B-A3B-GGUF"}),
                String::new()
            ))
        );
        // Lo ya visto y lo escrito entero no vuelven a preguntar.
        let antes = *veces.borrow();
        let igual = json!({"modelo": "qwen3.5-0.8b", "repo": "Qwen/Qwen4-35B-A3B"});
        assert_eq!(resolver(igual.clone()), Ok((igual, String::new())));
        assert_eq!(*veces.borrow(), antes);
        assert!(resolver(json!({"modelo": "Qwen"})).is_err_and(|m| m.contains("más de uno")));
        assert!(
            resolver(json!({"modelo": "qwen4-35b-a3b-mlx"}))
                .is_err_and(|m| m.contains("Lo más parecido: qwen4-35b-a3b."))
        );
        assert!(
            resolver(json!({"modelo": "Llama 4"})).is_err_and(|m| m.contains("Los que hay: muse"))
        );
        assert!(resolver(json!({"repo": "Glimmer"})).is_err_and(|m| m.contains("«autor/modelo»")));
        assert!(
            resolver(json!({"modelo": "otro"}))
                .is_ok_and(|(_, pista)| pista.contains("qwen4-35b-a3b"))
        );
    }
}
