//! Las tareas de Trabajar que van en su propia copia: qué pidió la persona, en qué punto está cada una y a cuál le toca.
//!
//! El estado vive en un archivo con un solo dueño, este módulo. La app cuenta lo que ve ([`conciliar`]) y hace lo que se le
//! contesta: preparar una copia, abrir un programa o cerrarlo. Se apunta primero la intención y después se hace, así que un corte
//! en cualquier punto se resuelve la vez siguiente. Con Brida cerrada nadie pide conciliar: lo empezado sigue y no empieza nada.

mod al_cerrar;
mod cola;
mod comprobar;
mod conciliar;
mod cuantas;
mod guardar;
mod mensajes;
mod ordenes;
mod pasos;
mod pedir;
mod plan;
mod recado;
mod repaso;
#[cfg(test)]
mod simulacion;
mod vida;

use std::path::Path;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::canal::Terminado;
use crate::fallo::Fallo;
use crate::programa::Programa;
use crate::pulso::Pulso;
use al_cerrar::AlCerrar;
use recado::Recados;
use repaso::{PasoRepaso, Repaso};

pub use comprobar::{
    PorRepasar, QueToca, acabar_lectura, acabar_pruebas, apuntar_gasto, empezar_paso,
};
pub use guardar::{PorAbrir, SinAbrir, no_se_abre, por_abrir};
pub use mensajes::{Buzon, Recibido};
pub use ordenes::{consentidas, ejecutar, paradas, permitir, retirar};
pub use plan::{DelPlan, TOPE_PLAN, comprobar as comprobar_plan};
pub use recado::{Comentario, Recado};
pub use repaso::{DeQuien, EstadoPruebas, Gravedad, Lectura, Pasada, Pega, Pruebas, Quien};

/// Lo que conserva una tarea el modelo desde la última vez que le pidió algo: lo que puede tardar en compilar entre dos peticiones.
pub const SUELTA_S: u64 = 600;

/// Lo que las tareas necesitan de otras partes de Brida.
pub trait Ayuda {
    /// Si un modelo puede atender a otra tarea ahora. `en_uso` son los que ya usa alguna, que no se pueden apagar.
    fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida;
    /// Lo que ha intentado la tarea que vive en `casa` y no se puede hacer dentro de su recinto: su código y su frase.
    fn limites(&self, casa: &Path, idioma: &str) -> Vec<(&'static str, String)>;
    /// Los demás modelos que podrían repasar lo que ha hecho `modelo`, con el más capaz delante.
    fn repasadores(&self, modelo: &str) -> Vec<String>;
}

/// El sitio de un modelo, según el mismo cálculo con el que se enciende.
#[derive(Debug, Clone, PartialEq)]
#[non_exhaustive]
pub enum Cabida {
    /// Ya está encendido.
    Encendido(Sitio),
    /// Se puede encender sin quitarle el suyo a nadie que lo use, y ocupará estos GiB más que ahora.
    Cabe(Sitio, f64),
    /// Alguien usa este otro, y se atiende un modelo cada vez: encenderlo sería quitárselo.
    Turno(String),
    /// No cabe con los demás modelos, y por qué, en el idioma de la persona.
    Espera(String),
    /// Con lo que ahora ocupa el Mac no quedan los GiB que pide.
    SinMemoria(f64),
    /// No se ha podido calcular: no se empieza a ciegas.
    NoSeSabe,
}

/// Lo que da un modelo a la vez.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sitio {
    /// Peticiones simultáneas.
    pub peticiones: u32,
    /// Los tokens que comparten todas.
    pub contexto: u64,
}

/// Una tarea.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "cada una responde a una pregunta distinta y se guardan por su nombre"
)]
pub(crate) struct Tarea {
    /// El identificador de su sesión en Trabajar.
    pub(crate) id: String,
    pub(crate) titulo: String,
    /// Lo que pidió la persona, tal cual.
    pub(crate) encargo: String,
    pub(crate) carpeta: String,
    /// Vacío si la hace un programa con la cuenta de la persona: ese trabaja con el que tenga puesto.
    pub(crate) modelo: String,
    /// Quién la hace.
    #[serde(default)]
    pub(crate) programa: Programa,
    /// La persona deja que ese programa empiece y siga solo con su cuenta. Se copia aquí de lo que haya dicho.
    #[serde(default)]
    pub(crate) consentida: bool,
    /// La persona acaba de pedir que empiece o que siga. Vale para esa vez, y solo si puede ser ya.
    #[serde(default)]
    pub(crate) pulsada: bool,
    /// La copia que tiene o tendrá: se elige al crear la tarea, y así se sabe después si llegó a existir.
    pub(crate) copia: String,
    /// Las que tienen que estar antes en la carpeta de la persona.
    #[serde(default)]
    pub(crate) tras: Vec<String>,
    /// El sitio que le ha dado la persona en la cola.
    #[serde(default)]
    pub(crate) turno: Option<i64>,
    pub(crate) creada: u64,
    pub(crate) fase: Fase,
    /// Desde cuándo está así.
    pub(crate) desde: u64,
    #[serde(default)]
    pub(crate) topes: Topes,
    /// Ha llegado a trabajar desde que se abrió: hasta entonces, estar libre no es haber acabado.
    #[serde(default)]
    pub(crate) ha_trabajado: bool,
    /// Lo que Brida ya ha vuelto a intentar sola, y no se repite hasta que la persona pida seguir.
    #[serde(default)]
    pub(crate) reintentos: Reintentos,
    /// Lleva desde entonces sin escribir, sin pedir nada al modelo y sin usar el procesador.
    #[serde(default)]
    pub(crate) quieta_desde: Option<u64>,
    /// Lleva las instrucciones que la persona tiene escritas para OMP.
    #[serde(default)]
    pub(crate) con_instrucciones: bool,
    /// La persona ha dicho si quiere que se compruebe: lo que valga para la carpeta no lo cambia.
    #[serde(default)]
    pub(crate) repaso_dicho: bool,
    /// La última vez que se pidió abrir su programa.
    #[serde(default)]
    pub(crate) pedida: Pedida,
    /// Se descarta en cuanto se cierre su programa.
    #[serde(default)]
    pub(crate) por_descartar: bool,
    /// La última vez que las demás le hicieron sitio y tampoco cupo. Hasta que pase otra vez su paciencia, no se le hace.
    #[serde(default)]
    pub(crate) sin_sitio: u64,
    /// Lo que hay que decirle al agente cuando se abra.
    #[serde(default)]
    pub(crate) recados: Recados,
    /// Lo que ya se ha atendido de lo que dice el agente.
    #[serde(default)]
    pub(crate) hablado: Hablado,
    #[serde(default)]
    pub(crate) repaso: Repaso,
    /// El guardado desde el que mirar solo lo nuevo, tras pedir arreglos.
    #[serde(default)]
    pub(crate) nuevo_desde: Option<u32>,
    /// Lo que la persona ha contestado o pedido después del encargo: quien repasa tiene que saberlo.
    #[serde(default)]
    pub(crate) hasta_ahora: Vec<Recado>,
    /// Los comentarios que ya se le han mandado.
    #[serde(default)]
    pub(crate) comentarios: Vec<String>,
    /// Cuándo empieza la que va detrás de otra.
    #[serde(default)]
    pub(crate) avance: Avance,
    /// La tarea de cuya copia salió la suya: llevar esta lleva también lo de aquella.
    #[serde(default)]
    pub(crate) parte_de: Option<String>,
    /// Está en la carpeta porque se llevó otra que la incluía.
    #[serde(default)]
    pub(crate) llevada_con: Option<String>,
    /// Lo que se hace con su copia en cuanto se cierre su programa.
    #[serde(default)]
    pub(crate) al_cerrar: Option<AlCerrar>,
    /// Desde cuándo se espera a que se cierre su programa para eso o para descartarla.
    #[serde(default)]
    pub(crate) cerrando_desde: Option<u64>,
    /// Desde cuándo no puede empezar aunque no haya otra que le quite el sitio.
    #[serde(default)]
    pub(crate) atascada_desde: Option<u64>,
    /// Lo que se ha dicho con las demás tareas de su proyecto.
    #[serde(default)]
    pub(crate) mensajes: Vec<mensajes::Anotado>,
    /// Cuándo la quitó de la lista la persona. Sigue guardada entera: se puede devolver.
    #[serde(default)]
    pub(crate) quitada: Option<u64>,
}

/// Hasta dónde se ha atendido lo que dice el agente por su canal.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct Hablado {
    /// Las veces que había dicho que ha acabado.
    veces: u64,
    /// La última pregunta contestada.
    contestadas: u64,
    /// La última que había al acabar un turno.
    vistas: u64,
    /// Lo que ha dicho al acabar el último turno.
    terminado: Option<Terminado>,
    /// Ya se le ha preguntado si ha acabado.
    preguntado: bool,
    /// La persona sigue la conversación en el terminal: es ella quien ve si ha acabado.
    a_mano: bool,
    /// Hasta qué mensaje de los que ha mandado a otras tareas se ha repartido.
    mandados: u64,
}

/// Qué espera una tarea de la que va delante.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Avance {
    /// Que la persona la lleve a su carpeta.
    #[default]
    EnLaCarpeta,
    /// Que acabe bien. Empieza desde su copia.
    Sola,
}

/// Cuándo se pidió abrir un programa y cuál hubo antes. Sin eso, lo que dejó dicho el anterior al acabar parecería del nuevo.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Pedida {
    cuando: u64,
    /// La marca del cuidador anterior, o 0.
    antes: u64,
}

/// Qué ha vuelto a intentar Brida sola.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Reintentos {
    /// Abrir otra vez el programa, que se cerró solo.
    #[serde(default)]
    pub(crate) programa: bool,
    /// Encender otra vez el modelo.
    #[serde(default)]
    pub(crate) modelo: bool,
}

/// Hasta dónde puede llegar una tarea sin preguntar. Al pedir que siga, se vuelve a contar desde ahí.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Topes {
    #[serde(default)]
    pub(crate) minutos: Option<u32>,
    #[serde(default)]
    pub(crate) tokens: Option<u64>,
    #[serde(default)]
    desde_s: u64,
    #[serde(default)]
    desde_tokens: u64,
}

impl Topes {
    /// El que se ha pasado, si alguno.
    pub(crate) fn pasados(&self, pulso: &Pulso, ahora: u64) -> Option<Causa> {
        let lleva = pulso.trabajado_s(ahora).saturating_sub(self.desde_s);
        let escritos = pulso.escritos.saturating_sub(self.desde_tokens);
        if self.minutos.is_some_and(|m| lleva >= u64::from(m) * 60) {
            Some(Causa::Minutos)
        } else if self.tokens.is_some_and(|t| escritos >= t) {
            Some(Causa::Tokens)
        } else {
            None
        }
    }
}

/// En qué punto está.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "fase", rename_all = "snake_case")]
pub(crate) enum Fase {
    /// En la cola, con su motivo.
    EnEspera {
        motivo: Motivo,
    },
    /// Le ha tocado: se hace su copia y se abre su programa.
    Preparando {
        paso: Paso,
    },
    Trabajando,
    /// No sigue sin la persona.
    TeEspera {
        que: Que,
    },
    /// Ha acabado y se comprueba.
    Repasando {
        paso: PasoRepaso,
    },
    /// Ha acabado su turno. `confirmada`: lo ha dado por bueno la persona.
    Lista {
        confirmada: bool,
    },
    EnCarpeta,
    Descartada,
    Parada {
        causa: Causa,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Paso {
    Copia,
    Programa,
}

/// Por qué no ha empezado todavía.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
pub(crate) enum Motivo {
    /// Hay otras delante, o no se ha mirado aún.
    Turno,
    /// Espera a que otra esté en la carpeta.
    Tras { tarea: String },
    /// El modelo atiende ya a todas las que puede.
    Peticiones { modelo: String, trabajan: u32 },
    /// Las conversaciones de las demás llenan la memoria del modelo.
    Contexto { modelo: String },
    /// Hay otro modelo encendiéndose.
    Encendiendo { modelo: String },
    /// Hay tareas con otro modelo, y se atiende uno cada vez.
    OtroModelo { modelo: String },
    /// El modelo no cabe ahora. La frase es del reparto.
    Modelo { frase: String },
    /// El Mac tiene ocupada la memoria que pide el modelo, en décimas de GiB.
    Memoria { modelo: String, pide: u64 },
    /// Lo que suele pedir este proyecto al compilar y probar, y lo que queda, en décimas de GiB.
    Procesos { pide: u64, quedan: u64 },
    /// Otra tarea se ha quedado sin cupo en esa cuenta, o le piden entrar: hasta que se arregle no vale de nada empezar.
    Cuenta { programa: String },
    /// El Mac anda justo de memoria.
    Presion,
    /// No se ha podido calcular.
    SinSaber,
}

/// Qué espera de la persona.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
pub(crate) enum Que {
    Permiso,
    Pregunta,
    Cuenta,
    /// Su cuenta no da para más por ahora.
    Cupo {
        programa: String,
    },
    /// Se ha abierto y no dice nada: casi siempre pregunta si se confía en la carpeta.
    Arranque {
        programa: String,
    },
    /// Trabaja con la cuenta de la persona, y ella no ha dicho que pueda empezar solo.
    Empezar {
        programa: String,
        /// Por qué no ha podido ser cuando lo pidió.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        frase: Option<String>,
    },
    /// Quiere conectarse a un sitio de internet.
    Internet,
    /// Se descartó la tarea que iba antes.
    Descartada {
        tarea: String,
    },
}

/// Por qué se ha parado.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
pub(crate) enum Causa {
    /// La paró la persona.
    Pedida,
    /// Alguien cerró su programa sin que fallara.
    Cerrada,
    /// Se cerró solo, dos veces. Sin código si no se sabe cómo.
    Programa {
        salida: Option<u8>,
    },
    /// No ha llegado a abrirse, y por qué si se sabe.
    NoAbre {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        frase: Option<String>,
    },
    /// No se ha podido hacer su copia.
    Copia {
        fallo: String,
        frase: String,
    },
    /// El modelo falla también tras volver a intentarlo.
    Modelo,
    /// Lo mismo, con el servicio de un programa que trabaja con la cuenta de la persona.
    Servicio {
        programa: String,
    },
    /// Llevaba horas sin hacer nada, también al abrirla otra vez.
    Colgada,
    /// Un solo turno ha durado un día entero.
    NoAcaba,
    /// Lleva horas sin sitio para empezar, sin que se lo quite ninguna otra.
    NoEmpieza {
        frase: String,
    },
    /// Había que cerrar su programa y no ha habido manera.
    SinCerrar,
    Minutos,
    Tokens,
}

/// Lo que tiene que hacer la app.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "accion", rename_all = "snake_case")]
pub(crate) enum Accion {
    /// `tareas preparar <id>`: puede tardar.
    Preparar { id: String },
    /// Abrir una sesión del terminal con `tareas abrir <id>`.
    Abrir { id: String },
    /// Cerrar su sesión.
    Cerrar { id: String },
    /// `tareas repaso <id>`: hace el paso del repaso en el que está. Puede tardar.
    Repasar { id: String },
}

impl Fase {
    /// Tiene o va a tener una petición del modelo. La que pregunta por internet sigue sola en menos de un minuto, con respuesta o
    /// sin ella.
    fn ocupa(&self) -> bool {
        matches!(
            self,
            Self::Preparando { .. } | Self::Trabajando | Self::TeEspera { que: Que::Internet }
        )
    }

    /// Hay procesos suyos compilando o probando, o los va a haber.
    fn gasta(&self) -> bool {
        self.ocupa()
            || matches!(
                self,
                Self::Repasando {
                    paso: PasoRepaso::Probando | PasoRepaso::Leyendo(_)
                }
            )
    }

    /// Le ha dicho su cuenta que no: o no da para más, o hay que entrar.
    fn sin_cuenta(&self) -> bool {
        matches!(
            self,
            Self::TeEspera {
                que: Que::Cupo { .. } | Que::Cuenta
            }
        )
    }

    /// Ya no cambia sola.
    fn acabada(&self) -> bool {
        matches!(self, Self::EnCarpeta | Self::Descartada)
    }
}

impl Tarea {
    /// Una que acaba de pedir la persona.
    pub(crate) fn nueva(id: String, carpeta: String, modelo: String, ahora: u64) -> Self {
        Self {
            id,
            titulo: String::new(),
            encargo: String::new(),
            carpeta,
            modelo,
            programa: Programa::Omp,
            consentida: false,
            pulsada: true,
            copia: String::new(),
            tras: Vec::new(),
            turno: None,
            creada: ahora,
            fase: Fase::EnEspera {
                motivo: Motivo::Turno,
            },
            desde: ahora,
            topes: Topes::default(),
            ha_trabajado: false,
            reintentos: Reintentos::default(),
            quieta_desde: None,
            con_instrucciones: false,
            repaso_dicho: false,
            pedida: Pedida::default(),
            por_descartar: false,
            sin_sitio: 0,
            recados: Recados::default(),
            hablado: Hablado::default(),
            repaso: Repaso::default(),
            nuevo_desde: None,
            hasta_ahora: Vec::new(),
            comentarios: Vec::new(),
            avance: Avance::EnLaCarpeta,
            parte_de: None,
            llevada_con: None,
            al_cerrar: None,
            cerrando_desde: None,
            atascada_desde: None,
            mensajes: Vec::new(),
            quitada: None,
        }
    }

    /// El modelo que atiende ahora por ella y el pulso de quien le habla: el suyo o, en el repaso, el de quien lee.
    fn atiende<'a>(&'a self, visto: &'a conciliar::Visto) -> Option<(&'a str, Option<&'a Pulso>)> {
        if let Fase::Repasando {
            paso: PasoRepaso::Leyendo(quien),
        } = &self.fase
        {
            return Some((&quien.modelo, visto.pulso_del_repaso(self)));
        }
        // La que usa una cuenta no le pide nada a ningún modelo de este Mac.
        (!self.programa.es_de_cuenta() && self.ocupa(visto))
            .then(|| (self.modelo.as_str(), visto.pulso(self)))
    }

    /// Cuenta entre las que atiende su modelo. Si hace rato que no le pide nada, su cuidador ya lo ha soltado: guardarle el sitio
    /// dejaría que un programa colgado, o un servidor que no acaba, parase a todas las demás.
    fn ocupa(&self, visto: &conciliar::Visto) -> bool {
        // Preparándose, su plazo es otro.
        if !self.fase.ocupa() || matches!(self.fase, Fase::Preparando { .. }) {
            return self.fase.ocupa();
        }
        let pulso = visto.pulso(self);
        let ultima = pulso.map_or(0, |p| p.ultima_peticion);
        let desde = ultima.max(self.desde).max(visto.seguido_desde);
        pulso.is_some_and(|p| p.pidiendo) || visto.ahora.saturating_sub(desde) < SUELTA_S
    }

    /// Trabajaría con la cuenta de la persona sin que ella lo haya dicho.
    pub(super) fn sin_permiso(&self) -> bool {
        self.programa.es_de_cuenta() && !self.consentida
    }

    /// Ya había empezado y se cortó: vuelve antes que las que no han empezado.
    fn vuelve(&self) -> bool {
        self.reintentos != Reintentos::default() || self.recados.hay()
    }

    /// Pide que se abra su programa.
    fn abrir(&mut self, visto: &conciliar::Visto) -> Accion {
        self.pedida = Pedida {
            cuando: visto.ahora,
            antes: visto.pulso(self).map_or(0, |p| p.nacio),
        };
        Accion::Abrir {
            id: self.id.clone(),
        }
    }

    /// Pasa a otra fase. Seguir en la misma no reinicia la cuenta, aunque cambie el motivo de una espera.
    fn pasar(&mut self, fase: Fase, ahora: u64) {
        if std::mem::discriminant(&self.fase) != std::mem::discriminant(&fase) {
            self.desde = ahora;
            self.atascada_desde = None;
        }
        // Una que vuelve a tener algo que hacer tiene que verse.
        if !fase.acabada() {
            self.quitada = None;
        }
        self.fase = fase;
    }

    /// Ha acabado y no se repasa: queda por guardar.
    fn lista_sin_repasar(&mut self) -> Fase {
        self.repaso.por_guardar = true;
        self.repaso.intentos = 0;
        Fase::Lista { confirmada: false }
    }

    /// Está lista y falta su guardado.
    fn toca_guardar(&self) -> bool {
        self.repaso.por_guardar && matches!(self.fase, Fase::Lista { .. })
    }

    /// No se ha podido guardar cómo ha quedado. Si la persona ya la ha dado por buena, no hay nada que decirle.
    fn sin_guardar(&mut self, causa: Causa, ahora: u64) {
        self.repaso.por_guardar = false;
        self.repaso.olvidar();
        if self.fase != (Fase::Lista { confirmada: true }) {
            self.pasar(Fase::Parada { causa }, ahora);
        }
    }
}

/// La frase de un motivo, una causa o una espera: la da el catálogo de fallos, que ya va en los tres idiomas.
fn frase(que: &impl Serialize, prefijo: &str, idioma: &str) -> String {
    let datos = serde_json::to_value(que).unwrap_or_default();
    if let Some(hecha) = datos.get("frase").and_then(Value::as_str) {
        return hecha.to_owned();
    }
    let codigo = datos.get("codigo").and_then(Value::as_str).unwrap_or("");
    let clave = format!("{prefijo}_{codigo}");
    let Some(clave) = crate::textos::clave(&clave) else {
        return String::new();
    };
    let mut fallo = Fallo::nuevo(clave);
    for (nombre, valor) in datos.as_object().into_iter().flatten() {
        let valor = match (nombre.as_str(), valor.as_u64()) {
            ("pide" | "quedan", Some(decimas)) => Value::from(cifra(decimas, idioma)),
            _ => valor.clone(),
        };
        fallo = fallo.con(nombre, valor);
    }
    crate::textos::frase(&fallo, idioma)
}

/// Décimas como cifra con un decimal.
fn cifra(decimas: u64, idioma: &str) -> String {
    let coma = if idioma == "es" { ',' } else { '.' };
    format!("{}{coma}{}", decimas / 10, decimas % 10)
}
