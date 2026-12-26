//! `estado_sistema.modelos_servicio()`: los modelos instalados del inventario, con la
//! modalidad que declara el backend y la salud real de los servicios que la tienen.
//!
//! Lo que en el original lanza deja la lista vacía (lo recoge `estado_app`); lo que solo él
//! resuelve igual se le deriva entero.

use std::time::Duration;

use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::motores::{catalogo as registro_motores, deteccion};
use brida_nucleo::recomendaciones::repo_de;
use brida_nucleo::{RutasBrida, json_py, libproc, memoria_sistema};
use serde_json::{Map, Value, json};

use super::pesos;
use crate::app::recursos;
use crate::app::recursos_locales::{Inventario, de_id_hf};
use crate::modelos_control::menu::{juntar_trozos, particion, pedir_crudo, trozos};
use crate::py;

/// `CARPETAS_DE_MODELO`: las carpetas del inventario que guardan un modelo suelto.
const CARPETAS_DE_MODELO: [&str; 4] = [
    "checkpoints",
    "diffusion_models",
    "upscale_models",
    "huggingface",
];
/// `MODALIDADES_GENERACION`.
const MODALIDADES_GENERACION: [&str; 5] = ["imagen", "video", "audio_voz", "musica", "3d"];
/// Plazo de `urlopen` en la salud de un servicio.
const ESPERA_SALUD: Duration = Duration::from_millis(300);
/// Los nombres que se imponen al final, por identificador.
const NOMBRES: [(&str, &str); 3] = [
    ("embeddinggemma-2", "EmbeddingGemma 2"),
    ("mistral-multimodal-embed-1b", "Mistral Multimodal Embed"),
    ("laya-multilingual", "Laya multilingual"),
];

/// `modelos_servicio()`.
///
/// # Errors
///
/// `Excepcion` donde el original lanza (el sobre la deja en una lista vacía); `Original` donde
/// solo él da el mismo resultado.
pub(super) fn modelos_servicio(rutas: &RutasBrida) -> Result<Vec<Value>, Fallo> {
    // Importar `estado_sistema` hereda su registro de `runtimes-locales` (fuera de una prueba).
    super::super::sistema::heredar_registro_runtimes(rutas)?;
    let registro = registro_motores::registro(rutas).map_err(|_| Fallo::Original)?;
    let cat = catalogo(rutas)?;
    // Un contrato que falla deja el inventario vacío; uno que deriva, deriva todo.
    let (lista, plantillas) = match recursos::contrato(rutas) {
        Ok(contrato) => (
            match contrato.get("recursos") {
                Some(Value::Array(lista)) => lista.clone(),
                _ => Vec::new(),
            },
            por_referencia(contrato.get("plantillas"))?,
        ),
        Err(Fallo::Excepcion) => (Vec::new(), Map::new()),
        Err(fallo) => return Err(fallo),
    };
    let mut motores: Vec<(&String, &Map<String, Value>)> = registro
        .iter()
        .filter_map(|(k, v)| v.as_object().map(|v| (k, v)))
        .collect();
    motores.sort_by(|a, b| a.0.cmp(b.0));
    let mut por_modelo: Map<String, Value> = Map::new();
    for &(ident, spec) in &motores {
        for declarado in
            modelos_instalados_de(rutas, &registro, ident, spec, &cat, &lista, &plantillas)?
        {
            let mid = id_de(declarado.get("id"))?;
            let modalidad = declarado.get("modalidad").cloned().unwrap_or(Value::Null);
            let fila = por_modelo.entry(mid.clone()).or_insert_with(|| {
                let modalidades = match declarado.get("modalidades") {
                    v if json_py::verdadero(v) => v.cloned().unwrap_or(Value::Null),
                    _ if json_py::verdadero(Some(&modalidad)) => json!([modalidad]),
                    _ => json!([]),
                };
                let nombre = match declarado.get("nombre") {
                    v if json_py::verdadero(v) => v.cloned().unwrap_or(Value::Null),
                    _ => json!(mid),
                };
                fila_nueva(&mid, &nombre, &modalidad, &modalidades, ident, &declarado)
            });
            let fila = fila.as_object_mut().ok_or(Fallo::Original)?;
            // `alguno(fila["instalado"], declarado.get("instalado", True))`.
            let suyo = declarado
                .get("instalado")
                .map_or(Some(true), Value::as_bool);
            let previo = fila.get("instalado").and_then(Value::as_bool);
            let instalado = pesos::alguno([previo, suyo]);
            fila.insert("instalado".to_owned(), json!(instalado));
            anadir_motor(fila, ident)?;
            o_bien(fila, "repo", &[declarado.get("repo")]);
            if let Some(Value::Object(datos)) = cat.get(&mid) {
                o_bien(fila, "pesos", &[datos.get("pesos"), datos.get("ruta")]);
                if let Some(elegido) = datos.get("motor")
                    && lista_de(fila, "motores")?.contains(elegido)
                {
                    fila.insert("motor".to_owned(), elegido.clone());
                }
            }
        }
    }
    let inv = Inventario::de(rutas)?;
    for &(ident, spec) in &motores {
        if spec.get("gestion") != Some(&json!("servicio"))
            || !json_py::verdadero(spec.get("modelo"))
        {
            continue;
        }
        servicio(rutas, &inv, &registro, ident, spec, &mut por_modelo)?;
    }
    let mut filas = Vec::with_capacity(por_modelo.len());
    let mut ids: Vec<String> = por_modelo.keys().cloned().collect();
    ids.sort();
    for mid in ids {
        let Some(Value::Object(mut fila)) = por_modelo.remove(&mid) else {
            return Err(Fallo::Original);
        };
        ordenar_motores(&mut fila)?;
        if let Some((_, nombre)) = NOMBRES.iter().find(|(id, _)| *id == mid) {
            fila.insert("nombre".to_owned(), json!(nombre));
        }
        filas.push(Value::Object(fila));
    }
    Ok(filas)
}

/// `{f"{p['id']}@v{p['version']}": p for p in contrato.get("plantillas") or []}`.
pub(in crate::app) fn por_referencia(
    plantillas: Option<&Value>,
) -> Result<Map<String, Value>, Fallo> {
    let lista = match plantillas {
        Some(Value::Array(lista)) => lista.as_slice(),
        v if !json_py::verdadero(v) => &[],
        _ => return Err(Fallo::Original),
    };
    let mut res = Map::new();
    for p in lista {
        let o = p.as_object().ok_or(Fallo::Original)?;
        let (Some(id), Some(version)) = (o.get("id"), o.get("version")) else {
            return Err(Fallo::excepcion());
        };
        let clave = format!(
            "{}@v{}",
            py::texto_de(Some(id)),
            py::texto_de(Some(version))
        );
        res.insert(clave, p.clone());
    }
    Ok(res)
}

/// El identificador de una fila: un texto. Otro tipo se ordena y se compara distinto en Python.
fn id_de(valor: Option<&Value>) -> Result<String, Fallo> {
    match valor {
        Some(Value::String(id)) => Ok(id.clone()),
        None => Err(Fallo::excepcion()),
        _ => Err(Fallo::Original),
    }
}

/// La fila de un modelo la primera vez que aparece.
fn fila_nueva(
    mid: &str,
    nombre: &Value,
    modalidad: &Value,
    modalidades: &Value,
    ident: &str,
    declarado: &Map<String, Value>,
) -> Value {
    let fuente = match declarado.get("fuente") {
        v if json_py::verdadero(v) => v.cloned().unwrap_or(Value::Null),
        _ => json!("inventario"),
    };
    json!({
        "id": mid, "nombre": nombre, "modalidad": modalidad, "modalidades": modalidades,
        "subtipo": null, "motor": ident, "motores": [], "repo": null, "pesos": null,
        "revision": null, "dimension": null, "instalado": false, "activo": null,
        "memoria_gib": null, "servicio": null, "fuente": fuente,
    })
}

/// `fila[clave]` como lista.
fn lista_de<'f>(fila: &'f Map<String, Value>, clave: &str) -> Result<&'f Vec<Value>, Fallo> {
    fila.get(clave)
        .and_then(Value::as_array)
        .ok_or(Fallo::Original)
}

/// `if ident not in fila["motores"]: fila["motores"].append(ident)`.
fn anadir_motor(fila: &mut Map<String, Value>, ident: &str) -> Result<(), Fallo> {
    let motores = fila
        .get_mut("motores")
        .and_then(Value::as_array_mut)
        .ok_or(Fallo::Original)?;
    if !motores.contains(&json!(ident)) {
        motores.push(json!(ident));
    }
    Ok(())
}

/// `fila[clave] = fila[clave] or a or b …`.
fn o_bien(fila: &mut Map<String, Value>, clave: &str, otros: &[Option<&Value>]) {
    if json_py::verdadero(fila.get(clave)) {
        return;
    }
    let ultimo = otros.last().copied().flatten();
    let valor = otros
        .iter()
        .copied()
        .find(|v| json_py::verdadero(*v))
        .flatten()
        .or(ultimo)
        .cloned()
        .unwrap_or(Value::Null);
    fila.insert(clave.to_owned(), valor);
}

/// Los motores de la fila por la preferencia de su modalidad y el elegido, si está entre ellos.
fn ordenar_motores(fila: &mut Map<String, Value>) -> Result<(), Fallo> {
    let orden: &[&str] = match fila.get("modalidad") {
        Some(Value::String(m)) => registro_motores::preferencia_modalidad(m),
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        _ => &[],
    };
    let mut motores = lista_de(fila, "motores")?.clone();
    let rango = |m: &Value| {
        m.as_str()
            .and_then(|m| orden.iter().position(|o| *o == m))
            .unwrap_or(orden.len())
    };
    motores.sort_by_key(rango);
    let elegido = fila.get("motor").cloned().unwrap_or(Value::Null);
    let motor = if motores.contains(&elegido) {
        elegido
    } else {
        motores.first().cloned().unwrap_or(Value::Null)
    };
    fila.insert("motores".to_owned(), Value::Array(motores));
    fila.insert("motor".to_owned(), motor);
    Ok(())
}

/// `modelos_instalados_de(ident, spec, catalogo, recursos=…, plantillas=…)`.
pub(in crate::app) fn modelos_instalados_de(
    rutas: &RutasBrida,
    registro: &Map<String, Value>,
    ident: &str,
    spec: &Map<String, Value>,
    cat: &Map<String, Value>,
    lista: &[Value],
    plantillas: &Map<String, Value>,
) -> Result<Vec<Map<String, Value>>, Fallo> {
    let entorno = rutas.entorno();
    let inv = Inventario::de(rutas)?;
    let mut filas = Vec::new();
    let mut chats: Vec<(&String, &Value)> = cat.iter().collect();
    chats.sort_by(|a, b| a.0.cmp(b.0));
    for (mid, mspec) in chats {
        let Value::Object(mspec) = mspec else {
            continue;
        };
        let suyo = mspec.get("motor") == Some(&json!(ident))
            || match mspec.get("motores") {
                Some(Value::Object(m)) => m.contains_key(ident),
                Some(Value::Array(m)) => m.contains(&json!(ident)),
                Some(Value::String(m)) => m.contains(ident),
                v if !json_py::verdadero(v) => false,
                _ => return Err(Fallo::excepcion()),
            };
        if !suyo {
            continue;
        }
        let vision = json_py::verdadero(mspec.get("vision"));
        let nombre = match mspec.get("nombre") {
            v if json_py::verdadero(v) => v.cloned().unwrap_or(Value::Null),
            _ => json!(mid),
        };
        let mut modalidades = vec![json!("texto")];
        if vision {
            modalidades.push(json!("multimodal"));
        }
        filas.push(objeto(json!({
            "id": mid, "nombre": nombre, "modalidad": "texto", "modalidades": modalidades,
            "vision": vision, "repo": repo_de(mspec, entorno.home_para_expandir(), entorno.cwd()),
            "fuente": "catalogo", "instalado": pesos::del_catalogo(&inv, mspec),
        })));
    }
    // El inventario va en su propio `try`: lo que lanza a medias se queda con lo ya añadido.
    match del_inventario(ident, lista, plantillas, &mut filas) {
        Ok(()) | Err(Fallo::Excepcion) => {}
        Err(fallo) => return Err(fallo),
    }
    if spec.get("gestion") == Some(&json!("servicio")) && json_py::verdadero(spec.get("modelo")) {
        let Some(Value::Object(modelo)) = spec.get("modelo") else {
            return Err(Fallo::excepcion());
        };
        if deteccion::instalado(rutas, registro, ident)
            && pesos::del_servicio(&inv, modelo) == Some(true)
        {
            let modalidad = primera(spec.get("modalidades"))?;
            let id = modelo.get("id").cloned().ok_or(Fallo::excepcion())?;
            let nombre = [modelo.get("nombre"), modelo.get("repo")]
                .into_iter()
                .find(|v| json_py::verdadero(*v))
                .flatten()
                .cloned()
                .unwrap_or_else(|| id.clone());
            let modalidades = if json_py::verdadero(Some(&modalidad)) {
                json!([modalidad])
            } else {
                json!([])
            };
            filas.push(objeto(json!({
                "id": id, "nombre": nombre, "modalidad": modalidad,
                "modalidades": modalidades, "repo": modelo.get("repo"), "fuente": "servicio",
            })));
        }
    }
    if filas.is_empty() && deteccion::instalado(rutas, registro, ident) {
        conocidos(&inv, spec, &mut filas)?;
    }
    Ok(filas)
}

/// `(lista or [None])[0]`.
fn primera(valor: Option<&Value>) -> Result<Value, Fallo> {
    match valor {
        v if !json_py::verdadero(v) => Ok(Value::Null),
        Some(Value::Array(l)) => Ok(l.first().cloned().unwrap_or(Value::Null)),
        Some(Value::String(t)) => Ok(json!(t.chars().next().map(String::from))),
        _ => Err(Fallo::Original),
    }
}

/// `generar.repo_de_recurso`: el de MFLUX, MLX-Audio y ACE Music, que son un repositorio entero, va en su id.
fn repo_de_recurso(r: &Map<String, Value>) -> Value {
    match r.get("repo") {
        Some(repo) if json_py::verdadero(Some(repo)) => repo.clone(),
        _ => r
            .get("id")
            .and_then(Value::as_str)
            .and_then(de_id_hf)
            .map_or(Value::Null, |(repo, _)| json!(repo)),
    }
}

/// Las filas del inventario de generación de este motor.
fn del_inventario(
    ident: &str,
    lista: &[Value],
    plantillas: &Map<String, Value>,
    filas: &mut Vec<Map<String, Value>>,
) -> Result<(), Fallo> {
    for r in lista {
        let r = r.as_object().ok_or(Fallo::Original)?;
        let carpeta = r.get("carpeta").and_then(Value::as_str);
        if r.get("motor") != Some(&json!(ident))
            || !carpeta.is_some_and(|c| CARPETAS_DE_MODELO.contains(&c))
        {
            continue;
        }
        let modalidades: Vec<&str> = if r.contains_key("plantillas") {
            let vistas = declaradas(r, plantillas)?;
            if vistas.is_empty() {
                // Pieza de otra plantilla (VAE, codificador, modelo de ruido bajo).
                continue;
            }
            vistas
        } else if r.get("familia") == Some(&json!("h3")) {
            vec!["video"]
        } else {
            vec!["imagen"]
        };
        let id = r.get("id").cloned().ok_or(Fallo::excepcion())?;
        let nombre = r.get("nombre").cloned().ok_or(Fallo::excepcion())?;
        let campo = |k: &str| r.get(k).cloned().unwrap_or(Value::Null);
        filas.push(objeto(json!({
            "id": id, "nombre": nombre, "modalidad": modalidades[0], "modalidades": modalidades,
            "familia": campo("familia"), "repo": repo_de_recurso(r), "fuente": "inventario",
            "bytes": campo("bytes"), "memoria_gib": memoria_prevista(r)?,
        })));
    }
    Ok(())
}

/// `_modalidades_declaradas(recurso, plantillas)`.
fn declaradas<'p>(
    r: &Map<String, Value>,
    plantillas: &'p Map<String, Value>,
) -> Result<Vec<&'p str>, Fallo> {
    let referencias = match r.get("plantillas") {
        Some(Value::Array(l)) => l.as_slice(),
        v if !json_py::verdadero(v) => &[],
        _ => return Err(Fallo::Original),
    };
    let mut vistas = Vec::new();
    for referencia in referencias {
        let Value::String(referencia) = referencia else {
            return Err(Fallo::Original);
        };
        let tipo = match plantillas.get(referencia) {
            Some(Value::Object(p)) => p.get("tipo"),
            v if !json_py::verdadero(v) => None,
            _ => return Err(Fallo::excepcion()),
        };
        if let Some(tipo) = tipo.and_then(Value::as_str)
            && let Some(m) = MODALIDADES_GENERACION.iter().find(|m| **m == tipo)
            && !vistas.contains(m)
        {
            vistas.push(*m);
        }
    }
    Ok(vistas)
}

/// `_memoria_prevista_gib(recurso)`.
fn memoria_prevista(r: &Map<String, Value>) -> Result<Value, Fallo> {
    let bytes = match r.get("requisitos") {
        Some(Value::Object(q)) => q.get("memoria_estimada_bytes"),
        v if !json_py::verdadero(v) => None,
        _ => return Err(Fallo::excepcion()),
    };
    let n = match bytes {
        Some(Value::Bool(true)) => 1.0,
        Some(Value::Number(n)) => n.as_f64().ok_or(Fallo::Original)?,
        _ => return Ok(Value::Null),
    };
    Ok(if n > 0.0 {
        json!(json_py::redondear(n / 1_073_741_824.0, 2))
    } else {
        Value::Null
    })
}

/// Runtimes que usan los modelos de su lista cerrada (IDOL para 3D, Haru para voz), si están en disco.
fn conocidos(
    inv: &Inventario<'_>,
    spec: &Map<String, Value>,
    filas: &mut Vec<Map<String, Value>>,
) -> Result<(), Fallo> {
    let lista = match spec.get("pesos") {
        Some(Value::Array(l)) => l.as_slice(),
        v if !json_py::verdadero(v) => &[],
        _ => return Err(Fallo::Original),
    };
    // El último de cada repositorio, como en el diccionario del original.
    let bloque_de = |repo: &str| {
        lista
            .iter()
            .rev()
            .filter_map(Value::as_object)
            .find(|b| b.get("repo").and_then(Value::as_str) == Some(repo))
    };
    let conocidos = match spec.get("modelos_conocidos") {
        Some(Value::Array(l)) => l.as_slice(),
        v if !json_py::verdadero(v) => &[],
        _ => return Err(Fallo::Original),
    };
    for c in conocidos.iter().filter_map(Value::as_object) {
        let Some(repo) = c.get("repo").and_then(Value::as_str) else {
            continue;
        };
        match bloque_de(repo) {
            Some(bloque) if pesos::del_bloque(inv, bloque)? => {}
            _ => continue,
        }
        let id = c.get("id").cloned().ok_or(Fallo::excepcion())?;
        let nombre = match c.get("nombre") {
            v if json_py::verdadero(v) => v.cloned().unwrap_or(Value::Null),
            _ => id.clone(),
        };
        let modalidad = c.get("modalidad").cloned().unwrap_or(Value::Null);
        let modalidades = if json_py::verdadero(Some(&modalidad)) {
            json!([modalidad])
        } else {
            json!([])
        };
        filas.push(objeto(json!({
            "id": id, "nombre": nombre, "modalidad": modalidad, "modalidades": modalidades,
            "familia": null, "repo": repo, "fuente": "motor", "bytes": null, "memoria_gib": null,
        })));
    }
    Ok(())
}

/// Lo que ocupa un servicio en marcha con todo lo que ha arrancado: el modelo suele estar en un hijo
/// suyo. Uno por socket se apaga solo al quedar en reposo: está en marcha mientras alguien lo tenga
/// abierto.
fn memoria(
    rutas: &RutasBrida,
    srv: &Map<String, Value>,
    fila: &mut Map<String, Value>,
) -> Result<(), Fallo> {
    let socket = match srv.get("socket") {
        Some(Value::String(ruta)) if !ruta.is_empty() => Some(ruta),
        v if !json_py::verdadero(v) => None,
        _ => return Err(Fallo::Original),
    };
    if socket.is_none() && !json_py::verdadero(fila.get("activo")) {
        return Ok(());
    }
    let pid = match (srv.get("url"), socket) {
        (Some(Value::String(url)), _) if !url.is_empty() => match puerto_de(url)? {
            Some(puerto) => libproc::oyentes(puerto).map(|pids| pids.first().copied()),
            None => Ok(None),
        },
        (v, Some(ruta)) if !json_py::verdadero(v) => {
            libproc::dueno_del_socket(&rutas.entorno().expandir(ruta))
        }
        _ => return Err(Fallo::Original),
    };
    if socket.is_some() {
        // Sin saberlo, ni encendido ni apagado.
        let activo = pid.map(|pid| pid.is_some()).ok();
        fila.insert("activo".to_owned(), json!(activo));
    }
    let gib = match pid.ok().flatten() {
        Some(pid) => memoria_sistema::huella_arbol_gib(pid)?,
        None => None,
    };
    fila.insert("memoria_gib".to_owned(), json!(gib));
    Ok(())
}

/// `urlsplit(url).port` de un `http://equipo:puerto`; otra forma la resuelve el original.
fn puerto_de(url: &str) -> Result<Option<u16>, Fallo> {
    let equipo = url
        .strip_prefix("http://")
        .and_then(|resto| resto.split(['/', '?', '#']).next())
        .ok_or(Fallo::Original)?;
    match equipo.rsplit_once(':') {
        None => Ok(None),
        Some((_, puerto)) => puerto
            .parse::<u16>()
            .map(|puerto| Some(puerto).filter(|p| *p != 0))
            .map_err(|_| Fallo::Original),
    }
}

/// Un servicio existente declara además subtipo, revisión y estado real.
fn servicio(
    rutas: &RutasBrida,
    inv: &Inventario<'_>,
    registro: &Map<String, Value>,
    ident: &str,
    spec: &Map<String, Value>,
    por_modelo: &mut Map<String, Value>,
) -> Result<(), Fallo> {
    let Some(Value::Object(modelo)) = spec.get("modelo") else {
        return Err(Fallo::excepcion());
    };
    let mid = id_de(modelo.get("id"))?;
    let modalidades = match spec.get("modalidades") {
        Some(Value::Array(l)) => l.clone(),
        v if !json_py::verdadero(v) => Vec::new(),
        _ => return Err(Fallo::Original),
    };
    let subtipo = primera(spec.get("subtipos"))?;
    let campo = |k: &str| modelo.get(k).cloned().unwrap_or(Value::Null);
    let fila = por_modelo.entry(mid.clone()).or_insert_with(|| {
        let nombre = [spec.get("nombre"), modelo.get("repo")]
            .into_iter()
            .find(|v| json_py::verdadero(*v))
            .flatten()
            .cloned()
            .unwrap_or_else(|| json!(mid));
        let pesos = [modelo.get("pesos"), modelo.get("ruta")];
        let pesos = pesos
            .iter()
            .copied()
            .find(|v| json_py::verdadero(*v))
            .flatten()
            .or(pesos[1])
            .cloned()
            .unwrap_or(Value::Null);
        json!({
            "id": mid, "nombre": nombre,
            "modalidad": modalidades.first().cloned().unwrap_or(Value::Null),
            "modalidades": modalidades, "subtipo": subtipo, "motor": ident, "motores": [],
            "repo": campo("repo"), "pesos": pesos, "revision": null,
            "dimension": campo("dimension"), "instalado": false, "activo": null,
            "memoria_gib": null, "servicio": null, "fuente": "servicio-existente",
        })
    });
    let fila = fila.as_object_mut().ok_or(Fallo::Original)?;
    if !modalidades.is_empty() {
        fila.insert("modalidad".to_owned(), modalidades[0].clone());
        fila.insert("modalidades".to_owned(), Value::Array(modalidades));
    }
    if json_py::verdadero(spec.get("subtipos")) {
        fila.insert("subtipo".to_owned(), subtipo);
    }
    anadir_motor(fila, ident)?;
    o_bien(fila, "repo", &[modelo.get("repo")]);
    o_bien(fila, "pesos", &[modelo.get("pesos"), modelo.get("ruta")]);
    if json_py::verdadero(modelo.get("dimension")) {
        fila.insert("dimension".to_owned(), campo("dimension"));
    }
    let srv = match spec.get("servicio") {
        Some(Value::Object(s)) => Some(s),
        v if !json_py::verdadero(v) => None,
        _ => return Err(Fallo::excepcion()),
    };
    if let Some(srv) = srv
        && json_py::verdadero(srv.get("url"))
        && json_py::verdadero(srv.get("salud"))
    {
        fila.insert(
            "servicio".to_owned(),
            srv.get("url").cloned().unwrap_or(Value::Null),
        );
        let (activo, revision) = match (srv.get("url"), srv.get("salud")) {
            (Some(Value::String(url)), Some(Value::String(salud))) => {
                salud_servicio(&format!("{url}{salud}"))?
            }
            // `url + salud` con algo que no es texto lanza dentro del `try`.
            _ => (false, None),
        };
        fila.insert("activo".to_owned(), json!(activo));
        if let Some(revision) = revision {
            fila.insert("revision".to_owned(), revision);
        }
    }
    if let Some(srv) = srv {
        memoria(rutas, srv, fila)?;
    }
    revision_del_bloqueo(rutas, inv, spec, fila)?;
    // Uno en marcha los tiene, aunque los guarde donde Brida no mira. Con su disco sin contestar, no se sabe.
    let suyos = match spec.get("modelo") {
        Some(Value::Object(modelo)) if deteccion::instalado(rutas, registro, ident) => {
            pesos::del_servicio(inv, modelo)
        }
        _ => Some(false),
    };
    let previo = fila.get("instalado").and_then(Value::as_bool);
    let activo = json_py::verdadero(fila.get("activo"));
    let instalado = pesos::alguno([previo, Some(activo), suyos]);
    fila.insert("instalado".to_owned(), json!(instalado));
    // El motor de un servicio lo decide la preferencia declarada.
    fila.insert("motor".to_owned(), Value::Null);
    Ok(())
}

/// La revisión que fija `bloqueo_lock`, si la tiene. Lo que no es un objeto lanza fuera del `try`
/// de la lectura.
fn revision_del_bloqueo(
    rutas: &RutasBrida,
    inv: &Inventario<'_>,
    spec: &Map<String, Value>,
    fila: &mut Map<String, Value>,
) -> Result<(), Fallo> {
    let lock = match spec.get("bloqueo_lock") {
        v if !json_py::verdadero(v) => String::new(),
        v => rutas.entorno().expandir(&py::texto_de(v)),
    };
    if !lock.is_empty() && !inv.inaccesible(&lock) && std::path::Path::new(&lock).is_file() {
        match py::leer_json(&lock)? {
            Some(Value::Object(datos)) => {
                if let Some(r) = datos
                    .get("revision")
                    .filter(|r| json_py::verdadero(Some(r)))
                {
                    fila.insert("revision".to_owned(), r.clone());
                }
            }
            // `.get` sobre lo que no es un objeto lanza fuera del `try` de la lectura.
            Some(_) => return Err(Fallo::excepcion()),
            None => {}
        }
    }
    Ok(())
}

/// `urlopen(url, timeout=0.3)` y su JSON: `(status == "ok", engine.worker.revision)`. Lo que
/// lanza deja el servicio inactivo.
fn salud_servicio(url: &str) -> Result<(bool, Option<Value>), Fallo> {
    let Some(datos) = pedir_objeto(url, ESPERA_SALUD)? else {
        return Ok((false, None));
    };
    let activo = datos.get("status") == Some(&json!("ok"));
    let revision = match datos.get("engine") {
        Some(Value::Object(e)) => match e.get("worker") {
            Some(Value::Object(w)) => w.get("revision").cloned().unwrap_or(Value::Null),
            v if !json_py::verdadero(v) => Value::Null,
            _ => return Ok((false, None)),
        },
        v if !json_py::verdadero(v) => Value::Null,
        _ => return Ok((false, None)),
    };
    Ok((activo, Some(revision)))
}

/// `with urlopen(url, timeout=plazo) as r: datos = json.load(r)`: el objeto que responde, o
/// `None` donde el original lanza (sin conexión, un error HTTP, un cuerpo incompleto, algo que no
/// es JSON o un JSON que no es un objeto, sin `.get`). Solo se emula HTTP en `127.0.0.1` sin
/// proxy; una redirección, una respuesta provisional o un cuerpo que no es UTF-8 se derivan.
pub(in crate::app) fn pedir_objeto(
    url: &str,
    plazo: Duration,
) -> Result<Option<Map<String, Value>>, Fallo> {
    let Some(resto) = url.strip_prefix("http://127.0.0.1") else {
        return Err(Fallo::Original);
    };
    if con_proxy() {
        return Err(Fallo::Original);
    }
    let (puerto, ruta) = match resto.find('/') {
        Some(i) => (&resto[..i], &resto[i..]),
        None => (resto, "/"),
    };
    let puerto: u16 = match puerto.strip_prefix(':') {
        Some(p) if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) => {
            p.parse().map_err(|_| Fallo::Original)?
        }
        _ => return Err(Fallo::Original),
    };
    if ruta.bytes().any(|b| b <= b' ' || b == b'#' || b >= 0x7f) {
        return Err(Fallo::Original);
    }
    let Some(crudo) = pedir_crudo(puerto, ruta, plazo) else {
        return Ok(None);
    };
    let (cabecera, cuerpo) = particion(&crudo, b"\r\n\r\n");
    let lineas = trozos(cabecera, b"\r\n");
    let estado = lineas.first().copied().unwrap_or_default();
    let mut partes = estado.split(|b| *b == b' ').filter(|t| !t.is_empty());
    let (Some(version), Some(codigo)) = (partes.next(), partes.next()) else {
        return Ok(None);
    };
    if !version.starts_with(b"HTTP/") {
        return Ok(None);
    }
    let codigo: u16 = match std::str::from_utf8(codigo)
        .ok()
        .and_then(|c| c.parse().ok())
    {
        Some(c) if (100..1000).contains(&c) => c,
        _ => return Ok(None),
    };
    match codigo {
        200..=299 => {}
        100..=199 | 300..=399 => return Err(Fallo::Original),
        _ => return Ok(None),
    }
    let cabecera_de = |nombre: &[u8]| {
        lineas.iter().skip(1).find_map(|l| {
            let (k, v) = particion(l, b":");
            k.eq_ignore_ascii_case(nombre).then(|| v.trim_ascii())
        })
    };
    let cuerpo =
        if cabecera_de(b"transfer-encoding").is_some_and(|v| v.eq_ignore_ascii_case(b"chunked")) {
            match juntar_trozos(cuerpo)? {
                Some(datos) => datos,
                None => return Ok(None),
            }
        } else if let Some(largo) = cabecera_de(b"content-length") {
            let largo: usize = std::str::from_utf8(largo)
                .ok()
                .and_then(|l| l.parse().ok())
                .ok_or(Fallo::Original)?;
            if cuerpo.len() < largo {
                // `IncompleteRead`.
                return Ok(None);
            }
            cuerpo[..largo].to_vec()
        } else {
            cuerpo.to_vec()
        };
    let cuerpo = cuerpo.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&cuerpo);
    let Ok(texto) = std::str::from_utf8(cuerpo) else {
        return Err(Fallo::Original);
    };
    match json_py::cargar(texto)? {
        Some(Value::Object(datos)) => Ok(Some(datos)),
        // Lo que no es JSON lanza; un JSON que no es un objeto no tiene `.get`.
        _ => Ok(None),
    }
}

/// `urllib` usa el proxy de `http_proxy` (en cualquier caja) para una URL `http`.
pub(in crate::app) fn con_proxy() -> bool {
    std::env::vars_os().any(|(k, v)| {
        k.to_str().is_some_and(|k| {
            k.eq_ignore_ascii_case("http_proxy") || k.eq_ignore_ascii_case("all_proxy")
        }) && !v.is_empty()
    })
}

/// Un `json!({…})` que se sabe objeto.
fn objeto(valor: Value) -> Map<String, Value> {
    match valor {
        Value::Object(o) => o,
        _ => Map::new(),
    }
}

#[cfg(test)]
mod pruebas {
    use std::io::{Read as _, Write as _};
    use std::net::TcpListener;

    use super::*;

    /// Un servidor de una sola respuesta, tal cual, en un puerto efímero de 127.0.0.1.
    fn servir(respuesta: &'static [u8]) -> String {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("un puerto libre");
        let puerto = escucha.local_addr().expect("su dirección").port();
        std::thread::spawn(move || {
            if let Ok((mut conexion, _)) = escucha.accept() {
                let mut peticion = [0; 1024];
                let _ = conexion.read(&mut peticion);
                let _ = conexion.write_all(respuesta);
            }
        });
        format!("http://127.0.0.1:{puerto}/health")
    }

    #[test]
    fn la_salud_de_un_servicio_como_urlopen() {
        let ok = servir(
            b"HTTP/1.1 200 OK\r\nContent-Length: 55\r\n\r\n{\"status\": \"ok\", \"engine\": {\"worker\": {\"revision\": 3}}}basura",
        );
        assert_eq!(
            salud_servicio(&ok),
            Ok((true, Some(json!(3)))),
            "Content-Length recorta"
        );
        let troceado = servir(
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"st\r\nb\r\natus\": \"x\"}\r\n0\r\n\r\n",
        );
        assert_eq!(salud_servicio(&troceado), Ok((false, Some(Value::Null))));
        let caido = servir(b"HTTP/1.1 503 No\r\n\r\n{\"status\": \"ok\"}");
        assert_eq!(salud_servicio(&caido), Ok((false, None)));
        let lista = servir(b"HTTP/1.1 200 OK\r\n\r\n[1]");
        assert_eq!(salud_servicio(&lista), Ok((false, None)));
        let motor_raro = servir(b"HTTP/1.1 200 OK\r\n\r\n{\"status\": \"ok\", \"engine\": 1}");
        assert_eq!(salud_servicio(&motor_raro), Ok((false, None)));
        let redirige = servir(b"HTTP/1.1 302 Found\r\nLocation: /otra\r\n\r\n");
        assert_eq!(salud_servicio(&redirige), Err(Fallo::Original));
        assert_eq!(
            salud_servicio("https://127.0.0.1:1/health"),
            Err(Fallo::Original)
        );
        assert_eq!(
            salud_servicio("http://localhost:1/health"),
            Err(Fallo::Original)
        );
    }

    #[test]
    fn el_repositorio_de_un_recurso_sale_tambien_de_su_id() {
        let id = format!("hf:org/voz@{}", "a".repeat(40));
        let caso = |r: Value| repo_de_recurso(&objeto(r));
        assert_eq!(caso(json!({"id": id})), json!("org/voz"));
        assert_eq!(caso(json!({"id": id, "repo": null})), json!("org/voz"));
        assert_eq!(
            caso(json!({"id": id, "repo": "org/otro"})),
            json!("org/otro")
        );
        assert_eq!(
            caso(json!({"id": "checkpoints/x.safetensors"})),
            Value::Null
        );
    }

    #[test]
    fn los_motores_se_ordenan_por_la_preferencia_de_su_modalidad() {
        let mut fila = objeto(json!({
            "modalidad": "imagen", "motor": "sd-cpp", "motores": ["otro", "mflux", "comfyui"],
        }));
        ordenar_motores(&mut fila).expect("se ordena");
        assert_eq!(fila["motores"], json!(["comfyui", "mflux", "otro"]));
        assert_eq!(fila["motor"], json!("comfyui"));
        let mut lista = objeto(json!({"modalidad": [1], "motores": []}));
        assert_eq!(ordenar_motores(&mut lista), Err(Fallo::Excepcion));
    }
}
