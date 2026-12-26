//! Piezas comunes del núcleo Rust de Brida: rutas, almacenamiento, JSON con la forma de Python,
//! procesos, escritura atómica y cerrojos.
//!
//! Es la base de la migración del backend a Rust: no lleva producto, así
//! que ninguna pieza imprime ni lanza procesos por sí sola. Cada una devuelve su resultado
//! con `Result` y su causa tipada con [`Error`], para que las órdenes la gobiernen desde
//! afuera. Las rutas se resuelven de un [`Entorno`] inyectable y del almacenamiento configurado,
//! sin rutas fijas, igual que `backend/gestor_modelos/rutas.py`.

pub mod ajuste;
pub mod almacenamiento;
#[cfg(test)]
mod apoyo_pruebas;
pub mod argumentos;
mod atomico;
pub mod autoajuste;
pub mod cache_hf;
pub mod cantidades;
pub mod catalogo_magnitude;
mod cerrojo;
pub mod comparativa_motores;
pub mod conversaciones;
pub mod convivencia;
pub mod credenciales;
pub mod declaraciones;
pub mod disco;
mod entorno;
pub mod equipo_remoto;
mod error;
pub mod errores_internos;
pub mod estado;
pub mod estado_sistema;
pub mod frases;
pub mod gguf_cabecera;
pub mod hardware;
pub mod hf;
pub mod historial;
pub mod identidad;
pub mod idioma;
pub mod json_py;
pub mod libproc;
pub mod logs;
pub mod medidas;
pub mod memoria;
pub mod memoria_sistema;
pub mod modelo_metadatos;
pub mod modelo_omision;
pub mod montajes;
pub mod motores;
pub mod nombres_modelo;
pub mod panel;
pub mod perfiles;
pub mod pesos_estado;
mod posix;
pub mod primera_ejecucion;
mod procesos;
pub mod programas_ajenos;
pub mod puertos;
pub mod puertos_gestores;
pub mod recomendaciones;
pub mod registro_uso;
mod rutas;
pub mod servicios;
pub mod servicios_externos;
mod sistema;
pub mod sondas;
pub mod tabla_procesos;
pub mod util;

pub use atomico::{escribir, escribir_privado};
pub use cerrojo::Cerrojo;
pub use entorno::Entorno;
pub use error::Error;
pub use procesos::{Plazo, Salida, Terminado, con_espera, con_plazo, ejecutar};
pub use rutas::{Ajuste, NVME_NO_MONTADO, RutasBrida, ajustes_defecto, es_sensible, nombre_opaco};
