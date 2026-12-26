//! Con qué programa se hace un trabajo: OMP con un modelo de este Mac, o uno que la persona ya tiene con su propia cuenta.
//!
//! Los de cuenta se abren tal como los publica su dueño. Brida no entra en la cuenta, no lee sus claves y no elige otra.

use serde::{Deserialize, Serialize};

/// Quien hace el trabajo.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
#[expect(
    clippy::exhaustive_enums,
    reason = "añadir otro pide decidir cómo se abre, cómo se encierra y cómo cuenta lo que hace"
)]
pub enum Programa {
    /// OMP con un modelo de este Mac, encerrado por Brida.
    #[default]
    Omp,
    /// Claude Code, con la cuenta de la persona.
    Claude,
    /// Codex, con la cuenta de la persona.
    Codex,
}

impl Programa {
    /// Los que trabajan con una cuenta de la persona.
    pub const DE_CUENTA: [Self; 2] = [Self::Claude, Self::Codex];

    /// El trabajo sale a internet y lo paga la persona con su plan.
    #[must_use]
    pub fn es_de_cuenta(self) -> bool {
        self != Self::Omp
    }

    /// Su nombre, igual en todos los idiomas.
    #[must_use]
    pub fn nombre(self) -> &'static str {
        match self {
            Self::Omp => "OMP",
            Self::Claude => "Claude Code",
            Self::Codex => "Codex",
        }
    }

    /// El archivo que se ejecuta, y cómo se le llama en la línea de órdenes de Brida.
    #[must_use]
    pub fn orden(self) -> &'static str {
        match self {
            Self::Omp => "omp",
            Self::Claude => "claude",
            Self::Codex => "codex",
        }
    }

    /// El que se llama así en la línea de órdenes.
    #[must_use]
    pub fn de(orden: &str) -> Option<Self> {
        [Self::Omp, Self::Claude, Self::Codex]
            .into_iter()
            .find(|p| p.orden() == orden)
    }
}
