//! El servidor MCP de Brida, por stdio.

pub(crate) mod brida;

use crate::Fila;

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("brida-mcp", None, brida::ejecutar)];
