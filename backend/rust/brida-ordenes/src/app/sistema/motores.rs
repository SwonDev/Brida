//! `estado_sistema.motores()`: el inventario de motores. Solo lee archivos locales; la única red
//! es la salud de los servicios y LM Studio, siempre en loopback y con plazo.

use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::estado_sistema::texto_o_none;
use brida_nucleo::motores::{
    self, catalogo as registro_motores, decisiones, desinstalados, deteccion,
    procedencia as procedencia_motores,
};
use brida_nucleo::pesos_estado::Estado;
use brida_nucleo::{RutasBrida, convivencia, idioma, json_py, montajes, registro_uso};
use serde_json::{Map, Value, json};

use super::procedencia::{self, Comprobacion};
use super::{lmstudio, mlx, servicio, situacion};
use crate::app::estado_app::iso_utc;
use crate::app::estado_app::servicio::{modelos_instalados_de, por_referencia};
use crate::app::recursos;
use crate::app::recursos::memoria_generar::{VmStat, memoria_disponible};
use crate::app::recursos_locales::Corte;
use crate::modelos_control::estado::motores_bloqueados;
use crate::modelos_control::servidores::nombre_dicho;
use crate::py;

/// `VERSION` del contrato de `estado_sistema`.
const VERSION_CONTRATO: u8 = 1;
/// `TEXTO_AVISO_MEMORIA`.
const TEXTO_AVISO_MEMORIA: &str = "Rinde mejor con más memoria libre: libera otros modelos";
/// Lo que se dice de un runtime que `runtimes-locales` verificó sin dejar `ORIGEN.txt`.
const VERIFICADA_SIN_ORIGEN: &str = "huella comprobada al instalar (esta no se guardó; \
     las de las versiones nuevas, sí)";
/// `lanzador_sushi.TOPE_SSD_GIB` y `RESERVA_FRACCION`.
const TOPE_SSD_GIB: f64 = 96.0;
const RESERVA_FRACCION: f64 = 0.20;
/// El mantenedor que deja su registro en `runtimes-locales.log`.
const RUNTIMES_LOCALES: &str = "runtimes-locales";

/// Un archivo de estado leído con `util.leer_json(…, {}) or {}`: un valor verdadero que no es un
/// objeto lanza en cuanto se le pide `.get`, no antes.
enum Tabla {
    Objeto(Map<String, Value>),
    NoObjeto,
}

impl Tabla {
    fn leer(rutas: &RutasBrida, nombre: &str) -> Result<Self, Fallo> {
        Ok(match py::leer_json(&rutas.estado(nombre))? {
            Some(Value::Object(mapa)) => Self::Objeto(mapa),
            Some(valor) if json_py::verdadero(Some(&valor)) => Self::NoObjeto,
            _ => Self::Objeto(Map::new()),
        })
    }

    fn get(&self, clave: &str) -> Result<Option<&Value>, Fallo> {
        match self {
            Self::Objeto(mapa) => Ok(mapa.get(clave)),
            Self::NoObjeto => Err(Fallo::excepcion()),
        }
    }
}

/// `motores()`: `{version_contrato, capturado, motores, mlx, error}`.
///
/// # Errors
///
/// `Excepcion` donde el original lanza (su error genérico) y `Original` donde solo él da el mismo
/// resultado.
pub(super) fn motores(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let reg = registro_motores::registro(rutas).map_err(|_| Fallo::Original)?;
    let versiones = Tabla::leer(rutas, "versiones.json")?;
    let estados = Tabla::leer(rutas, "estado.json")?;
    let instalados = Tabla::leer(rutas, "motores-instalados.json")?;
    let cat = catalogo(rutas)?;
    let bloqueados = motores_bloqueados(rutas).ok_or(Fallo::Original)?;
    let lineas_rt = procedencia::leer_registro_runtimes(rutas);
    // El inventario enriquecido de `generar`, una sola vez para todos los motores. Un contrato que
    // lanza deja las dos listas vacías.
    let (recursos_generar, plantillas) = match recursos::contrato(rutas).and_then(|c| {
        Ok((
            c.get("recursos").cloned(),
            por_referencia(c.get("plantillas"))?,
        ))
    }) {
        Ok((lista, plantillas)) => (
            match lista {
                Some(Value::Array(lista)) => lista,
                _ => Vec::new(),
            },
            plantillas,
        ),
        Err(Fallo::Excepcion) => (Vec::new(), Map::new()),
        Err(fallo) => return Err(fallo),
    };
    let contexto = Contexto {
        rutas,
        reg: &reg,
        versiones,
        estados,
        instalados,
        cat: &cat,
        bloqueados: &bloqueados,
        lineas_rt: &lineas_rt,
        recursos: &recursos_generar,
        plantillas: &plantillas,
    };
    let mut idents: Vec<&String> = reg.keys().collect();
    idents.sort();
    let mut lista = Vec::with_capacity(idents.len() + 1);
    for ident in idents {
        if let Some(Value::Object(spec)) = reg.get(ident) {
            lista.push(Value::Object(contexto.fila(ident, spec)?));
        }
    }
    // LM Studio (Bionic): motor externo secundario; solo aporta fila si está instalado.
    if let Some(fila) = lmstudio::fila(rutas, &iso_utc(jiff::Timestamp::now()))? {
        lista.push(fila);
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    salida.insert(
        "capturado".to_owned(),
        json!(iso_utc(jiff::Timestamp::now())),
    );
    salida.insert("motores".to_owned(), Value::Array(lista));
    salida.insert("mlx".to_owned(), mlx::resumen(rutas)?);
    salida.insert("error".to_owned(), Value::Null);
    Ok(salida)
}

/// Lo que `motores()` lee una vez para todos los motores.
struct Contexto<'a> {
    rutas: &'a RutasBrida,
    reg: &'a Map<String, Value>,
    versiones: Tabla,
    estados: Tabla,
    instalados: Tabla,
    cat: &'a Map<String, Value>,
    bloqueados: &'a Map<String, Value>,
    lineas_rt: &'a [String],
    recursos: &'a [Value],
    plantillas: &'a Map<String, Value>,
}

impl Contexto<'_> {
    /// Los modelos encendidos que corren con otra versión de este motor, y con cuál (`_en_marcha()`).
    fn siguen_con_otra(&self, ident: &str, instalada: &str) -> Vec<(String, String)> {
        let Ok(suya) = deteccion::carpeta(self.rutas, self.reg, ident) else {
            return Vec::new();
        };
        let suya = suya.rsplit('/').next().unwrap_or_default();
        let limpia = |v: &str| v.trim_start_matches('v').to_owned();
        let mut vivas: Vec<(String, Value)> = convivencia::vivas(self.rutas).into_iter().collect();
        vivas.sort_by(|a, b| a.0.cmp(&b.0));
        let con_otra = |(modelo, carga): (String, Value)| {
            if carga.get("configuracion")?.get("motor")?.as_str()? != ident {
                return None;
            }
            let pid = u32::try_from(carga.get("pid")?.as_u64()?).ok()?;
            // Un modelo puede ir con una compilación suya del mismo programa: su versión no dice nada de la del motor.
            let (carpeta, version) = registro_uso::motor_en_marcha(self.rutas, pid)?;
            if carpeta != suya || limpia(&version) == limpia(instalada) {
                return None;
            }
            Some((modelo, version))
        };
        vivas.into_iter().filter_map(con_otra).collect()
    }

    /// La fila de un motor, con sus claves en el orden del original.
    #[expect(
        clippy::too_many_lines,
        reason = "cada clave se calcula en el orden del original, que fija qué error sale primero"
    )]
    fn fila(&self, ident: &str, spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
        let rutas = self.rutas;
        let vacio = Map::new();
        let estado_local = match self.estados.get(ident)? {
            Some(Value::Object(e)) => e,
            _ => &vacio,
        };
        let leida = deteccion::version_instalada(rutas, self.reg, ident)
            .map_err(|_| Fallo::Original)?
            .map(Value::String);
        let mut instalada = match texto_o_none(leida.as_ref()) {
            Some(v) => Some(v),
            None => texto_o_none(self.versiones.get(ident)?),
        };
        // Algunos mantenedores apuntan a la carpeta de la versión.
        if let Some(v) = instalada.as_mut()
            && v.contains('/')
        {
            let base = v
                .trim_end_matches('/')
                .rsplit('/')
                .next()
                .unwrap_or_default();
            if !base.is_empty() {
                *v = base.to_owned();
            }
        }
        let origen = match spec.get("origen") {
            Some(Value::Object(o)) => o,
            _ => &vacio,
        };
        let de_runtimes = origen.get("mantenedor") == Some(&json!(RUNTIMES_LOCALES))
            || spec.get("actualizador") == Some(&json!(RUNTIMES_LOCALES));
        let rt = if de_runtimes {
            procedencia::comprobacion_runtimes(self.lineas_rt, ident, instalada.as_deref())?
        } else {
            Comprobacion::default()
        };
        let de_rt =
            |valor: &Option<String>| texto_o_none(valor.clone().map(Value::String).as_ref());
        let mut resultado =
            texto_o_none(estado_local.get("resultado")).or_else(|| de_rt(&rt.resultado));
        if spec.get("gestion") == Some(&json!("servicio")) {
            // Servicios que ya existen fuera del gestor; versión y estado reales, sin arrancarlos.
            let (version, estado) = servicio::estado_servicio(rutas, self.reg, ident, spec)?;
            instalada = version;
            resultado = Some(estado);
        }
        if brida_nucleo::motores::sin_frenos(ident)
            && resultado
                .as_deref()
                .is_some_and(|r| r.starts_with("bloqueado"))
        {
            // Lo anotó una Brida anterior, que lo retenía.
            resultado = None;
        }
        let quitado = spec
            .get(desinstalados::CLAVE)
            .and_then(|d| d.get("estado"))
            .and_then(Value::as_str);
        if matches!(quitado, Some("borrando" | "desinstalado")) {
            // Lo que anotó su actualizador ya no vale.
            instalada = None;
            resultado = None;
        }
        // La versión de un servicio puede ser un texto vacío: sale tal cual, pero cuenta como falsa.
        let hay = instalada.as_deref().filter(|v| !v.is_empty());
        let mut disponible =
            texto_o_none(estado_local.get("publicada")).or_else(|| de_rt(&rt.publicada));
        if disponible.is_none()
            && hay.is_some()
            && resultado
                .as_deref()
                .is_some_and(|r| r.starts_with("al día"))
        {
            // El mantenedor acaba de comprobar que no hay nada más nuevo.
            disponible.clone_from(&instalada);
        }
        let texto_origen = hay
            .and_then(|v| procedencia::leer_origen(rutas, spec, v))
            .filter(|t| !t.is_empty());
        let sha_origen = procedencia::sha256(texto_origen.as_deref().unwrap_or_default())?;
        let verificacion = match &texto_origen {
            Some(texto) => json!(procedencia::verificacion(texto)),
            None if rt.verificada => json!(VERIFICADA_SIN_ORIGEN),
            None => Value::Null,
        };
        let (canal, canal_motivo) =
            procedencia::canal(spec, self.bloqueados.get(ident).and_then(Value::as_str));
        let mut compatibles = Vec::new();
        for (mid, mspec) in self.cat {
            let Value::Object(mspec) = mspec else {
                continue;
            };
            if mspec.get("motor") == Some(&json!(ident)) || contiene(mspec.get("motores"), ident)? {
                compatibles.push(Value::from(mid.as_str()));
            }
        }
        let modelos = modelos_instalados_de(
            rutas,
            self.reg,
            ident,
            spec,
            self.cat,
            self.recursos,
            self.plantillas,
        )?;
        if spec.get("gestion") != Some(&json!("servicio")) && compatibles.is_empty() {
            compatibles = modelos
                .iter()
                .map(|m| m.get("id").cloned().ok_or(Fallo::excepcion()))
                .collect::<Result<_, _>>()?;
        }
        let compatibles = ordenados(compatibles)?;
        let version_propia = procedencia_motores::motivo_de(rutas, self.reg, ident)
            .map_err(|_| Fallo::Original)?
            .is_some();
        // El que falta y tiene su propio actualizador lo repone él; también cambia uno de la persona.
        let puede_instalar = registro_motores::instalable(self.reg, ident)
            || ((hay.is_none() || version_propia)
                && desinstalados::CON_MANTENEDOR.contains(&ident));

        let mut fila = Map::new();
        fila.insert("id".to_owned(), json!(ident));
        fila.insert("version_instalada".to_owned(), json!(instalada));
        // Lo que hay en su carpeta cuando ninguna versión está activa.
        let en_disco = if hay.is_some() || spec.get("gestion") == Some(&json!("servicio")) {
            None
        } else {
            deteccion::version_en_disco(rutas, self.reg, ident).map_err(|_| Fallo::Original)?
        };
        let pendiente = hay.and_then(|v| {
            procedencia::pendiente(Some(v), disponible.as_deref(), resultado.as_deref())
        });
        let programa = if hay.is_some() {
            deteccion::estado_programa(rutas, self.reg, ident)
        } else {
            Estado::NoInstalado
        };
        let (situacion, mut porque) = situacion::de(
            &situacion::Motor {
                programa,
                instalada: hay,
                en_disco: en_disco.as_deref(),
                pendiente: pendiente == Some(true),
                resultado: resultado.as_deref(),
            },
            idioma::resolver(rutas.entorno()),
        );
        // Al actualizar un motor, lo que ya estaba encendido sigue con la versión que tenía.
        let otras = hay.map_or_else(Vec::new, |v| self.siguen_con_otra(ident, v));
        if situacion != "problema"
            && let Some((modelo, version)) = otras.first()
        {
            let nombre = nombre_dicho(rutas, modelo);
            let valores = [("modelo", nombre.as_str()), ("version", version.as_str())];
            let codigo = idioma::resolver(rutas.entorno());
            porque = Some(idioma::texto("situacion_sigue_con", codigo, &valores));
        }
        fila.insert("version_en_disco".to_owned(), json!(en_disco));
        // Lo publicado se leyó antes de instalar esta: ya no dice nada.
        let vigente = disponible.as_deref().filter(|publicada| {
            hay.is_none_or(|v| brida_nucleo::motores::es_posterior(v, publicada) != Some(true))
        });
        fila.insert("version_disponible".to_owned(), json!(vigente));
        let oficial = match origen.get("repo") {
            repo if json_py::verdadero(repo) => repo,
            _ => origen.get("paquete"),
        };
        fila.insert("origen_oficial".to_owned(), json!(texto_o_none(oficial)));
        let sha_instalado = match self.instalados.get(ident)? {
            Some(Value::Object(i)) => texto_o_none(i.get("sha256")),
            _ => None,
        };
        fila.insert("sha256".to_owned(), json!(sha_instalado.or(sha_origen)));
        let estado = match (&resultado, hay) {
            (Some(r), _) => r.as_str(),
            (None, Some(_)) => "instalado",
            (None, None) => "no instalado",
        };
        fila.insert("estado".to_owned(), json!(estado));
        fila.insert("situacion".to_owned(), json!(situacion));
        fila.insert("situacion_detalle".to_owned(), json!(porque));
        let salud = hay.and_then(|_| texto_o_none(spec.get("salud")));
        fila.insert("salud".to_owned(), json!(salud));
        fila.insert("modelos_compatibles".to_owned(), Value::Array(compatibles));
        fila.insert("modalidades".to_owned(), modalidades(spec)?);
        let tipo = match spec.get("clase") {
            clase if json_py::verdadero(clase) => clase.cloned().unwrap_or(Value::Null),
            _ => json!("motor"),
        };
        fila.insert("tipo".to_owned(), tipo);
        fila.insert("alias".to_owned(), lista_py(spec.get("alias"))?);
        fila.insert(
            "modelos".to_owned(),
            Value::Array(modelos.into_iter().map(Value::Object).collect()),
        );
        fila.insert(
            "modelos_conocidos".to_owned(),
            lista_py(spec.get("modelos_conocidos"))?,
        );
        fila.insert("canal".to_owned(), json!(canal));
        fila.insert("canal_motivo".to_owned(), canal_motivo);
        // Un registro mal escrito no tumba la vista.
        let fijacion = motores::motivo_fijacion(spec, idioma::resolver(rutas.entorno()));
        fila.insert("motivo_fijacion".to_owned(), json!(fijacion.ok().flatten()));
        if let Some(motivo) = motores::sin_servidor(spec, idioma::resolver(rutas.entorno())) {
            fila.insert("sin_servidor".to_owned(), Value::from(motivo));
        }
        fila.insert(
            "modelos_en_version_anterior".to_owned(),
            json!(en_version_anterior(rutas, ident, spec, self.cat)),
        );
        let siguen_con: Vec<Value> = otras
            .iter()
            .map(|(modelo, version)| json!({"modelo": modelo, "version": version}))
            .collect();
        fila.insert("siguen_con".to_owned(), Value::Array(siguen_con));
        fila.insert("verificacion".to_owned(), verificacion);
        let comprobado =
            texto_o_none(estado_local.get("comprobado")).or_else(|| de_rt(&rt.comprobado));
        fila.insert("comprobado".to_owned(), json!(comprobado));
        if json_py::verdadero(spec.get("estado_b21")) {
            let b21 = texto_o_none(spec.get("estado_b21"));
            fila.insert(
                "estado_b21".to_owned(),
                servicio::con_version_instalada(rutas, b21, spec)?,
            );
        }
        fila.insert("actualizacion_pendiente".to_owned(), json!(pendiente));
        fila.insert("instalable".to_owned(), json!(puede_instalar));
        let motivo = if puede_instalar {
            None
        } else {
            registro_motores::motivo_no_instalable(
                self.reg,
                ident,
                idioma::resolver(rutas.entorno()),
            )
        };
        fila.insert("motivo_no_instalable".to_owned(), json!(motivo));
        fila.insert(
            "aviso_memoria".to_owned(),
            json!(aviso_memoria(rutas, ident, self.cat)?),
        );
        let ficha_instalada = match self.instalados.get(ident)? {
            Some(Value::Object(ficha)) => Some(ficha),
            _ => None,
        };
        let nombre_motor = texto_o_none(spec.get("nombre")).unwrap_or_else(|| ident.to_owned());
        let avisos = textos_avisos(
            ficha_instalada,
            ident,
            &nombre_motor,
            idioma::resolver(rutas.entorno()),
        );
        fila.insert("avisos_seguridad".to_owned(), json!(avisos));
        let frenos = decisiones::frenos(rutas, self.reg, ident).map_err(|_| Fallo::Original)?;
        fila.insert("frenos".to_owned(), Value::Array(frenos));
        // Solo mientras se usa una versión vetada por decisión de la persona.
        let segura = decisiones::activa_autorizada(rutas, self.reg, ident)
            .map_err(|_| Fallo::Original)?
            .then(|| texto_o_none(estado_local.get("version_segura")))
            .flatten();
        fila.insert("version_segura".to_owned(), json!(segura));
        fila.insert("version_propia".to_owned(), json!(version_propia));
        self.desinstalacion(&mut fila, ident, spec, hay)?;
        Ok(fila)
    }

    /// `_desinstalacion`: si la persona lo puede desinstalar, por qué no y, si lo desinstaló, cuándo
    /// y lo que ocupaba.
    fn desinstalacion(
        &self,
        fila: &mut Map<String, Value>,
        ident: &str,
        spec: &Map<String, Value>,
        instalada: Option<&str>,
    ) -> Result<(), Fallo> {
        let motivo = if instalada.is_some() {
            desinstalados::motivo_no_desinstalable(self.rutas, self.reg, ident, spec)
                .map_err(|_| Fallo::Original)?
        } else {
            None
        };
        fila.insert(
            "desinstalable".to_owned(),
            json!(instalada.is_some() && motivo.is_none()),
        );
        fila.insert("motivo_no_desinstalable".to_owned(), json!(motivo));
        let quitado = spec
            .get(desinstalados::CLAVE)
            .and_then(Value::as_object)
            .map(|d| {
                json!({"fecha": d.get("fecha"), "bytes": d.get("bytes"), "estado": d.get("estado")})
            });
        fila.insert(desinstalados::CLAVE.to_owned(), json!(quitado));
        Ok(())
    }
}

/// Modelos que siguen con la compilación que había antes de que el registro instalara el motor.
fn en_version_anterior(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Map<String, Value>,
    cat: &Map<String, Value>,
) -> Vec<String> {
    if !json_py::verdadero(spec.get("conserva_compilacion")) {
        return Vec::new();
    }
    let legado = spec
        .get("binario_legado")
        .and_then(Value::as_str)
        .unwrap_or("");
    if legado.is_empty() {
        return Vec::new();
    }
    let raiz = legado.split("/actual/").next().unwrap_or("");
    let raiz = format!("{}/", deteccion::ruta_registro(rutas, raiz));
    let mut nombres: Vec<String> = cat
        .iter()
        .filter_map(|(mid, modelo)| {
            let modelo = modelo.as_object()?;
            let variante = modelo
                .get("motores")
                .and_then(|m| m.get(ident))
                .filter(|v| json_py::verdadero(Some(v)))
                .and_then(Value::as_object);
            let suyo = match variante {
                Some(v) => v,
                None if modelo.get("motor") == Some(&json!(ident)) => modelo,
                None => return None,
            };
            let binario = rutas.entorno().expandir(suyo.get("binario")?.as_str()?);
            let nombre = modelo
                .get("nombre")
                .and_then(Value::as_str)
                .filter(|n| !n.is_empty());
            binario
                .starts_with(&raiz)
                .then(|| nombre.unwrap_or(mid).to_owned())
        })
        .collect();
    nombres.sort();
    nombres
}

/// `ident in (valor or [])`: en una lista, un elemento igual; en un texto, una subcadena; en un
/// objeto, una clave. Un número o `true` no admiten `in`.
fn contiene(valor: Option<&Value>, ident: &str) -> Result<bool, Fallo> {
    match valor {
        _ if !json_py::verdadero(valor) => Ok(false),
        Some(Value::Array(lista)) => Ok(lista.iter().any(|v| v.as_str() == Some(ident))),
        Some(Value::String(texto)) => Ok(texto.contains(ident)),
        Some(Value::Object(mapa)) => Ok(mapa.contains_key(ident)),
        _ => Err(Fallo::excepcion()),
    }
}

/// `sorted(…)` de identificadores: solo se ordenan aquí los textos; otra mezcla deriva.
fn ordenados(valores: Vec<Value>) -> Result<Vec<Value>, Fallo> {
    let mut textos = valores
        .into_iter()
        .map(|v| match v {
            Value::String(s) => Ok(s),
            _ => Err(Fallo::Original),
        })
        .collect::<Result<Vec<_>, _>>()?;
    // `sorted` de Python compara por puntos de código, igual que `str::cmp` sobre UTF-8.
    textos.sort();
    Ok(textos.into_iter().map(Value::String).collect())
}

/// `list(valor or [])`: una lista se copia, un texto da sus caracteres y un objeto sus claves; un
/// número o `true` no son iterables.
fn lista_py(valor: Option<&Value>) -> Result<Value, Fallo> {
    Ok(match valor {
        _ if !json_py::verdadero(valor) => json!([]),
        Some(Value::Array(lista)) => Value::Array(lista.clone()),
        Some(Value::String(texto)) => texto.chars().map(|c| json!(c.to_string())).collect(),
        Some(Value::Object(mapa)) => mapa.keys().map(|k| json!(k)).collect(),
        _ => return Err(Fallo::excepcion()),
    })
}

/// `list(spec.get("modalidades") or MODALIDADES_POR_TIPO.get(spec.get("tipo"), []))`.
fn modalidades(spec: &Map<String, Value>) -> Result<Value, Fallo> {
    if json_py::verdadero(spec.get("modalidades")) {
        return lista_py(spec.get("modalidades"));
    }
    match spec.get("tipo") {
        // Una lista o un objeto no se pueden buscar en un `dict`: `TypeError`.
        Some(Value::Array(_) | Value::Object(_)) => Err(Fallo::excepcion()),
        Some(Value::String(tipo)) => Ok(registro_motores::modalidades_por_tipo(tipo)
            .iter()
            .map(|m| json!(m))
            .collect()),
        _ => Ok(json!([])),
    }
}

/// `_aviso_memoria(ident, catalogo)`: el aviso si el presupuesto dinámico del motor
/// (`lanzador_sushi.presupuesto_ssd_gb`) no llega a la memoria óptima de sus modelos instalados.
/// Solo cuentan los modelos con `memoria_optima_gib` cuya carpeta existe; sin medida de memoria no
/// hay aviso.
fn aviso_memoria(
    rutas: &RutasBrida,
    ident: &str,
    cat: &Map<String, Value>,
) -> Result<Option<&'static str>, Fallo> {
    let entorno = rutas.entorno();
    let (home, cwd) = (entorno.home_para_expandir(), entorno.cwd());
    let mut optimo: Option<f64> = None;
    for m in cat.values() {
        let Value::Object(m) = m else { continue };
        if m.get("motor") != Some(&json!(ident)) || !json_py::verdadero(m.get("memoria_optima_gib"))
        {
            continue;
        }
        let ruta = match m.get("ruta") {
            r if json_py::verdadero(r) => py::texto_de(r),
            _ => String::new(),
        };
        let ruta = entorno.expandir(&ruta);
        if montajes::inaccesible(&ruta, home, cwd) || !std::path::Path::new(&ruta).is_dir() {
            continue;
        }
        let valor = flotante(m.get("memoria_optima_gib"))?;
        optimo = Some(optimo.map_or(valor, |o| o.min(valor)));
    }
    let Some(optimo) = optimo else {
        return Ok(None);
    };
    let disponible = match memoria_disponible() {
        Ok(VmStat::Medida(Some(gib))) => gib,
        Ok(VmStat::Medida(None)) => return Ok(None),
        Ok(VmStat::Lanza) | Err(Corte::Excepcion(_)) => return Err(Fallo::excepcion()),
        Err(Corte::Derivar) => return Err(Fallo::Original),
    };
    // `min(96, int(disponible · 0,8))`: `int()` trunca hacia cero y, con el tope, el valor es
    // exacto en coma flotante, como la comparación de Python entre un entero y un real.
    let presupuesto = TOPE_SSD_GIB.min((disponible * (1.0 - RESERVA_FRACCION)).trunc());
    Ok((presupuesto < optimo).then_some(TEXTO_AVISO_MEMORIA))
}

/// `avisos_seguridad.textos_avisos`: por cada aviso, el riesgo, qué hace Brida y qué hay que hacer.
fn textos_avisos(
    ficha: Option<&Map<String, Value>>,
    ident: &str,
    nombre: &str,
    codigo: &str,
) -> Vec<String> {
    let Some(ficha) = ficha else {
        return Vec::new();
    };
    if let Some(Value::Array(detalle)) = ficha.get("avisos_detalle")
        && !detalle.is_empty()
        && detalle.iter().all(aviso_valido)
    {
        return detalle
            .iter()
            .filter_map(Value::as_object)
            .map(|aviso| texto_de_aviso(aviso, ident, nombre, codigo))
            .collect();
    }
    match ficha.get("avisos") {
        Some(Value::Array(avisos)) => avisos
            .iter()
            .filter_map(|aviso| aviso.as_str().filter(|texto| !texto.is_empty()))
            .map(str::to_owned)
            .collect(),
        _ => Vec::new(),
    }
}

fn aviso_valido(aviso: &Value) -> bool {
    let Some(objeto) = aviso.as_object() else {
        return false;
    };
    ["paquete", "version", "id"].iter().all(|campo| {
        objeto
            .get(*campo)
            .and_then(Value::as_str)
            .is_some_and(|valor| !valor.is_empty())
    })
}

fn texto_de_aviso(aviso: &Map<String, Value>, ident: &str, motor: &str, codigo: &str) -> String {
    let paquete = aviso
        .get("paquete")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let version = aviso
        .get("version")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let id = aviso.get("id").and_then(Value::as_str).unwrap_or_default();
    let cve = aviso
        .get("cve")
        .and_then(Value::as_str)
        .filter(|valor| !valor.is_empty());
    let cabecera = format!("{paquete} {version} · {}", cve.unwrap_or(id));
    let gravedad_clave = match aviso
        .get("gravedad")
        .and_then(Value::as_str)
        .map(|valor| valor.trim().to_lowercase())
        .as_deref()
    {
        Some("critical") => "aviso_motor_gravedad_critica",
        Some("high") => "aviso_motor_gravedad_alta",
        Some("moderate") => "aviso_motor_gravedad_moderada",
        Some("low") => "aviso_motor_gravedad_baja",
        _ => "aviso_motor_gravedad_desconocida",
    };
    let gravedad = idioma::texto(gravedad_clave, codigo, &[]);
    let resumen = aviso
        .get("resumen")
        .and_then(Value::as_str)
        .map_or_else(String::new, |texto| {
            texto.split_whitespace().collect::<Vec<_>>().join(" ")
        });
    let riesgo = if resumen.is_empty() {
        idioma::texto(
            "aviso_motor_riesgo_sin_resumen",
            codigo,
            &[("gravedad", gravedad.as_str())],
        )
    } else {
        idioma::texto(
            "aviso_motor_riesgo",
            codigo,
            &[
                ("gravedad", gravedad.as_str()),
                ("resumen", resumen.as_str()),
            ],
        )
    };
    let brida = if ident == "splash" {
        idioma::texto("aviso_motor_brida_splash", codigo, &[("motor", motor)])
    } else {
        match aviso.get("corregidos") {
            Some(Value::Array(valores)) => {
                let mut corregidos: Vec<&str> = Vec::new();
                for valor in valores {
                    if let Some(texto) = valor.as_str().filter(|valor| !valor.is_empty())
                        && !corregidos.contains(&texto)
                    {
                        corregidos.push(texto);
                    }
                }
                if corregidos.is_empty() {
                    idioma::texto(
                        "aviso_motor_brida_sin_correccion",
                        codigo,
                        &[("motor", motor)],
                    )
                } else {
                    idioma::texto(
                        "aviso_motor_brida_con_correccion",
                        codigo,
                        &[("motor", motor), ("corregidos", &corregidos.join(", "))],
                    )
                }
            }
            _ => idioma::texto(
                "aviso_motor_brida_correccion_desconocida",
                codigo,
                &[("motor", motor)],
            ),
        }
    };
    let accion = idioma::texto("aviso_motor_accion", codigo, &[]);
    format!("{cabecera}\n{riesgo}\n{brida}\n{accion}")
}

/// `float(valor)` de un número o un booleano. Un texto lo convierte solo Python (`" 1_0 "`,
/// `"inf"`…): deriva. Una lista o un objeto lanzan `TypeError`.
fn flotante(valor: Option<&Value>) -> Result<f64, Fallo> {
    match valor {
        Some(Value::Number(n)) => n.as_f64().ok_or(Fallo::Original),
        Some(Value::Bool(b)) => Ok(f64::from(u8::from(*b))),
        Some(Value::String(_)) => Err(Fallo::Original),
        _ => Err(Fallo::excepcion()),
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::{contiene, flotante, lista_py, modalidades, ordenados, textos_avisos};

    #[test]
    fn in_y_list_como_python() {
        assert_eq!(contiene(Some(&json!(["a", "b"])), "b").ok(), Some(true));
        assert_eq!(contiene(Some(&json!("xaby")), "ab").ok(), Some(true));
        assert_eq!(contiene(Some(&json!({"ab": 1})), "ab").ok(), Some(true));
        assert_eq!(contiene(Some(&json!(0)), "ab").ok(), Some(false));
        assert!(contiene(Some(&json!(3)), "ab").is_err());
        assert_eq!(lista_py(Some(&json!("ñx"))).ok(), Some(json!(["ñ", "x"])));
        assert_eq!(lista_py(Some(&json!({"k": 1}))).ok(), Some(json!(["k"])));
        assert!(lista_py(Some(&json!(true))).is_err());
    }

    #[test]
    fn avisos_de_seguridad_localizados_y_con_respaldo() {
        let ficha = json!({
            "avisos_detalle": [
                {"paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w-vmjp-9cg9",
                 "cve": "CVE-2026-137940", "gravedad": "moderate", "corregidos": [],
                 "resumen": "Pillow: ImageMath integer division and modulo can trigger a hardware exception"},
                {"paquete": "transformers", "version": "5.24.1", "id": "GHSA-p9cj-vqc4-6qf6",
                 "cve": "CVE-2026-145808", "gravedad": "high", "corregidos": ["5.25.0"],
                 "resumen": "Transformers: serve model-pin bypass allows arbitrary model loading and conditional code execution"},
            ]
        });
        let mapa = ficha.as_object().expect("objeto");
        let es = textos_avisos(Some(mapa), "mflux", "MFLUX", "es");
        assert_eq!(es.len(), 2);
        assert_eq!(
            es[0],
            "pillow 13.0.0 · CVE-2026-137940\nRiesgo: moderado. Pillow: ImageMath integer division and modulo can trigger a hardware exception\nQué hace Brida: mantiene MFLUX funcionando y no cambia sus dependencias por su cuenta. No hay una versión corregida publicada.\nQué tienes que hacer: nada."
        );
        assert!(es[1].contains("instalará la versión corregida (5.25.0) si es compatible."));
        let en = textos_avisos(Some(mapa), "mflux", "MFLUX", "en");
        assert!(en[0].contains("Risk: moderate. Pillow: ImageMath"));
        assert!(en[0].contains("No fixed version has been published."));
        assert!(en[1].contains("will install the fixed version (5.25.0) if it’s compatible."));
        let zh = textos_avisos(Some(mapa), "mflux", "MFLUX", "zh-Hans");
        assert!(zh[0].contains("风险：中等。Pillow: ImageMath"));
        assert!(zh[0].contains("你需要做什么：无需操作。"));
        let splash = textos_avisos(Some(mapa), "splash", "Splash", "es");
        assert!(splash[0].contains(
            "mantiene Splash funcionando y sigue con sus actualizaciones; el aviso no lo frena."
        ));
        let desconocida = json!({"avisos_detalle": [{"paquete": "pkg", "version": "1.0", "id": "GHSA-1",
            "gravedad": null, "corregidos": null, "resumen": ""}]});
        let texto = textos_avisos(desconocida.as_object(), "mflux", "MFLUX", "es");
        assert_eq!(texto[0].lines().nth(1), Some("Riesgo: sin clasificar."));
        assert!(texto[0].contains("No se ha podido comprobar si hay una versión corregida."));
        let legado = json!({"avisos": ["orjson==3.13.0: PYSEC-2026-4403"], "avisos_detalle": ["no es ficha"]});
        assert_eq!(
            textos_avisos(legado.as_object(), "mflux", "MFLUX", "es"),
            vec!["orjson==3.13.0: PYSEC-2026-4403".to_owned()]
        );
        assert_eq!(
            textos_avisos(None, "mflux", "MFLUX", "es"),
            Vec::<String>::new()
        );
    }

    #[test]
    fn modalidades_del_registro_o_del_tipo() {
        let spec = json!({"modalidades": [], "tipo": "audio"});
        assert_eq!(
            modalidades(spec.as_object().unwrap_or(&serde_json::Map::new())).ok(),
            Some(json!(["audio_voz", "musica"]))
        );
        let spec = json!({"tipo": ["x"]});
        assert!(modalidades(spec.as_object().unwrap_or(&serde_json::Map::new())).is_err());
    }

    #[test]
    fn ordenados_y_flotante() {
        assert_eq!(
            ordenados(vec![json!("b"), json!("a")]).ok(),
            Some(vec![json!("a"), json!("b")])
        );
        assert!(ordenados(vec![json!(1)]).is_err());
        assert_eq!(flotante(Some(&json!(true))).ok(), Some(1.0));
        assert!(flotante(Some(&json!("2"))).is_err());
    }
}
