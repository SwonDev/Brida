//! `recomendaciones.calcular()` (estilo llmfit): los modelos de chat que este Mac podría mover, de
//! los listados de Hugging Face (tendencia y descargas, MLX y GGUF, texto y visión), con su
//! memoria, contexto y velocidad estimados con la fórmula de la guardia, las evaluaciones del Hub
//! de los que se proponen y el catálogo de motores. El resultado se guarda en
//! `estado/recomendaciones.json`, que es lo que lee la app.
//!
//! Lo que solo el original reproduce (un error con el texto del sistema, un valor que no tiene la
//! forma esperada) devuelve el cálculo entero al original: [`Fallo::Original`].

use std::cell::OnceCell;
use std::collections::HashSet;
use std::path::Path;

use brida_nucleo::ajuste::{self, Perfil};
use brida_nucleo::cantidades;
use brida_nucleo::estado::Fallo;
use brida_nucleo::hf::red::Cliente;
use brida_nucleo::hf::{self, EXCESIVA, ErrorHf, Info};
use brida_nucleo::motores::catalogo as registro_motores;
use brida_nucleo::motores::deteccion;
use brida_nucleo::recomendaciones::{self as piezas, Evaluado};
use brida_nucleo::{
    RutasBrida, catalogo_magnitude, disco, gguf_cabecera, hardware, json_py, medidas, memoria,
    modelo_metadatos, util,
};
use serde_json::{Map, Value, json};

use super::mtplx::{self, PerfilCandidato};
use super::{catalogo_motores, novedades_motores, origen, por_perfil, radar};
use crate::mcode_catalogo::escaneo::{bytes_pesos_residentes_qwen4, tope_memoria_qwen4};

/// `CONSULTAS`: los listados que se piden, por formato y tarea.
const CONSULTAS: [(&str, &str); 4] = [
    ("mlx", "text-generation"),
    ("mlx", "image-text-to-text"),
    ("gguf", "text-generation"),
    ("gguf", "image-text-to-text"),
];
/// `CONSULTAS_A_MEDIDA`: lo que se pide primero en un Mac con poca memoria, del tamaño que le cabe.
const CONSULTAS_A_MEDIDA: [(&str, &str); 2] =
    [("mlx", "text-generation"), ("mlx", "image-text-to-text")];
/// `MEMORIA_JUSTA_GIB`.
const MEMORIA_JUSTA_GIB: f64 = 24.0;
/// `CRITERIO`: sube al cambiar cómo se ordena la lista.
const CRITERIO: i64 = 5;
/// `PEDIDOS_A_MEDIDA`.
const PEDIDOS_A_MEDIDA: u32 = 12;
/// `RESULTADOS_A_MEDIDA`.
const RESULTADOS_A_MEDIDA: usize = 6;
/// `VIGENCIA_A_MEDIDA_DIAS`.
const VIGENCIA_A_MEDIDA_DIAS: i64 = 365;
/// `(orden, n)` de cada listado.
const ORDENES: [(&str, u32); 2] = [("trendingScore", 8), ("downloads", 4)];
/// `MAX_EVALUADOS`.
const MAX_EVALUADOS: usize = 25;
/// `MAX_CANDIDATOS`.
const MAX_CANDIDATOS: usize = 12;
/// `ajuste.PROFUNDIDAD_REFERENCIA` como contexto de la medida a 32K.
const CTX_32K: i64 = 32768;

/// Lo que comparten todos los repos de un cálculo.
struct Comun<'a> {
    rutas: &'a RutasBrida,
    cliente: &'a Cliente,
    /// El registro de motores, leído la primera vez que se pide (`motores.candidatos`).
    registro: OnceCell<Option<Map<String, Value>>>,
    perfil: &'a Map<String, Value>,
    calibra: &'a Map<String, Value>,
    disco: Option<&'a Map<String, Value>>,
    magnitude: &'a [Value],
    /// Margen de memoria del sistema (`memoria.margen_sistema_gib`).
    margen: f64,
}

/// Lo que necesita la evaluación de un pack MTPLX cuando el preludio lo deja listo: el motor que
/// lo sirve, el drafter verificado en el Hub y la memoria medida del Mac.
struct DatosMtplx {
    motor: String,
    drafter_gib: f64,
    disponible: f64,
    wired: f64,
}

/// Un repo por evaluar. Los packs llevan siempre sus datos MTPLX, de modo que evaluar un pack sin
/// drafter no se puede representar.
enum RepoAEvaluar<'a> {
    Pack {
        pack: &'static mtplx::Pack,
        datos: &'a DatosMtplx,
        entrada: Map<String, Value>,
    },
    Normal(&'a Map<String, Value>),
}

/// El resultado de evaluar un repo: un candidato o el motivo por el que se descarta.
enum Paso {
    Candidato(Map<String, Value>),
    Descarte(String),
    /// Con las cifras de `ev["falta"]`.
    SinMemoria(String, Value),
}

/// `str(e)[:160]` de una excepción con texto propio; las demás las resuelve el original.
fn descarte(error: &ErrorHf) -> Result<String, Fallo> {
    // Sin red o con el cupo agotado el original no guarda nada: que lo diga él.
    let cupo_agotado = matches!(
        error,
        ErrorHf::Remoto {
            codigo: Some(429),
            ..
        }
    );
    if error.clase().is_none() || cupo_agotado {
        return Err(Fallo::Original);
    }
    Ok(error.mensaje().chars().take(160).collect())
}

/// ¿Falla el servicio y no el repositorio? Si el Hub se corta a medias, el original no sustituye la
/// lista por una a la que le faltan modelos.
fn caida(error: &ErrorHf) -> bool {
    match error {
        ErrorHf::Hf(_) => true,
        ErrorHf::Remoto {
            clase: EXCESIVA, ..
        } => false,
        ErrorHf::Remoto { codigo, .. } => codigo.is_none_or(|c| c >= 500),
        _ => false,
    }
}

/// `int(valor)` de un entero o un booleano; un flotante (que el original trunca) o un texto los
/// resuelve el original.
fn entero(valor: &Value) -> Result<i64, Fallo> {
    match valor {
        Value::Number(n) => n.as_i64().ok_or(Fallo::Original),
        Value::Bool(b) => Ok(i64::from(*b)),
        _ => Err(Fallo::Original),
    }
}

/// `x or y` de dos valores de JSON.
fn o(x: Option<&Value>, y: Value) -> Value {
    if json_py::verdadero(x) {
        x.cloned().unwrap_or(Value::Null)
    } else {
        y
    }
}

/// `hf_tareas._IDIOMAS`: códigos ISO 639-1. Entre las etiquetas de un repositorio van sueltos, junto a
/// otras cortas que no son idiomas («moe», «mlx»).
const IDIOMAS: &str = "aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu \
    cv cy da de dv dz ee el en eo es et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi \
    ho hr ht hu hy hz ia id ie ig ii ik io is it iu ja jv ka kg ki kj kk kl km kn ko kr ks \
    ku kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl \
    nn no nr nv ny oc oj om or os pa pi pl ps pt qu rm rn ro ru rw sa sc sd se sg si sk sl \
    sm sn so sq sr ss st su sv sw ta te tg th ti tk tl tn to tr ts tt tw ty ug uk ur uz ve \
    vi vo wa wo xh yi yo za zh zu multilingual";

/// `hf_tareas.idiomas_declarados(tags)`: los idiomas que el autor dice que habla su modelo, sin región.
fn idiomas_declarados(tags: &Value) -> Vec<&'static str> {
    let mut idiomas = Vec::new();
    for tag in tags
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
    {
        let (codigo, region) = tag.split_once('-').unwrap_or((tag, ""));
        let codigo = match codigo {
            "eng" => "en",
            "spa" => "es",
            "zho" | "chi" | "cmn" => "zh",
            otro => otro,
        };
        let region_valida = match region.as_bytes() {
            [a, b] => a.is_ascii_uppercase() && b.is_ascii_uppercase(),
            [a, resto @ ..] if resto.len() == 3 => {
                a.is_ascii_uppercase() && resto.iter().all(u8::is_ascii_lowercase)
            }
            _ => !tag.contains('-'),
        };
        if let Some(codigo) = IDIOMAS.split(' ').find(|idioma| *idioma == codigo)
            && region_valida
            && !idiomas.contains(&codigo)
        {
            idiomas.push(codigo);
        }
    }
    idiomas
}

/// `x.get(clave)` de un diccionario, o `None` en JSON.
fn campo(m: &Map<String, Value>, clave: &str) -> Value {
    m.get(clave).cloned().unwrap_or(Value::Null)
}

/// `isinstance(x, (int, float))` (los booleanos son enteros) como flotante.
fn numero(valor: Option<&Value>) -> Option<f64> {
    match valor {
        Some(Value::Number(n)) => n.as_f64(),
        Some(Value::Bool(b)) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }
}

/// `_bytes_pesos_mtplx(info)`: la suma comprobada de los safetensors de un artefacto
/// MTPLX/DFlash2, o `None` si el repo está restringido, no trae pesos o alguno no tiene un
/// tamaño positivo.
fn bytes_pesos_mtplx(info: &Info) -> Result<Option<i64>, Fallo> {
    if json_py::verdadero(info.crudo.get("gated")) {
        return Ok(None);
    }
    let mut total: i64 = 0;
    let mut encontrados = 0_usize;
    for a in &info.archivos {
        if !a.ruta.ends_with(".safetensors") {
            continue;
        }
        if a.tam <= 0 {
            return Ok(None);
        }
        total = total.checked_add(a.tam).ok_or(Fallo::Original)?;
        encontrados += 1;
    }
    Ok((encontrados > 0).then_some(total))
}

/// Descarta los curados con el motivo dado y los vacía.
fn descartar_curados(
    curados: &mut Vec<&'static mtplx::Pack>,
    descartes: &mut Map<String, Value>,
    motivo: &str,
) {
    for pack in curados.iter() {
        descartes.insert(pack.repo.to_owned(), Value::from(motivo));
    }
    curados.clear();
}

/// El preludio de los packs curados: exige un motor MTPLX instalado o instalable, memoria
/// disponible y el drafter `DFlash2` medido en el Hub. Si falta algo, deja el descarte de cada
/// curado y devuelve `None`; si todo está listo, los datos con los que se evalúan los packs.
fn preparar_mtplx(
    rutas: &RutasBrida,
    cliente: &Cliente,
    margen: f64,
    curados: &mut Vec<&'static mtplx::Pack>,
    descartes: &mut Map<String, Value>,
) -> Result<Option<DatosMtplx>, Fallo> {
    if curados.is_empty() {
        return Ok(None);
    }
    let registro = registro_motores::registro(rutas).map_err(|_| Fallo::Original)?;
    let candidatos =
        deteccion::candidatos(rutas, &registro, "mtplx", "chat").map_err(|_| Fallo::Original)?;
    let motor = candidatos
        .into_iter()
        .find(|m| {
            m.id == "mtplx" && (m.instalado || registro_motores::instalable(&registro, &m.id))
        })
        .map(|m| m.id);
    let Some(motor) = motor else {
        descartar_curados(
            curados,
            descartes,
            "ningún motor MTPLX instalado o instalable",
        );
        return Ok(None);
    };
    let disponible = crate::app::memoria_disponible_gib()?;
    let wired = brida_nucleo::memoria_sistema::wired_gib();
    let Some((disponible, wired)) = disponible.zip(wired).filter(|(d, _)| *d > margen) else {
        descartar_curados(
            curados,
            descartes,
            "no queda memoria reutilizable suficiente para el pack y DFlash2",
        );
        return Ok(None);
    };
    let drafter_gib = match hf::info_modelo(cliente, mtplx::DRAFTER) {
        Ok(drafter) => {
            if let Some(bytes) = bytes_pesos_mtplx(&drafter)? {
                memoria::exacto(bytes).ok_or(Fallo::Original)? / mtplx::GIB
            } else {
                descartar_curados(
                    curados,
                    descartes,
                    "no se conoce el tamaño completo de los pesos DFlash2",
                );
                return Ok(None);
            }
        }
        Err(error) => {
            let clase = match error.clase() {
                Some(clase) => clase,
                None if matches!(error, ErrorHf::Red) => "ErrorRed",
                None => return Err(Fallo::Original),
            };
            let motivo = format!("no se pudo verificar el tamaño de DFlash2 ({clase})");
            descartar_curados(curados, descartes, &motivo);
            return Ok(None);
        }
    };
    Ok(Some(DatosMtplx {
        motor,
        drafter_gib,
        disponible,
        wired,
    }))
}

/// El cuerpo del `try` de cada repo de `calcular`.
#[expect(
    clippy::too_many_lines,
    reason = "los pasos de la evaluación de un repo en el orden del original"
)]
fn evaluar_repo(
    c: &Comun<'_>,
    m: &Map<String, Value>,
    repo: &str,
    pack: Option<(&'static mtplx::Pack, &DatosMtplx)>,
) -> Result<Paso, ErrorHf> {
    let mut info: Info = hf::info_modelo(c.cliente, repo)?;
    if pack.is_some() && json_py::verdadero(info.crudo.get("gated")) {
        return Ok(Paso::Descarte(
            "el pack MTPLX requiere acceso en Hugging Face".to_owned(),
        ));
    }
    let clas = hf::clasificar(&info)?;
    if clas.tipo != "chat" {
        return Ok(Paso::Descarte(format!("no es de chat ({})", clas.motivo)));
    }
    if pack.is_some() && clas.formato != "mtplx" {
        return Ok(Paso::Descarte(
            "el repositorio ya no se reconoce como pack MTPLX".to_owned(),
        ));
    }
    let motor = if let Some((_, datos)) = pack {
        Some(datos.motor.clone())
    } else {
        let registro = c
            .registro
            .get_or_init(|| registro_motores::registro(c.rutas).ok())
            .as_ref()
            .ok_or(ErrorHf::Original)?;
        deteccion::candidatos(c.rutas, registro, clas.formato, "chat")
            .map_err(|_| ErrorHf::Original)?
            .into_iter()
            .find(|m| m.instalado)
            .map(|m| m.id)
    };
    let Some(motor) = motor else {
        return Ok(Paso::Descarte(format!(
            "ningún motor instalado sirve «{}»",
            clas.formato
        )));
    };
    let gguf_formato = clas.formato == "gguf";
    hf::completar_config(c.cliente, &mut info)?;
    let config = info.config.clone();
    let gguf = match info.crudo.get("gguf") {
        Some(Value::Object(g)) => g.clone(),
        g if !json_py::verdadero(g) => Map::new(),
        _ => return Err(ErrorHf::Original),
    };
    let mut ctx_modelo = if json_py::verdadero(gguf.get("context_length")) {
        entero(gguf.get("context_length").unwrap_or(&Value::Null))?
    } else {
        ajuste::contexto_del_config(&config, Some(32768))?.ok_or(ErrorHf::Original)?
    };
    let (_, fuente_kv) = ajuste::kv_kib_por_token(&config, None)?;
    if fuente_kv.starts_with(ajuste::SIN_DATOS) {
        // Sin él se propondría algo que quizá no se pueda encender.
        return Ok(Paso::Descarte(format!(
            "no se puede calcular el KV: {fuente_kv}"
        )));
    }
    let mut cabecera = Value::Null;
    let (mut politica, mut alternativa, mut comparacion) = (Value::Null, Value::Null, Vec::new());
    let (plan, pesos) = if gguf_formato {
        if let Some(primero) = hf::grupos_gguf(&info.archivos)?.into_iter().next() {
            let parte = primero.partes.first().ok_or(ErrorHf::Original)?;
            cabecera = gguf_cabecera::leer(
                c.rutas,
                c.cliente,
                repo,
                &info.sha,
                &parte.ruta,
                parte.sha256.as_ref(),
                parte.tam,
            )?;
            if json_py::verdadero(cabecera.get("contexto_maximo")) {
                ctx_modelo = entero(cabecera.get("contexto_maximo").unwrap_or(&Value::Null))?;
            }
        }
        let e = evaluado(c, &info, &config, ctx_modelo, &motor, c.perfil);
        let (plan, eleccion) = match piezas::elegir_gguf(&e) {
            Err(ErrorHf::NoCabe(_)) => {
                return Ok(Paso::Descarte("ninguna cuantización cabe".to_owned()));
            }
            otro => otro?,
        };
        politica = Value::from(eleccion);
        alternativa = piezas::alternativa_menor(c.rutas, &e, &plan)?.unwrap_or(Value::Null);
        comparacion = piezas::comparar_cuantizaciones(c.rutas, &e, &plan, c.disco)?;
        let pesos = plan.bytes;
        (plan, pesos)
    } else {
        let plan = hf::elegir_archivos(&info, clas.formato, None, None)?;
        let tamanos: Vec<i64> = info
            .archivos
            .iter()
            .filter(|a| a.ruta.ends_with(".safetensors"))
            .map(|a| a.tam)
            .collect();
        let pesos = tamanos
            .iter()
            .try_fold(0_i64, |t, tam| t.checked_add(*tam))
            .ok_or(ErrorHf::Original)?;
        if pack.is_some() && (tamanos.is_empty() || tamanos.iter().any(|tam| *tam <= 0)) {
            return Ok(Paso::Descarte(
                "no se conoce el tamaño de los pesos del pack MTPLX".to_owned(),
            ));
        }
        if piezas::pesos_no_estandar(&info.archivos, pesos)? {
            return Ok(Paso::Descarte(
                "parte de los pesos no es safetensors y Brida no la descarga".to_owned(),
            ));
        }
        (plan, pesos)
    };
    let mut perfil_candidato: Option<Map<String, Value>> = None;
    let mut tope_mtplx_gib: Option<f64> = None;
    let mut drafter_reserva = 0.0_f64;
    if let Some((_pack, datos)) = pack {
        let archivos_base: Vec<(String, u64)> = info
            .archivos
            .iter()
            .map(|a| {
                (
                    mtplx::nombre_base(&a.ruta).to_owned(),
                    u64::try_from(a.tam).unwrap_or(0),
                )
            })
            .collect();
        let pesos_residentes = bytes_pesos_residentes_qwen4(&archivos_base);
        let ram_gib = match c.perfil.get("ram_gib") {
            Some(Value::Number(n)) => n.as_f64().filter(|x| x.is_finite()),
            _ => None,
        };
        let plan_memoria = match (pesos_residentes, ram_gib) {
            (Some(pesos), Some(ram)) => {
                mtplx::ram_total_bytes(ram)?.and_then(|bytes| tope_memoria_qwen4(pesos, bytes))
            }
            _ => None,
        };
        let Some(tope_bytes) = plan_memoria else {
            return Ok(Paso::Descarte(
                "no se conoce el tamaño residente o el mínimo MTPLX del pack".to_owned(),
            ));
        };
        let tope = i64::try_from(tope_bytes).map_err(|_| Fallo::Original)?;
        let minimo_gib = memoria::exacto(tope).ok_or(Fallo::Original)? / mtplx::GIB;
        tope_mtplx_gib = Some(minimo_gib);
        drafter_reserva = datos.drafter_gib;
        let idioma = mtplx::idioma_descripciones(c.rutas.entorno())?;
        let perfil = mtplx::perfil_qwen4_mtplx(
            c.perfil,
            Some(datos.disponible),
            Some(datos.wired),
            c.margen,
            datos.drafter_gib,
            minimo_gib,
            &idioma,
        )?;
        match perfil {
            PerfilCandidato::Listo(mapa) => perfil_candidato = Some(mapa),
            PerfilCandidato::Rechazo(motivo) => return Ok(Paso::Descarte(motivo)),
        }
    }
    let perfil_eval: &Map<String, Value> = perfil_candidato.as_ref().unwrap_or(c.perfil);
    if !gguf_formato && ajuste::contexto_mal_escrito(&config) {
        return Ok(Paso::Descarte(
            "la configuración publicada no se entiende".to_owned(),
        ));
    }
    let e = evaluado(c, &info, &config, ctx_modelo, &motor, perfil_eval);
    let ev = e.evaluar(pesos, ctx_modelo)?;
    if !ev.cabe() {
        return Ok(match ev.falta {
            Some(falta) => Paso::SinMemoria(ev.motivo, falta),
            None => Paso::Descarte(ev.motivo),
        });
    }
    // La memoria a 32K (o a su contexto, si es menor) y el margen que deja bajo el techo.
    let ctx32 = CTX_32K.min(ctx_modelo);
    let ev32 = e.evaluar(pesos, ctx32)?;
    let extra = if config.is_empty() {
        None
    } else {
        Some(modelo_metadatos::extraer_config(&config)?)
    };
    let de_extra = |clave: &str| {
        extra
            .as_ref()
            .and_then(|x| x.get(clave))
            .cloned()
            .unwrap_or(Value::Null)
    };
    let base = match perfil_eval.get("wired_reposo_gib") {
        None => hardware::WIRED_REPOSO_DEFECTO_GIB,
        otro => numero(otro).ok_or(ErrorHf::Original)?,
    };
    let techo = numero(perfil_eval.get("techo_wired_gib")).ok_or(ErrorHf::Original)?;
    // `ev32` da la memoria al contexto que cabe, que puede ser menor: aquí es siempre a ese contexto.
    let memoria32 = ajuste::memoria_gib(
        memoria::exacto(pesos).ok_or(Fallo::Original)? / mtplx::GIB,
        ev32.kv_kib,
        memoria::exacto(ctx32).ok_or(Fallo::Original)?,
    );
    let a_32k = json!({
        "contexto": ctx32,
        "memoria_gib": json_py::redondear(memoria32 + drafter_reserva, 1),
        "margen_gib": json_py::redondear(techo - base - memoria32, 1),
        "cabe": ev32.cabe() && ev32.contexto.unwrap_or(0) >= ctx32,
    });
    let curado = c.magnitude.iter().filter_map(Value::as_object).find(|x| {
        x.get("repositorio")
            .and_then(Value::as_str)
            .is_some_and(|r| r.to_lowercase() == repo.to_lowercase())
            && x.get("commit").and_then(Value::as_str) == Some(info.sha.as_str())
    });
    let aceleradores = match curado.and_then(|x| x.get("aceleradores")) {
        Some(Value::Array(a)) => Value::Array(a.clone()),
        _ => Value::Array(Vec::new()),
    };
    let total_config = modelo_metadatos::parametros_del_config(&info.crudo, Some(&config))?;
    let total_valor = total_config.map(Value::from);
    let total = total_valor
        .as_ref()
        .or_else(|| info.crudo.get("safetensors_total"));
    let activos = ev.activos.map_or(Value::Null, Value::from);
    let motivo = match pack {
        Some(_) => {
            let registro = c
                .registro
                .get_or_init(|| registro_motores::registro(c.rutas).ok())
                .as_ref()
                .ok_or(ErrorHf::Original)?;
            let idioma = mtplx::idioma_descripciones(c.rutas.entorno())?;
            let descripcion = mtplx::descripcion_pack_mtplx(registro, repo, &idioma)?;
            format!(
                "{descripcion} · DFlash2: {} reservados · {}",
                cantidades::memoria(drafter_reserva, "es"),
                ev.motivo
            )
        }
        None => ev.motivo.clone(),
    };
    let mut cand = Map::new();
    let mut poner = |clave: &str, valor: Value| {
        cand.insert(clave.to_owned(), valor);
    };
    poner("repo", Value::from(repo));
    poner(
        "origen",
        Value::from(origen::de_etiquetas(repo, &info.tags)),
    );
    poner("formato", Value::from(clas.formato));
    poner("vision", Value::Bool(clas.vision));
    poner("motor", Value::from(motor.clone()));
    poner("bytes", Value::from(plan.bytes));
    poner(
        "cuantizacion",
        match pack {
            Some((p, _)) => Value::from(p.precision),
            None => plan.cuantizacion.clone().map_or(Value::Null, Value::from),
        },
    );
    poner("gguf_cabecera", cabecera);
    poner("cuantizaciones_evaluadas", Value::Array(comparacion));
    poner(
        "catalogo_magnitude_id",
        curado.map_or(Value::Null, |x| campo(x, "id")),
    );
    poner("aceleradores", aceleradores);
    poner("contexto", ev.contexto.map_or(Value::Null, Value::from));
    poner(
        "memoria_gib",
        Value::from(json_py::redondear(ev.memoria_gib + drafter_reserva, 1)),
    );
    poner(
        "memoria_drafter_gib",
        if pack.is_some() {
            Value::from(json_py::redondear(drafter_reserva, 2))
        } else {
            Value::Null
        },
    );
    poner(
        "tope_memoria_mtplx_gib",
        tope_mtplx_gib.map_or(Value::Null, |v| Value::from(json_py::redondear(v, 2))),
    );
    poner("cabe", Value::Bool(ev.cabe()));
    poner(
        "tok_s",
        ev.tok_s
            .filter(|t| *t != 0.0)
            .map_or(Value::Null, |t| Value::from(json_py::redondear(t, 0))),
    );
    poner("tok_s_ref", ev.tok_s_ref.map_or(Value::Null, Value::from));
    poner("profundidad_ref", Value::from(ev.profundidad_ref));
    poner("nivel", Value::from(ajuste::nivel(ev.tok_s_ref)));
    poner("politica_cuantizacion", politica);
    poner(
        "carga_s",
        piezas::carga_s(c.rutas, plan.bytes, c.disco)?.map_or(Value::Null, Value::from),
    );
    poner("alternativa_menor", alternativa);
    poner("parametros", o(total, activos.clone()));
    poner(
        "parametros_totales",
        o(total, de_extra("parametros_totales")),
    );
    poner(
        "parametros_activos",
        o(Some(&activos), de_extra("parametros_activos")),
    );
    poner("moe", de_extra("moe"));
    poner("descargas", campo(&info.crudo, "descargas"));
    poner("licencia", campo(&info.crudo, "licencia"));
    poner(
        "idiomas",
        Value::from(idiomas_declarados(&campo(&info.crudo, "tags"))),
    );
    poner("motivo", Value::from(motivo));
    poner("a_32k", a_32k);
    poner("evaluaciones", Value::Null);
    // La tendencia del listado de HF, para la señal «hf» con peso.
    poner(
        "tendencia_hf",
        json!({"trending_score": campo(m, "tendencia"), "likes": campo(m, "likes"),
               "modificado": campo(m, "modificado")}),
    );
    Ok(Paso::Candidato(cand))
}

/// El repo y cómo se evalúa en este Mac.
fn evaluado<'a>(
    c: &'a Comun<'_>,
    info: &'a Info,
    config: &'a Map<String, Value>,
    ctx_modelo: i64,
    motor: &'a str,
    perfil: &'a Map<String, Value>,
) -> Evaluado<'a> {
    Evaluado {
        info,
        config: Some(config),
        contexto_modelo: ctx_modelo,
        motor,
        perfil: Perfil::new(perfil),
        calibra: Some(c.calibra),
    }
}

/// `parametros_a_medida(perfil)`: el tamaño que se busca en un Mac con poca memoria
/// (`min:2B,max:3B`), o `None` si le caben los de los listados.
fn parametros_a_medida(perfil: &Map<String, Value>) -> Result<Option<String>, Fallo> {
    let Some(techo) = perfil
        .get("techo_wired_gib")
        .and_then(Value::as_number)
        .and_then(serde_json::Number::as_f64)
    else {
        return Ok(None);
    };
    let base = match perfil.get("wired_reposo_gib") {
        None => hardware::WIRED_REPOSO_DEFECTO_GIB,
        otro => numero(otro).ok_or(Fallo::Original)?,
    };
    let resto = techo - base;
    if resto >= MEMORIA_JUSTA_GIB {
        return Ok(None);
    }
    let mayor = (1..24)
        .rev()
        .find(|n| f64::from(*n) <= resto)
        .unwrap_or(1_i32);
    Ok(Some(format!("min:{}B,max:{mayor}B", (mayor + 1) / 2)))
}

/// Los listados de modelos del tamaño de este Mac, sin los que nadie toca desde hace un año.
fn listar_a_medida(
    cliente: &Cliente,
    parametros: &str,
) -> Result<Vec<Vec<Map<String, Value>>>, Fallo> {
    let vigencia = jiff::SignedDuration::from_hours(24 * VIGENCIA_A_MEDIDA_DIAS);
    // reloj: la fecha la pone Hugging Face
    let desde = jiff::Timestamp::now()
        .checked_sub(vigencia)
        .map_err(|_| Fallo::Original)?
        .strftime("%Y-%m-%d")
        .to_string();
    let mut paginas = Vec::new();
    for (filtro, tag) in CONSULTAS_A_MEDIDA {
        let pagina = hf::listar(
            cliente,
            filtro,
            tag,
            "downloads",
            PEDIDOS_A_MEDIDA,
            Some(parametros),
        )
        .map_err(|_| Fallo::Original)?;
        let mut vigentes = Vec::new();
        for m in pagina {
            let modificado = match m.get("modificado") {
                Some(Value::String(s)) => s.as_str(),
                v if !json_py::verdadero(v) => "",
                _ => return Err(Fallo::Original),
            };
            if modificado >= desde.as_str() {
                vigentes.push(m);
            }
        }
        vigentes.truncate(RESULTADOS_A_MEDIDA);
        paginas.push(vigentes);
    }
    Ok(paginas)
}

/// `recomendaciones.calcular()` con la presión de memoria ya leída (`procesos.presion_memoria()`):
/// el resultado, ya guardado en `estado/recomendaciones.json`.
///
/// # Errors
///
/// [`Fallo::Original`] donde el original lanza o con lo que solo él reproduce.
#[expect(
    clippy::too_many_lines,
    reason = "los pasos de `calcular` en el orden del original"
)]
pub(crate) fn calcular(
    rutas: &RutasBrida,
    presion: Option<u64>,
) -> Result<Map<String, Value>, Fallo> {
    let token = brida_nucleo::credenciales::token(rutas)?;
    let mut perfil = hardware::perfil(rutas).ok_or(Fallo::Original)?;
    let margen = memoria::margen_sistema_gib(rutas, presion)?;
    let techo_sin_margen = perfil.get("techo_wired_gib").cloned();
    let para_modelos = json_py::redondear(memoria::presupuesto_gib(rutas, &perfil)?, 1);
    // La lista dura horas: lo que cabe no puede salir de la presión de un momento.
    if let Some(techo) = numero(techo_sin_margen.as_ref()) {
        let resto = techo - memoria::margen_sistema_gib(rutas, Some(1))?;
        perfil.insert(
            "techo_wired_gib".to_owned(),
            Value::from(if resto > 0.0 { resto } else { 0.0 }),
        );
    }
    let calibra = ajuste::calibracion(rutas)?;
    let ya = piezas::instalados(&piezas::fichas_catalogo(rutas)?)?;
    let cliente = Cliente::nuevo(rutas, token.clone()).map_err(|_| Fallo::Original)?;
    let precision_mtplx = mtplx::precision_qwen4_mtplx(perfil.get("chip"))?;
    let mut curados: Vec<&'static mtplx::Pack> = Vec::new();
    if let Some(precision) = precision_mtplx {
        for pack in &mtplx::PACKS {
            if pack.precision == precision && !ya.contains(&pack.clave()) {
                curados.push(pack);
            }
        }
    }
    let mut descartes = Map::new();
    let mut descartes_memoria = Map::new();
    let datos_mtplx = preparar_mtplx(rutas, &cliente, margen, &mut curados, &mut descartes)?;
    let mut listado: Vec<(String, Map<String, Value>)> = Vec::new();
    let mut vistos: HashSet<String> = HashSet::new();
    let mut paginas = match parametros_a_medida(&perfil)? {
        Some(medida) => listar_a_medida(&cliente, &medida)?,
        None => Vec::new(),
    };
    for (filtro, tag) in CONSULTAS {
        for (orden, n) in ORDENES {
            paginas.push(
                hf::listar(&cliente, filtro, tag, orden, n, None).map_err(|_| Fallo::Original)?,
            );
        }
    }
    for m in paginas.into_iter().flatten() {
        let clave = match m.get("repo") {
            Some(Value::String(r)) if !r.is_empty() => r.to_lowercase(),
            r if !json_py::verdadero(r) => String::new(),
            _ => return Err(Fallo::Original),
        };
        if !clave.is_empty()
            && !ya.contains(&clave)
            && !json_py::verdadero(m.get("gated"))
            && vistos.insert(clave.clone())
        {
            listado.push((clave, m));
        }
    }
    // Los packs compatibles tienen plaza, pero comparten el límite del listado normal. Si el
    // preludio no los descartó, `datos_mtplx` trae el motor, el drafter y la memoria que
    // necesitan; cada pack se empareja con ellos desde aquí.
    let mut repos: Vec<RepoAEvaluar<'_>> = Vec::new();
    if let Some(datos) = datos_mtplx.as_ref() {
        for &pack in &curados {
            let clave = pack.clave();
            let mut entrada = listado
                .iter()
                .find(|(c, _)| *c == clave)
                .map_or_else(Map::new, |(_, m)| m.clone());
            entrada.insert("repo".to_owned(), Value::from(pack.repo));
            repos.push(RepoAEvaluar::Pack {
                pack,
                datos,
                entrada,
            });
        }
    }
    for (clave, m) in &listado {
        if mtplx::pack_de(clave).is_none() {
            repos.push(RepoAEvaluar::Normal(m));
        }
    }
    repos.truncate(MAX_EVALUADOS);
    let evaluados = repos.len();
    let disco_medido = disco::leer(rutas)?;
    // `catalogo_magnitude.ARCHIVO`: junto al paquete que se importa, como `motores.json`.
    let magnitude = catalogo_magnitude::leer(&format!(
        "{}/gestor_modelos/catalogo_magnitude.json",
        registro_motores::raiz_backend(rutas)
    ))
    .map_err(|_| Fallo::Original)?;
    let comun = Comun {
        rutas,
        cliente: &cliente,
        registro: OnceCell::new(),
        perfil: &perfil,
        calibra: &calibra,
        disco: disco_medido.as_ref(),
        magnitude: &magnitude,
        margen,
    };
    let mut cands: Vec<Map<String, Value>> = Vec::new();
    let mut hub_caido = false;
    for item in &repos {
        let (m, pack) = match item {
            RepoAEvaluar::Pack {
                pack,
                datos,
                entrada,
            } => (entrada, Some((*pack, *datos))),
            RepoAEvaluar::Normal(m) => (*m, None),
        };
        let repo = m.get("repo").and_then(Value::as_str).unwrap_or_default();
        match evaluar_repo(&comun, m, repo, pack) {
            Ok(Paso::Candidato(c)) => cands.push(c),
            Ok(Paso::Descarte(motivo)) => {
                descartes.insert(repo.to_owned(), Value::from(motivo));
            }
            Ok(Paso::SinMemoria(motivo, falta)) => {
                descartes.insert(repo.to_owned(), Value::from(motivo));
                descartes_memoria.insert(repo.to_owned(), falta);
            }
            Err(error) => {
                hub_caido |= caida(&error);
                descartes.insert(repo.to_owned(), Value::from(descarte(&error)?));
            }
        }
    }
    if hub_caido {
        return Err(Fallo::Original);
    }
    let mut versiones = Vec::new();
    if !cands.is_empty() {
        let mut max_peso: Option<f64> = None;
        let mut max_descargas: Option<f64> = None;
        for c in &cands {
            let p = piezas::peso_util(c)?;
            let d = piezas::numero_o(c.get("descargas"), 0.0)?;
            max_peso = Some(max_peso.map_or(p, |m| if p > m { p } else { m }));
            max_descargas = Some(max_descargas.map_or(d, |m| if d > m { d } else { m }));
        }
        for c in &mut cands {
            let puntuacion =
                piezas::puntuar(c, max_peso.unwrap_or(1e9), max_descargas.unwrap_or(0.0))?;
            c.insert("puntuacion".to_owned(), Value::from(puntuacion));
        }
        (cands, versiones) = origen::repartir(cands, &origen::lo_que_tengo(rutas)?)?;
        // Las evaluaciones, solo para los que se proponen.
        for c in cands.iter_mut().take(MAX_CANDIDATOS) {
            let repo = c
                .get("repo")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
            let evaluaciones = hf::evaluaciones(&cliente, &repo)?;
            c.insert(
                "evaluaciones".to_owned(),
                evaluaciones.unwrap_or(Value::Null),
            );
        }
    }
    cands.truncate(MAX_CANDIDATOS);
    versiones.truncate(MAX_CANDIDATOS);
    let novedades = novedades_motores(rutas)?;
    let mut res = Map::new();
    let fecha = jiff::ZonedDateTime::now()
        .strftime("%Y-%m-%d %H:%M")
        .to_string();
    res.insert("fecha".into(), Value::from(fecha));
    res.insert("criterio".into(), Value::from(CRITERIO));
    res.insert("chip".into(), campo(&perfil, "chip"));
    res.insert("ram_gib".into(), campo(&perfil, "ram_gib"));
    res.insert("techo_gib".into(), techo_sin_margen.unwrap_or(Value::Null));
    res.insert("para_modelos_gib".into(), Value::from(para_modelos));
    res.insert("calibracion".into(), Value::Object(calibra.clone()));
    res.insert(
        "candidatos".into(),
        Value::Array(cands.into_iter().map(Value::Object).collect()),
    );
    res.insert(
        "versiones_de_lo_instalado".into(),
        Value::Array(versiones.into_iter().map(Value::Object).collect()),
    );
    res.insert("catalogo_magnitude".into(), Value::Array(magnitude.clone()));
    res.insert(
        "catalogo_motores".into(),
        Value::Array(catalogo_motores::listar(&novedades)?),
    );
    res.insert(
        "catalogo_version".into(),
        Value::from(catalogo_motores::VERSION_CATALOGO),
    );
    res.insert(
        "margen_memoria".into(),
        json!({"presion": presion, "sistema_gib": margen,
               "techo_seguro_gib": campo(&perfil, "techo_wired_gib")}),
    );
    res.insert("evaluados".into(), Value::from(evaluados));
    res.insert("descartes".into(), Value::Object(descartes));
    res.insert("descartes_memoria".into(), Value::Object(descartes_memoria));
    res.insert(
        "con_token".into(),
        Value::Bool(token.as_deref().is_some_and(|t| !t.is_empty())),
    );
    res.insert(
        "objetivo".into(),
        json!({"tok_s": ajuste::OBJETIVO_TOK_S, "profundidad": ajuste::PROFUNDIDAD_REFERENCIA}),
    );
    res.insert(
        "disco".into(),
        disco_medido.map_or(Value::Null, Value::Object),
    );
    res.insert(
        "recomendacion_por_perfil".into(),
        recomendacion_o_payload(por_perfil::recomendacion(rutas, None, None))?,
    );
    if let Some(radar) = radar(rutas)? {
        res.insert("radar_loras".into(), radar);
    }
    // La recomendación de embeddings por modalidad viaja en la caché que lee la app; solo lee
    // medidas ya registradas y nunca mide ni descarga.
    res.insert(
        "recomendacion_embeddings".into(),
        medidas::recomendacion_embeddings(&medidas::leer(rutas)?)?,
    );
    util::guardar_json(
        Path::new(&rutas.estado("recomendaciones.json")),
        &Value::Object(res.clone()),
        None,
    )
    .map_err(|_| Fallo::Original)?;
    Ok(res)
}

/// El valor del campo `recomendacion_por_perfil`: la recomendación de la comparación ciega, o su
/// payload de error si el catálogo no es válido. Cualquier otro error devuelve el cálculo entero
/// al original.
fn recomendacion_o_payload(resultado: Result<Map<String, Value>, ErrorHf>) -> Result<Value, Fallo> {
    match resultado {
        Ok(recomendacion) => Ok(Value::Object(recomendacion)),
        Err(ErrorHf::Valor(mensaje)) => Ok(por_perfil::payload_error(&mensaje)),
        Err(_) => Err(Fallo::Original),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_recomendacion_viaja_como_objeto() {
        assert_eq!(
            recomendacion_o_payload(Ok(json!({"perfiles": {"texto": "m"}})
                .as_object()
                .unwrap()
                .clone())),
            Ok(json!({"perfiles": {"texto": "m"}}))
        );
    }

    #[test]
    fn el_valor_error_del_catalogo_viaja_como_payload() {
        assert_eq!(
            recomendacion_o_payload(Err(ErrorHf::Valor("la versión 2 no es 1".to_owned()))),
            Ok(json!({"version": 1, "perfiles": {},
                "error": "La comparación ciega no está disponible: la versión 2 no es 1"}))
        );
    }

    #[test]
    fn otro_error_declina_el_cálculo_entero_al_original() {
        assert_eq!(
            recomendacion_o_payload(Err(ErrorHf::Original)),
            Err(Fallo::Original)
        );
    }
}
