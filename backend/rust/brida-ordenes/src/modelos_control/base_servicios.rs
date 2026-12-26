//! Inventario de servicios externos reutilizando motores.json; solo hace sondas HTTP a loopback.

use std::os::unix::net::UnixStream;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use brida_nucleo::RutasBrida;
use brida_nucleo::montajes::{self, EstadoRuta, UltimoTramo};
use brida_nucleo::motores::{registro, ruta_registro};
use serde_json::{Map, Value, json};

const INACCESIBLE: &str = "inaccesible";

pub(super) fn inventariar(rutas: &RutasBrida) -> Map<String, Value> {
    let reg = match registro(rutas) {
        Ok(reg) => reg,
        Err(error) => {
            let mut out = Map::new();
            out.insert("estado".into(), json!("error"));
            out.insert(
                "error".into(),
                json!(format!(
                    "no se pudo sondear el estado de servicios: {}",
                    error.mensaje()
                )),
            );
            return out;
        }
    };
    let mut ids: Vec<&String> = reg
        .iter()
        .filter_map(|(id, f)| {
            (f.get("gestion").and_then(Value::as_str) == Some("servicio")).then_some(id)
        })
        .collect();
    ids.sort();
    let servicios: Vec<Value> = ids
        .into_iter()
        .filter_map(|id| Some(estado_servicio(id, reg.get(id)?.as_object()?, rutas)))
        .collect();
    let mut resumen = Map::new();
    for estado in ["sano", "presente", "ausente", "inaccesible", "desconocido"] {
        resumen.insert(
            estado.into(),
            json!(
                servicios
                    .iter()
                    .filter(|s| s.get("estado").and_then(Value::as_str) == Some(estado))
                    .count()
            ),
        );
    }
    resumen.insert(
        "brida".into(),
        json!(
            servicios
                .iter()
                .filter(|s| s.get("propietario").and_then(Value::as_str) == Some("brida"))
                .count()
        ),
    );
    let capturado = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |t| t.as_secs_f64());
    let mut out = Map::new();
    out.insert("version".into(), json!(1));
    out.insert("capturado".into(), json!(capturado));
    out.insert("servicios".into(), json!(servicios));
    out.insert("resumen".into(), Value::Object(resumen));
    out
}

fn estado_servicio(id: &str, ficha: &Map<String, Value>, rutas: &RutasBrida) -> Value {
    let servicio = ficha.get("servicio").and_then(Value::as_object);
    let binario = path_field(ficha.get("binario"), rutas);
    let principal = path_field(ficha.get("principal"), rutas);
    let declaradas: Vec<&str> = [binario.as_deref(), principal.as_deref()]
        .into_iter()
        .flatten()
        .collect();
    let artefacto = if declaradas.is_empty() {
        None
    } else {
        let estados: Vec<_> = declaradas.iter().map(|p| estado_ruta(p, rutas)).collect();
        if estados.contains(&INACCESIBLE) {
            Some(INACCESIBLE)
        } else if estados.iter().all(|e| *e == "ausente") {
            Some("ausente")
        } else {
            Some("presente")
        }
    };
    let salud = salud(servicio, rutas);
    let (estado, motivo) = clasificar(artefacto, salud);
    let ejecutable = binario.as_deref().or(principal.as_deref());
    let (propietario, propiedad) = propiedad(ficha, ejecutable, rutas);
    let puede = propietario == "brida"
        && matches!(estado, "ausente" | "presente")
        && ficha.get("receta").is_some_and(Value::is_object)
        && credencial_ok(ficha, rutas);
    let instruccion = if propietario != "brida" {
        let arranque = servicio
            .and_then(|s| s.get("arranque"))
            .and_then(Value::as_str)
            .unwrap_or("Ábrelo o instálalo con su propio mantenedor.");
        Some(format!(
            "Servicio externo: no lo gestiona Brida. {arranque}"
        ))
    } else if estado == INACCESIBLE {
        Some("Brida lo posee, pero su raíz no responde: no se repara hasta que vuelva.".to_owned())
    } else if !puede {
        Some("Brida lo posee pero no puede repararlo: falta receta o credencial.".to_owned())
    } else {
        None
    };
    let identidad = principal
        .or(binario)
        .or_else(|| {
            servicio
                .and_then(|s| s.get("url"))
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .or_else(|| {
            servicio
                .and_then(|s| s.get("socket"))
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .or_else(|| {
            servicio
                .and_then(|s| s.get("mcp"))
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .map(|p| abreviar(&p, rutas.home()));
    json!({"id":id,"estado":estado,"motivo":motivo,"propietario":propietario,"propiedad":propiedad,
        "puede_reparar":puede,"instruccion":instruccion,"identidad":identidad})
}

fn path_field(v: Option<&Value>, r: &RutasBrida) -> Option<String> {
    let s = v?.as_str()?;
    (!s.is_empty()).then(|| ruta_registro(r, s))
}

fn estado_ruta(path: &str, r: &RutasBrida) -> &'static str {
    match montajes::estado_ruta(
        path,
        UltimoTramo::Seguir,
        r.entorno().home_para_expandir(),
        r.entorno().cwd(),
    ) {
        EstadoRuta::Inaccesible | EstadoRuta::Bucle => INACCESIBLE,
        EstadoRuta::Falta => "ausente",
        EstadoRuta::Existe(_) => "presente",
        _ => "desconocido",
    }
}

fn salud(s: Option<&Map<String, Value>>, r: &RutasBrida) -> &'static str {
    let Some(s) = s else { return "sin_señal" };
    if let Some(base) = s
        .get("url")
        .and_then(Value::as_str)
        .filter(|v| !v.is_empty())
    {
        let path = s.get("salud").and_then(Value::as_str).unwrap_or("/health");
        let path = if path.contains("://") || path.starts_with("//") {
            "/health"
        } else {
            path
        };
        return http_sano(&format!(
            "{}/{}",
            base.trim_end_matches('/'),
            path.trim_start_matches('/')
        ));
    }
    let Some(socket) = s.get("socket").and_then(Value::as_str) else {
        return "sin_señal";
    };
    let path = r.entorno().expandir(socket);
    match estado_ruta(&path, r) {
        "ausente" => "sin_respuesta",
        "inaccesible" => INACCESIBLE,
        _ => unix_sano(&path),
    }
}

fn http_sano(url: &str) -> &'static str {
    let Ok(uri) = url.parse::<ureq::http::Uri>() else {
        return "sin_respuesta";
    };
    if uri.scheme_str() != Some("http") {
        return "sin_respuesta";
    }
    let host = uri
        .host()
        .unwrap_or_default()
        .trim_matches(['[', ']'])
        .to_ascii_lowercase();
    if !matches!(host.as_str(), "127.0.0.1" | "localhost" | "::1") {
        return "sin_respuesta";
    }
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(2)))
        .max_redirects(0)
        .proxy(None)
        .build()
        .into();
    match agent.get(url).call() {
        Ok(response) if (200..300).contains(&response.status().as_u16()) => "sano",
        Err(ureq::Error::Io(e))
            if matches!(
                e.kind(),
                std::io::ErrorKind::TimedOut | std::io::ErrorKind::PermissionDenied
            ) =>
        {
            INACCESIBLE
        }
        _ => "sin_respuesta",
    }
}

fn unix_sano(path: &str) -> &'static str {
    let (tx, rx) = std::sync::mpsc::channel();
    let p = path.to_owned();
    std::thread::spawn(move || {
        let _ = tx.send(UnixStream::connect(p).is_ok());
    });
    match rx.recv_timeout(Duration::from_secs(2)) {
        Ok(true) => "sano",
        Ok(false) => "sin_respuesta",
        Err(_) => INACCESIBLE,
    }
}

fn clasificar(artefacto: Option<&str>, salud: &str) -> (&'static str, &'static str) {
    if artefacto == Some(INACCESIBLE) || salud == INACCESIBLE {
        (
            INACCESIBLE,
            "su raíz o su salud no responden; no se da por ausente",
        )
    } else if salud == "sano" {
        ("sano", "responde a su comprobación de salud")
    } else if artefacto == Some("ausente") {
        (
            "ausente",
            "no se encuentra su artefacto y su salud no lo acredita",
        )
    } else if artefacto.is_some() {
        ("presente", "su identidad existe pero no responde ahora")
    } else {
        (
            "presente",
            "no responde ahora y no hay artefacto que verificar",
        )
    }
}

fn propiedad(f: &Map<String, Value>, exe: Option<&str>, r: &RutasBrida) -> (&'static str, String) {
    if let Some(label) = f.get("etiqueta").and_then(Value::as_str) {
        let path = std::path::Path::new(r.home())
            .join("Library/LaunchAgents")
            .join(format!("{label}.plist"));
        let target = plist::Value::from_file(path)
            .ok()
            .and_then(|valor| programa_plist(&valor))
            .map(|p| r.entorno().expandir(&p));
        if let (Some(exe), Some(target)) = (exe, target)
            && normaliza(exe) == normaliza(&target)
        {
            return (
                "brida",
                format!("su agente launchd ({label}) lanza ese ejecutable"),
            );
        }
    }
    if let Some(exe) = exe
        && std::iter::once(r.runtimes_dedicados())
            .chain(r.prueba())
            .any(|root| dentro(exe, root))
    {
        return (
            "brida",
            "su ejecutable vive bajo una raíz de instalación de Brida".to_owned(),
        );
    }
    (
        "externo",
        "sin agente de Brida ni ejecutable bajo sus raíces".to_owned(),
    )
}

fn programa_plist(v: &plist::Value) -> Option<String> {
    let d = v.as_dictionary()?;
    d.get("Program")
        .and_then(plist::Value::as_string)
        .or_else(|| {
            d.get("ProgramArguments")
                .and_then(plist::Value::as_array)
                .and_then(|a| a.first())
                .and_then(plist::Value::as_string)
        })
        .map(str::to_owned)
}

fn credencial_ok(f: &Map<String, Value>, r: &RutasBrida) -> bool {
    let Some(v) = f.get("credencial") else {
        return true;
    };
    let name = v.as_str().or_else(|| {
        v.get("variable")
            .or_else(|| v.get("env"))
            .and_then(Value::as_str)
    });
    name.is_some_and(|n| r.entorno().var(n).is_some_and(|x| !x.is_empty()))
}
fn dentro(path: &str, root: &str) -> bool {
    let p = normaliza(path);
    let r = normaliza(root);
    p == r || p.strip_prefix(&r).is_some_and(|x| x.starts_with('/'))
}
fn normaliza(p: &str) -> String {
    let mut parts = Vec::new();
    for x in p.split('/') {
        match x {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            _ => parts.push(x),
        }
    }
    format!("/{}", parts.join("/"))
}
fn abreviar(p: &str, home: &str) -> String {
    let p = normaliza(p);
    let h = normaliza(home);
    if p == h {
        "~".into()
    } else if let Some(t) = p.strip_prefix(&h).filter(|x| x.starts_with('/')) {
        format!("~{t}")
    } else {
        p
    }
}
