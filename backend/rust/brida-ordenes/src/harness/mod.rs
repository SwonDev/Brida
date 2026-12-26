//! Guardas comunes de los programas de programación (antes el módulo `harness_mantenimiento` de Python) y los
//! procesos hijos con plazo.

pub(crate) mod mantenimiento;
pub(crate) mod proceso;

pub(crate) use mantenimiento::{Aplazamiento, en_uso, intentar_candado};
pub(crate) use proceso::{FalloHijo, corre};
