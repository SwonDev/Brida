//! Lo que la persona contesta o pide de una tarea que ya ha trabajado, y las tareas en cadena.

use std::path::Path;

use serde::Deserialize;
use serde_json::{Value, json};

use super::guardar::{Abierto, Libro, objeto};
use super::ordenes::{Tareas, nombre_de, poner_tras};
use super::recado::{Comentario, Recado};
use super::repaso::PasoRepaso;
use super::{Avance, Fase, Tarea};
use crate::almacen::{Almacen, lugar};
use crate::canal::{Canal, limpio};
use crate::fallo::{Fallo, Hecho};
use crate::repasos;

/// Lo más largo que puede ser lo que se le dice al agente de una vez.
const TOPE: usize = 100_000;

/// Qué se quiere de lo dicho para una carpeta.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum DeProyecto {
    Ver,
    Poner,
}

impl Tareas<'_> {
    /// Contesta a una pregunta del agente. Con la última, vuelve a la cola y sigue la misma conversación.
    pub(super) fn contestar_pregunta(&self, id: &str, texto: &str) -> Hecho<Value> {
        #[derive(Deserialize)]
        struct Contesta {
            pregunta: u64,
            respuesta: String,
        }
        let contesta: Contesta =
            serde_json::from_value(objeto(texto)?).map_err(|_| Fallo::nuevo("entrada"))?;
        let respuesta = limpio(&contesta.respuesta, TOPE);
        if respuesta.is_empty() {
            return Err(Fallo::nuevo("entrada"));
        }
        let copia = Libro::leer(&self.rutas)?.tarea(id)?.copia.clone();
        let canal = Canal::leer(&lugar(&self.rutas, &copia)?.copia);
        self.cambiar(id, |t, ahora| {
            t.que_siga()?;
            // Se contestan por orden: contestar a una deja atrás las de antes.
            let pregunta = canal
                .preguntas
                .iter()
                .find(|p| p.id == contesta.pregunta && p.id > t.hablado.contestadas)
                .ok_or_else(|| Fallo::nuevo("no_hay_pregunta"))?;
            t.hablado.contestadas = pregunta.id;
            let recado = Recado::Respuesta {
                pregunta: pregunta.texto.clone(),
                respuesta,
            };
            t.hasta_ahora.push(recado.clone());
            t.pulsada = true;
            // Si aún trabaja, se le da al acabar el turno. Si se cerró su programa, contestar es pedirle que siga.
            if pregunta.id < canal.ultima || t.fase.en_su_programa() {
                t.recados.poner(recado);
            } else {
                t.decir(recado, ahora);
            }
            Ok(())
        })
    }

    /// «Pedir arreglos»: todos juntos, y ninguno dos veces.
    pub(super) fn arreglos(&self, id: &str, texto: &str) -> Hecho<Value> {
        #[derive(Deserialize)]
        struct Pide {
            #[serde(default)]
            texto: String,
            #[serde(default)]
            comentarios: Vec<Comentario>,
        }
        let pide: Pide =
            serde_json::from_value(objeto(texto)?).map_err(|_| Fallo::nuevo("entrada"))?;
        let texto = limpio(&pide.texto, TOPE);
        let tarea = Libro::leer(&self.rutas)?.tarea(id)?.clone();
        tarea.que_siga()?;
        if matches!(tarea.fase, Fase::EnEspera { .. } | Fase::Preparando { .. })
            && lugar(&self.rutas, &tarea.copia).is_err()
        {
            return Err(Fallo::nuevo("ahora_no"));
        }
        let guardado = repasos::guardar(&self.rutas, &tarea.copia)?;
        let ultima = Canal::leer(&lugar(&self.rutas, &tarea.copia)?.copia).ultima;
        self.cambiar(id, |t, ahora| {
            t.que_siga()?;
            let mut nuevos = pide.comentarios;
            nuevos.retain(|c| !t.comentarios.contains(&c.id) && !c.texto.trim().is_empty());
            let largo: usize = nuevos
                .iter()
                .map(|c| c.texto.len() + c.cita.as_ref().map_or(0, String::len))
                .sum();
            if texto.is_empty() && nuevos.is_empty() {
                return Err(Fallo::nuevo("nada_que_pedir"));
            }
            if largo > TOPE {
                return Err(Fallo::nuevo("encargo"));
            }
            t.comentarios.extend(nuevos.iter().map(|c| c.id.clone()));
            t.nuevo_desde = Some(guardado);
            t.repaso.vueltas = 0;
            let recado = Recado::Arreglos {
                texto,
                comentarios: nuevos,
            };
            t.hasta_ahora.push(recado.clone());
            t.pulsada = true;
            if t.fase.en_su_programa() {
                t.recados.poner(recado);
            } else {
                // Lo que preguntara lo deja atrás la persona al pedir otra cosa.
                t.hablado.contestadas = ultima;
                t.decir(recado, ahora);
            }
            Ok(())
        })
    }

    /// Repasa ahora, aunque ya se hubiera hecho o no se quisiera.
    pub(super) fn repasar(&self, id: &str) -> Hecho<Value> {
        self.cambiar(id, |t, ahora| {
            t.que_siga()?;
            if !matches!(t.fase, Fase::Lista { .. }) {
                return Err(Fallo::nuevo("ahora_no"));
            }
            t.repaso.olvidar();
            t.repaso.vueltas = 0;
            t.repaso.intentos = 0;
            t.repaso.por_guardar = false;
            let paso = PasoRepaso::PorProbar { motivo: None };
            t.pasar(Fase::Repasando { paso }, ahora);
            Ok(())
        })
    }

    /// Cómo se comprueba lo que se haga en una carpeta: con qué orden y si se repasa.
    pub(super) fn proyecto(&self, que: DeProyecto, texto: &str) -> Hecho<Value> {
        let pide = objeto(texto)?;
        let ruta = pide["carpeta"]
            .as_str()
            .ok_or_else(|| Fallo::nuevo("entrada"))?;
        let nombre = nombre_de(&self.taller()?.carpeta(Path::new(ruta))?);
        let mut suya = Libro::leer(&self.rutas)?
            .carpetas
            .get(&nombre)
            .cloned()
            .unwrap_or_default();
        if que == DeProyecto::Poner {
            // Lo que no se dice se queda como estaba; `null` lo quita.
            if let Some(pruebas) = pide.get("pruebas") {
                let orden = pruebas.as_str().map(|p| limpio(p, 2_000));
                suya.pruebas = orden.filter(|p| !p.is_empty());
            }
            if let Some(quiere) = pide.get("con_repaso") {
                suya.con_repaso = quiere.as_bool();
            }
            let mut abierto = Abierto::tomar(&self.rutas)?;
            abierto.libro.carpetas.insert(nombre.clone(), suya.clone());
            abierto.guardar()?;
        }
        Ok(json!({
            "carpeta": nombre,
            "pruebas": suya.pruebas,
            "con_repaso": suya.con_repaso.unwrap_or(true),
        }))
    }

    /// Pone detrás de cuáles va y si sigue sola: entonces va detrás de una, en la misma carpeta, y empieza desde su copia.
    pub(super) fn poner_tras(
        &self,
        libro: &mut Libro,
        id: &str,
        otras: &[String],
        avance: Avance,
    ) -> Hecho<()> {
        if avance == Avance::Sola {
            let [otra] = otras else {
                return Err(Fallo::nuevo("sola_con_varias"));
            };
            let (suya, mia) = (&libro.tarea(otra)?.carpeta, &libro.tarea(id)?.carpeta);
            if suya != mia {
                let taller = self.taller()?;
                let raiz = |carpeta: &str| {
                    let raiz = taller.carpeta(Path::new(carpeta))?.raiz;
                    Hecho::Ok(Almacen::raiz_de(&self.rutas, &raiz))
                };
                if raiz(suya)? != raiz(mia)? {
                    return Err(Fallo::nuevo("sola_en_otra_carpeta"));
                }
            }
        }
        poner_tras(libro, id, otras)?;
        libro.tarea_mut(id)?.avance = avance;
        Ok(())
    }

    /// Las tareas cuyo trabajo va entero dentro de la copia de esta: la anterior de su cadena, y la anterior a esa. La que haya
    /// seguido cambiando después no está entera, y se queda como estaba.
    pub(super) fn incluidas(&self, tarea: &Tarea) -> Vec<String> {
        let Ok(libro) = Libro::leer(&self.rutas) else {
            return Vec::new();
        };
        let mut incluidas = Vec::new();
        let mut actual = tarea.clone();
        while let Some(anterior) = actual.parte_de.as_deref().and_then(|a| libro.tarea(a).ok()) {
            if anterior.fase.acabada()
                || incluidas.contains(&anterior.id)
                || !self.esta_entera(&actual, anterior)
            {
                break;
            }
            incluidas.push(anterior.id.clone());
            actual = anterior.clone();
        }
        incluidas
    }

    fn esta_entera(&self, hija: &Tarea, anterior: &Tarea) -> bool {
        let sigue = || -> Hecho<bool> {
            let taller = self.taller()?;
            let madre = taller.abrir_sin_acabar(&hija.copia)?.copia.madre;
            let Some(madre) = madre.filter(|m| m.copia == anterior.copia) else {
                return Ok(false);
            };
            taller
                .abrir_sin_acabar(&anterior.copia)?
                .sigue_en(&madre.commit)
        };
        sigue().unwrap_or(false)
    }
}

impl Fase {
    /// Su programa está a lo suyo: lo que haya que decirle espera a que acabe el turno.
    fn en_su_programa(&self) -> bool {
        matches!(
            self,
            Self::Preparando { .. } | Self::Trabajando | Self::EnEspera { .. }
        )
    }
}
