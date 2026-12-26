//! `modelos-control imagenes-similares --json-stdin` (`imagenes_similares.buscar`): imágenes
//! parecidas a una imagen o a un texto entre las generaciones y las miniaturas del catálogo.
//!
//! Se responden aquí los rechazos: la entrada, el almacenamiento sin conectar y la consulta que no
//! señala una imagen del gestor. La consulta válida ([`consulta`]) pregunta al servicio de
//! embeddings de 127.0.0.1:8737, indexa en SQLite ([`indice`]) y puntúa; si el motor del servicio no
//! está cargado, la memoria libre la mira el original. En una prueba aislada,
//! `GESTOR_IMAGENES_SIMILARES_URL` puede cambiar esa dirección por otra de loopback.

mod consulta;
mod fuentes;
mod indice;
mod servicio;

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::almacenamiento::aviso_sin_almacen;
use brida_nucleo::estado::Fallo;
use brida_nucleo::{Entorno, RutasBrida, json_py};
use serde_json::{Map, Value};

use self::consulta::{Consulta, Entrada};
use self::fuentes::{es_imagen, firma, imagen_de_generacion};
use super::artefactos::{dentro, recortar, unir};
use super::{arrancar, entrada_objeto, responder};

type Campos = Map<String, Value>;

/// `MAX_ENTRADA_B7`, el tope de `_leer_json_limitado`.
const MAX_ENTRADA: usize = 32 * 1024;
/// `DIMENSIONES`, `MAX_LIMITE`, `MAX_TEXTO`, `MAX_BYTES_IMAGEN` y `MAX_IMAGENES`.
const DIMENSIONES: i64 = 256;
const MAX_LIMITE: i64 = 50;
const MAX_TEXTO: usize = 500;
const MAX_BYTES_IMAGEN: u64 = 8 * 1024 * 1024;
const MAX_IMAGENES: usize = 20_000;
/// `limite` y `umbral` por defecto.
const LIMITE: i64 = 20;
const UMBRAL: f64 = 0.0;
/// `AMBITOS` y `EXTENSIONES`.
const AMBITOS: [&str; 2] = ["generaciones", "catalogo"];
const EXTENSIONES: [&str; 4] = [".png", ".jpg", ".jpeg", ".webp"];
/// `URL`, el servicio de embeddings local.
const URL: &str = "http://127.0.0.1:8737";
/// `VARIABLE_URL_PRUEBA`: la dirección del servicio en una prueba aislada.
const VARIABLE_URL_PRUEBA: &str = "GESTOR_IMAGENES_SIMILARES_URL";
const CAMPOS: [&str; 5] = [
    "version_contrato",
    "consulta",
    "ambitos",
    "limite",
    "umbral",
];

/// Responde `imagenes-similares --json-stdin` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    // Otra forma cae en el resto del despachador del original.
    if argumentos.get(1..)? != ["--json-stdin"] {
        return None;
    }
    let respuesta = match entrada_objeto(MAX_ENTRADA) {
        Ok(datos) => buscar(&rutas, &datos),
        Err(respuesta) => respuesta,
    };
    responder(&rutas, respuesta)
}

/// `url()`: la dirección fija o, solo en una prueba aislada, la de `GESTOR_IMAGENES_SIMILARES_URL`.
fn url(rutas: &RutasBrida) -> &str {
    url_de(
        rutas
            .entorno()
            .var(VARIABLE_URL_PRUEBA)
            .filter(|_| rutas.aislado()),
    )
}

/// `RE_URL_PRUEBA.fullmatch(otra) and int(puerto) <= 65535`: `http://127.0.0.1:<puerto>`, con un
/// puerto de 1 a 65535 sin ceros delante.
fn url_de(otra: Option<&str>) -> &str {
    let valida = |otra: &str| {
        otra.strip_prefix("http://127.0.0.1:")
            .is_some_and(|puerto| {
                // Más de cinco cifras sin ceros delante ya pasa de 65535.
                !puerto.starts_with('0')
                    && puerto.bytes().all(|b| b.is_ascii_digit())
                    && puerto.parse::<u32>().is_ok_and(|p| p <= 65_535)
            })
    };
    match otra {
        Some(otra) if valida(otra) => otra,
        _ => URL,
    }
}

/// `{clave: valor, …}` con este orden.
fn objeto<const N: usize>(campos: [(&str, Value); N]) -> Value {
    Value::Object(campos.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
}

/// `_salida("error", error=…)`.
fn rechazo(rutas: &RutasBrida, codigo: &str, mensaje: &str) -> Campos {
    let error = objeto([
        ("codigo", Value::from(codigo)),
        ("mensaje", Value::from(mensaje)),
    ]);
    salida(rutas, "error", [("error", error)])
}

/// `_salida(estado, **campos)`: la respuesta con todos sus campos, en su orden, y estos cambiados.
fn salida<const N: usize>(rutas: &RutasBrida, estado: &str, cambios: [(&str, Value); N]) -> Campos {
    let mut campos: Campos = [
        ("version_contrato", Value::from(1)),
        ("estado", Value::from(estado)),
        ("consulta", Value::Null),
        ("resultados", Value::Array(Vec::new())),
        ("indexadas", Value::Null),
        ("nuevas", Value::Null),
        ("pendientes", Value::Null),
        ("dimensiones", Value::from(DIMENSIONES)),
        ("modelo", Value::from("embeddinggemma-2")),
        (
            "red",
            objeto([
                ("usa", Value::Bool(false)),
                ("local", Value::from(url(rutas))),
            ]),
        ),
        ("lee_llavero", Value::Bool(false)),
        ("error", Value::Null),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect();
    for (clave, valor) in cambios {
        campos.insert(clave.to_owned(), valor);
    }
    campos
}

/// `buscar(datos)`.
fn buscar(rutas: &RutasBrida, datos: &Campos) -> Result<Campos, Fallo> {
    if !json_py::igual_a_uno(datos.get("version_contrato"))
        || datos.keys().any(|k| !CAMPOS.contains(&k.as_str()))
    {
        return Ok(rechazo(
            rutas,
            "entrada",
            "campos: version_contrato, consulta, ambitos?, limite?, umbral?",
        ));
    }
    if !parametros_validos(datos)? {
        let mensaje =
            format!("ambitos ⊆ ['generaciones', 'catalogo'], limite 1..{MAX_LIMITE}, umbral -1..1");
        return Ok(rechazo(rutas, "entrada", &mensaje));
    }
    if !Path::new(rutas.nvme()).is_dir() {
        let mensaje = aviso_sin_almacen(rutas.nvme(), rutas.entorno());
        return Ok(rechazo(rutas, "nvme", &mensaje));
    }
    match consulta_de(rutas, datos)? {
        Ok(consulta) => consulta::responder(rutas, datos, &consulta),
        Err((codigo, mensaje)) => Ok(rechazo(rutas, codigo, &mensaje)),
    }
}

/// `ambitos`, `limite` y `umbral`. Un ámbito que no se puede meter en un `set` (lista u objeto)
/// lanza `TypeError`, y el despachador responde su error interno.
fn parametros_validos(datos: &Campos) -> Result<bool, Fallo> {
    let ambitos_validos = match datos.get("ambitos") {
        None => true,
        Some(Value::Array(lista)) if !lista.is_empty() => {
            if lista.iter().any(|a| a.is_array() || a.is_object()) {
                return Err(Fallo::excepcion());
            }
            lista
                .iter()
                .all(|a| a.as_str().is_some_and(|a| AMBITOS.contains(&a)))
        }
        Some(_) => false,
    };
    let limite_valido = match datos.get("limite") {
        None => true,
        Some(Value::Number(n)) => n.as_i64().is_some_and(|l| (1..=MAX_LIMITE).contains(&l)),
        Some(_) => false,
    };
    let umbral_valido = match datos.get("umbral") {
        None => true,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|u| (-1.0..=1.0).contains(&u)),
        Some(_) => false,
    };
    Ok(ambitos_validos && limite_valido && umbral_valido)
}

/// `raiz_cache()`: las miniaturas que Brida guardó.
fn raiz_cache(rutas: &RutasBrida) -> String {
    unir(&unir(rutas.nvme(), "cache"), "brida-miniaturas")
}

/// `[0-9a-f]{n,m}` entero.
fn hexadecimal(texto: &str, minimo: usize, maximo: usize) -> bool {
    (minimo..=maximo).contains(&texto.len())
        && texto
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// El rechazo de una consulta: su código y su mensaje.
type Rechazo = (&'static str, String);

/// `_consulta(datos)`: lo que se pide al servicio y su descripción, o el rechazo.
fn consulta_de(rutas: &RutasBrida, datos: &Campos) -> Result<Result<Consulta, Rechazo>, Fallo> {
    let mal = |codigo, mensaje: &str| Ok(Err((codigo, mensaje.to_owned())));
    let Some((tipo, valor)) = datos
        .get("consulta")
        .and_then(Value::as_object)
        .filter(|c| c.len() == 1)
        .and_then(|c| c.iter().next())
        .filter(|(tipo, _)| ["ruta", "clave", "job_id", "texto"].contains(&tipo.as_str()))
    else {
        return mal(
            "entrada",
            "consulta: exactamente una de ruta, clave, job_id o texto",
        );
    };
    let Some(valor) = valor.as_str().filter(|v| !recortar(v).is_empty()) else {
        return mal("entrada", &format!("{tipo} debe ser un texto"));
    };
    let tipo = match tipo.as_str() {
        "clave" => "clave",
        "job_id" => "job_id",
        "texto" => "texto",
        _ => "ruta",
    };
    let ruta = match tipo {
        "texto" => {
            if !texto_valido(valor) {
                return mal("entrada", &format!("texto de hasta {MAX_TEXTO} caracteres"));
            }
            let texto = recortar(valor);
            return Ok(Ok(Consulta {
                tipo: "texto",
                valor: texto.to_owned(),
                entrada: Entrada::Texto(format!("task: search result | query: {texto}")),
            }));
        }
        "clave" => {
            if !hexadecimal(valor, 64, 64) {
                return mal("entrada", "clave: 64 hexadecimales (sha256 de la URL)");
            }
            unir(&raiz_cache(rutas), valor)
        }
        "job_id" => {
            if !hexadecimal(valor, 6, 32) {
                return mal("entrada", "job_id no válido");
            }
            match imagen_de_generacion(rutas.generaciones(), valor)? {
                Some(ruta) => ruta,
                None => return mal("imagen", "esa generación no tiene imágenes guardadas"),
            }
        }
        _ => valor.to_owned(),
    };
    // `realpath` de una ruta con NUL lanza `ValueError`: el despachador responde su error interno.
    if ruta.contains('\0') {
        return Err(Fallo::excepcion());
    }
    if !es_del_gestor(
        rutas.entorno(),
        &ruta,
        [rutas.generaciones(), &raiz_cache(rutas)],
    ) {
        return mal(
            "imagen",
            "la imagen no existe o está fuera de las generaciones y la caché",
        );
    }
    Ok(Ok(Consulta {
        tipo,
        valor: valor.to_owned(),
        entrada: Entrada::Imagen(rutas.entorno().real(&ruta)),
    }))
}

/// La imagen está en las generaciones o en la caché de miniaturas, no es un enlace, pesa de 1 byte a
/// 8 MiB y su cabecera es de PNG, JPEG o WebP. El `islink` del original ya lo cubre `_firma`, que mira
/// la propia entrada con `lstat`.
fn es_del_gestor(entorno: &Entorno, ruta: &str, raices: [&str; 2]) -> bool {
    raices.iter().any(|raiz| dentro(entorno, ruta, raiz))
        && firma(ruta).is_some()
        && es_imagen(ruta)
}

/// Hasta 500 caracteres y sin otros de control que el salto de línea y el tabulador.
fn texto_valido(texto: &str) -> bool {
    texto.chars().count() <= MAX_TEXTO && !texto.chars().any(|c| c < ' ' && c != '\n' && c != '\t')
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;
    use std::fs;
    use std::os::unix::fs::symlink;

    use super::*;

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nresto";

    fn escribir(raiz: &Path, relativa: &str, datos: &[u8]) {
        let ruta = raiz.join(relativa);
        fs::create_dir_all(ruta.parent().expect("carpeta")).expect("carpeta");
        fs::write(ruta, datos).expect("archivo");
    }

    fn carpeta(nombre: &str) -> (std::path::PathBuf, String) {
        let base =
            std::env::temp_dir().join(format!("brida-similares-{nombre}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).expect("temporal");
        let real = fs::canonicalize(&base).expect("real");
        let texto = real.to_str().expect("utf-8").to_owned();
        (real, texto)
    }

    #[test]
    fn el_recorrido_sigue_el_orden_y_las_exclusiones_de_os_walk() {
        let (raiz, texto) = carpeta("walk");
        let job = "abcdef12";
        // Ni `previas`, ni carpetas ocultas, ni entradas, ni otras extensiones, ni a menos de tres carpetas.
        escribir(&raiz, &format!("img/a/{job}/previas/p.png"), PNG);
        escribir(&raiz, &format!("img/.b/{job}/x/o.png"), PNG);
        escribir(&raiz, &format!("img/c/{job}/entrada.png"), PNG);
        escribir(&raiz, &format!("img/c/{job}/nota.txt"), PNG);
        escribir(&raiz, &format!("img/{job}/x.png"), PNG);
        assert_eq!(imagen_de_generacion(&texto, job).expect("recorrido"), None);
        // La primera en el orden de `os.walk`: los archivos de una carpeta antes que sus subcarpetas.
        escribir(&raiz, &format!("img/d/{job}/z/hondo.png"), PNG);
        escribir(&raiz, &format!("img/d/{job}/B.JPG"), PNG);
        escribir(&raiz, &format!("img/e/{job}/a.png"), PNG);
        let primera = imagen_de_generacion(&texto, job).expect("recorrido");
        assert_eq!(primera, Some(format!("{texto}/img/d/{job}/B.JPG")));
        // `tipo` es la primera carpeta; `job_id`, la tercera si hay un archivo debajo de ella.
        let mut lista = Vec::new();
        assert!(!fuentes::generaciones(&texto, &mut lista).expect("recorrido"));
        let vistas: Vec<_> = lista
            .iter()
            .map(|c| (c.tipo.as_deref(), c.job_id.as_deref(), c.clave.is_none()))
            .collect();
        assert_eq!(
            vistas,
            [
                (Some("img"), None, true),
                (Some("img"), Some(job), true),
                (Some("img"), Some(job), true),
                (Some("img"), Some(job), true),
            ]
        );
        // Una carpeta enlazada no se recorre.
        escribir(&raiz, &format!("fuera/{job}/y.png"), PNG);
        let otro = "fedcba98";
        escribir(&raiz, &format!("ajeno/q/{otro}/k.png"), PNG);
        symlink(raiz.join("ajeno"), raiz.join("img/enlace")).expect("enlace");
        assert_eq!(
            imagen_de_generacion(&format!("{texto}/img"), otro).expect("recorrido"),
            None
        );
        assert_eq!(
            imagen_de_generacion(&format!("{texto}/nada"), job).expect("recorrido"),
            None
        );
        let _ = fs::remove_dir_all(&raiz);
    }

    #[test]
    fn solo_vale_una_imagen_real_de_las_raices() {
        let (raiz, texto) = carpeta("imagen");
        let entorno = Entorno::nuevo(BTreeMap::new(), texto.clone());
        let generaciones = format!("{texto}/gen");
        let cache = format!("{texto}/cache");
        escribir(&raiz, "gen/a.png", PNG);
        escribir(&raiz, "cache/b", b"\xff\xd8\xffjpeg");
        escribir(&raiz, "cache/w", b"RIFF\0\0\0\0WEBPVP8");
        escribir(&raiz, "cache/riff", b"RIFF\0\0\0\0WAVEfmt");
        escribir(&raiz, "cache/sin-riff", b"RIFX\0\0\0\0WEBPVP8");
        escribir(&raiz, "cache/vacia", b"");
        escribir(&raiz, "cache/texto", b"hola");
        escribir(&raiz, "fuera.png", PNG);
        let grande = vec![0_u8; 8 * 1024 * 1024 + 1];
        let mut grande_png = PNG.to_vec();
        grande_png.extend(grande);
        escribir(&raiz, "gen/grande.png", &grande_png);
        symlink(raiz.join("gen/a.png"), raiz.join("cache/enlace")).expect("enlace");
        let vale =
            |r: &str| es_del_gestor(&entorno, &format!("{texto}/{r}"), [&generaciones, &cache]);
        assert!(vale("gen/a.png") && vale("cache/b") && vale("cache/w"));
        for mala in [
            "cache/riff",
            "cache/sin-riff",
            "cache/vacia",
            "cache/texto",
            "fuera.png",
            "gen/grande.png",
            "cache/enlace",
            "cache/nada",
            "gen",
            "cache/../fuera.png",
        ] {
            assert!(!vale(mala), "{mala}");
        }
        let _ = fs::remove_dir_all(&raiz);
    }

    #[test]
    fn la_url_de_prueba_solo_cuenta_en_una_prueba_aislada() {
        let (raiz, texto) = carpeta("url");
        let prueba = format!("{texto}/btmp/pruebas-gestor/p");
        fs::create_dir_all(format!("{prueba}/datos")).expect("prueba");
        fs::create_dir_all(format!("{texto}/home")).expect("home");
        let rutas = |aislada: bool| {
            let mut variables = BTreeMap::from([
                ("HOME".to_owned(), format!("{texto}/home")),
                ("BRIDA_TMP".to_owned(), format!("{texto}/btmp")),
                (
                    VARIABLE_URL_PRUEBA.to_owned(),
                    "http://127.0.0.1:9".to_owned(),
                ),
            ]);
            if aislada {
                variables.insert("GESTOR_PRUEBA".to_owned(), prueba.clone());
                variables.insert("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos"));
            }
            RutasBrida::resolver(&Entorno::nuevo(variables, format!("{texto}/home")))
                .expect("rutas")
        };
        assert_eq!(url(&rutas(true)), "http://127.0.0.1:9");
        // Sin el modo de prueba, la variable se ignora.
        assert_eq!(url(&rutas(false)), URL);
        assert_eq!(
            url_de(Some("http://127.0.0.1:65535")),
            "http://127.0.0.1:65535"
        );
        for mala in [
            "",
            "http://example.com:80",
            "http://127.0.0.1:65536",
            "http://127.0.0.1:0",
            "http://127.0.0.1:09",
            "http://127.0.0.1:123456",
            "https://127.0.0.1:9",
            "http://127.0.0.1:9/",
            "http://127.0.0.1:+9",
            "http://127.0.0.1:\u{663}",
        ] {
            assert_eq!(url_de(Some(mala)), URL, "{mala}");
        }
        assert_eq!(url_de(None), URL);
        let _ = fs::remove_dir_all(&raiz);
    }

    #[test]
    fn los_parametros_siguen_las_comparaciones_de_python() {
        let datos = |v: Value| v.as_object().expect("objeto").clone();
        let valido = |v: Value| parametros_validos(&datos(v));
        assert_eq!(valido(serde_json::json!({})), Ok(true));
        assert_eq!(
            valido(serde_json::json!({"ambitos": ["catalogo"], "limite": 50, "umbral": -1})),
            Ok(true)
        );
        assert_eq!(
            valido(serde_json::json!({"umbral": 1.0, "limite": 1})),
            Ok(true)
        );
        for malo in [
            serde_json::json!({"ambitos": []}),
            serde_json::json!({"ambitos": "catalogo"}),
            serde_json::json!({"ambitos": ["otro"]}),
            serde_json::json!({"limite": 0}),
            serde_json::json!({"limite": 5.0}),
            serde_json::json!({"limite": true}),
            serde_json::json!({"umbral": 1.5}),
            serde_json::json!({"umbral": false}),
            serde_json::json!({"umbral": null}),
        ] {
            assert_eq!(valido(malo.clone()), Ok(false), "{malo}");
        }
        assert!(valido(serde_json::json!({"ambitos": ["catalogo", [1]]})).is_err());
        assert!(texto_valido(&"ñ".repeat(500)) && texto_valido(" a\n\tb\u{7f}"));
        assert!(
            !texto_valido(&"x".repeat(501)) && !texto_valido("a\rb") && !texto_valido("\u{1f}")
        );
        assert!(
            hexadecimal("abcdef", 6, 32)
                && !hexadecimal("ABCDEF", 6, 32)
                && !hexadecimal("abcde", 6, 32)
        );
    }
}
