//! Lo que hay que decirle al agente la próxima vez que se abra: la respuesta a una pregunta, unos arreglos o si ha acabado.
//!
//! Todo va por aquí y de una sola manera: la tarea vuelve a la cola y su programa retoma la conversación con el recado delante. Así
//! no importa si entretanto se cierra Brida, OMP o el Mac, ni que la persona conteste por la mañana. Sale una sola vez: queda dado
//! cuando el modelo recibe algo después de abrirse con él.

use serde::{Deserialize, Serialize};

use super::repaso::{Pega, Pruebas};

/// Algo que decirle.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
#[non_exhaustive]
pub enum Recado {
    /// Ha dejado de trabajar sin decir que ha acabado.
    HasAcabado,
    /// Lo que contesta la persona a una pregunta suya.
    Respuesta {
        /// Lo que preguntó.
        pregunta: String,
        /// Lo que le contesta.
        respuesta: String,
    },
    /// Lo que pide cambiar la persona tras mirar el resultado.
    Arreglos {
        /// Lo que dice en general.
        texto: String,
        /// Lo que dice de unas líneas o de un archivo.
        comentarios: Vec<Comentario>,
    },
    /// Lo que otra tarea del mismo proyecto quiere que sepa. No es de la persona.
    Mensaje {
        /// El título de esa tarea.
        de: String,
        /// Lo que dice.
        texto: String,
    },
    /// Sigue lo que empezó otro programa: sus cambios ya están en la copia.
    Relevo,
    /// La persona ha vuelto sus archivos a como estaban en un guardado anterior.
    Vuelto,
    /// Se le ha pasado lo que ha cambiado en la carpeta de la persona mientras trabajaba.
    PorUnir {
        /// Los que tienen las dos versiones dentro.
        archivos: Vec<String>,
        /// Los que chocaban y no se pueden escribir con las dos: están como los tiene la persona.
        de_la_carpeta: Vec<String>,
    },
    /// Lo que han encontrado las pruebas y el modelo que repasó.
    Repaso {
        /// Lo grave que ha visto quien repasó.
        pegas: Vec<Pega>,
        /// Las pruebas, si fallan.
        pruebas: Option<Pruebas>,
    },
}

impl Recado {
    fn es_mensaje(&self) -> bool {
        matches!(self, Self::Mensaje { .. })
    }
}

/// Lo que la persona escribe junto a unas líneas.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Comentario {
    /// El de la app: uno que ya se mandó no se repite.
    pub id: String,
    /// El archivo, desde la raíz de la copia.
    pub archivo: String,
    /// La primera línea. Sin ella habla del archivo entero.
    #[serde(default)]
    pub linea: Option<u32>,
    /// La última, si son varias.
    #[serde(default)]
    pub hasta: Option<u32>,
    /// Lo que decían esas líneas.
    #[serde(default)]
    pub cita: Option<String>,
    /// Lo que pide.
    pub texto: String,
}

/// Un recado y si ya se ha abierto su programa con él.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Pendiente {
    pub(crate) recado: Recado,
    /// Las peticiones que llevaba hechas al modelo cuando se abrió con él.
    #[serde(default)]
    dado: Option<u64>,
}

/// Si el agente se acuerda de lo que se le ha dicho.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Conversacion {
    Guardada,
    /// Se cortó antes de la primera respuesta: al abrirse empieza otra.
    SinGuardar,
}

/// Los que tiene una tarea.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub(crate) struct Recados(Vec<Pendiente>);

impl Recados {
    pub(crate) fn poner(&mut self, recado: Recado) {
        // Volver atrás tres veces seguidas es decírselo una.
        if !self
            .0
            .iter()
            .any(|p| p.dado.is_none() && p.recado == recado)
        {
            self.0.push(Pendiente { recado, dado: None });
        }
    }

    /// Queda alguno con el que no se ha abierto su programa y por el que hay que abrirlo.
    pub(crate) fn hay(&self) -> bool {
        self.nuevos().any(|r| !r.es_mensaje())
    }

    /// Otra tarea le ha dicho algo que aún no ha leído. No basta para volver a abrir una que ya ha acabado.
    pub(crate) fn hay_mensajes(&self) -> bool {
        self.nuevos().any(Recado::es_mensaje)
    }

    fn nuevos(&self) -> impl Iterator<Item = &Recado> {
        self.0
            .iter()
            .filter(|p| p.dado.is_none())
            .map(|p| &p.recado)
    }

    /// Ha acabado un turno: los que tenía delante están leídos.
    pub(crate) fn leidos(&mut self) {
        self.0.retain(|p| p.dado.is_none());
    }

    /// Los primeros `leidos` mensajes de las demás ya los ha leído él.
    pub(crate) fn sin_los_leidos(&mut self, leidos: usize, recibidos: usize) {
        let por_leer = recibidos.saturating_sub(leidos);
        let hay = self.0.iter().filter(|p| p.recado.es_mensaje()).count();
        let mut sobran = hay.saturating_sub(por_leer);
        self.0.retain(|p| {
            let quitar = sobran > 0 && p.recado.es_mensaje();
            sobran -= usize::from(quitar);
            !quitar
        });
    }

    /// Los que van al abrirse ahora, con las peticiones que lleva hechas. Los que ya le llegaron no se repiten, aunque se cortara
    /// después. Si su conversación no ha llegado a guardarse, van todos otra vez.
    pub(crate) fn dar(&mut self, peticiones: u64, conversacion: Conversacion) -> Vec<Recado> {
        self.0.retain(|p| {
            conversacion == Conversacion::SinGuardar || p.dado.is_none_or(|n| peticiones <= n)
        });
        for pendiente in &mut self.0 {
            pendiente.dado = Some(peticiones);
        }
        self.0.iter().map(|p| p.recado.clone()).collect()
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn un_recado_sale_una_vez_aunque_su_programa_se_corte_antes_o_despues_de_leerlo() {
        let mut recados = Recados::default();
        recados.poner(Recado::HasAcabado);
        assert!(recados.hay());
        assert_eq!(recados.dar(5, Conversacion::Guardada), [Recado::HasAcabado]);
        assert!(!recados.hay(), "ya va con él");
        // Se cerró sin que el modelo recibiera nada: se le vuelve a dar.
        assert_eq!(recados.dar(5, Conversacion::Guardada), [Recado::HasAcabado]);
        // Lo recibió, pero se cortó antes de que su conversación se guardara.
        assert_eq!(
            recados.dar(6, Conversacion::SinGuardar),
            [Recado::HasAcabado]
        );
        // Llegó y luego se cortó.
        assert_eq!(recados.dar(7, Conversacion::Guardada), []);
        recados.poner(Recado::HasAcabado);
        recados.dar(7, Conversacion::Guardada);
        recados.leidos();
        assert_eq!(recados, Recados::default());
    }
}
