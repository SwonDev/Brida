//! Los ajustes de la instancia en el gestor: `_AJUSTES_INSTANCIA`, que el original lee una vez al
//! importarse, y lo que `comando_backend` hace con ellos al arrancar un modelo: el contexto y las
//! ranuras que caben (`contexto_y_slots_que_caben`), el registro, el archivo
//! `efectivo-<instancia>.json` y lo que enseña `/health`.
//!
//! La spec se ajusta al preparar la orden, sin efectos; lo que el original escribe o anota se
//! guarda en [`Aplicados`] y se hace al arrancar, en su sitio ([`anotar`]).

use std::io::Write as _;
use std::path::Path;

use brida_nucleo::{RutasBrida, json_py, memoria};
use serde_json::{Map, Value, json};

use super::asegurar::error_py;
use super::gestor::Gestor;
use super::liberar::Registro;
use super::prever;
use super::probar::aviso;

type Spec = Map<String, Value>;

/// `ajustes_motores.CAMPOS`.
const CAMPOS: [&str; 7] = [
    "contexto",
    "paralelismo",
    "puerto",
    "ttl_s",
    "razonamiento_profundo",
    "ssd_offload",
    "mtplx_s_mode",
];

/// `_CAMPOS_BOOLEANOS`: los que solo valen si son booleanos.
const BOOLEANOS: [&str; 2] = ["razonamiento_profundo", "ssd_offload"];

/// `_MODOS_MTPLX`: los modos que acepta `mtplx_s_mode`.
pub(crate) const MODOS_MTPLX: [&str; 3] = ["off", "standard", "extreme"];

/// Si `texto` es uno de los modos válidos de `mtplx_s_mode`.
pub(crate) fn es_modo_mtplx(texto: &str) -> bool {
    MODOS_MTPLX.contains(&texto)
}

/// `ANDAMIAJE_FIJO_GIB` y `ANDAMIAJE_PESOS` de `memoria.estimado`.
const ANDAMIAJE: (f64, f64) = (1.5, 0.05);

/// Un GiB en KiB: `1048576`.
const KIB_POR_GIB: f64 = 1_048_576.0;

/// Lo que caben los modelos de este Mac entre todos (`memoria.presupuesto_gib`). Aquí se calcula con él lo que cabe un modelo
/// él solo (`contexto_y_slots_que_caben`); lo que ocupan los que conviven se reparte después, en [`asiento`](super::asiento).
#[derive(Clone, Copy)]
pub(super) struct Presupuesto {
    /// `ram_gib` del perfil del hardware; 0 si no la trae.
    ram_gib: f64,
    gib: f64,
}

impl Presupuesto {
    /// El de este Mac, con el perfil de rendimiento activo. `None` deriva.
    pub(super) fn del_hardware(rutas: &RutasBrida, perfil: &Map<String, Value>) -> Option<Self> {
        Some(Self {
            ram_gib: perfil.get("ram_gib").and_then(Value::as_f64).unwrap_or(0.0),
            gib: memoria::presupuesto_gib(rutas, perfil).ok()?,
        })
    }

    pub(super) const fn gib(self) -> f64 {
        self.gib
    }

    /// Si hay con qué calcular: sin RAM, el original no calcula nada.
    fn hay_memoria(self) -> bool {
        self.ram_gib > 0.0
    }

    /// Lo que queda para la caché KV, en KiB, con `base_gib` ya ocupados por el modelo.
    fn libre_kib(self, base_gib: f64) -> f64 {
        (self.gib - base_gib).max(0.0) * KIB_POR_GIB
    }
}

/// `ajustes_efectivos(INSTANCIA)` con el archivo ya validado por
/// [`importar::ajustes_validos`](super::importar::ajustes_validos): los campos conocidos con el
/// tipo que les toca (booleanos o enteros que no son booleanos). `None` deriva: un número que
/// `serde_json` no lee como Python.
pub(super) fn efectivos(rutas: &RutasBrida, instancia: &str) -> Option<Map<String, Value>> {
    let Some(datos) =
        brida_nucleo::util::leer_json(Path::new(&rutas.estado("ajustes-motores.json")))
    else {
        return Some(Map::new());
    };
    let guardados = datos
        .get("instancias")
        .filter(|i| i.is_object())
        .and_then(|i| i.get(instancia))
        .and_then(|e| e.get("ajustes"));
    let Some(Value::Object(guardados)) = guardados else {
        return Some(Map::new());
    };
    if !json_py::fiel(&Value::Object(guardados.clone())) {
        return None;
    }
    let mut resultado = Map::new();
    for campo in CAMPOS {
        let valor = guardados.get(campo);
        let vale = if BOOLEANOS.contains(&campo) {
            valor.is_some_and(Value::is_boolean)
        } else if campo == "mtplx_s_mode" {
            valor.is_some_and(|v| v.as_str().is_some_and(es_modo_mtplx))
        } else {
            valor.is_some_and(|v| v.is_i64() || v.is_u64())
        };
        if let (true, Some(valor)) = (vale, valor) {
            resultado.insert(campo.into(), valor.clone());
        }
    }
    Some(resultado)
}

/// Lo que `comando_backend` deja hecho al aplicar los ajustes, para hacerlo al arrancar.
pub(super) struct Aplicados {
    /// `spec["contexto"]`: lo que devuelve `contexto_y_slots_que_caben`.
    contexto: i64,
    /// `spec["parallel_slots"]`.
    paralelismo: i64,
    /// `contexto_aviso`, que se anota como «contexto limitado».
    aviso: Option<String>,
    /// Lo que se escribe en stderr si el contexto automático no se calculó.
    no_calculado: Option<String>,
}

/// El resultado de `contexto_y_slots_que_caben`.
struct Caben {
    contexto: i64,
    slots: i64,
    por_peticion: bool,
    aviso: Option<String>,
    no_calculado: Option<String>,
}

/// Los ajustes sobre la spec ya con su perfil, con lo que deja el `presupuesto`. Sin ajustes, la
/// spec tal cual y nada que anotar. `None` deriva: un contexto o unos ajustes que el original lee
/// de otra forma, o una cuenta que no cabe en un `i64`.
pub(super) fn aplicar(
    spec: &Spec,
    ajustes: &Map<String, Value>,
    presupuesto: Presupuesto,
) -> Option<(Spec, Option<Aplicados>)> {
    if ajustes.is_empty() {
        return Some((spec.clone(), None));
    }
    let guardado = |clave: &str, defecto: i64| match ajustes.get(clave) {
        Some(v) if json_py::verdadero(Some(v)) => v.as_i64(),
        _ => Some(defecto),
    };
    let caben = que_caben(
        spec,
        (guardado("contexto", 0)?, guardado("paralelismo", 1)?),
        presupuesto,
    )?;
    let mut resultado = spec.clone();
    resultado.insert("contexto".into(), caben.contexto.into());
    resultado.insert("parallel_slots".into(), caben.slots.into());
    if caben.por_peticion {
        resultado.insert("contexto_por_peticion".into(), true.into());
    }
    if let Some(aviso) = &caben.aviso {
        resultado.insert("contexto_aviso".into(), aviso.clone().into());
    }
    let aplicados = Aplicados {
        contexto: caben.contexto,
        paralelismo: caben.slots,
        aviso: caben.aviso,
        no_calculado: caben.no_calculado,
    };
    Some((resultado, Some(aplicados)))
}

/// `contexto_y_slots_que_caben(spec, contexto_guardado, paralelismo_guardado)` con lo que deja el
/// `presupuesto`. `None` deriva.
fn que_caben(
    spec: &Spec,
    (guardado, paralelismo): (i64, i64),
    presupuesto: Presupuesto,
) -> Option<Caben> {
    let actual = prever::entero_o(spec.get("contexto"), 32768)?;
    let declarado = spec.get("contexto_max").filter(|v| !v.is_null());
    let nativo = actual.max(prever::entero_o(declarado, actual)?);
    let slots = paralelismo.max(1);
    let aviso = |contexto: i64| {
        (declarado.is_none() && contexto >= nativo).then(|| {
            format!(
                "El modelo no declara contexto máximo; se limita a {nativo} tokens, su contexto \
                 de catálogo."
            )
        })
    };
    let numero = |clave: &str| match spec.get(clave) {
        Some(Value::Number(n)) => n.as_f64(),
        _ => None,
    };
    let kv = numero("kv_kib_por_token")
        .filter(|kv| *kv != 0.0)
        .unwrap_or(32.0);
    let base = numero("pesos_gib")
        .map(|pesos| json_py::redondear(pesos + ANDAMIAJE.0 + ANDAMIAJE.1 * pesos, 3));
    let (Some(base), true, true) = (base, presupuesto.hay_memoria(), kv > 0.0) else {
        return Some(Caben {
            contexto: if guardado == 0 { actual } else { guardado },
            slots,
            por_peticion: false,
            aviso: None,
            no_calculado: Some(
                "contexto automático no calculado: ValueError: sin pesos medidos o sin RAM".into(),
            ),
        });
    };
    let libre = presupuesto.libre_kib(base);
    let cuantos = |entre: i64| truncar(libre / (kv * memoria::exacto(entre)?));
    let (contexto, slots) = if guardado > 0 {
        let contexto = guardado.min(nativo);
        (contexto, slots.min(cuantos(contexto)?).max(1))
    } else {
        let mut slots = slots;
        while slots > 1 && libre / (kv * memoria::exacto(slots)?) < 1024.0 {
            slots -= 1;
        }
        let maximo = cuantos(slots)?.div_euclid(4096) * 4096;
        (nativo.min(maximo.max(1024)), slots)
    };
    Some(Caben {
        contexto,
        slots,
        por_peticion: true,
        aviso: aviso(contexto),
        no_calculado: None,
    })
}

/// `int(x)` de un flotante: `None` (deriva) si no es finito o no cabe en un `i64`.
fn truncar(x: f64) -> Option<i64> {
    let entero = x.trunc();
    if !entero.is_finite() || entero.abs() >= 9.0e15 {
        return None;
    }
    format!("{entero:.0}").parse().ok()
}

/// Lo que `comando_backend` hace con los ajustes aplicados al modelo `ident`, en su orden: el aviso de
/// stderr del contexto no calculado, «contexto limitado», lo que enseña `/health`, el archivo
/// `efectivo-<instancia>.json` y «ajustes de la instancia aplicados».
pub(super) fn anotar(gestor: &Gestor, ident: &str, aplicados: &Aplicados) {
    if let Some(texto) = &aplicados.no_calculado {
        aviso(texto);
    }
    if let Some(texto) = &aplicados.aviso {
        gestor.log(&format!("contexto limitado: {texto}"));
    }
    let ttl = gestor.ttl();
    let contexto = (aplicados.contexto != 0).then_some(aplicados.contexto);
    gestor.fijar_efectivo(contexto, aplicados.paralelismo, aplicados.aviso.clone());
    if let Err(error) = guardar_efectivo(gestor.rutas(), gestor.instancia(), ident, ttl, aplicados)
    {
        gestor.log(&format!(
            "no se pudo guardar el efectivo de {}: {error}",
            gestor.instancia()
        ));
    }
    gestor.log(&format!(
        "ajustes de la instancia aplicados: contexto {}, paralelismo {}, TTL {ttl} s",
        aplicados.contexto, aplicados.paralelismo
    ));
}

/// Los mismos registros y archivos de `comando_backend` cuando se prepara desde `--probar-spec` o
/// `--servir-modelo`, órdenes que no tienen un `Gestor` vivo.
pub(super) fn anotar_preparacion(
    rutas: &RutasBrida,
    home: &Path,
    instancia: &str,
    ident: &str,
    ttl: &Value,
    aplicados: &Aplicados,
) {
    if let Some(texto) = &aplicados.no_calculado {
        aviso(texto);
    }
    let registro = super::INSTANCIAS
        .iter()
        .find(|fila| fila.0 == instancia)
        .map(|fila| Registro {
            instancia,
            archivo: home.join(fila.1).join(format!("{}.log", fila.2)),
            rutas,
        });
    let log = |mensaje: &str| {
        if let Some(registro) = registro.as_ref() {
            registro.log(mensaje);
        } else {
            let mut salida = std::io::stdout().lock();
            let _ = writeln!(salida, "[modelos-{instancia}] {mensaje}");
            let _ = salida.flush();
        }
    };
    if let Some(texto) = &aplicados.aviso {
        log(&format!("contexto limitado: {texto}"));
    }
    if let Err(error) = guardar_efectivo(rutas, instancia, ident, ttl, aplicados) {
        log(&format!(
            "no se pudo guardar el efectivo de {instancia}: {error}"
        ));
    }
    log(&format!(
        "ajustes de la instancia aplicados: contexto {}, paralelismo {}, TTL {ttl} s",
        aplicados.contexto, aplicados.paralelismo
    ));
}

fn guardar_efectivo(
    rutas: &RutasBrida,
    instancia: &str,
    ident: &str,
    ttl: &Value,
    aplicados: &Aplicados,
) -> Result<(), String> {
    let contexto = (aplicados.contexto != 0).then_some(aplicados.contexto);
    let datos = json!({
        "contexto": contexto,
        "paralelismo": aplicados.paralelismo,
        "ttl_s": ttl,
        "contexto_aviso": aplicados.aviso,
        "modelo": ident,
    });
    let ruta = rutas.estado(&format!("efectivo-{instancia}.json"));
    guardar(Path::new(&ruta), &json_py::volcar(&datos))
}

/// `os.makedirs(carpeta, exist_ok=True)` y `open(ruta, "w").write(texto)`; el error, como el
/// `str(OSError)` del original.
fn guardar(ruta: &Path, texto: &str) -> Result<(), String> {
    if let Some(carpeta) = ruta.parent() {
        std::fs::create_dir_all(carpeta).map_err(|e| error_py(&e, &carpeta.to_string_lossy()))?;
    }
    let mut archivo =
        std::fs::File::create(ruta).map_err(|e| error_py(&e, &ruta.to_string_lossy()))?;
    archivo
        .write_all(texto.as_bytes())
        .map_err(|e| error_py(&e, &ruta.to_string_lossy()))?;
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn objeto(valor: Value) -> Map<String, Value> {
        serde_json::from_value(valor).unwrap()
    }

    fn aplicados(spec: Value, ajustes: Value, ram: f64) -> (Spec, Option<Aplicados>) {
        let presupuesto = Presupuesto {
            ram_gib: ram,
            gib: ram - 8.0,
        };
        aplicar(&objeto(spec), &objeto(ajustes), presupuesto).unwrap()
    }

    #[test]
    fn sin_ajustes_la_spec_no_cambia() {
        let (resultado, aplicados) = aplicados(json!({"contexto": 4096}), json!({}), 64.0);
        assert_eq!(resultado, objeto(json!({"contexto": 4096})), "la spec");
        assert!(aplicados.is_none(), "nada que anotar");
    }

    #[test]
    fn el_contexto_automatico_lo_limita_el_de_catalogo() {
        // 64 GiB - 8 de reserva - 12 de base dejan 44 GiB: a 32 KiB por token caben mucho más que
        // los 65 536 del catálogo, que sin `contexto_max` es el techo, con su aviso.
        let spec = json!({"contexto": 65536, "pesos_gib": 10});
        let (r, a) = aplicados(spec, json!({"ttl_s": 60}), 64.0);
        assert_eq!(r.get("contexto"), Some(&json!(65536)), "contexto");
        assert_eq!(r.get("parallel_slots"), Some(&json!(1)), "ranuras");
        assert_eq!(
            r.get("contexto_por_peticion"),
            Some(&json!(true)),
            "por petición"
        );
        let aviso = a.and_then(|a| a.aviso).unwrap_or_default();
        assert!(aviso.contains("se limita a 65536 tokens"), "{aviso}");
    }

    #[test]
    fn el_contexto_automatico_es_el_mayor_que_cabe() {
        // 24 - 8 - 12 = 4 GiB libres entre 4 ranuras a 32 KiB por token: 32 768 tokens cada una.
        let spec = json!({"contexto": 8192, "contexto_max": 131_072, "pesos_gib": 10});
        let (r, a) = aplicados(spec, json!({"paralelismo": 4}), 24.0);
        assert_eq!(r.get("contexto"), Some(&json!(32768)), "contexto");
        assert_eq!(r.get("parallel_slots"), Some(&json!(4)), "ranuras");
        assert!(a.is_some_and(|a| a.aviso.is_none()), "declara su máximo");
    }

    #[test]
    fn el_contexto_fijo_ajusta_las_ranuras() {
        // 44 GiB libres a 32 KiB por token y 1 048 576 tokens: cabe 1,375 ranuras.
        let spec = json!({"contexto": 4096, "contexto_max": 1_048_576, "pesos_gib": 10});
        let (r, _) = aplicados(spec, json!({"contexto": 1_048_576, "paralelismo": 8}), 64.0);
        assert_eq!(r.get("contexto"), Some(&json!(1_048_576)), "contexto");
        assert_eq!(r.get("parallel_slots"), Some(&json!(1)), "ranuras");
    }

    #[test]
    fn sin_pesos_conserva_el_contexto_y_lo_dice() {
        let (r, a) = aplicados(json!({"contexto": 8192}), json!({"paralelismo": 3}), 64.0);
        assert_eq!(r.get("contexto"), Some(&json!(8192)), "contexto");
        assert_eq!(r.get("parallel_slots"), Some(&json!(3)), "ranuras");
        assert!(
            r.get("contexto_por_peticion").is_none(),
            "no es por petición"
        );
        assert!(
            a.is_some_and(|a| a.no_calculado.is_some()),
            "aviso en stderr"
        );
    }

    #[test]
    fn un_contexto_que_no_es_entero_deriva() {
        let spec = objeto(json!({"contexto": "4096", "pesos_gib": 1}));
        assert!(
            aplicar(
                &spec,
                &objeto(json!({"ttl_s": 60})),
                Presupuesto {
                    ram_gib: 64.0,
                    gib: 56.0,
                }
            )
            .is_none(),
            "deriva"
        );
    }
}
