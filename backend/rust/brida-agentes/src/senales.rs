//! Lo que cuenta de sí mismo un programa que trabaja con la cuenta de la persona.
//!
//! OMP lo dice en su terminal. Claude Code y Codex llaman a una orden cuando empiezan, piden permiso o acaban (sus *hooks*), y esa
//! orden es `brida agentes aviso`. Lo que llega se apunta junto a la copia: aquí solo queda en qué está, cuál es su conversación y
//! cuánto ha gastado. Ni lo que se le pide ni lo que contesta.

use std::path::{Path, PathBuf};

use brida_nucleo::{Cerrojo, Error, util};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::canal::limpio;
use crate::programa::Programa;

/// Lo largo que puede ser lo que se enseña de lo que pide.
const TOPE_FRASE: usize = 300;
/// Los trabajos en segundo plano que no hay que esperar: un servidor de prueba no acaba nunca.
const NO_SE_ESPERAN: [&str; 2] = ["shell", "monitor"];

/// En qué está.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
#[non_exhaustive]
pub enum EnQue {
    /// Aún no ha dicho nada desde que se abrió. Suele estar preguntando algo: si se confía en la carpeta, o que se entre.
    #[default]
    Abriendo,
    /// Abierto y sin nada que hacer.
    Libre,
    /// A lo suyo.
    Trabajando,
    /// Ha acabado su turno.
    Terminado,
    /// La persona le ha cortado.
    Interrumpido,
    /// Pide permiso para algo.
    EsperaPermiso,
    /// Pregunta algo en su terminal.
    EsperaPregunta,
    /// Pide que se entre en la cuenta.
    EsperaCuenta,
    /// La cuenta no da para más por ahora.
    SinCupo,
    /// Su servicio falla.
    Error,
}

/// Lo que se sabe de él.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
#[non_exhaustive]
pub struct Senales {
    /// De quién es. Lo que contaba otro no vale para este.
    pub programa: Programa,
    /// En qué está.
    pub en: EnQue,
    /// Desde cuándo.
    pub desde: u64,
    /// Qué pide, o qué dice su servicio, con sus palabras. Se borra en cuanto sigue.
    pub frase: Option<String>,
    /// Los encargos que ha recibido.
    pub turnos: u64,
    /// El identificador que él le da a la conversación.
    pub conversacion: Option<String>,
    /// Donde él la guarda. Brida solo mira si está.
    pub registro: Option<PathBuf>,
    /// Los tokens que dice haber escrito, si lo dice.
    pub tokens: Option<u64>,
}

impl Senales {
    fn archivo(carpeta: &Path) -> PathBuf {
        carpeta.join("senales.json")
    }

    /// Lo último que se sabe del que trabaja en `carpeta`.
    #[must_use]
    pub fn leer(carpeta: &Path) -> Option<Self> {
        serde_json::from_value(util::leer_json(&Self::archivo(carpeta))?).ok()
    }

    /// Cambia lo apuntado. Dos avisos a la vez van uno detrás de otro.
    fn cambiar(carpeta: &Path, cambio: impl FnOnce(&mut Self)) -> Result<(), Error> {
        let archivo = Self::archivo(carpeta);
        let _turno = Cerrojo::tomar(&archivo.with_extension("lock"))?;
        let mut suyas = Self::leer(carpeta).unwrap_or_default();
        cambio(&mut suyas);
        let datos = serde_json::to_value(&suyas)
            .map_err(|causa| Error::io("escribir lo que dice el programa", causa.into()))?;
        util::guardar_json(&archivo, &datos, None)
    }

    /// Se va a abrir. Conserva la conversación si la última era suya.
    ///
    /// # Errors
    ///
    /// `Io` si no se puede escribir en la carpeta.
    pub fn abrir(carpeta: &Path, programa: Programa, ahora: u64) -> Result<(), Error> {
        Self::cambiar(carpeta, |suyas| {
            if suyas.programa != programa {
                *suyas = Self {
                    programa,
                    turnos: suyas.turnos,
                    ..Self::default()
                };
            }
            suyas.pasar(EnQue::Abriendo, None, ahora);
        })
    }

    /// Apunta un aviso del programa.
    ///
    /// # Errors
    ///
    /// `Io` si no se puede escribir en la carpeta.
    pub fn avisar(
        carpeta: &Path,
        programa: Programa,
        aviso: &Value,
        ahora: u64,
    ) -> Result<(), Error> {
        Self::cambiar(carpeta, |suyas| {
            // Uno que se quedó de antes no habla por el de ahora.
            if suyas.programa == programa {
                suyas.apuntar(aviso, ahora);
            }
        })
    }

    /// Su conversación, si ha llegado a guardarla: es con la que se vuelve a abrir.
    #[must_use]
    pub fn guardada(&self, programa: Programa) -> Option<&str> {
        let registro = self.registro.as_ref()?;
        let esta = registro
            .metadata()
            .is_ok_and(|m| m.is_file() && m.len() > 0);
        (esta && self.programa == programa)
            .then_some(self.conversacion.as_deref())
            .flatten()
    }

    fn pasar(&mut self, en: EnQue, frase: Option<&str>, ahora: u64) {
        if self.en != en {
            self.desde = ahora;
        }
        self.en = en;
        self.frase = frase
            .map(|f| {
                limpio(
                    &f.split_whitespace().collect::<Vec<_>>().join(" "),
                    TOPE_FRASE,
                )
            })
            .filter(|f| !f.is_empty());
    }

    fn apuntar(&mut self, aviso: &Value, ahora: u64) {
        let texto = |clave: &str| aviso[clave].as_str().filter(|t| !t.is_empty());
        // Lo que haga un ayudante suyo no cambia en qué conversación está.
        if aviso["agent_id"].is_null() {
            if let Some(id) = texto("session_id").filter(|id| es_identificador(id)) {
                self.conversacion = Some(id.to_owned());
            }
            if let Some(registro) = texto("transcript_path") {
                self.registro = Some(PathBuf::from(registro)).filter(|r| r.is_absolute());
            }
        }
        match texto("hook_event_name").unwrap_or_default() {
            // Codex lo dice al recibir el encargo, justo antes de ponerse.
            "SessionStart" if self.en == EnQue::Abriendo => self.pasar(EnQue::Libre, None, ahora),
            "UserPromptSubmit" => {
                self.turnos += 1;
                self.pasar(EnQue::Trabajando, None, ahora);
            }
            "PreModelRequest" | "PostToolUse" | "PostToolUseFailure" => {
                self.pasar(EnQue::Trabajando, None, ahora);
            }
            // Solo se escucha de las herramientas con las que pregunta.
            "PreToolUse" => self.pasar(EnQue::EsperaPregunta, None, ahora),
            "PermissionRequest" => {
                let en = if pregunta_con(texto("tool_name")) {
                    EnQue::EsperaPregunta
                } else {
                    EnQue::EsperaPermiso
                };
                self.pasar(en, que_pide(aviso).as_deref(), ahora);
            }
            "Notification" => match texto("notification_type").unwrap_or_default() {
                // Llega unos segundos después de pedirlo: lo que ya se sabía dice más.
                "permission_prompt" if self.en == EnQue::Trabajando => {
                    self.pasar(EnQue::EsperaPermiso, texto("message"), ahora);
                }
                "elicitation_dialog" | "elicitation_url_dialog" => {
                    self.pasar(EnQue::EsperaPregunta, texto("message"), ahora);
                }
                _ => {}
            },
            "Stop" if !espera_a_los_suyos(aviso) => self.pasar(EnQue::Terminado, None, ahora),
            "Interrupt" => self.pasar(EnQue::Interrumpido, None, ahora),
            "StopFailure" => {
                let en = match texto("error").unwrap_or_default() {
                    "rate_limit" | "billing_error" | "account_on_hold" => EnQue::SinCupo,
                    "authentication_failed"
                    | "oauth_org_not_allowed"
                    | "cloud_credential_error" => EnQue::EsperaCuenta,
                    _ => EnQue::Error,
                };
                let dicho = texto("last_assistant_message").or(texto("error_details"));
                self.pasar(en, dicho, ahora);
            }
            "PostModelRequest" => self.tras_la_peticion(aviso, ahora),
            _ => {}
        }
    }

    /// Cómo ha ido una petición de Codex a su servicio. Es el único sitio donde dice que se ha quedado sin cupo.
    fn tras_la_peticion(&mut self, aviso: &Value, ahora: u64) {
        if let Some(escritos) = aviso["token_usage"]["output_tokens"].as_u64() {
            *self.tokens.get_or_insert(0) += escritos;
        }
        if aviso["status"] != "failed" {
            return;
        }
        let dicho = aviso["error"].as_str().unwrap_or_default();
        let minusculas = dicho.to_lowercase();
        let dice = |partes: &[&str]| partes.iter().any(|p| minusculas.contains(p));
        let en = if dice(&["usage limit", "quota", "out of credits", "spend cap"]) {
            EnQue::SinCupo
        } else if dice(&["401", "unauthorized", "log in", "sign in", "refresh token"]) {
            EnQue::EsperaCuenta
        } else {
            EnQue::Error
        };
        self.pasar(en, Some(dicho), ahora);
    }
}

/// Con esa forma no puede pasar por una opción al volver a abrirlo.
fn es_identificador(id: &str) -> bool {
    id.len() <= 64
        && id.starts_with(|c: char| c.is_ascii_alphanumeric())
        && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

fn pregunta_con(herramienta: Option<&str>) -> bool {
    herramienta.is_some_and(|h| ["AskUserQuestion", "ExitPlanMode"].contains(&h))
}

/// Lo que quiere hacer, en una línea: la orden o el archivo, y si no la herramienta.
fn que_pide(aviso: &Value) -> Option<String> {
    let entrada = &aviso["tool_input"];
    ["command", "file_path", "url", "description"]
        .iter()
        .find_map(|clave| entrada[*clave].as_str())
        .or_else(|| aviso["tool_name"].as_str())
        .map(str::to_owned)
}

/// Ha parado, pero volverá solo cuando acabe algo que ha dejado en marcha.
fn espera_a_los_suyos(aviso: &Value) -> bool {
    let suyos = aviso["background_tasks"].as_array().into_iter().flatten();
    suyos
        .filter_map(|t| t["type"].as_str())
        .any(|tipo| !NO_SE_ESPERAN.contains(&tipo))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn tras(avisos: &[Value]) -> Senales {
        let mut suyas = Senales::default();
        for (n, aviso) in (1_u64..).zip(avisos) {
            suyas.apuntar(aviso, n);
        }
        suyas
    }

    fn aviso(nombre: &str, mas: Value) -> Value {
        let mut aviso = json!({ "hook_event_name": nombre, "session_id": "a-1", "transcript_path": "/x/a.jsonl" });
        if let (Some(aviso), Value::Object(mas)) = (aviso.as_object_mut(), mas) {
            aviso.extend(mas);
        }
        aviso
    }

    #[test]
    fn un_turno_de_principio_a_fin() {
        let empieza = aviso("SessionStart", json!({ "source": "startup" }));
        let encargo = aviso("UserPromptSubmit", json!({ "prompt": "algo secreto" }));
        let permiso = aviso(
            "PermissionRequest",
            json!({ "tool_name": "Bash", "tool_input": { "command": "curl\n x.es" } }),
        );
        let usada = aviso("PostToolUse", json!({}));
        let acaba = aviso("Stop", json!({ "last_assistant_message": "algo secreto" }));
        let todos = [empieza, encargo, permiso, usada, acaba];
        for (n, en) in [
            (1, EnQue::Libre),
            (2, EnQue::Trabajando),
            (3, EnQue::EsperaPermiso),
            (4, EnQue::Trabajando),
            (5, EnQue::Terminado),
        ] {
            let suyas = tras(&todos[..n]);
            assert_eq!(suyas.en, en, "{n}");
            assert_eq!(suyas.frase.is_some(), n == 3, "{n}");
        }
        let suyas = tras(&todos);
        assert_eq!(
            (suyas.turnos, suyas.conversacion.as_deref()),
            (1, Some("a-1"))
        );
        assert_eq!(tras(&todos[..3]).frase.as_deref(), Some("curl x.es"));
        let guardado = serde_json::to_string(&suyas).expect("JSON");
        assert!(
            !guardado.contains("secreto"),
            "guarda lo que se dijo: {guardado}"
        );
    }

    #[test]
    fn sin_cupo_sin_sesion_y_con_el_servicio_caido_no_son_lo_mismo() {
        let falla = |error: &str| {
            tras(&[aviso(
                "StopFailure",
                json!({ "error": error, "last_assistant_message": "Se acabó" }),
            )])
        };
        for (error, en) in [
            ("rate_limit", EnQue::SinCupo),
            ("billing_error", EnQue::SinCupo),
            ("authentication_failed", EnQue::EsperaCuenta),
            ("server_error", EnQue::Error),
            ("uno nuevo", EnQue::Error),
        ] {
            assert_eq!(falla(error).en, en, "{error}");
            assert_eq!(falla(error).frase.as_deref(), Some("Se acabó"));
        }
        let peticion = |error: &str| {
            tras(&[aviso(
                "PostModelRequest",
                json!({ "status": "failed", "error": error, "token_usage": null }),
            )])
            .en
        };
        assert_eq!(
            peticion("You’ve hit your usage limit. Try again at 3:05 PM."),
            EnQue::SinCupo
        );
        assert_eq!(
            peticion("unexpected status 401 Unauthorized"),
            EnQue::EsperaCuenta
        );
        assert_eq!(
            peticion("stream disconnected before completion"),
            EnQue::Error
        );
        let bien =
            json!({ "status": "completed", "error": null, "token_usage": { "output_tokens": 40 } });
        let dos = tras(&[
            aviso("PostModelRequest", bien.clone()),
            aviso("PostModelRequest", bien),
        ]);
        assert_eq!((dos.en, dos.tokens), (EnQue::Abriendo, Some(80)));
        assert_eq!(tras(&[aviso("Stop", json!({}))]).tokens, None, "no lo dice");
    }

    #[test]
    fn no_ha_acabado_si_vuelve_solo_ni_espera_por_un_servidor() {
        let encargo = aviso("UserPromptSubmit", json!({}));
        let para = |tipo: &str| {
            let acaba = aviso(
                "Stop",
                json!({ "background_tasks": [{ "id": "1", "type": tipo }] }),
            );
            tras(&[encargo.clone(), acaba]).en
        };
        assert_eq!(para("subagent"), EnQue::Trabajando);
        assert_eq!(para("shell"), EnQue::Terminado);
    }

    /// El identificador acaba en su línea de órdenes, y puede venir de lo que diga un repositorio.
    #[test]
    fn un_identificador_no_puede_ser_una_opcion_ni_el_de_un_ayudante() {
        let raro = json!({ "session_id": "--yolo", "hook_event_name": "Stop" });
        assert_eq!(tras(&[raro]).conversacion, None);
        let ayudante = aviso(
            "PostToolUse",
            json!({ "session_id": "b-2", "agent_id": "x" }),
        );
        assert_eq!(
            tras(&[aviso("SessionStart", json!({})), ayudante])
                .conversacion
                .as_deref(),
            Some("a-1")
        );
    }

    #[test]
    fn la_conversacion_solo_vale_si_esta_guardada_y_es_del_mismo() {
        let base = std::env::temp_dir().join(format!("brida-senales-{}", std::process::id()));
        std::fs::create_dir_all(&base).expect("carpeta");
        let registro = base.join("a.jsonl");
        Senales::abrir(&base, Programa::Claude, 1).expect("se apunta");
        let empieza = json!({ "hook_event_name": "SessionStart", "session_id": "a-1", "transcript_path": registro });
        Senales::avisar(&base, Programa::Claude, &empieza, 2).expect("se apunta");
        let ahora = || Senales::leer(&base).expect("hay");
        assert_eq!(
            ahora().guardada(Programa::Claude),
            None,
            "aún no la ha escrito"
        );
        std::fs::write(&registro, "{}\n").expect("archivo");
        assert_eq!(ahora().guardada(Programa::Claude), Some("a-1"));
        assert_eq!(ahora().guardada(Programa::Codex), None);
        Senales::avisar(
            &base,
            Programa::Codex,
            &json!({ "hook_event_name": "Stop" }),
            3,
        )
        .expect("se tira");
        assert_eq!(ahora().en, EnQue::Libre, "habla otro");
        Senales::abrir(&base, Programa::Codex, 4).expect("se apunta");
        assert_eq!((ahora().en, ahora().conversacion), (EnQue::Abriendo, None));
        std::fs::remove_dir_all(&base).expect("se quita");
    }
}
