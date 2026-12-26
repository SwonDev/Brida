//! `modelos-control motores-reconciliar estado --json` y errores de contrato de lectura
//! (`gestor_modelos/motores_reconciliar.py` §4.1).

use std::collections::BTreeSet;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::montajes::{self, EstadoRuta, UltimoTramo};
use brida_nucleo::motores::{
    ErrorMotor, actual_legado, carpeta, instalable, motivo_no_instalable, registro,
    ruta_instalados, ruta_registro, version_instalada,
};
use brida_nucleo::{RutasBrida, frases, idioma, json_py, util};
use serde_json::{Map, Value};

use crate::modelos_control::{linea, preparar};
use crate::motores::ocultar_credenciales;

const VERSION_CONTRATO: i64 = 2;
const MOTIVO_COLGADO: &str =
    "el almacenamiento donde vive el motor no responde; no se puede comprobar";
const MOTIVO_SIN_VERSION: &str = "hay restos de una instalación sin versión activa";
const MOTIVO_ENLACE_FANTASMA: &str = "la versión activa apunta a una carpeta que no existe";
const MOTIVO_FALTA_BINARIO: &str = "falta el ejecutable de la versión activa";
const MOTIVO_FALTA_PRINCIPAL: &str = "falta el archivo principal de la versión activa";

fn tiene_actualizador(reg: &Map<String, Value>) -> bool {
    reg.values()
        .filter_map(Value::as_object)
        .any(|m| m.get("gestion").and_then(Value::as_str) == Some("actualizador"))
}

/// Los motores `actualizador` llevan el estado de `actualizador_verificable`, que sigue en Python.
/// Rust declara esa rama en lugar de devolver un `verificable` incompleto o un contrato distinto.
pub(crate) fn requiere_python(rutas: &RutasBrida) -> bool {
    registro(rutas).is_ok_and(|reg| tiene_actualizador(&reg))
}

/// Responde `motores-reconciliar estado` (y errores de subverbo desconocido) o declina (`None`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    if argumentos.len() != 3 {
        return None;
    }
    let sub = argumentos[1].as_str();
    let modo = argumentos[2].as_str();
    if !matches!(modo, "--json" | "--json-stdin") {
        return None;
    }
    if sub == "estado" && requiere_python(&rutas) {
        return None;
    }
    if matches!(sub, "preparar" | "aplicar" | "rehabilitar" | "probar") {
        return None;
    }
    let salida = if sub == "estado" {
        if modo == "--json" {
            estado(&rutas)
        } else {
            error_entrada("motores-reconciliar estado solo admite --json")
        }
    } else {
        error_entrada("subverbo de motores-reconciliar desconocido")
    };
    let ok = salida.get("error").is_none_or(Value::is_null);
    let mut stdout = std::io::stdout().lock();
    let texto = ocultar_credenciales(&frases::volcar(rutas.entorno(), Value::Object(salida)));
    linea(&mut stdout, &texto);
    rutas.limpiar_scratch_aislado();
    Some(if ok {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

fn error_entrada(mensaje: &str) -> Map<String, Value> {
    let mut err = Map::new();
    err.insert("codigo".to_owned(), Value::from("entrada"));
    let corto: String = mensaje.chars().take(200).collect();
    err.insert("mensaje".to_owned(), Value::from(corto));
    let mut res = Map::new();
    res.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    res.insert("estado".to_owned(), Value::from("error"));
    res.insert("error".to_owned(), Value::Object(err));
    res
}

fn error_estado(consultado: &str, mensaje: &str) -> Map<String, Value> {
    let mut err = Map::new();
    err.insert("codigo".to_owned(), Value::from("estado"));
    let corto: String = mensaje.chars().take(400).collect();
    err.insert("mensaje".to_owned(), Value::from(corto));
    let mut resumen = Map::new();
    resumen.insert("deseados".to_owned(), Value::from(0));
    resumen.insert("presentes".to_owned(), Value::from(0));
    resumen.insert("ausentes".to_owned(), Value::from(0));
    resumen.insert("colgados".to_owned(), Value::from(0));
    let mut res = Map::new();
    res.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    res.insert("consultado".to_owned(), Value::from(consultado));
    res.insert("estado".to_owned(), Value::from("error"));
    res.insert("error".to_owned(), Value::Object(err));
    res.insert("motores".to_owned(), Value::Array(Vec::new()));
    res.insert("resumen".to_owned(), Value::Object(resumen));
    res
}

fn sondear(rutas: &RutasBrida, ruta: &str) -> EstadoRuta {
    montajes::estado_ruta(
        ruta,
        UltimoTramo::Seguir,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    )
}

fn leer_instalados_estricto(rutas: &RutasBrida) -> Result<Map<String, Value>, String> {
    let ruta = ruta_instalados(rutas);
    if matches!(sondear(rutas, &ruta), EstadoRuta::Inaccesible) {
        return Ok(Map::new());
    }
    let texto = match std::fs::read_to_string(&ruta) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Map::new()),
        Err(e) => {
            return Err(format!(
                "no se puede leer el estado de motores instalados ({ruta}): {e}"
            ));
        }
    };
    let valor: Value = serde_json::from_str(&texto)
        .map_err(|e| format!("no se puede leer el estado de motores instalados ({ruta}): {e}"))?;
    match valor {
        Value::Object(mapa) => Ok(mapa),
        _ => Err(format!(
            "el estado de motores instalados ({ruta}) no es un objeto JSON"
        )),
    }
}

fn leer_catalogo(rutas: &RutasBrida) -> Map<String, Value> {
    let mut modelos = Map::new();
    for (es_cat, ruta) in [(true, rutas.catalogo()), (false, rutas.overrides())] {
        if matches!(sondear(rutas, ruta), EstadoRuta::Inaccesible) {
            continue;
        }
        let Some(Value::Object(datos)) = util::leer_json(Path::new(ruta)) else {
            continue;
        };
        if es_cat && let Some(Value::Object(sub)) = datos.get("modelos") {
            for (k, v) in sub {
                modelos.insert(k.clone(), v.clone());
            }
        } else {
            for (k, v) in datos {
                modelos.insert(k, v);
            }
        }
    }
    modelos
}

fn leer_politica(rutas: &RutasBrida) -> Map<String, Value> {
    let ruta = rutas.estado("actualizaciones-elementos.json");
    if matches!(sondear(rutas, &ruta), EstadoRuta::Inaccesible) {
        return Map::new();
    }
    match util::leer_json(Path::new(&ruta)) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    }
}

fn usado_por(ident: &str, catalogo: &Map<String, Value>) -> bool {
    catalogo.values().filter_map(Value::as_object).any(|spec| {
        spec.get("motor").and_then(Value::as_str) == Some(ident)
            || match spec.get("motores") {
                Some(Value::Object(mapa)) => mapa.contains_key(ident),
                Some(Value::Array(lista)) => lista.iter().any(|x| x.as_str() == Some(ident)),
                _ => false,
            }
    })
}

fn requerido(ident: &str, m: &Map<String, Value>, politica: &Map<String, Value>) -> bool {
    if m.get("requerido") == Some(&Value::Bool(true)) {
        return true;
    }
    politica
        .get("canales")
        .and_then(Value::as_object)
        .and_then(|c| c.get(&format!("motor:{ident}")))
        .and_then(Value::as_object)
        .is_some_and(|e| e.get("requerido") == Some(&Value::Bool(true)))
}

fn calcular_deseados(
    reg: &Map<String, Value>,
    inst: &Map<String, Value>,
    catalogo: &Map<String, Value>,
    politica: &Map<String, Value>,
) -> BTreeSet<String> {
    let mut des = BTreeSet::new();
    for (ident, val) in reg {
        let Some(m) = val.as_object() else {
            continue;
        };
        if m.get("gestion").and_then(Value::as_str) != Some("registro")
            || brida_nucleo::motores::desinstalados::quitado(m)
        {
            continue;
        }
        let en_estado = inst.get(ident).is_some_and(Value::is_object);
        if en_estado || usado_por(ident, catalogo) || requerido(ident, m, politica) {
            des.insert(ident.clone());
        }
    }
    des
}

fn raiz_de(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    m: &Map<String, Value>,
) -> Result<String, ErrorMotor> {
    let gestion = m.get("gestion").and_then(Value::as_str);
    if matches!(gestion, Some("actualizador" | "servicio"))
        && let Some(r) = m
            .get("raiz")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
    {
        return Ok(ruta_registro(rutas, r));
    }
    carpeta(rutas, reg, ident)
}

fn es_ejecutable(ruta: &str) -> bool {
    brida_nucleo::util::es_ejecutable(Path::new(ruta))
}

fn presencia(
    rutas: &RutasBrida,
    m: &Map<String, Value>,
    raiz: &str,
) -> (&'static str, Option<String>, Option<&'static str>) {
    let mut candidatos: Vec<(String, Option<String>)> = vec![(format!("{raiz}/actual"), None)];
    if let Some(legado) = actual_legado(rutas, m) {
        let bin_leg = m
            .get("binario_legado")
            .and_then(Value::as_str)
            .map(|b| ruta_registro(rutas, b));
        candidatos.push((legado, bin_leg));
    }
    for (enlace, binario_legado) in candidatos {
        match sondear(rutas, &enlace) {
            EstadoRuta::Falta => {
                if std::fs::symlink_metadata(&enlace).is_ok() {
                    return ("incompleto", None, Some(MOTIVO_ENLACE_FANTASMA));
                }
                continue;
            }
            EstadoRuta::Existe(_) => {}
            _ => return ("colgado", None, Some(MOTIVO_COLGADO)),
        }
        let Ok(destino_enlace) = std::fs::read_link(&enlace) else {
            continue;
        };
        let version = destino_enlace.to_string_lossy().into_owned();
        let bin_rel = m.get("binario").and_then(Value::as_str).unwrap_or("");
        let binario = binario_legado
            .clone()
            .unwrap_or_else(|| format!("{enlace}/{bin_rel}"));
        if matches!(
            sondear(rutas, &binario),
            EstadoRuta::Inaccesible | EstadoRuta::Bucle
        ) {
            return ("colgado", None, Some(MOTIVO_COLGADO));
        }
        if es_ejecutable(&binario) {
            let principal = if binario_legado.is_none() {
                m.get("principal")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
            } else {
                None
            };
            if let Some(prin) = principal {
                let ruta_prin = format!("{enlace}/{prin}");
                if matches!(
                    sondear(rutas, &ruta_prin),
                    EstadoRuta::Inaccesible | EstadoRuta::Bucle
                ) {
                    return ("colgado", None, Some(MOTIVO_COLGADO));
                }
                if !Path::new(&ruta_prin).is_file() {
                    return ("incompleto", None, Some(MOTIVO_FALTA_PRINCIPAL));
                }
            }
            return ("presente", Some(version), None);
        }
        return ("incompleto", None, Some(MOTIVO_FALTA_BINARIO));
    }
    if matches!(sondear(rutas, raiz), EstadoRuta::Existe(_))
        && let Ok(lectura) = std::fs::read_dir(raiz)
        && lectura
            .flatten()
            .any(|e| !e.file_name().to_string_lossy().starts_with('.'))
    {
        return ("incompleto", None, Some(MOTIVO_SIN_VERSION));
    }
    ("ausente", None, None)
}

struct CamposFila<'a> {
    ident: &'a str,
    deseado: bool,
    estado: &'a str,
    instalada: Option<String>,
    reparable: bool,
    accion: &'a str,
    motivo: Option<String>,
    raiz: Option<String>,
    confianza: &'a str,
}

fn empaquetar_fila(c: CamposFila<'_>) -> Map<String, Value> {
    let mut fila = Map::new();
    fila.insert("id".to_owned(), Value::from(c.ident));
    fila.insert("deseado".to_owned(), Value::Bool(c.deseado));
    fila.insert("estado".to_owned(), Value::from(c.estado));
    fila.insert(
        "instalada".to_owned(),
        c.instalada.map_or(Value::Null, Value::String),
    );
    fila.insert("disponible".to_owned(), Value::Null);
    fila.insert("verificable".to_owned(), Value::Null);
    fila.insert("reparable".to_owned(), Value::Bool(c.reparable));
    fila.insert("accion".to_owned(), Value::from(c.accion));
    fila.insert(
        "motivo".to_owned(),
        c.motivo.map_or(Value::Null, Value::String),
    );
    fila.insert("raiz".to_owned(), c.raiz.map_or(Value::Null, Value::String));
    fila.insert("confianza".to_owned(), Value::from(c.confianza));
    fila
}

fn fila_sin_accion(
    ident: &str,
    des: &BTreeSet<String>,
    estado: &str,
    instalada: Option<String>,
    motivo: Option<String>,
    raiz: Option<String>,
    confianza: &str,
) -> Map<String, Value> {
    empaquetar_fila(CamposFila {
        ident,
        deseado: des.contains(ident),
        estado,
        instalada,
        reparable: false,
        accion: "ninguna",
        motivo,
        raiz,
        confianza,
    })
}

fn construir_fila(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    des: &BTreeSet<String>,
    ident: &str,
    m: &Map<String, Value>,
) -> Map<String, Value> {
    let deseado = des.contains(ident);
    let raiz = match raiz_de(rutas, reg, ident, m) {
        Ok(r) => r,
        Err(e) => {
            return fila_sin_accion(
                ident,
                des,
                "bloqueado",
                None,
                Some(e.mensaje().to_owned()),
                None,
                "local",
            );
        }
    };
    if matches!(
        sondear(rutas, &raiz),
        EstadoRuta::Inaccesible | EstadoRuta::Bucle
    ) {
        return fila_sin_accion(
            ident,
            des,
            "colgado",
            None,
            Some(MOTIVO_COLGADO.to_owned()),
            Some(raiz),
            "colgado",
        );
    }
    if matches!(
        m.get("gestion").and_then(Value::as_str),
        Some("actualizador" | "servicio")
    ) {
        let instalada = version_instalada(rutas, reg, ident).ok().flatten();
        return fila_sin_accion(
            ident,
            des,
            "externo",
            instalada,
            motivo_no_instalable(reg, ident, idioma::resolver(rutas.entorno())),
            Some(raiz),
            "local",
        );
    }
    let motivo_no = motivo_no_instalable(reg, ident, idioma::resolver(rutas.entorno()));
    if json_py::verdadero(m.get("bloqueo")) || motivo_no.is_some() {
        return fila_sin_accion(
            ident,
            des,
            "bloqueado",
            None,
            Some(motivo_no.unwrap_or_else(|| "el registro lo marca como bloqueado".to_owned())),
            Some(raiz),
            "local",
        );
    }
    let (estado_p, version, motivo_p) = presencia(rutas, m, &raiz);
    let (accion, reparable, motivo_fin) = match estado_p {
        "presente" => ("ninguna", false, None),
        "colgado" => (
            "ninguna",
            false,
            Some(motivo_p.unwrap_or(MOTIVO_COLGADO).to_owned()),
        ),
        _ => {
            let acc = if deseado && instalable(reg, ident) {
                if estado_p == "ausente" {
                    "instalar"
                } else {
                    "reparar"
                }
            } else {
                "ninguna"
            };
            (acc, acc != "ninguna", motivo_p.map(str::to_owned))
        }
    };
    empaquetar_fila(CamposFila {
        ident,
        deseado,
        estado: estado_p,
        instalada: (estado_p == "presente").then_some(version).flatten(),
        reparable,
        accion,
        motivo: motivo_fin,
        raiz: Some(raiz),
        confianza: if estado_p == "colgado" {
            "colgado"
        } else {
            "local"
        },
    })
}

/// `motores_reconciliar.estado()` de solo lectura, sin red ni escrituras.
pub(crate) fn estado(rutas: &RutasBrida) -> Map<String, Value> {
    estado_con(rutas, || registro(rutas))
}

/// [`estado`] con el registro que se le da (la pasada de `motores-registro-actualizar` usa el
/// que ya leyó; sus pruebas, uno propio).
pub(crate) fn estado_con(
    rutas: &RutasBrida,
    leer_registro: impl FnOnce() -> Result<Map<String, Value>, ErrorMotor>,
) -> Map<String, Value> {
    let consultado = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    if let Some(err_raices) = rutas.raices_error() {
        return error_estado(
            &consultado,
            &format!("las raíces configuradas no son válidas: {err_raices}"),
        );
    }
    let reg = match leer_registro() {
        Ok(r) => r,
        Err(e) => return error_estado(&consultado, e.mensaje()),
    };
    let instalados = match leer_instalados_estricto(rutas) {
        Ok(i) => i,
        Err(msg) => return error_estado(&consultado, &msg),
    };
    let catalogo = leer_catalogo(rutas);
    let politica = leer_politica(rutas);
    let des = calcular_deseados(&reg, &instalados, &catalogo, &politica);
    let mut claves: Vec<&String> = reg.keys().collect();
    claves.sort();
    let mut filas = Vec::new();
    let mut presentes = 0_usize;
    let mut ausentes = 0_usize;
    let mut colgados = 0_usize;
    for ident in claves {
        let Some(m) = reg.get(ident).and_then(Value::as_object) else {
            continue;
        };
        let fila = construir_fila(rutas, &reg, &des, ident, m);
        if fila.get("deseado") == Some(&Value::Bool(true)) {
            match fila.get("estado").and_then(Value::as_str) {
                Some("presente") => presentes += 1,
                Some("ausente") => ausentes += 1,
                Some("colgado") => colgados += 1,
                _ => {}
            }
        }
        filas.push(Value::Object(fila));
    }
    let mut resumen = Map::new();
    resumen.insert("deseados".to_owned(), Value::from(des.len()));
    resumen.insert("presentes".to_owned(), Value::from(presentes));
    resumen.insert("ausentes".to_owned(), Value::from(ausentes));
    resumen.insert("colgados".to_owned(), Value::from(colgados));
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    salida.insert("consultado".to_owned(), Value::from(consultado));
    salida.insert("estado".to_owned(), Value::from("ok"));
    salida.insert("error".to_owned(), Value::Null);
    salida.insert("motores".to_owned(), Value::Array(filas));
    salida.insert("resumen".to_owned(), Value::Object(resumen));
    salida
}

#[cfg(test)]
mod pruebas {
    use super::tiene_actualizador;
    use serde_json::{Map, json};

    #[test]
    fn detecta_solo_actualizadores_para_delegar() {
        let mut registro = Map::new();
        registro.insert("regular".to_owned(), json!({"gestion": "registro"}));
        registro.insert("servicio".to_owned(), json!({"gestion": "servicio"}));
        assert!(!tiene_actualizador(&registro));
        registro.insert(
            "actualizador".to_owned(),
            json!({"gestion": "actualizador"}),
        );
        assert!(tiene_actualizador(&registro));
    }
}
