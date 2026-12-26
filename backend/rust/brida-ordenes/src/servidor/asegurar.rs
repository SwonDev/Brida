//! `Gestor.asegurar_backend(ident)` y `_arrancar`: deja el modelo servido en el puerto del backend de la
//! instancia, con su runtime principal o, si este falla al arrancar, con su respaldo, o dice por qué no.
//!
//! Todo lo que esta versión no reproduce se decide en [`preparar`], antes de cualquier efecto, y la petición
//! responde el 502 de lo que no se resuelve aquí: los servidores externos y de LM Studio, la medida de
//! `capacidad` de los motores que se miden por su árbol de procesos, los motores cuya orden escribe algo al
//! prepararse y las specs que `comando_backend` lee de otra forma. Los servidores de modelos ajenos están en
//! [`super::ajenos`]. Los ajustes de la instancia se aplican al preparar la orden y se anotan al arrancar
//! ([`super::ajustes`]).

use std::fs::{File, OpenOptions};
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::process::Child;
use std::time::{Duration, Instant};

use brida_nucleo::registro_uso::{self, Corte};
use brida_nucleo::{cantidades, convivencia, idioma, json_py};
use serde_json::{Map, Value, json};

use super::ajenos::{self, Ajeno};
use super::ajustes;
use super::comando::Motor;
use super::gestor::{Fallo, Gestor, es_modalidad, sin_portar_al_arrancar};
use super::huella;
use super::prever::{self, Mundo, Techos};
use super::probar::{Lanzamiento, NoPreparado, SinOrden, estimacion};
use super::turno::Turno;
use super::{cancelar, cerrojo_cargas, importar, liberar, version};
use crate::http_local::{self, Peticion, SinRespuesta};

/// `MARGEN_TURNO_MLX_GIB`: lo que mlx-serve necesita, además de los pesos, para un turno normal.
const MARGEN_TURNO_MLX_GIB: f64 = 3.5;

/// Una marca de prueba de motor que el original leería distinto o con la que lanzaría.
const MARCA_ILEGIBLE: Fallo = Fallo::NoPortado("una marca de prueba de motor que solo Python lee");

/// `MAX_ESPERA_CARGA`: el techo del arranque de un backend, en segundos.
pub(super) const MAX_ESPERA_CARGA: u32 = 240;

/// Lo que responde `asegurar_backend`: `Ok(Ok(()))` si el modelo queda servido, `Ok(Err(motivo))`
/// si no (el proxy responde 503) y `Err` si la petición no se responde.
pub(super) type Asegurado = Result<Result<(), String>, Fallo>;

/// `asegurar_backend(ident, turno=turno)`. Si ya está servido, contesta sin tocar el cerrojo global; si hay que
/// cargar, toma antes el cerrojo del Mac entero y después el de la instancia. Si queda servido, `turno` empieza a
/// contar como una respuesta suya antes de que nadie pueda apagarlo.
pub(super) fn asegurar(gestor: &Gestor, ident: &str, turno: &mut Turno<'_>) -> Asegurado {
    asegurar_tras(gestor, ident, (Otros::PorMirar, Modo::Normal), turno)
}

/// `asegurar_backend(ident, solo_respaldo=True)`: sustituye el runtime principal por su respaldo,
/// como hace el relay cuando mlx-serve rechaza una petición por memoria.
pub(super) fn asegurar_respaldo(gestor: &Gestor, ident: &str, turno: &mut Turno<'_>) -> Asegurado {
    asegurar_tras(gestor, ident, (Otros::PorMirar, Modo::SoloRespaldo), turno)
}

/// Qué candidatos se prueban: todos o solo los respaldos (`solo_respaldo`).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Modo {
    Normal,
    SoloRespaldo,
}

impl Modo {
    /// Por qué arranca el respaldo, si arranca él: uno de `fallback_hardware.MOTIVOS`. Se va solo a
    /// los respaldos cuando el principal no tiene memoria.
    const fn causa_respaldo(self) -> &'static str {
        match self {
            Self::Normal => "motor_no_arranca",
            Self::SoloRespaldo => "motor_no_cabe",
        }
    }
}

/// Si el modelo ya está servido como pide `modo`: con `solo_respaldo`, solo vale el respaldo.
fn ya_servido(gestor: &Gestor, ident: &str, modo: Modo) -> bool {
    gestor.ya_estaba(ident) && (modo == Modo::Normal || gestor.etiqueta_empieza("respaldo"))
}

/// Los servidores de modelos ajenos, si ya se buscaron justo antes.
pub(super) enum Otros {
    PorMirar,
    Mirados(Vec<Ajeno>),
}

/// [`asegurar`] tras [`prever`]: si este ya buscó otros servidores de modelos, la primera búsqueda
/// (la de `esperar_apps_que_liberan`) es esa, y no se repite.
pub(super) fn asegurar_tras(
    gestor: &Gestor,
    ident: &str,
    como: (Otros, Modo),
    turno: &mut Turno<'_>,
) -> Asegurado {
    let asegurado = en_turno(gestor, ident, como, turno);
    // Para intentarlo se pudo parar el anterior; si sale bien, avisa quien lo deja servido.
    if let Ok(Err(motivo)) = &asegurado {
        gestor.log(&format!("{ident}: no se enciende: {motivo}"));
        gestor.avisar_cambio_de_modelo("modelo-no-cargado");
    }
    asegurado
}

fn en_turno(
    gestor: &Gestor,
    ident: &str,
    (otros, modo): (Otros, Modo),
    turno: &mut Turno<'_>,
) -> Asegurado {
    {
        let _operacion = gestor.operar();
        gestor.refrescar()?;
        if ya_servido(gestor, ident, modo) {
            turno.responde(gestor.respuestas());
            return Ok(Ok(()));
        }
    }
    // `esperar_apps_que_liberan()` mira los servidores ajenos antes del cerrojo global.
    let primera = match otros {
        Otros::PorMirar => ajenos::primera_busqueda(gestor),
        Otros::Mirados(lista) => lista,
    };
    let inicio = Instant::now();
    if let Some(motivo) = ajenos::esperar_apps_que_liberan(gestor, &primera, turno.queda)? {
        return Ok(Err(motivo));
    }
    turno.gastar(inicio);
    let _carga = match cerrojo_cargas::tomar(gestor, ident, turno)? {
        Ok(carga) => carga,
        Err(motivo) => return Ok(Err(motivo)),
    };
    if modo == Modo::Normal
        && let Some(motivo) = hacer_sitio(gestor, ident, turno)?
    {
        return Ok(Err(motivo));
    }
    let asegurado = cargar_en_turno(gestor, ident, modo, turno)?;
    if asegurado.is_ok() {
        turno.responde(gestor.respuestas());
    }
    Ok(asegurado)
}

/// `_asegurar_backend(ident, solo_respaldo, turno)`, con el cerrojo de cargas tomado.
fn cargar_en_turno(gestor: &Gestor, ident: &str, modo: Modo, turno: &mut Turno<'_>) -> Asegurado {
    let _operacion = gestor.operar();
    gestor.refrescar()?;
    if ya_servido(gestor, ident, modo) {
        return Ok(Ok(()));
    }
    let catalogo = gestor.catalogo();
    let spec = match catalogo.get(ident) {
        Some(Value::Object(spec)) if !spec.is_empty() => spec.clone(),
        Some(valor) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::NoPortado("una spec que no es un objeto"));
        }
        _ => return Ok(Err(format!("«{ident}» no está en el catálogo"))),
    };
    if json_py::verdadero(spec.get("ambiguo")) {
        return Ok(Err(format!(
            "«{ident}» tiene varias cuantizaciones sin elegir"
        )));
    }
    if let Some(motivo) =
        brida_nucleo::motores::desinstalados::motivo_de_modelo(gestor.rutas(), &spec)
    {
        return Ok(Err(motivo));
    }
    let mut plan = preparar(gestor, ident, &spec, &catalogo)?;
    // Con todo comprobado, cerrar una prueba de motor ajena es el primer efecto.
    if let Some(prueba) = cancelar::buscar(gestor.rutas()).map_err(|_| MARCA_ILEGIBLE)? {
        prueba.cancelar(|linea| gestor.log(linea));
    }
    let carga = plan.candidatos.first().map(|principal| {
        let carga = ajenos::Carga {
            ident,
            pedira: principal.pedira,
            origen: principal.origen,
            saliente: plan.saliente,
        };
        (carga, principal.techos)
    });
    let decision = carga.map_or(ajenos::Decision::Seguir, |(carga, techos)| {
        let vivos = ajenos::otros_llama_servers(gestor);
        ajenos::decidir(gestor, &carga, vivos, (prever::ram_gib(), techos))
    });
    match decision {
        ajenos::Decision::Seguir => {}
        ajenos::Decision::Extrano(motivo) => return Ok(Err(motivo)),
        // El modelo de otra instancia: se le pide que lo suelte (el último que pide manda), si sirve de algo y nadie lo
        // retiene.
        ajenos::Decision::Hermanos(hermanos) => {
            if modo == Modo::Normal
                && let Some(principal) = plan.candidatos.first_mut()
                && let Some(motivo) = principal.no_cabe_solo(ident)
            {
                principal.anotar_rechazo();
                return Ok(Err(motivo));
            }
            let retenido = |hermana| {
                let mundo = (gestor.home(), &catalogo);
                liberar::motivo_de_no_soltar(gestor.rutas(), mundo, ident, hermana)
            };
            let retenido = hermanos.iter().find_map(|(hermana, _)| retenido(hermana));
            for (hermana, ajeno) in hermanos {
                let quien = (&hermana, ajeno.pid);
                let soltado = match &retenido {
                    Some(retenido) => retenido.clone(),
                    None => ajenos::soltar_hermano(gestor, quien, ident, &mut turno.queda)?,
                };
                match soltado {
                    ajenos::Soltado::Si => {}
                    ajenos::Soltado::Ocupado(motivo) => {
                        if let Some(principal) = plan.candidatos.first_mut() {
                            principal.publicar_ocupado(&motivo);
                        }
                        return Ok(Err(motivo));
                    }
                    ajenos::Soltado::No(motivo) => return Ok(Err(motivo)),
                }
            }
        }
    }
    cargar(gestor, ident, plan, modo)
}

/// `_hacer_sitio(ident)`: si no cabe junto a los servicios encendidos, apaga los ociosos hasta que
/// quepa; el motivo si ni así. No retiene la operación del gestor mientras espera: las respuestas en
/// marcha la necesitan para terminar. Un modelo que no cabría ni con el Mac vacío no apaga nada: su
/// rechazo lo da [`cargar`].
fn hacer_sitio(
    gestor: &Gestor,
    ident: &str,
    turno: &mut Turno<'_>,
) -> Result<Option<String>, Fallo> {
    let operacion = gestor.operar();
    gestor.refrescar()?;
    let catalogo = gestor.catalogo();
    let Some(Value::Object(spec)) = catalogo.get(ident) else {
        return Ok(None);
    };
    let aparte = ["ambiguo", "proxy_externo", "modalidad", "compartido"]
        .iter()
        .any(|clave| json_py::verdadero(spec.get(*clave)));
    let cargado = gestor.backend_vivo() && gestor.modelo().as_deref() == Some(ident);
    if spec.is_empty() || aparte || cargado {
        return Ok(None);
    }
    let Plan {
        mundo,
        mut candidatos,
        saliente,
    } = preparar(gestor, ident, spec, &catalogo)?;
    let Some(principal) = candidatos.first_mut() else {
        return Ok(None);
    };
    let Some(base) = liberar::wired(&gestor.registro()) else {
        return Ok(None);
    };
    // Una marca que no se entiende se responde antes del primer efecto.
    let prueba = cancelar::buscar(gestor.rutas()).map_err(|_| MARCA_ILEGIBLE)?;
    let saliente = saliente.unwrap_or(0.0);
    let (pedira, origen) = (principal.pedira, principal.origen);
    if principal.no_cabe_solo(ident).is_some()
        || sin_sitio((gestor, &mundo), ident, principal, (base, saliente)).is_none()
    {
        return Ok(None);
    }
    drop(operacion);
    if let Some(prueba) = prueba {
        prueba.cancelar(|linea| gestor.log(linea));
    }
    let ilegible = Fallo::NoPortado("los servicios que habría que apagar");
    let Some(exclusivos) = mundo.exclusivos(ident, spec) else {
        return Err(ilegible);
    };
    let Ok(sitio) = liberar::Sitio::buscar(&mundo, (ident, spec), (pedira, origen), exclusivos)
    else {
        return Err(ilegible);
    };
    let programas = gestor.hermanas();
    let cuenta = liberar::Cuenta {
        espera: &mut |sin, libera| {
            no_convive((gestor, &mundo), ident, principal, (sin, saliente + libera))
        },
        saliente,
        queda: &mut turno.queda,
        programas: &programas,
        propias: Some(gestor.respuestas()),
    };
    match sitio.hacer(&gestor.registro(), cuenta) {
        liberar::Liberado::Listo => Ok(None),
        liberar::Liberado::NoCabe(motivo) => {
            principal.anotar_rechazo();
            Ok(Some(motivo))
        }
        liberar::Liberado::Ocupado(motivo) => {
            principal.publicar_ocupado(&motivo);
            Ok(Some(motivo))
        }
        liberar::Liberado::Fallo(motivo) => Err(Fallo::Lanza(motivo)),
    }
}

/// Lo que [`asegurar`] dejaría sin resolver, comprobado sin efectos y sin releer el catálogo: el
/// chat con stream lo mira antes de mandar su 200, para no derivar con la cabecera ya enviada.
/// Devuelve los servidores ajenos que encontró, que son la primera búsqueda de [`asegurar_tras`].
/// Con el modelo ya cargado no mira nada, ni su salud, que `asegurar` comprueba después: si
/// entonces no responde, lo que haya que derivar al recargarlo deriva con la cabecera ya enviada.
pub(super) fn prever(gestor: &Gestor, ident: &str) -> Result<Otros, Fallo> {
    {
        let _operacion = gestor.operar();
        if gestor.backend_vivo() && gestor.modelo().as_deref() == Some(ident) {
            return Ok(Otros::PorMirar);
        }
    }
    let primera = ajenos::primera_busqueda(gestor);
    let catalogo = gestor.catalogo();
    let spec = match catalogo.get(ident) {
        Some(Value::Object(spec)) if !spec.is_empty() => spec,
        Some(valor) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::NoPortado("una spec que no es un objeto"));
        }
        _ => return Ok(Otros::Mirados(primera)),
    };
    if json_py::verdadero(spec.get("ambiguo")) {
        return Ok(Otros::Mirados(primera));
    }
    preparar(gestor, ident, spec, &catalogo)?;
    // Una prueba de verdad la cierra después [`asegurar`]; aquí solo deriva lo que no se lee.
    cancelar::buscar(gestor.rutas()).map_err(|_| MARCA_ILEGIBLE)?;
    Ok(Otros::Mirados(primera))
}

/// Lo que `_asegurar_backend` necesita, ya comprobado: los candidatos en su orden y lo que ocupa el
/// modelo que se va a parar.
struct Plan<'a> {
    mundo: Mundo<'a>,
    /// `candidatos(spec)`: el principal y, si lo hay, su respaldo, cada uno seguido de su versión
    /// `anterior` si la tiene. Nunca está vacío.
    candidatos: Vec<Candidato<'a>>,
    /// Lo que se descuenta del wired por el modelo que se va a parar, si hay otro cargado.
    saliente: Option<f64>,
}

/// Lo que `_arrancar(ident, cand)` necesita de un candidato.
struct Candidato<'a> {
    /// `spec.get("motor", "llamacpp")` o `respaldo <motor>`: con qué falla o queda listo.
    etiqueta: String,
    /// `cand.get("motor", "llamacpp")`: con qué arranca, en el registro y en el del backend.
    motor: String,
    /// La orden, o por qué no la tiene («no existe el binario …»).
    lanzamiento: Result<Lanzamiento<'a>, SinOrden>,
    ruta_salud: &'static str,
    /// Los alias que puede anunciar el backend; `None` con `mlx`, que no se comprueba.
    alias: Option<Vec<String>>,
    /// `cand.get("medir", True)`.
    medir: bool,
    /// `memoria_estimada_gib(ident, cand)`.
    pedira: f64,
    /// Los techos de memoria de su ficha.
    techos: Option<Techos>,
    /// Con mlx-serve, `cand.get("pesos_gib") or 8.5`.
    pesos_mlx: Option<f64>,
    origen: &'static str,
    /// Lo que mide `capacidad` al cargar: `cand["contexto"]` y `spec["motor_elegido"] or
    /// cand["motor"]`.
    para_huella: (Option<Value>, Option<Value>),
    /// `cand.get("binario")` si es un texto: la versión `actual` que se veta si su `anterior` arranca.
    binario: Option<String>,
    /// `cand.get("motor")`, para comparar con el candidato previo antes de vetar.
    motor_spec: Option<Value>,
}

/// Todo lo que se comprueba antes de tocar nada; `Err` si esta versión no lo reproduce. Se preparan
/// todos los candidatos, aunque el original solo llegue al respaldo si el principal falla al
/// arrancar.
fn preparar<'a>(
    gestor: &'a Gestor,
    ident: &str,
    spec: &Map<String, Value>,
    catalogo: &'a Map<String, Value>,
) -> Result<Plan<'a>, Fallo> {
    if sin_portar_al_arrancar(&Value::Object(spec.clone())) {
        return Err(Fallo::NoPortado(
            "un servidor de LM Studio, un respaldo que no es un objeto o un servidor externo",
        ));
    }
    let mundo = Mundo {
        rutas: gestor.rutas(),
        home: gestor.home(),
        catalogo,
        instancia: gestor.instancia(),
    };
    let etiqueta = spec
        .get("motor")
        .and_then(Value::as_str)
        .unwrap_or("llamacpp");
    let mut candidatos = Vec::new();
    con_anterior(
        &mut candidatos,
        (gestor, &mundo),
        (ident, spec),
        (etiqueta.to_owned(), spec),
    )?;
    match spec.get("respaldo").filter(|r| json_py::verdadero(Some(r))) {
        None => {}
        Some(Value::Object(respaldo)) => {
            let motor = respaldo
                .get("motor")
                .and_then(Value::as_str)
                .unwrap_or("llamacpp");
            let etiqueta = format!("respaldo {motor}");
            con_anterior(
                &mut candidatos,
                (gestor, &mundo),
                (ident, spec),
                (etiqueta, respaldo),
            )?;
        }
        Some(_) => return Err(Fallo::NoPortado("un respaldo que no es un objeto")),
    }
    Ok(Plan {
        candidatos,
        saliente: saliente(gestor, ident, &mundo)?,
        mundo,
    })
}

/// `con_anterior` de `candidatos`: el candidato y, si su binario está en `/actual/` y hay otra
/// versión en `/anterior/`, la misma spec con ese binario.
fn con_anterior<'a>(
    candidatos: &mut Vec<Candidato<'a>>,
    (gestor, mundo): (&'a Gestor, &Mundo<'a>),
    modelo: (&str, &Map<String, Value>),
    (etiqueta, cand): (String, &Map<String, Value>),
) -> Result<(), Fallo> {
    candidatos.push(candidato(gestor, modelo, (etiqueta.clone(), cand), mundo)?);
    // `s.get("binario") or ""`: un binario que no es un texto ya ha derivado al preparar la orden.
    let binario = cand
        .get("binario")
        .and_then(Value::as_str)
        .unwrap_or_default();
    if let Some(alt) = version::anterior(gestor, binario) {
        version::comprobar_vetos(gestor.home(), binario)?;
        let mut otra = cand.clone();
        otra.insert("binario".into(), Value::String(alt));
        let etiqueta = format!("{etiqueta} (versión anterior)");
        candidatos.push(candidato(gestor, modelo, (etiqueta, &otra), mundo)?);
    }
    Ok(())
}

/// Si [`preparar`] sabe arrancar esta entrada del catálogo: ella y su respaldo, con un motor cuya orden
/// se prepara sin efectos. Una modalidad o un servidor dedicado no se arrancan aquí.
/// Con el gestor en marcha ya no hay original al que ceder, así que se mira antes de levantarlo.
pub(super) fn sabe_cargar(entrada: &Value) -> bool {
    let Value::Object(spec) = entrada else {
        return true;
    };
    if es_modalidad(entrada) || sin_portar_al_arrancar(entrada) {
        return true;
    }
    let respaldo = spec
        .get("respaldo")
        .and_then(Value::as_object)
        .filter(|r| !r.is_empty());
    std::iter::once(spec).chain(respaldo).all(|cand| {
        !cand.get("motor").is_some_and(Value::is_null)
            && Motor::de(cand).is_some_and(Motor::prepara_sin_efectos)
    })
}

/// Un candidato `(etiqueta, cand)` de `ident`, cuya spec del catálogo es `spec`.
fn candidato<'a>(
    gestor: &'a Gestor,
    (ident, spec): (&str, &Map<String, Value>),
    (etiqueta, cand): (String, &Map<String, Value>),
    mundo: &Mundo<'a>,
) -> Result<Candidato<'a>, Fallo> {
    let deriva = |motivo| move |_| Fallo::NoPortado(motivo);
    // `_anotar_huella(ident, pid, cand["contexto"], spec["motor_elegido"] or cand["motor"])`.
    let motor_medido = huella::motor_de(spec.get("motor_elegido"), cand.get("motor"));
    huella::comprobar(gestor.rutas(), (cand.get("contexto"), motor_medido))?;
    // `"motor": null` arranca, pero el original lanza después, al mirar la etiqueta («None»).
    if cand.get("motor").is_some_and(Value::is_null) {
        return Err(Fallo::NoPortado("un motor nulo"));
    }
    // MTPLX ya no escribe al preparar (sus cachés se crean al arrancar), así que entra en
    // `prepara_sin_efectos` junto al resto de motores.
    let motor = Motor::de(cand)
        .filter(|motor| motor.prepara_sin_efectos())
        .ok_or(Fallo::NoPortado("el motor de la spec"))?;
    // `Motor::de` solo admite un texto o la clave ausente.
    let texto_motor = cand.get("motor").and_then(Value::as_str);
    let motor_registro = texto_motor.unwrap_or("llamacpp").to_owned();
    let alias = if texto_motor == Some("mlx") {
        None
    } else {
        Some(alias_esperados(ident, cand).ok_or(Fallo::NoPortado("los alias de la spec"))?)
    };
    let (pedira, origen) = estimacion(mundo, ident, cand).map_err(deriva("la estimación"))?;
    let pesos_mlx = if texto_motor == Some("mlx-serve") {
        match cand
            .get("pesos_gib")
            .filter(|p| json_py::verdadero(Some(p)))
        {
            None => Some(8.5),
            Some(Value::Number(n)) => n.as_f64(),
            Some(_) => return Err(Fallo::NoPortado("unos pesos que no son un número")),
        }
    } else {
        None
    };
    let medir = cand
        .get("medir")
        .is_none_or(|m| json_py::verdadero(Some(m)));
    if medir && origen != "medido" {
        medidas_legibles(gestor.home())?;
    }
    let lanzamiento = match Lanzamiento::preparar_o_motivo(
        (mundo, gestor.ajustes()),
        ident,
        cand,
        (motor, gestor.puerto_backend()),
    ) {
        Ok(lanzamiento) => Ok(lanzamiento),
        Err(NoPreparado::NoArranca(sin)) => Err(*sin),
        Err(NoPreparado::Deriva) => return Err(Fallo::NoPortado("la orden del backend")),
    };
    Ok(Candidato {
        etiqueta,
        motor: motor_registro,
        lanzamiento,
        ruta_salud: brida_nucleo::motores::ruta_salud(texto_motor),
        alias,
        medir,
        pedira,
        techos: Techos::de(cand),
        pesos_mlx,
        origen,
        para_huella: (cand.get("contexto").cloned(), motor_medido.cloned()),
        binario: cand
            .get("binario")
            .and_then(Value::as_str)
            .map(str::to_owned),
        motor_spec: cand.get("motor").cloned(),
    })
}

/// `set(spec.get("aliases") or [ident])`, si son textos.
fn alias_esperados(ident: &str, spec: &Map<String, Value>) -> Option<Vec<String>> {
    match spec.get("aliases").filter(|a| json_py::verdadero(Some(a))) {
        None => Some(vec![ident.to_owned()]),
        Some(Value::Array(lista)) => lista
            .iter()
            .map(|v| v.as_str().map(str::to_owned))
            .collect(),
        Some(_) => None,
    }
}

/// Lo que ocupa el modelo cargado si se va a cambiar por otro: lo que midió al cargar o, sin
/// medida, su estimación. `None` si no hay otro.
fn saliente(gestor: &Gestor, ident: &str, mundo: &Mundo<'_>) -> Result<Option<f64>, Fallo> {
    let vivo = gestor.backend_vivo();
    let Some(modelo) = gestor
        .modelo()
        .filter(|m| vivo && !m.is_empty() && m != ident)
    else {
        return Ok(None);
    };
    if let Some(consumo) = gestor.consumo() {
        return Ok(Some(consumo));
    }
    let vacia = Map::new();
    let spec = match mundo.catalogo.get(&modelo) {
        Some(Value::Object(spec)) => spec,
        Some(valor) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::NoPortado("una spec que no es un objeto"));
        }
        _ => &vacia,
    };
    estimacion(mundo, &modelo, spec)
        .map(|(gib, _)| Some(gib))
        .map_err(|_| Fallo::NoPortado("la estimación del modelo cargado"))
}

/// `_sin_sitio(ident, spec, base)`: el motivo si el candidato no cabe con lo que seguirá cargado cuando
/// se pare el modelo de ahora, que ocupa `saliente` de los `base` GiB de wired. Se mira antes de
/// pararlo, para no dejar al harness sin ninguno.
fn sin_sitio(
    quien: (&Gestor, &Mundo<'_>),
    ident: &str,
    candidato: &mut Candidato<'_>,
    (base, saliente): (f64, f64),
) -> Option<String> {
    let previa = (base - saliente).max(0.0);
    let (pedira, origen) = (candidato.pedira, candidato.origen);
    prever::motivo_no_cabe(ident, (previa, "ahora"), pedira, origen, candidato.techos)
        .or_else(|| no_convive(quien, ident, candidato, (&[], saliente)))
}

/// El motivo si el candidato no puede cargarse con los demás modelos que hay encendidos, sin el de
/// ahora ni los de `sin`, que ocupan `libera` GiB.
fn no_convive(
    (gestor, mundo): (&Gestor, &Mundo<'_>),
    ident: &str,
    candidato: &mut Candidato<'_>,
    (sin, libera): (&[&str], f64),
) -> Option<String> {
    ajenos::estorba_un_servicio((gestor, mundo), ident, (prever::ram_gib(), sin)).or_else(|| {
        let saliente = gestor.modelo().unwrap_or_default();
        let lanzamiento = candidato.lanzamiento.as_mut().ok()?;
        lanzamiento.guardar_hardware();
        let salientes: Vec<&str> = sin.iter().copied().chain([saliente.as_str()]).collect();
        lanzamiento.asiento().espera_sin((&salientes, libera))
    })
}

/// Con el plan listo: la guardia, el cambio de modelo y los candidatos, uno tras otro mientras
/// fallen al arrancar. Si uno no cabe, no se prueba el siguiente.
fn cargar(gestor: &Gestor, ident: &str, plan: Plan<'_>, modo: Modo) -> Asegurado {
    let Some(base) = liberar::wired(&gestor.registro()) else {
        return Ok(Err(liberar::SIN_MEDIDA.into()));
    };
    let mut candidatos = plan.candidatos;
    if modo == Modo::SoloRespaldo {
        // Al pasar a respaldo no hay guardia previa: se sustituye el MISMO modelo y la
        // comprobación se repite, por candidato, tras pararlo.
        candidatos.retain(|c| c.etiqueta.starts_with("respaldo"));
        if candidatos.is_empty() {
            return Ok(Err(format!("«{ident}» no tiene respaldo")));
        }
    } else {
        let memoria = (base, plan.saliente.unwrap_or(0.0));
        if let Some(principal) = candidatos.first_mut()
            && let Some(motivo) = sin_sitio((gestor, &plan.mundo), ident, principal, memoria)
        {
            principal.anotar_rechazo();
            return Ok(Err(motivo));
        }
    }
    if let Err(motivo) = parar_el_anterior(gestor, ident, base) {
        return Ok(Err(motivo));
    }
    let mut fallos = Vec::new();
    let modo = directo_al_respaldo(gestor, ident, modo, (&mut candidatos, &mut fallos));
    // El binario y el motor del candidato anterior, por si este es su versión `anterior`.
    let mut previo: Option<(Option<String>, Option<Value>)> = None;
    for (i, mut candidato) in candidatos.into_iter().enumerate() {
        let este = (candidato.binario.clone(), candidato.motor_spec.clone());
        let previo_de_este = previo.replace(este.clone());
        let Some(base) = liberar::wired(&gestor.registro()) else {
            return Ok(Err(liberar::SIN_MEDIDA.into()));
        };
        let etiqueta = candidato.etiqueta.clone();
        let momento = if i == 0 {
            "ahora"
        } else {
            "tras el intento anterior"
        };
        let (pedira, origen) = (candidato.pedira, candidato.origen);
        let techos = candidato.techos;
        if let Some(motivo) = prever::motivo_no_cabe(ident, (base, momento), pedira, origen, techos)
        {
            candidato.anotar_rechazo();
            fallos.push(format!("{etiqueta}: {motivo}"));
            break;
        }
        let (medir, (contexto, motor)) = (candidato.medir, candidato.para_huella.clone());
        let mut intento = None;
        if let Err(motivo) = arrancar(gestor, ident, candidato, &mut intento)? {
            if let Some((corte, configuracion)) = intento {
                let corte =
                    corte.unwrap_or_else(|| registro_uso::tipo_de_fallo(gestor.registro_backend()));
                anotar_corte(gestor, ident, corte, Some(&configuracion));
            }
            fallos.push(format!("{etiqueta}: {motivo}"));
            gestor.log(&format!("{ident}: falló con {etiqueta} ({motivo})"));
            gestor.parar_backend();
            esperar_wired(gestor, base, 20);
            continue;
        }
        let ahora = liberar::wired(&gestor.registro());
        gestor.listo(
            ident,
            (&etiqueta, modo.causa_respaldo()),
            ahora.map(|a| (a - base).max(0.0)),
        );
        gestor.log(&match ahora {
            Some(a) => format!(
                "{ident} listo con {etiqueta} (wired {})",
                cantidades::memoria(a, "es")
            ),
            None => format!("{ident} listo con {etiqueta} (wired: sin medida)"),
        });
        if etiqueta.contains("(versión anterior)")
            && i > 0
            && let Some((Some(binario), motor)) = previo_de_este
            && motor == este.1
        {
            version::vetar(gestor, &binario);
        }
        let medible =
            medir && origen != "medido" && !convivencia::pide_de_mas(gestor.rutas(), ident);
        if let Some(a) = ahora.filter(|a| medible && *a > base) {
            anotar_medida(gestor, ident, a - base);
        }
        let medida = (contexto.as_ref(), motor.as_ref());
        huella::anotar(
            gestor,
            (ident, huella::Origen::Pid(gestor.pid())),
            medida,
            huella::Momento::Carga,
        );
        return Ok(Ok(()));
    }
    Ok(Err(fallos.join(" · ")))
}

/// Para el modelo que hubiera y espera a que suelte su memoria. `Err(motivo)` si no la suelta a tiempo.
fn parar_el_anterior(gestor: &Gestor, ident: &str, base: f64) -> Result<(), String> {
    if !gestor.backend_vivo() {
        return Ok(());
    }
    let anterior = gestor.modelo().unwrap_or_default();
    gestor.log(&format!(
        "cambio de modelo: {anterior} → {ident} (wired antes {base:.1})"
    ));
    gestor.parar_backend();
    if esperar_wired(gestor, base, 45) {
        return Ok(());
    }
    Err(
        "el modelo anterior no liberó su memoria a tiempo. Vuelve a intentarlo en un momento"
            .into(),
    )
}

/// mlx-serve solo se intenta si, con SU cuenta de memoria, cabe un turno normal después de cargar
/// los pesos; si no, se pasa directamente al respaldo y queda anotado entre los fallos. Devuelve el modo con
/// el que se sigue.
fn directo_al_respaldo(
    gestor: &Gestor,
    ident: &str,
    modo: Modo,
    (candidatos, fallos): (&mut Vec<Candidato<'_>>, &mut Vec<String>),
) -> Modo {
    let Some(pesos) = candidatos.first().and_then(|c| c.pesos_mlx) else {
        return modo;
    };
    if candidatos.len() < 2
        || !candidatos
            .iter()
            .any(|c| c.etiqueta.starts_with("respaldo"))
    {
        return modo;
    }
    let libre = liberar::disponible_mlx_gib();
    let necesita = pesos + liberar::reserva_macos_gib() + MARGEN_TURNO_MLX_GIB;
    let Some(libre) = libre.filter(|l| *l < necesita) else {
        return modo;
    };
    gestor.log(&format!(
        "{ident}: mlx-serve vería {} disponibles y necesita ~{} \
         (pesos + reserva de macOS + un turno); uso el respaldo directamente",
        cantidades::memoria(libre, "es"),
        cantidades::cifra(necesita, "es")
    ));
    fallos.push(format!(
        "mlx-serve: memoria disponible {} < {}",
        cantidades::cifra(libre, "es"),
        cantidades::memoria(necesita, "es")
    ));
    candidatos.retain(|c| c.etiqueta.starts_with("respaldo"));
    Modo::SoloRespaldo
}

impl Candidato<'_> {
    /// El motivo si no cabría ni con el Mac vacío.
    fn no_cabe_solo(&self, ident: &str) -> Option<String> {
        prever::motivo_no_cabe(ident, (0.0, "ahora"), self.pedira, self.origen, self.techos)
    }

    /// No cabe: se apunta con la configuración que se iba a cargar, que el original calcula con el
    /// perfil del hardware al día.
    fn anotar_rechazo(&mut self) {
        if let Ok(lanzamiento) = &mut self.lanzamiento {
            lanzamiento.guardar_hardware();
            lanzamiento.asiento().anotar_corte(Corte::CargaRechazada);
        }
    }

    /// Otro modelo no le deja sitio a tiempo: quien ya esperaba este no repite el plazo.
    fn publicar_ocupado(&mut self, motivo: &str) {
        if let Ok(lanzamiento) = &mut self.lanzamiento {
            lanzamiento
                .asiento()
                .publicar_espera(motivo, convivencia::Falta::OtroResponde);
        }
    }
}

/// `anotar_corte(ident, tipo, configuracion)`: apunta en el registro de uso que `ident` no pudo
/// servirse. Nunca impide responder.
pub(super) fn anotar_corte(
    gestor: &Gestor,
    ident: &str,
    corte: Corte,
    configuracion: Option<&Map<String, Value>>,
) {
    if let Err(error) = registro_uso::anotar_corte(gestor.rutas(), ident, corte, configuracion) {
        gestor.log(&format!("no se pudo apuntar el corte de {ident} ({error})"));
    }
}

/// `_arrancar(ident, cand)`: arranca el candidato y comprueba que responde, que anuncia su alias y
/// que genera. `Ok(Err(motivo))` si no; `intento` dice entonces con qué configuración se lanzó, y el
/// corte si no fue cosa del motor. Sin lanzarlo se queda vacío.
fn arrancar(
    gestor: &Gestor,
    ident: &str,
    candidato: Candidato<'_>,
    intento: &mut Option<(Option<Corte>, Map<String, Value>)>,
) -> Asegurado {
    let mut lanzamiento = match candidato.lanzamiento {
        Ok(lanzamiento) => lanzamiento,
        Err(sin) => {
            sin.guardar_hardware();
            if let Some(aplicados) = sin.ajustes() {
                ajustes::anotar(gestor, ident, aplicados);
            }
            let _ = convivencia::soltar(gestor.rutas(), ident, std::process::id());
            return Ok(Err(sin.motivo));
        }
    };
    if let Some(aplicados) = lanzamiento.ajustes() {
        ajustes::anotar(gestor, ident, aplicados);
    }
    if let Some(motivo) = lanzamiento.reservar_sin_derivar() {
        gestor.log(&motivo);
    }
    lanzamiento.avisar();
    let configuracion = lanzamiento.asiento().configuracion();
    if let Some(motivo) = lanzamiento.asiento().espera() {
        lanzamiento
            .asiento()
            .publicar_espera(&motivo, convivencia::Falta::Sitio);
        *intento = Some((Some(Corte::CargaRechazada), configuracion));
        return Ok(Err(motivo));
    }
    gestor.fijar_ruta_salud(candidato.ruta_salud);
    let orden = lanzamiento.orden();
    let primeros = orden.iter().take(3).map(String::as_str).collect::<Vec<_>>();
    gestor.log(&format!(
        "arrancando {ident} con {}: {} …",
        candidato.motor,
        primeros.join(" ")
    ));
    let registro = gestor.registro_backend();
    let hijo = match lanzar(registro, (ident, &candidato.motor), lanzamiento) {
        Ok(hijo) => hijo,
        Err(motivo) => {
            let _ = convivencia::soltar(gestor.rutas(), ident, std::process::id());
            return Ok(Err(format!("no se pudo arrancar el motor: {motivo}")));
        }
    };
    if let Err(error) = convivencia::traspasar(gestor.rutas(), ident, hijo.id()) {
        gestor.log(&format!("no se pudo apuntar la carga de {ident}: {error}"));
    }
    *intento = Some((None, configuracion));
    gestor.arrancado(hijo);
    let mut responde = false;
    for _ in 0..MAX_ESPERA_CARGA * 2 {
        if !gestor.backend_vivo() {
            let registro = registro.display();
            gestor.log(&format!(
                "{ident}: el backend murió al arrancar; mira {registro}"
            ));
            return Ok(Err(texto_de(gestor, "modelo_se_cierra", ident)));
        }
        if gestor.salud_backend() {
            responde = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    if !responde {
        gestor.parar_backend();
        return Ok(Err(format!(
            "«{ident}» no respondió en {MAX_ESPERA_CARGA}s"
        )));
    }
    if let Some(esperados) = &candidato.alias {
        match alias_backend(gestor.puerto_backend()) {
            Value::String(real) if !real.is_empty() && !esperados.contains(&real) => {
                gestor.parar_backend();
                return Ok(Err(format!(
                    "se esperaba «{ident}» en el motor y responde «{real}»"
                )));
            }
            Value::String(_) => {}
            otro if json_py::verdadero(Some(&otro)) => {
                return Err(Fallo::NoPortado("un alias que no es un texto"));
            }
            _ => {}
        }
    }
    if !modelo_responde(gestor, ident) {
        gestor.parar_backend();
        let registro = registro.display();
        gestor.log(&format!(
            "{ident}: arrancó pero no responde a una generación de prueba; mira {registro}"
        ));
        return Ok(Err(texto_de(gestor, "modelo_no_genera", ident)));
    }
    Ok(Ok(()))
}

/// `idioma.texto(clave, modelo=ident)`.
pub(super) fn texto_de(gestor: &Gestor, clave: &str, ident: &str) -> String {
    let codigo = idioma::resolver(gestor.rutas().entorno());
    idioma::texto(clave, codigo, &[("modelo", ident)])
}

/// Abre el registro del backend para añadir, escribe la cabecera del arranque y lanza el motor
/// (`popen_backend`). El error, con el texto de `OSError`.
fn lanzar(
    registro: &Path,
    (ident, motor): (&str, &str),
    lanzamiento: Lanzamiento<'_>,
) -> Result<Child, String> {
    let mut archivo: File = OpenOptions::new()
        .append(true)
        .create(true)
        .open(registro)
        .map_err(|e| error_py(&e, &registro.to_string_lossy()))?;
    let hora = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    archivo
        .write_all(format!("\n=== {hora} · {ident} · {motor} ===\n").as_bytes())
        .map_err(|e| error_py(&e, &registro.to_string_lossy()))?;
    let programa = lanzamiento.orden()[0].clone();
    lanzamiento
        .lanzar(&archivo)
        .map_err(|e| error_py(&e, &programa))
}

/// `str(OSError)`: `[Errno N] texto: 'ruta'`.
pub(super) fn error_py(error: &std::io::Error, ruta: &str) -> String {
    let Some(numero) = error.raw_os_error() else {
        return error.to_string();
    };
    let completo = error.to_string();
    let texto = completo
        .strip_suffix(&format!(" (os error {numero})"))
        .unwrap_or(&completo);
    format!("[Errno {numero}] {texto}: '{ruta}'")
}

/// `alias_backend()`: el primer `id` de `data` o el primer `name` de `models` de `/v1/models`;
/// `null` si no responde o no tiene esa forma.
fn alias_backend(puerto: u16) -> Value {
    let Some(Value::Object(datos)) =
        http_local::json(puerto, &Peticion::get("/v1/models", Duration::from_secs(3)))
    else {
        return Value::Null;
    };
    let primero = |lista: &str, clave: &str| match datos.get(lista) {
        Some(Value::Array(elementos)) if !elementos.is_empty() => Some(match &elementos[0] {
            Value::Object(elemento) => elemento.get(clave).cloned().unwrap_or(Value::Null),
            _ => Value::Null,
        }),
        _ => None,
    };
    primero("data", "id")
        .or_else(|| primero("models", "name"))
        .unwrap_or(Value::Null)
}

/// `modelo_responde(ident)`: una generación de un token que responde exactamente 200. Se le pide hasta tres veces, de 60 s
/// cada una: que tarde no dice que no pueda.
fn modelo_responde(gestor: &Gestor, ident: &str) -> bool {
    let mlx = gestor
        .catalogo()
        .get(ident)
        .and_then(|spec| spec.get("motor"))
        .and_then(Value::as_str)
        == Some("mlx");
    let modelo = if mlx { "default_model" } else { ident };
    let cuerpo = json!({
        "model": modelo,
        "messages": [{"role": "user", "content": "."}],
        "max_tokens": 1,
        "temperature": 0,
    });
    let cuerpo = json_py::a_ascii(&json_py::volcar(&cuerpo));
    let peticion = Peticion {
        metodo: "POST",
        ruta: "/v1/chat/completions",
        plazo: Duration::from_secs(60),
        cabeceras: &[("Content-Type", "application/json")],
        cuerpo: cuerpo.as_bytes(),
    };
    let puerto = gestor.puerto_backend();
    for _ in 0..3 {
        match http_local::contestar(puerto, &peticion) {
            Ok((codigo, _)) => return codigo == 200,
            Err(SinRespuesta::Tarda) if gestor.backend_vivo() => {}
            Err(_) => return false,
        }
    }
    false
}

/// `esperar_a_que_baje_el_wired(base, limite)`: hasta `limite` segundos a que el wired deje de
/// bajar (seis medidas seguidas sin bajar más de 0,05 GiB).
pub(super) fn esperar_wired(gestor: &Gestor, base: f64, limite: u32) -> bool {
    let mut anterior: Option<f64> = None;
    let mut estables = 0;
    for _ in 0..limite * 2 {
        let ahora = liberar::wired(&gestor.registro());
        match (ahora, anterior) {
            (Some(a), Some(p)) if a >= p - 0.05 => {
                estables += 1;
                if estables >= 6 {
                    gestor.log(&format!(
                        "el wired se asentó en {} (venía de {})",
                        cantidades::memoria(a, "es"),
                        cantidades::cifra(base, "es")
                    ));
                    return true;
                }
            }
            _ => estables = 0,
        }
        anterior = ahora;
        std::thread::sleep(Duration::from_millis(500));
    }
    false
}

/// `MEDIDAS`.
fn ruta_medidas(home: &Path) -> std::path::PathBuf {
    home.join(".minimax/wired-medido.json")
}

/// Que [`anotar_medida`] lea las medidas como `json.load`: lo que solo Python lee no se reescribe.
fn medidas_legibles(home: &Path) -> Result<(), Fallo> {
    let Ok(bytes) = std::fs::read(ruta_medidas(home)) else {
        return Ok(());
    };
    match serde_json::from_slice::<Value>(&bytes) {
        Ok(valor) if json_py::fiel(&valor) => Ok(()),
        Err(_) if !String::from_utf8_lossy(&bytes).contains(['N', 'I', '\\']) => Ok(()),
        _ => Err(Fallo::NoPortado("unas medidas que solo Python lee")),
    }
}

/// `anotar_medida(ident, gib)`: lo que ocupó de verdad el modelo, redondeado a dos decimales, en
/// `wired-medido.json` (claves ordenadas, sangría de 2 y solo para el usuario).
fn anotar_medida(gestor: &Gestor, ident: &str, gib: f64) {
    let ruta = ruta_medidas(gestor.home());
    let leidas = std::fs::read(&ruta)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok());
    let mut medidas = match leidas {
        None => Map::new(),
        Some(Value::Object(medidas)) => medidas,
        Some(otro) => {
            let error = match otro {
                Value::Array(_) => "list indices must be integers or slices, not str".to_owned(),
                otro => format!(
                    "'{}' object does not support item assignment",
                    importar::tipo_py(&otro)
                ),
            };
            gestor.log(&format!("no pude anotar la medida de {ident}: {error}"));
            return;
        }
    };
    medidas.insert(ident.to_owned(), json!(json_py::redondear(gib, 2)));
    let texto = json_py::a_ascii(&json_py::volcar_con_sangria(
        &json_py::ordenar_claves(&Value::Object(medidas)),
        2,
    ));
    let escribir = || -> Result<(), String> {
        if let Some(carpeta) = ruta.parent() {
            std::fs::create_dir_all(carpeta)
                .map_err(|e| error_py(&e, &carpeta.to_string_lossy()))?;
        }
        std::fs::write(&ruta, texto).map_err(|e| error_py(&e, &ruta.to_string_lossy()))?;
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o600))
            .map_err(|e| error_py(&e, &ruta.to_string_lossy()))
    };
    if let Err(error) = escribir() {
        gestor.log(&format!("no pude anotar la medida de {ident}: {error}"));
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::sabe_cargar;

    #[test]
    fn solo_atiende_un_catalogo_con_motores_que_sabe_arrancar() {
        assert!(sabe_cargar(&json!({"motor": "llamacpp", "contexto": 4096})));
        assert!(sabe_cargar(&json!({"binario": "llama-server"})));
        for motor in ["splash", "omlx", "megakernel", "motor-nuevo"] {
            assert!(!sabe_cargar(&json!({"motor": motor})), "{motor}");
        }
        assert!(!sabe_cargar(
            &json!({"motor": "mtplx", "respaldo": {"motor": "splash"}})
        ));
        assert!(!sabe_cargar(&json!({"motor": null})));
    }

    #[test]
    fn lo_que_no_se_arranca_aqui_no_obliga_a_ceder() {
        assert!(sabe_cargar(
            &json!({"motor": "mlx-audio", "modalidad": "voz"})
        ));
        assert!(sabe_cargar(
            &json!({"motor": "externo", "url": "http://127.0.0.1:1"})
        ));
    }
}
