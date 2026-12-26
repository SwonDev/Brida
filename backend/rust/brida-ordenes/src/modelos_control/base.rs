//! Orden modelos-control base estado --json: inventario de dependencias, solo lectura.

use std::collections::HashSet;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::motores::catalogo::python_control;
use brida_nucleo::motores::externo::{Ejecutor, EjecutorReal};
use brida_nucleo::motores::resolucion::{
    self, Candidata, EstadoVersion, ejecutable, estado_version, humo, orden, resolver, suficiente,
    version_estable,
};
use brida_nucleo::{RutasBrida, frases};
use serde_json::{Map, Value, json};

use super::{base_servicios, linea, preparar};
use crate::motores::ocultar_credenciales;

const CAMPOS: &[&str] = &[
    "resolutor",
    "id",
    "licencia",
    "sha256",
    "opcional",
    "version_minima",
    "actualizacion",
    "nivel",
    "version_fijada",
    "bytes",
    "instalable_propia",
    "origen",
    "humo",
    "sin_fijacion_motivo",
];
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let es_estado = argumentos == ["base", "estado", "--json"];
    let es_estado_version = argumentos.len() == 5
        && argumentos[0] == "base"
        && argumentos[1] == "estado-version"
        && argumentos[4] == "--json";
    if !es_estado && !es_estado_version {
        return None;
    }
    let rutas = preparar(argumentos)?;
    if es_estado && crate::motores::requiere_python(&rutas) {
        return None;
    }
    let salida = if es_estado {
        estado(&rutas)
    } else {
        estado_version_orden(&rutas, &argumentos[2], &argumentos[3])
    };
    let correcto = salida.get("error").is_some_and(Value::is_null);
    let texto = ocultar_credenciales(&frases::volcar(rutas.entorno(), Value::Object(salida)));
    let mut stdout = std::io::stdout().lock();
    linea(&mut stdout, &texto);
    rutas.limpiar_scratch_aislado();
    Some(if correcto {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

fn estado(rutas: &RutasBrida) -> Map<String, Value> {
    let manifiesto = match leer_manifiesto(rutas) {
        Ok(m) => m,
        Err(error) => return error,
    };
    let Some(componentes) = manifiesto.get("componentes").and_then(Value::as_array) else {
        return error_manifiesto("el manifiesto no contiene componentes");
    };
    let ejecutables: HashSet<&str> = manifiesto
        .get("ejecutables_declarados")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let python = Some(python_control(rutas)).filter(|p| ejecutable(Path::new(p)));
    let mut filas = Vec::with_capacity(componentes.len());
    for componente in componentes {
        let Some(pieza) = componente.as_object() else {
            return error_manifiesto("cada componente debe ser un objeto");
        };
        let mut fila = Map::new();
        for campo in CAMPOS {
            if let Some(v) = pieza.get(*campo) {
                fila.insert((*campo).to_owned(), v.clone());
            }
        }
        let ident = pieza.get("id").and_then(Value::as_str).unwrap_or_default();
        if matches!(ident, "mcode-servidor" | "gltfkit2") {
            fija(
                &mut fila,
                "incluida_en_app",
                pieza.get("version_fijada").cloned().unwrap_or(Value::Null),
            );
        } else if ident == "modelos-control" {
            estado_modelos_control(&mut fila, pieza, rutas);
        } else if ident == "python-app" {
            estado_python(&mut fila, pieza, python.as_deref(), rutas);
        } else if ident == "packaging" {
            estado_packaging(&mut fila, pieza, python.as_deref(), rutas);
        } else if matches!(ident, "embeddinggemma-2-bf16" | "laya-multilingual")
            || !ejecutables.contains(ident)
        {
            fija(
                &mut fila,
                "declarada_dinamica",
                pieza.get("version_fijada").cloned().unwrap_or(Value::Null),
            );
        } else {
            estado_ejecutable(&mut fila, pieza, rutas);
        }
        filas.push(Value::Object(fila));
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(1));
    salida.insert("estado".to_owned(), json!("ok"));
    salida.insert("error".to_owned(), Value::Null);
    salida.insert("dependencias".to_owned(), Value::Array(filas.clone()));
    salida.insert("resumen".to_owned(), Value::Object(resumen(&filas)));
    salida.insert(
        "fuentes_dinamicas".to_owned(),
        manifiesto
            .get("fuentes_dinamicas")
            .cloned()
            .unwrap_or_else(|| json!({})),
    );
    salida.insert(
        "motores".to_owned(),
        Value::Object(crate::motores::estado_reconciliar(rutas)),
    );
    salida.insert(
        "servicios".to_owned(),
        Value::Object(base_servicios::inventariar(rutas)),
    );
    salida
}

fn error_manifiesto(mensaje: &str) -> Map<String, Value> {
    error_codigo("manifiesto", mensaje)
}

fn error_codigo(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut e = Map::new();
    e.insert("codigo".to_owned(), json!(codigo));
    e.insert("mensaje".to_owned(), json!(mensaje));
    let mut r = Map::new();
    r.insert("version_contrato".to_owned(), json!(1));
    r.insert("estado".to_owned(), json!("error"));
    r.insert("error".to_owned(), Value::Object(e));
    r
}

/// Lee y valida el manifiesto de dependencias; `Err` trae el sobre de error ya listo.
fn leer_manifiesto(rutas: &RutasBrida) -> Result<Map<String, Value>, Map<String, Value>> {
    resolucion::manifiesto(rutas).map_err(|mensaje| error_manifiesto(&mensaje))
}

/// `base estado-version <componente> <version> --json`: salud de seguridad de una versión
/// concreta, para que la App juzgue candidatos de instalación antes de cargarlos.
fn estado_version_orden(rutas: &RutasBrida, componente: &str, version: &str) -> Map<String, Value> {
    match leer_manifiesto(rutas) {
        Ok(manifiesto) => estado_version_desde_manifiesto(&manifiesto, componente, version),
        Err(error) => error,
    }
}

fn estado_version_desde_manifiesto(
    manifiesto: &Map<String, Value>,
    componente: &str,
    version: &str,
) -> Map<String, Value> {
    let pieza = manifiesto
        .get("componentes")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .find_map(|c| {
            c.as_object()
                .filter(|o| o.get("id").and_then(Value::as_str) == Some(componente))
                .cloned()
        });
    let Some(pieza) = pieza else {
        return error_codigo(
            "entrada",
            &format!("el componente «{componente}» no está en el manifiesto de base"),
        );
    };
    let seg = estado_version(&pieza, version);
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(1));
    salida.insert("estado".to_owned(), json!("ok"));
    salida.insert("error".to_owned(), Value::Null);
    salida.insert("estado_version".to_owned(), json!(seg.estado));
    salida.insert("ultima_version_estable".to_owned(), seg.ultima);
    salida.insert("avisos_seguridad".to_owned(), seg.avisos);
    salida
}

fn fija(fila: &mut Map<String, Value>, estado: &str, version: Value) {
    fila.insert("estado".to_owned(), json!(estado));
    fila.insert("version".to_owned(), version);
    fila.insert("ruta".to_owned(), Value::Null);
    fila.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
}

fn estado_modelos_control(
    fila: &mut Map<String, Value>,
    pieza: &Map<String, Value>,
    rutas: &RutasBrida,
) {
    let bin = rutas
        .entorno()
        .backend()
        .map(|b| Path::new(b).join("bin/modelos-control"));
    if let Some(bin) = bin.filter(|p| ejecutable(p)) {
        let real = bin.canonicalize().unwrap_or(bin);
        fila.insert("estado".to_owned(), json!("presente"));
        fila.insert("version".to_owned(), Value::Null);
        fila.insert("ruta".to_owned(), json!(real.to_string_lossy()));
        fila.insert("decision".to_owned(), Value::Null);
        fila.insert(
            "ocupacion_ejecutable_bytes".to_owned(),
            json!(std::fs::metadata(real).ok().map(|m| m.len())),
        );
    } else {
        estado_ejecutable(fila, pieza, rutas);
    }
}

fn estado_python(
    f: &mut Map<String, Value>,
    p: &Map<String, Value>,
    python: Option<&str>,
    r: &RutasBrida,
) {
    let v = python.and_then(|bin| humo(bin, &["--version"], r));
    if let Some(v) = v {
        let seg = estado_version(p, &v);
        let estado = if seg.estado == "vulnerable" {
            "vulnerable"
        } else if suficiente(&v, p.get("version_minima").and_then(Value::as_str)) {
            "presente"
        } else {
            "version_incompatible"
        };
        f.insert("estado".to_owned(), json!(estado));
        f.insert("version".to_owned(), json!(v));
        f.insert("estado_version".to_owned(), json!(seg.estado));
        f.insert("ultima_version_estable".to_owned(), seg.ultima);
        f.insert("avisos_seguridad".to_owned(), seg.avisos);
        f.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
        f.insert("ruta".to_owned(), json!("runtime activo"));
    } else {
        f.insert("estado".to_owned(), json!("pendiente"));
        f.insert("version".to_owned(), Value::Null);
        f.insert("estado_version".to_owned(), json!("versión sin comprobar"));
        f.insert("ultima_version_estable".to_owned(), Value::Null);
        f.insert("avisos_seguridad".to_owned(), json!([]));
        f.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
        f.insert("ruta".to_owned(), json!("runtime activo"));
    }
}

fn estado_packaging(
    f: &mut Map<String, Value>,
    p: &Map<String, Value>,
    python: Option<&str>,
    r: &RutasBrida,
) {
    let v = python.and_then(|bin| {
        let code = "import importlib.metadata; print(importlib.metadata.version('packaging'))";
        let out = EjecutorReal.ejecutar(&orden(bin, &["-c", code], r)).ok()?;
        if !out.bien() {
            return None;
        }
        version_estable(&out.stdout)
    });
    if let Some(v) = v {
        let seg = estado_version(p, &v);
        let estado = if seg.estado == "vulnerable" {
            "vulnerable"
        } else if suficiente(&v, p.get("version_minima").and_then(Value::as_str)) {
            "presente"
        } else {
            "version_incompatible"
        };
        f.insert("estado".to_owned(), json!(estado));
        f.insert("version".to_owned(), json!(v));
        f.insert("estado_version".to_owned(), json!(seg.estado));
        f.insert("ultima_version_estable".to_owned(), seg.ultima);
        f.insert("avisos_seguridad".to_owned(), seg.avisos);
        f.insert("ruta".to_owned(), json!("runtime activo"));
        f.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
    } else {
        f.insert("estado".to_owned(), json!("pendiente"));
        f.insert("version".to_owned(), Value::Null);
        f.insert("ruta".to_owned(), Value::Null);
        f.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
    }
}

fn estado_ejecutable(
    fila: &mut Map<String, Value>,
    pieza: &Map<String, Value>,
    rutas: &RutasBrida,
) {
    if let Some(candidata) = resolver(pieza, rutas) {
        estado_ejecutable_con_candidata(fila, pieza, &candidata);
    } else {
        estado_ejecutable_sin_candidata(fila, pieza);
    }
}

fn estado_ejecutable_con_candidata(
    fila: &mut Map<String, Value>,
    pieza: &Map<String, Value>,
    candidata: &Candidata,
) {
    let id = pieza.get("id").and_then(Value::as_str).unwrap_or_default();
    let ffmpeg_con_aviso = matches!(id, "ffmpeg" | "ffprobe")
        && matches!(
            candidata.estado.estado.as_str(),
            "versión sin comprobar" | "vulnerable_sin_corrección"
        );
    if ffmpeg_con_aviso {
        let aviso = if candidata.estado.estado == "versión sin comprobar" {
            "No se pudo comprobar si FFmpeg tiene avisos de seguridad; Brida mantiene esta versión como sin comprobar".to_owned()
        } else {
            aviso_ffmpeg("vulnerable_sin_corrección", &candidata.version)
        };
        fila.insert("estado".to_owned(), json!("reutilizada_con_aviso"));
        candidata_fila_sin_motivo(fila, candidata);
        fila.insert("decision".to_owned(), json!("usar_con_aviso"));
        fila.insert("aviso".to_owned(), json!(aviso));
        fila.insert("motivo".to_owned(), json!(aviso));
        return;
    }

    if !matches!(
        candidata.estado.estado.as_str(),
        "vulnerable" | "vulnerable_sin_corrección"
    ) {
        fila.insert("estado".to_owned(), json!("reutilizada"));
        candidata_fila(fila, candidata);
        fila.insert("decision".to_owned(), json!("reutilizar_externa"));
        return;
    }

    let instalable = pieza
        .get("instalable_propia")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let propia = if instalable {
        estado_propia(pieza)
    } else {
        EstadoVersion {
            estado: candidata.estado.estado.clone(),
            ultima: candidata.estado.ultima.clone(),
            avisos: candidata.estado.avisos.clone(),
            version: Some(candidata.version.clone()),
        }
    };
    estado_ejecutable_vulnerable(fila, pieza, &propia, candidata);
}

fn estado_ejecutable_vulnerable(
    fila: &mut Map<String, Value>,
    pieza: &Map<String, Value>,
    propia: &EstadoVersion,
    candidata: &Candidata,
) {
    let id = pieza.get("id").and_then(Value::as_str).unwrap_or_default();
    let instalable = pieza
        .get("instalable_propia")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let propia_vulnerable = matches!(
        propia.estado.as_str(),
        "vulnerable" | "vulnerable_sin_corrección"
    );
    let estado_fila = if propia_vulnerable || !instalable {
        "vulnerable"
    } else {
        "instalacion_propia_pendiente"
    };
    let decision = if propia_vulnerable || !instalable {
        "resolver_dependencia"
    } else {
        "instalar_propia"
    };
    let version = propia.version.as_deref().unwrap_or(&candidata.version);

    fila.insert("estado".to_owned(), json!(estado_fila));
    fila.insert("decision".to_owned(), json!(decision));
    fila.insert("version".to_owned(), json!(version));
    fila.insert("ruta".to_owned(), Value::Null);
    fila.insert(
        "motivo".to_owned(),
        json!(if id == "ffmpeg" {
            aviso_ffmpeg(estado_fila, version)
        } else {
            "la copia externa tiene avisos de seguridad conocidos".to_owned()
        }),
    );
    seguridad_fila(fila, propia);
    fila.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
    fila.insert(
        "version_externa_vulnerable".to_owned(),
        json!(candidata.version),
    );
}

fn estado_ejecutable_sin_candidata(fila: &mut Map<String, Value>, pieza: &Map<String, Value>) {
    let instalable = pieza
        .get("instalable_propia")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let propia = if instalable {
        estado_propia(pieza)
    } else {
        EstadoVersion::desconocida(None)
    };
    let vulnerable = matches!(
        propia.estado.as_str(),
        "vulnerable" | "vulnerable_sin_corrección"
    );
    let opcional = pieza
        .get("opcional")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let (estado, decision) = if vulnerable {
        ("vulnerable", "resolver_dependencia")
    } else if instalable {
        ("instalacion_propia_pendiente", "instalar_propia")
    } else if opcional {
        ("opcional_ausente", "omitir_opcional")
    } else {
        ("pendiente", "resolver_dependencia")
    };

    fila.insert("estado".to_owned(), json!(estado));
    fila.insert("decision".to_owned(), json!(decision));
    fila.insert(
        "version".to_owned(),
        propia
            .version
            .as_ref()
            .map_or(Value::Null, |version| json!(version)),
    );
    fila.insert("ruta".to_owned(), Value::Null);
    fila.insert(
        "motivo".to_owned(),
        json!(if vulnerable {
            "la versión fijada tiene avisos de seguridad conocidos"
        } else {
            "no está disponible"
        }),
    );
    if instalable {
        seguridad_fila(fila, &propia);
    }
    fila.insert("ocupacion_ejecutable_bytes".to_owned(), Value::Null);
}

fn candidata_fila(f: &mut Map<String, Value>, c: &Candidata) {
    f.insert("version".into(), json!(c.version));
    f.insert("motivo".into(), Value::Null);
    f.insert("ruta".into(), json!(c.ruta));
    f.insert(
        "ocupacion_ejecutable_bytes".into(),
        c.bytes.map_or(Value::Null, |n| json!(n)),
    );
    seguridad_fila(f, &c.estado);
}
fn candidata_fila_sin_motivo(f: &mut Map<String, Value>, c: &Candidata) {
    f.insert("version".into(), json!(c.version));
    f.insert("ruta".into(), json!(c.ruta));
    f.insert(
        "ocupacion_ejecutable_bytes".into(),
        c.bytes.map_or(Value::Null, |n| json!(n)),
    );
    seguridad_fila(f, &c.estado);
}
fn seguridad_fila(f: &mut Map<String, Value>, e: &EstadoVersion) {
    f.insert("estado_version".into(), json!(e.estado));
    f.insert("ultima_version_estable".into(), e.ultima.clone());
    f.insert("avisos_seguridad".into(), e.avisos.clone());
}
fn estado_propia(p: &Map<String, Value>) -> EstadoVersion {
    let v = p.get("version_fijada").and_then(Value::as_str);
    let Some(v) = v else {
        return EstadoVersion::desconocida(None);
    };
    let mut e = estado_version(p, v);
    e.version = Some(v.to_owned());
    e
}

fn resumen(rows: &[Value]) -> Map<String, Value> {
    let mut out = Map::new();
    let mut seen = HashSet::<(Value, Value)>::new();
    let mut bytes = 0u64;
    let mut dinamicos = Vec::new();
    let mut faltan = Vec::new();
    let mut opc = Vec::new();
    for row in rows {
        let Some(f) = row.as_object() else {
            continue;
        };
        let id = f.get("id").cloned().unwrap_or(Value::Null);
        let b = f.get("bytes").cloned().unwrap_or(Value::Null);
        if let Some(n) = b.as_u64() {
            if seen.insert((f.get("sha256").cloned().unwrap_or(Value::Null), b)) {
                bytes = bytes.saturating_add(n);
            }
        } else {
            dinamicos.push(id.clone());
        }
        if f.get("estado").and_then(Value::as_str).is_some_and(|s| {
            matches!(
                s,
                "pendiente"
                    | "version_incompatible"
                    | "instalacion_propia_pendiente"
                    | "vulnerable"
            )
        }) {
            faltan.push(id.clone());
        }
        if f.get("estado").and_then(Value::as_str) == Some("opcional_ausente") {
            opc.push(id);
        }
    }
    out.insert("componentes".into(), json!(rows.len()));
    out.insert("bytes_declarados_conocidos".into(), json!(bytes));
    out.insert("bytes_dinamicos".into(), json!(dinamicos));
    out.insert("faltantes".into(), json!(faltan));
    out.insert("opcionales_ausentes".into(), json!(opc));
    out
}
fn aviso_ffmpeg(estado: &str, v: &str) -> String {
    if estado == "vulnerable_sin_corrección" {
        format!(
            "FFmpeg {v} tiene un aviso de seguridad. No hay una versión corregida disponible; Brida lo actualizará automáticamente en cuanto exista."
        )
    } else {
        format!(
            "FFmpeg {v} tiene un aviso de seguridad. Hay una versión corregida disponible; Brida lo está actualizando automáticamente."
        )
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn estado_version_componente_desconocido_es_error() {
        let manifiesto = json!({"version_contrato": 1, "componentes": [{"id": "ffmpeg"}]});
        let salida =
            estado_version_desde_manifiesto(manifiesto.as_object().unwrap(), "no-existe", "1.0");
        assert_eq!(salida.get("estado").and_then(Value::as_str), Some("error"));
        assert_eq!(
            salida
                .get("error")
                .and_then(|e| e.get("codigo"))
                .and_then(Value::as_str),
            Some("entrada")
        );
    }
    #[test]
    fn estado_version_conocido_sin_red_informa_sin_comprobar() {
        let manifiesto = json!({"version_contrato": 1,
            "componentes": [{"id": "ffmpeg", "version_minima": "4.0"}]});
        let salida =
            estado_version_desde_manifiesto(manifiesto.as_object().unwrap(), "ffmpeg", "6.0");
        assert_eq!(salida.get("estado").and_then(Value::as_str), Some("ok"));
        assert!(salida.get("error").is_some_and(Value::is_null));
        assert_eq!(
            salida.get("estado_version").and_then(Value::as_str),
            Some("versión sin comprobar")
        );
    }
}
