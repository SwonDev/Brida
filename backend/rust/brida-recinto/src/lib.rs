//! El recinto de una tarea: dónde escribe el agente, con quién habla y quién lo vigila mientras vive.
//!
//! `brida agentes ejecutar` ([`cuidador`]) abre el programa encerrado con [`perfil`], le da sus puertos ([`puertos`]) y es su
//! única salida a internet ([`paso`]), que pregunta por cada dominio ([`permisos`]).
//!
//! Se supone que el repositorio puede ser hostil y que el modelo puede obedecerle: aquí no se intenta detectar la mala
//! intención, se limita el daño.

mod cadena;
mod canal;
mod cuenta;
pub mod cuentas;
pub mod cuidador;
mod despierto;
pub mod destino;
pub mod herramientas;
mod lanzar;
mod lectura;
mod ocupados;
mod omp;
pub mod ordenes;
mod paso;
pub mod perfil;
pub mod permisos;
mod propios;
mod pruebas;
pub mod puertos;
mod recados;
mod reparto;
mod repaso;
mod reposo;
mod secreto;
mod suelta;
mod textos;

pub use omp::DIRECCION;
