//! `brida_mcp/areas.py`: qué herramientas ve el modelo en cada momento.
//!
//! El catálogo entero no cabe en el contexto de un modelo local, y elegir entre cien herramientas
//! falla más que elegir entre veinte. El modelo ve siempre las del núcleo y las de una sola área;
//! `abrir_area` cambia de área y el servidor avisa al harness de que la lista cambió. El área
//! decide lo que se enseña, nunca lo que se permite: de eso se encargan el nivel, la firma y la
//! lista de la persona.

use std::cell::RefCell;
use std::collections::HashSet;

use serde_json::{Value, json};

use super::nucleo::ErrorHerramienta;

const NUCLEO: &str = "nucleo";
const ABRIR: &str = "abrir_area";
/// Lo lee el modelo con la lista ya cambiada: sin decírselo, alguno espera a otro mensaje para usarlas.
const LISTAS: &str = "Ya las tienes: llama ahora a la que haga falta.";
/// Con una persona que usa pocas herramientas no hace falta abrir nada: caben todas a la vez.
const MAX_DIRECTAS: usize = 12;

/// `Areas`: el área de cada herramienta y las que permite la persona (`None`, todas).
#[derive(Debug)]
pub(super) struct Areas {
    por_herramienta: Vec<(String, String)>,
    permitidas: Option<HashSet<String>>,
    directas: bool,
    abierta: RefCell<Option<String>>,
    retenida: RefCell<Option<String>>,
    anunciadas: RefCell<HashSet<String>>,
}

impl Areas {
    pub(super) fn new(
        por_herramienta: Vec<(String, String)>,
        permitidas: Option<HashSet<String>>,
    ) -> Self {
        let mut nuevas = Self {
            por_herramienta,
            permitidas,
            directas: false,
            abierta: RefCell::default(),
            retenida: RefCell::default(),
            anunciadas: RefCell::default(),
        };
        let fuera = nuevas
            .por_herramienta
            .iter()
            .filter(|(nombre, area)| area != NUCLEO && nuevas.permitida(nombre))
            .count();
        nuevas.directas = nuevas.permitidas.is_some() && fuera <= MAX_DIRECTAS;
        nuevas.anunciadas = RefCell::new(nuevas.visibles());
        nuevas
    }

    /// `abrir_area` no actúa sobre nada: la persona no tiene que elegirla.
    pub(super) fn permitida(&self, nombre: &str) -> bool {
        nombre == ABRIR
            || self
                .permitidas
                .as_ref()
                .is_none_or(|permitidas| permitidas.contains(nombre))
    }

    fn area_de(&self, nombre: &str) -> Option<&str> {
        self.por_herramienta
            .iter()
            .find(|(suya, _)| suya == nombre)
            .map(|(_, area)| area.as_str())
    }

    pub(super) fn visible(&self, nombre: &str) -> bool {
        if !self.permitida(nombre) {
            return false;
        }
        if nombre == ABRIR {
            return !self.directas;
        }
        let area = self.area_de(nombre).unwrap_or(NUCLEO);
        self.directas
            || area == NUCLEO
            || self.abierta.borrow().as_deref() == Some(area)
            || self.retenida.borrow().as_deref() == Some(nombre)
    }

    /// Cambia el área abierta y dice qué herramientas trae.
    ///
    /// # Errors
    ///
    /// Si la persona no permite ninguna herramienta de esa área.
    pub(super) fn abrir(&self, area: &str) -> Result<Value, ErrorHerramienta> {
        let nombres: Vec<&str> = self
            .por_herramienta
            .iter()
            .filter(|(nombre, suya)| suya == area && self.permitida(nombre))
            .map(|(nombre, _)| nombre.as_str())
            .collect();
        if nombres.is_empty() {
            return Err(ErrorHerramienta::vetado(
                "esta conversación no puede usar las herramientas de esa área",
            ));
        }
        *self.abierta.borrow_mut() = Some(area.to_owned());
        Ok(json!({"area": area, "herramientas": nombres, "aviso": LISTAS}))
    }

    /// Mantiene a la vista la herramienta que espera a la persona, sin el resto de su área: el
    /// modelo tiene que repetirla.
    pub(super) fn retener(&self, nombre: Option<String>) {
        self.retenida.replace(nombre);
    }

    /// Si la lista cambió desde la última vez que se preguntó.
    pub(super) fn consumir_cambio(&self) -> bool {
        let ahora = self.visibles();
        let antes = self.anunciadas.replace(ahora);
        antes != *self.anunciadas.borrow()
    }

    fn visibles(&self) -> HashSet<String> {
        self.por_herramienta
            .iter()
            .map(|(nombre, _)| nombre)
            .filter(|nombre| self.visible(nombre))
            .cloned()
            .collect()
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn areas(permitidas: Option<&[&str]>) -> Areas {
        let mut todas = vec![
            ("estado".to_owned(), NUCLEO.to_owned()),
            (ABRIR.to_owned(), NUCLEO.to_owned()),
            ("cargar".to_owned(), "modelos".to_owned()),
            ("descargar".to_owned(), "modelos".to_owned()),
        ];
        todas.extend((0..13).map(|n| (format!("motor_{n}"), "motores".to_owned())));
        Areas::new(
            todas,
            permitidas.map(|lista| lista.iter().map(|&nombre| nombre.to_owned()).collect()),
        )
    }

    #[test]
    fn se_ve_el_nucleo_y_una_sola_area() {
        let areas = areas(None);
        assert!(areas.visible("estado") && areas.visible(ABRIR));
        assert!(!areas.visible("cargar") && areas.permitida("cargar"));
        assert_eq!(
            areas.abrir("modelos").unwrap(),
            json!({"area": "modelos", "herramientas": ["cargar", "descargar"], "aviso": LISTAS})
        );
        assert!(areas.consumir_cambio() && !areas.consumir_cambio());
        assert!(areas.visible("cargar"));
        areas.retener(Some("cargar".to_owned()));
        areas.abrir("motores").unwrap();
        assert!(areas.visible("motor_0") && areas.visible("cargar"));
        assert!(
            !areas.visible("descargar"),
            "solo la que espera, no su área"
        );
        areas.retener(None);
        assert!(!areas.visible("cargar"));
        assert!(areas.abrir("inventada").is_err());
    }

    #[test]
    fn la_persona_limita_y_con_pocas_no_hay_que_abrir() {
        let pocas = areas(Some(&["cargar"]));
        assert!(pocas.visible("cargar") && !pocas.visible(ABRIR));
        assert!(!pocas.permitida("estado") && !pocas.visible("estado"));
        assert!(pocas.abrir("motores").is_err());
        let motores: Vec<String> = (0..13).map(|n| format!("motor_{n}")).collect();
        let motores: Vec<&str> = motores.iter().map(String::as_str).collect();
        let muchas = areas(Some(&motores));
        assert!(!muchas.visible("motor_0") && muchas.visible(ABRIR));
    }
}
