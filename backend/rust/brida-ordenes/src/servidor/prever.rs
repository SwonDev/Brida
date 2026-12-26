//! `mcode-servidor --prever <id> [--motor m] [--contextos a,b]`: la guardia de memoria evaluada para
//! varios contextos sin cargar ni tocar nada, con salida JSON. Son los mismos pasos que una carga de
//! verdad: `spec_con_motor`, `memoria_estimada_gib` (lo medido por `capacidad`, lo medido tras una
//! carga o la estimación por pesos, KV y andamiaje), `motivo_no_cabe` y `_hay_exclusivo`.
//!
//! Lo único que el original escribe es la carpeta de la instancia, al importar. Todo lo que le haría
//! escribir algo más (el registro del gestor cuando no lee el catálogo o `vm_stat`, el aviso de unos
//! ajustes dañados) o lanzar deriva antes: se calcula entero y solo entonces se crea la carpeta.

use std::collections::BTreeSet;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::sync::{Mutex, OnceLock, PoisonError};
use std::time::Duration;

use brida_nucleo::memoria;
use brida_nucleo::{RutasBrida, cantidades, hardware, json_py};
use serde_json::{Map, Value, json};

use super::comando::contexto_llamacpp;
use super::importar;
use super::liberar;
use super::liberar::Registro;
use crate::harness::proceso;

/// `CONTEXTOS_PREVISION`: los contextos que se evalúan si no se piden otros.
const CONTEXTOS_PREVISION: [i64; 3] = [4096, 32768, 131_072];
/// `_CON_CONTEXTO_LLAMACPP`: los motores que reservan su contexto como llama.cpp.
const CON_CONTEXTO_LLAMACPP: [&str; 3] = ["llamacpp", "llamacpp-prism", "atomic"];
/// El texto del error de uso de la orden.
const USO: &str = "uso: --prever <id> [--motor m] [--contextos a,b]";
static RAM_GIB_CACHE: OnceLock<f64> = OnceLock::new();
/// `_RESERVAS_AVISADAS`: se estima muchas veces por arranque y basta con decirlo una.
static RESERVAS_AVISADAS: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
/// Responde `--prever` (o deriva con `None`) y crea la carpeta de la instancia como el original.
pub(super) fn ejecutar(
    argumentos: &[String],
    rutas: &RutasBrida,
    instancia: &str,
    carpeta: &Path,
) -> Option<ExitCode> {
    let home = crate::casa::home()?;
    importar::ajustes_validos(rutas, instancia)?;
    let catalogo = importar::catalogo_del_servidor(rutas, &home)?;
    let resultado = match pedido(argumentos)? {
        Pedido::Uso => json!({"error": {"codigo": "orden", "mensaje": USO}}),
        Pedido::Prever {
            ident,
            motor,
            contextos,
        } => {
            let mundo = Mundo {
                rutas,
                home: &home,
                catalogo: &catalogo,
                instancia,
            };
            mundo.prever(ident, motor, contextos.as_deref())?
        }
    };
    let _ = std::fs::create_dir_all(carpeta);
    let fallo = resultado.get("error").is_some_and(|e| !e.is_null());
    let _ = writeln!(std::io::stdout().lock(), "{}", json_py::volcar(&resultado));
    Some(ExitCode::from(if fallo { 2 } else { 0 }))
}

/// Lo que pide la línea de órdenes, leída como `main`: posiciones del primer `--prever`,
/// `--contextos` y `--motor`.
enum Pedido<'a> {
    /// Falta un valor: el JSON de error de uso.
    Uso,
    /// La previsión de `ident`.
    Prever {
        ident: &'a str,
        motor: Option<&'a str>,
        contextos: Option<Vec<i64>>,
    },
}

/// `None` si un contexto no es un entero que se lea igual sin el original.
fn pedido(argumentos: &[String]) -> Option<Pedido<'_>> {
    let valor = |opcion: &str| -> Result<Option<&str>, ()> {
        match argumentos.iter().position(|a| a == opcion) {
            None => Ok(None),
            Some(i) => argumentos.get(i + 1).map(|v| Some(v.as_str())).ok_or(()),
        }
    };
    let Ok(contextos) = valor("--contextos") else {
        return Some(Pedido::Uso);
    };
    let contextos = match contextos.filter(|t| !t.is_empty()) {
        None => None,
        Some(texto) => Some(
            texto
                .split(',')
                .map(entero_simple)
                .collect::<Option<Vec<_>>>()?,
        ),
    };
    let (Ok(Some(ident)), Ok(motor)) = (valor("--prever"), valor("--motor")) else {
        return Some(Pedido::Uso);
    };
    Some(Pedido::Prever {
        ident,
        motor,
        contextos,
    })
}

/// Un entero en ASCII, con signo menos opcional: lo que `int()` lee igual que Rust.
fn entero_simple(texto: &str) -> Option<i64> {
    let cifras = texto.strip_prefix('-').unwrap_or(texto);
    if cifras.is_empty() || !cifras.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    texto.parse().ok()
}

/// El original lanzaría o haría algo que solo él reproduce: responde él.
#[derive(Debug)]
pub(super) struct Deriva;

/// Lo que la previsión consulta: las rutas, el HOME y el catálogo del gestor.
#[derive(Clone, Copy)]
pub(super) struct Mundo<'a> {
    pub(super) rutas: &'a RutasBrida,
    pub(super) home: &'a Path,
    pub(super) catalogo: &'a Map<String, Value>,
    pub(super) instancia: &'a str,
}

/// Los puertos que `_hay_exclusivo` sondea, en su orden.
#[cfg_attr(test, derive(Default))]
pub(super) struct Exclusivos {
    /// Los compartidos de chat: cuentan si responden 200 en `/health`, o si están ahí y tardan.
    compartidos: Vec<(String, i64)>,
    /// Los de imagen, con la misma regla en `/v1/models`.
    imagenes: Vec<(String, i64)>,
}

impl Exclusivos {
    /// Si alguno está encendido (el primero que responde corta la búsqueda).
    pub(super) fn hay(&self) -> bool {
        self.quedan(&[])
    }

    /// [`Self::hay`] dando por apagados los de `sin`.
    pub(super) fn quedan(&self, sin: &[&str]) -> bool {
        let alguno = |servicios: &[(String, i64)], ruta: &str| {
            servicios.iter().any(|(ident, puerto)| {
                !sin.contains(&ident.as_str()) && liberar::encendido(*puerto, ruta)
            })
        };
        alguno(&self.compartidos, "/health") || alguno(&self.imagenes, "/v1/models")
    }
}

/// Los techos de la guardia: el del wired de ahora y el del resultante.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Techos {
    wired: f64,
    resultante: f64,
}

impl From<hardware::Techos> for Techos {
    fn from(techos: hardware::Techos) -> Self {
        Self {
            wired: techos.previo,
            resultante: techos.lleno,
        }
    }
}

impl Techos {
    /// `WIRED_TECHO_GIB` y `TECHO_WIRED_RESULTANTE_GIB`: los de este Mac, con la RAM de [`ram_gib`] y el tope de su gráfica.
    /// Se leen una vez por proceso, sin guardar nada.
    fn generales() -> Self {
        static GENERALES: OnceLock<Techos> = OnceLock::new();
        *GENERALES.get_or_init(|| {
            let hw = crate::paquete::rutas("mcode-servidor")
                .and_then(|rutas| hardware::leer(&rutas))
                .map_or_default(|(hw, _)| hw);
            let reposo = hw
                .get("wired_reposo_gib")
                .and_then(Value::as_f64)
                .unwrap_or(0.0);
            hardware::techos(ram_gib(), hardware::tope_gpu_gib(&hw), reposo).into()
        })
    }

    #[cfg(test)]
    pub(super) fn con_ram(ram: f64) -> Self {
        hardware::techos(ram, None, 0.0).into()
    }

    /// `techos_de(spec)`: los de la ficha (`limites_memoria`) y, los que no diga, los generales. `None` si
    /// están malformados.
    pub(super) fn de(spec: &Map<String, Value>) -> Option<Self> {
        Self::generales().con_los_de(spec)
    }

    /// Si con `base` GiB de wired caben los `pide` de otro modelo.
    pub(super) fn admiten(self, base: f64, pide: f64) -> bool {
        base <= self.wired && (pide == 0.0 || base + pide <= self.resultante)
    }

    pub(super) fn con_los_de(self, spec: &Map<String, Value>) -> Option<Self> {
        let limites = match spec.get("limites_memoria") {
            None | Some(Value::Null) => return Some(self),
            Some(Value::Object(limites)) => limites,
            Some(_) => return None,
        };
        let limite = |clave: &str, general: f64| match limites.get(clave) {
            None | Some(Value::Null) => Some(general),
            Some(valor) => {
                let limite = valor.as_f64().filter(|v| v.is_finite())?;
                Some(if limite == 0.0 { general } else { limite })
            }
        };
        Some(Self {
            wired: limite("wired_previo_max_gib", self.wired)?,
            resultante: limite("techo_resultante_gib", self.resultante)?,
        })
    }
}

impl Mundo<'_> {
    /// El `LOGFILE` de la instancia que `mcode-servidor` configura al importar.
    pub(super) fn registro(&self) -> Option<Registro<'_>> {
        let fila = super::INSTANCIAS
            .iter()
            .find(|fila| fila.0 == self.instancia)?;
        Some(Registro {
            instancia: self.instancia,
            archivo: self.home.join(fila.1).join(format!("{}.log", fila.2)),
            rutas: self.rutas,
        })
    }

    /// `log(msg)`: además de la salida, conserva el archivo por instancia como Python.
    pub(super) fn log(&self, mensaje: &str) {
        if let Some(registro) = self.registro() {
            registro.log(mensaje);
            return;
        }
        let mut salida = std::io::stdout().lock();
        let _ = writeln!(salida, "[modelos-{}] {mensaje}", self.instancia);
        let _ = salida.flush();
    }

    /// `prever(ident, motor, contextos)`. `None`: responde el original.
    fn prever(
        &self,
        ident: &str,
        pedido: Option<&str>,
        contextos: Option<&[i64]>,
    ) -> Option<Value> {
        let spec = match self.catalogo.get(ident) {
            Some(Value::Object(spec)) if !spec.is_empty() => spec,
            Some(valor) if json_py::verdadero(Some(valor)) => return None,
            _ => {
                let mensaje = format!("«{ident}» no está en el catálogo");
                return Some(json!({"error": {"codigo": "modelo", "mensaje": mensaje}}));
            }
        };
        let mut spec = spec.clone();
        spec.shift_remove("compartido");
        let (motor, spec) = match pedido.filter(|m| !m.is_empty()) {
            Some(m) if spec.get("motor").and_then(Value::as_str) != Some(m) => {
                let Some(otra) = con_motor(&spec, m).ok()? else {
                    let mensaje = format!("«{ident}» no tiene el motor «{m}»");
                    return Some(json!({"error": {"codigo": "motor", "mensaje": mensaje}}));
                };
                (Value::String(m.to_owned()), otra)
            }
            _ => (spec.get("motor").cloned().unwrap_or(Value::Null), spec),
        };
        let configurado = entero_o(spec.get("contexto"), 0)?;
        let maximo_modelo = entero_o(spec.get("contexto_max"), configurado)?;
        let tope = self.tope_del_motor(&motor).ok()?;
        let maximo = tope.map_or(maximo_modelo, |t| {
            if t < maximo_modelo { t } else { maximo_modelo }
        });
        let defecto = [
            CONTEXTOS_PREVISION[0],
            CONTEXTOS_PREVISION[1],
            CONTEXTOS_PREVISION[2],
            configurado,
            maximo,
        ];
        let mut pedidos: Vec<i64> = contextos
            .unwrap_or(&defecto)
            .iter()
            .copied()
            .filter(|c| 0 < *c && *c <= maximo)
            .collect();
        pedidos.sort_unstable();
        pedidos.dedup();
        let mut excesivos: Vec<i64> = contextos
            .unwrap_or(&[])
            .iter()
            .copied()
            .filter(|c| *c > maximo)
            .collect();
        excesivos.sort_unstable();
        excesivos.dedup();
        let limite = match tope {
            Some(t) if t < maximo_modelo => {
                format!(
                    "el motor {} admite como máximo {maximo} tokens",
                    json_py::str_py(Some(&motor))?
                )
            }
            _ => format!("el modelo admite como máximo {maximo} tokens"),
        };
        let base = wired_gib()?;
        let techos = Techos::de(&spec);
        let exclusivo = self.hay_exclusivo(ident, &spec)?;
        let mut evaluaciones = Vec::new();
        let mut medidas = Medidas::SinLeer;
        for ctx in pedidos {
            let mut s2 = spec.clone();
            s2.insert("contexto".into(), Value::from(ctx));
            if ctx != configurado {
                s2.insert("medir".into(), Value::Bool(false));
            }
            let (pedira, origen) = self.memoria_estimada(ident, &s2, ctx, &mut medidas)?;
            evaluaciones.push(evaluacion(
                ident,
                (ctx, configurado),
                (pedira, origen),
                base,
                techos,
            ));
        }
        let techos = techos.unwrap_or_else(Techos::generales);
        for ctx in excesivos {
            evaluaciones.push(
                json!({"contexto": ctx, "configurado": false, "pedira_gib": null,
                "origen": null, "resultante_gib": null, "veredicto": "no_cabe", "cabe_ahora": false,
                "motivo": format!("supera el contexto máximo: {limite}"), "supera_maximo": true}),
            );
        }
        Some(json!({"error": null, "modelo": ident, "motor": motor,
            "contexto_configurado": configurado, "contexto_maximo": maximo,
            "wired_gib": json_py::redondear(base, 1), "techo_wired_gib": techos.wired,
            "techo_resultante_gib": techos.resultante,
            "umbral_justo_gib": json_py::redondear(0.9 * techos.resultante, 1),
            "requiere_liberar": exclusivo, "evaluaciones": evaluaciones}))
    }

    /// El `contexto_max` del motor en `motores.json` del paquete instalado (el megakernel: 32K).
    /// `Ok(None)` si no lo declara o no se puede leer.
    fn tope_del_motor(&self, motor: &Value) -> Result<Option<i64>, Deriva> {
        let ruta = brida_nucleo::motores::catalogo::ruta_registro_json(self.rutas);
        let Ok(texto) = std::fs::read_to_string(ruta) else {
            return Ok(None);
        };
        let datos: Value = serde_json::from_str(&texto).map_err(|_| Deriva)?;
        let datos = datos.as_object().ok_or(Deriva)?;
        let ficha = match motor {
            Value::String(m) => datos.get(m),
            Value::Array(_) | Value::Object(_) => return Err(Deriva),
            _ => None,
        };
        match ficha.filter(|f| json_py::verdadero(Some(f))) {
            None => Ok(None),
            Some(Value::Object(ficha)) => match ficha.get("contexto_max") {
                Some(t) if json_py::verdadero(Some(t)) => t.as_i64().map(Some).ok_or(Deriva),
                _ => Ok(None),
            },
            Some(_) => Err(Deriva),
        }
    }

    /// `_hay_exclusivo(ident, spec)`: si hay que vaciar los demás servidores antes de cargarlo.
    pub(super) fn hay_exclusivo(&self, ident: &str, spec: &Map<String, Value>) -> Option<bool> {
        Some(self.exclusivos(ident, spec)?.hay())
    }

    /// Lo que `_hay_exclusivo` sondea, validado sin sondear: los servicios compartidos de los que
    /// alguno de los dos es exclusivo y, si lo es el pedido, los de imagen. `None` si lanzaría.
    pub(super) fn exclusivos(&self, ident: &str, spec: &Map<String, Value>) -> Option<Exclusivos> {
        let exclusivo = json_py::verdadero(spec.get("exclusivo"));
        let mut compartidos = Vec::new();
        for (otro, otra) in self.catalogo {
            if otro == ident {
                continue;
            }
            let otra = otra.as_object()?;
            let srv = match otra
                .get("compartido")
                .filter(|c| json_py::verdadero(Some(c)))
            {
                None => &Map::new(),
                Some(Value::Object(srv)) => srv,
                Some(_) => return None,
            };
            let puerto = [srv.get("puerto"), otra.get("puerto")]
                .into_iter()
                .flatten()
                .find(|p| json_py::verdadero(Some(p)));
            let puerto = match puerto {
                None => 0,
                Some(Value::Number(n)) if n.is_i64() => n.as_i64()?,
                Some(_) => return None,
            };
            let servicio =
                json_py::verdadero(srv.get("servicio")) || json_py::verdadero(otra.get("servicio"));
            if puerto != 0 && servicio && (exclusivo || json_py::verdadero(otra.get("exclusivo"))) {
                compartidos.push((otro.clone(), puerto));
            }
        }
        let mut imagenes = Vec::new();
        if exclusivo {
            for (otro, m) in servicios_imagen(self.rutas)? {
                if otro == ident {
                    continue;
                }
                match m.get("puerto") {
                    Some(Value::Number(n)) if n.is_i64() => imagenes.push((otro, n.as_i64()?)),
                    _ => return None,
                }
            }
        }
        Some(Exclusivos {
            compartidos,
            imagenes,
        })
    }

    /// `memoria_estimada_gib(ident, spec)`: (GiB que sumará al wired, de dónde sale). `contexto` es el
    /// contexto con el que se consulta lo medido.
    pub(super) fn memoria_estimada(
        &self,
        ident: &str,
        spec: &Map<String, Value>,
        contexto: i64,
        medidas: &mut Medidas,
    ) -> Option<(f64, &'static str)> {
        let reserva = match spec.get("reserva_memoria_gib") {
            None => 0.0,
            Some(Value::Number(n)) => n
                .as_f64()
                .filter(|v| v.is_finite() && *v >= 0.0)
                .unwrap_or_else(|| self.reserva_invalida(ident)),
            Some(_) => self.reserva_invalida(ident),
        };
        let sufijo = reserva != 0.0;
        match memoria::para_la_guardia(self.rutas, ident, spec, memoria::exacto(contexto)?) {
            Ok(Some(previsto)) if previsto != 0.0 => {
                return Some((
                    previsto + reserva,
                    if sufijo {
                        "medido KV + reserva de memoria"
                    } else {
                        "medido KV"
                    },
                ));
            }
            Ok(_) => {}
            Err(_) => return None,
        }
        let medir = spec
            .get("medir")
            .is_none_or(|m| json_py::verdadero(Some(m)));
        if medir && let Some(medido) = medidas.de(self.home, ident).ok()? {
            return Some((
                medido + reserva,
                if sufijo {
                    "medido + reserva de memoria"
                } else {
                    "medido"
                },
            ));
        }
        let pesos = match spec.get("pesos_gib") {
            None | Some(Value::Null) => return Some((0.0, "desconocido")),
            Some(valor) => flotante(valor)?,
        };
        let kv = spec.get("kv_kib_por_token").map_or(Some(32.0), flotante)?;
        // llama.cpp reserva al cargar el contexto de todas sus peticiones; los demás, conforme se usa.
        let de_llamacpp = match spec.get("motor") {
            None => true,
            Some(motor) => motor
                .as_str()
                .is_some_and(|m| CON_CONTEXTO_LLAMACPP.contains(&m)),
        };
        let contexto = if de_llamacpp {
            contexto_llamacpp(spec)?
        } else {
            spec.get("contexto")?.as_i64()?
        };
        let kv = memoria::exacto(contexto)? * kv / 1_048_576.0;
        let andamiaje = 1.5 + pesos * 0.05;
        Some((
            pesos + kv + andamiaje + reserva,
            if sufijo {
                "estimado + reserva de memoria"
            } else {
                "estimado"
            },
        ))
    }

    fn reserva_invalida(&self, ident: &str) -> f64 {
        let nueva = RESERVAS_AVISADAS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(ident.to_owned());
        if nueva {
            self.log(&format!(
                "reserva_memoria_gib no válida para {ident}; se ignora"
            ));
        }
        0.0
    }
}

/// Una fila de `evaluaciones` para un contexto que el modelo admite.
fn evaluacion(
    ident: &str,
    (ctx, configurado): (i64, i64),
    (pedira, origen): (f64, &str),
    base: f64,
    techos: Option<Techos>,
) -> Value {
    let motivo = motivo_no_cabe(ident, (base, "ahora"), pedira, origen, techos);
    let resultante = json_py::redondear(base + pedira, 1);
    let veredicto = if motivo.is_some() {
        "no_cabe"
    } else if origen == "desconocido" {
        "sin_estimacion"
    } else if resultante > 0.9 * techos.unwrap_or_else(Techos::generales).resultante {
        "justo"
    } else {
        "cabe"
    };
    json!({"contexto": ctx, "configurado": ctx == configurado, "pedira_gib": json_py::redondear(pedira, 1),
        "origen": origen, "resultante_gib": resultante, "veredicto": veredicto,
        "cabe_ahora": motivo.is_none(), "motivo": motivo, "supera_maximo": false})
}

/// `motivo_no_cabe(ident, base, pedira, origen, cuando, spec)`: `None` si cabe; si no, por qué. `techos` son los de
/// su ficha ([`Techos::de`]): sin saberlos no se puede asegurar que quepa.
pub(super) fn motivo_no_cabe(
    ident: &str,
    (base, cuando): (f64, &str),
    pedira: f64,
    origen: &str,
    techos: Option<Techos>,
) -> Option<String> {
    let Some(techos) = techos else {
        return Some(format!(
            "el catálogo de «{ident}» tiene límites de memoria malformados; no se puede asegurar que quepa"
        ));
    };
    if base > techos.wired {
        return Some(format!(
            "ya hay {} de memoria ocupados ({cuando}) y el límite seguro es {}: con «{ident}» este \
             Mac podría bloquearse",
            cantidades::memoria(base, "es"),
            cantidades::cifra(techos.wired, "es")
        ));
    }
    if pedira != 0.0 && base + pedira > techos.resultante {
        return Some(format!(
            "«{ident}» necesita unos {} ({}) y ya hay {} ocupados ({cuando}): llegaría a \
             {}, por encima del límite seguro de {}. Cierra el navegador u otra aplicación que use mucha \
             memoria y vuelve a intentarlo",
            cantidades::memoria(pedira, "es"),
            origen.replace(" KV", ""),
            cantidades::cifra(base, "es"),
            cantidades::memoria(base + pedira, "es"),
            cantidades::cifra(techos.resultante, "es")
        ));
    }
    None
}

/// `memorias_medidas()`, leído una sola vez: `~/.minimax/wired-medido.json`.
pub(super) enum Medidas {
    SinLeer,
    Leidas(Value),
}

impl Medidas {
    /// `float(memorias_medidas().get(ident))` si es verdadero.
    fn de(&mut self, home: &Path, ident: &str) -> Result<Option<f64>, Deriva> {
        if matches!(self, Self::SinLeer) {
            let leidas = match std::fs::read(home.join(".minimax/wired-medido.json")) {
                Ok(bytes) => match String::from_utf8(bytes) {
                    Ok(texto) => serde_json::from_str(&texto).map_err(|_| Deriva)?,
                    Err(_) => Value::Object(Map::new()),
                },
                Err(_) => Value::Object(Map::new()),
            };
            *self = Self::Leidas(leidas);
        }
        let Self::Leidas(datos) = self else {
            return Err(Deriva);
        };
        match datos.as_object().ok_or(Deriva)?.get(ident) {
            Some(valor) if json_py::verdadero(Some(valor)) => {
                flotante(valor).map(Some).ok_or(Deriva)
            }
            _ => Ok(None),
        }
    }
}

/// Un número de JSON como `float()`; `None` (deriva) si no es un número que se convierta exacto.
pub(super) fn flotante(valor: &Value) -> Option<f64> {
    match valor {
        Value::Number(n) if n.is_f64() => n.as_f64(),
        Value::Number(n) => n.as_i64().and_then(memoria::exacto),
        _ => None,
    }
}

/// `int(valor or defecto)` para enteros; `None` (deriva) si no es un entero.
pub(super) fn entero_o(valor: Option<&Value>, defecto: i64) -> Option<i64> {
    match valor {
        Some(v) if json_py::verdadero(Some(v)) => v.as_i64().filter(|_| !v.is_boolean()),
        _ => Some(defecto),
    }
}

/// `spec_con_motor(spec, motor)` tras comprobar que lo tiene: `Ok(None)` si no lo tiene.
fn con_motor(spec: &Map<String, Value>, motor: &str) -> Result<Option<Map<String, Value>>, Deriva> {
    let motores = match spec.get("motores").filter(|m| json_py::verdadero(Some(m))) {
        None => return Ok(None),
        Some(Value::Object(motores)) => motores,
        Some(_) => return Err(Deriva),
    };
    let Some(destino) = motores.get(motor) else {
        return Ok(None);
    };
    let destino = destino.as_object().ok_or(Deriva)?;
    let elegido = match spec.get("motor_elegido") {
        Some(Value::String(e)) => motores.get(e),
        Some(Value::Array(_) | Value::Object(_)) => return Err(Deriva),
        _ => None,
    };
    let vacio = Map::new();
    let elegido = match elegido.filter(|e| json_py::verdadero(Some(e))) {
        None => &vacio,
        Some(Value::Object(e)) => e,
        Some(_) => return Err(Deriva),
    };
    let mut resultado: Map<String, Value> = spec
        .iter()
        .filter(|(k, _)| !elegido.contains_key(*k) || destino.contains_key(*k))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    for (k, v) in destino {
        resultado.insert(k.clone(), v.clone());
    }
    Ok(Some(resultado))
}

/// `CATALOGO_IMAGEN`: `MODELOS_CATALOGO_IMAGEN` o el que escribe el alta (`rutas.CATALOGO_IMAGEN`).
pub(super) fn catalogo_imagen(rutas: &RutasBrida) -> PathBuf {
    std::env::var_os("MODELOS_CATALOGO_IMAGEN")
        .filter(|r| !r.is_empty())
        .map_or_else(|| rutas.catalogo_imagen().into(), Into::into)
}

/// `_servicios_imagen()`: los modelos de imagen con puerto y servicio. `None` si lanzaría.
pub(super) fn servicios_imagen(rutas: &RutasBrida) -> Option<Vec<(String, Map<String, Value>)>> {
    let Ok(bytes) = std::fs::read(catalogo_imagen(rutas)) else {
        return Some(Vec::new());
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Some(Vec::new());
    };
    let datos: Value = serde_json::from_str(&texto).ok()?;
    let modelos = datos
        .as_object()?
        .get("modelos")
        .filter(|m| json_py::verdadero(Some(m)));
    let Some(modelos) = modelos else {
        return Some(Vec::new());
    };
    let mut lista = Vec::new();
    for (ident, m) in modelos.as_object()? {
        let m = m.as_object()?;
        if json_py::verdadero(m.get("puerto")) && json_py::verdadero(m.get("servicio")) {
            lista.push((ident.clone(), m.clone()));
        }
    }
    Some(lista)
}

/// `wired_gib()` con una sola lectura de `vm_stat` (por el PATH, como el original). `None` si no
/// da una medida limpia: el original reintenta y, si sigue sin medir, escribe en su registro.
pub(super) fn wired_gib() -> Option<f64> {
    let salida = proceso::corre(Command::new("vm_stat"), Duration::from_secs(15)).ok()?;
    let raros = [
        '\u{fffd}', '\r', '\u{b}', '\u{c}', '\u{1c}', '\u{1d}', '\u{1e}', '\u{85}', '\u{2028}',
        '\u{2029}',
    ];
    if salida.stdout.contains(raros) {
        return None;
    }
    let linea = salida.stdout.lines().find(|l| l.contains("Pages wired"))?;
    let paginas = linea.split(':').nth(1)?.trim().trim_end_matches('.');
    if paginas.is_empty() || !paginas.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let bytes = paginas.parse::<i64>().ok()?.checked_mul(16_384)?;
    Some(memoria::exacto(bytes)? / 1_073_741_824.0)
}

/// `_RAM_GIB`: la RAM de `sysctl -n hw.memsize` (por el PATH), en GiB; 24 si no responde.
pub(super) fn ram_gib() -> f64 {
    *RAM_GIB_CACHE.get_or_init(|| {
        proceso::corre(
            {
                let mut orden = Command::new("sysctl");
                orden.args(["-n", "hw.memsize"]);
                orden
            },
            Duration::from_secs(5),
        )
        .ok()
        .and_then(|s| s.stdout.trim().parse::<i64>().ok())
        .and_then(memoria::exacto)
        .map_or(24.0, |bytes| bytes / 1_073_741_824.0)
    })
}
