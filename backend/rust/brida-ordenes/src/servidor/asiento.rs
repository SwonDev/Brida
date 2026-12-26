//! El sitio en memoria de un modelo que va a arrancar (`repartir_memoria`, `reparto_en_arranque` y
//! `motivo_de_espera`): junto a quién carga, qué se ajusta para que quepan todos y por qué espera si
//! no cabe. La decisión es de [`brida_nucleo::convivencia`]; aquí está lo que la alimenta.
//!
//! Lo que Brida añade a la configuración del catálogo pasa por la guardia de memoria con lo que de
//! verdad se va a cargar, y se quita si no cabe. Una prueba de motor se apunta con su propio nombre,
//! para no pisar la carga del modelo que prueba.
//!
//! [`Asiento::leer`] valida antes de cualquier efecto lo que costará cada servicio del catálogo que
//! pudiera estar encendido, para volver a decidir tras apagar uno sin tener que derivar.

use std::cell::OnceCell;
use std::collections::BTreeSet;
use std::path::Path;

use brida_nucleo::convivencia::{self, Condiciones, DeMas, Estado, Falta, Ocupante, Reparto};
use brida_nucleo::estado::Fallo;
use brida_nucleo::registro_uso::{self, Corte};
use brida_nucleo::{RutasBrida, autoajuste, idioma, memoria, util};
use serde_json::{Map, Value};

use super::comando::Spec;
use super::liberar::{SIN_MEDIDA, compartidos, encendida, encendido, imagenes, wired};
use super::prever::{self, Deriva, Mundo, Techos};
use super::probar::estimacion;
use crate::otros_programas;

/// Lo que una configuración tiene que ocupar de más para contar, en GiB: por debajo es redondeo.
const APRECIABLE_GIB: f64 = 0.01;

/// Un servicio del catálogo que puede estar encendido.
struct Vecino {
    ident: String,
    puerto: i64,
    ruta: Ruta,
    /// Lo que ocupa si responde; `None` si solo lo sabe calcular el original.
    gib: Option<f64>,
}

/// Con qué se comprueba que un servicio responde.
enum Ruta {
    Chat(&'static str),
    Imagen,
}

impl Vecino {
    fn encendido(&self) -> bool {
        match self.ruta {
            Ruta::Chat(ruta) => encendido(self.puerto, ruta),
            Ruta::Imagen => encendida(self.puerto),
        }
    }
}

/// El sitio de `ident`, con su spec definitiva y el último reparto calculado.
pub(super) struct Asiento<'a> {
    mundo: Mundo<'a>,
    ident: String,
    /// La configuración del catálogo, de la que salió `pedida`.
    base: Spec,
    pedida: Spec,
    puerto: u16,
    /// Con qué nombre se apunta.
    clave: String,
    fijados: BTreeSet<&'static str>,
    presupuesto: f64,
    vecinos: Vec<Vecino>,
    actual: Option<Reparto>,
}

impl<'a> Asiento<'a> {
    /// Lo que hace falta para decidir, con lo aprendido del uso y sin efectos: `pedida` es la
    /// configuración con los ajustes de la instancia y `base`, la del catálogo. `presupuesto` es lo que
    /// caben entre todos los modelos.
    pub(super) fn leer(
        mundo: Mundo<'a>,
        ident: &str,
        (pedida, base): (&Spec, Spec),
        ajustes: &Map<String, Value>,
        (puerto, presupuesto): (u16, f64),
    ) -> Result<Self, Deriva> {
        let overrides = util::leer_json(Path::new(mundo.rutas.overrides())).unwrap_or_default();
        let fijados = convivencia::fijados(ident, &overrides, ajustes);
        let clave = convivencia::clave(ident, pedida, puerto);
        Ok(Self {
            mundo,
            ident: ident.to_owned(),
            base,
            pedida: autoajuste::aplicar(mundo.rutas, ident, pedida, &fijados),
            puerto,
            fijados,
            presupuesto,
            vecinos: vecinos(&mundo, &clave)?,
            clave,
            actual: None,
        })
    }

    /// `ocupantes_de_memoria(clave, salientes)`: los que apuntó Brida al cargarlos y los servicios
    /// encendidos que no están apuntados. Cuentan también los que nunca se apagan, las pruebas y los programas con un modelo
    /// dentro que no abrió Brida, con lo que ocupan ahora.
    fn ocupantes(&self, salientes: &[&str]) -> Result<Vec<Ocupante>, Deriva> {
        let mut ocupantes: Vec<Ocupante> = convivencia::en_memoria(self.mundo.rutas)
            .into_iter()
            .filter(|(id, _)| *id != self.clave && !salientes.contains(&id.as_str()))
            .map(|(id, carga)| Ocupante {
                id,
                gib: carga.get("gib").and_then(Value::as_f64).unwrap_or(0.0),
                puerto: None,
            })
            .collect();
        for vecino in &self.vecinos {
            let visto = salientes.contains(&vecino.ident.as_str())
                || ocupantes.iter().any(|o| o.id == vecino.ident);
            if !visto && vecino.encendido() {
                ocupantes.push(Ocupante {
                    id: vecino.ident.clone(),
                    gib: vecino.gib.ok_or(Deriva)?,
                    puerto: Some(vecino.puerto),
                });
            }
        }
        let otros = otros_programas::ahora(self.mundo.rutas).map_err(|_| Deriva)?;
        let idioma = idioma::resolver(self.mundo.rutas.entorno());
        ocupantes.extend(otros.into_iter().map(|programa| Ocupante {
            id: programa.dicho(idioma),
            gib: programa.ram_gib,
            puerto: programa.puertos.first().map(|p| i64::from(*p)),
        }));
        Ok(ocupantes)
    }

    /// Con qué configuración se carga: la que salió del reparto o, sin él, la que se pide.
    pub(super) fn configuracion(&self) -> Spec {
        convivencia::configuracion(self.actual.as_ref().map_or(&self.pedida, |r| &r.spec))
    }

    /// `anotar_corte(ident, tipo, spec)`: lo apunta en el registro de uso. Nunca impide responder.
    pub(super) fn anotar_corte(&self, corte: Corte) {
        let (rutas, configuracion) = (self.mundo.rutas, self.configuracion());
        if let Err(error) =
            registro_uso::anotar_corte(rutas, &self.ident, corte, Some(&configuracion))
        {
            let ident = &self.ident;
            self.mundo
                .log(&format!("no se pudo apuntar el corte de {ident} ({error})"));
        }
    }

    /// Las rutas y la instancia con las que se prepara la orden.
    pub(super) const fn quien(&self) -> (&'a RutasBrida, &'a str) {
        (self.mundo.rutas, self.mundo.instancia)
    }

    /// Una línea en el registro de la instancia.
    pub(super) fn log(&self, linea: &str) {
        self.mundo.log(linea);
    }

    /// `repartir_memoria(ident, spec, base=base)` sin apuntarlo, y si lo que sale pide más que `base`.
    /// Lo que `pedida` tiene de más se mira con la memoria de ahora. `salientes` son los modelos que se
    /// van a parar para cargarlo, que no cuentan, y los GiB que dejarán libres.
    fn calcular(
        &self,
        prevision: &Prevision<'_>,
        (salientes, libera): (&[&str], f64),
    ) -> Result<(Reparto, bool), Deriva> {
        let base = &self.base;
        let ram_gib = prever::ram_gib();
        let prevision = |spec: &Spec| prevision.de(spec).map_err(|_| Fallo::Original);
        let ocupara = |spec: &Spec| convivencia::ocupara(spec, ram_gib, prevision);
        let de_base = ocupara(base).map_err(|_| Deriva)?;
        let cableada = OnceCell::new();
        let no_cabe = |spec: &Spec| -> Result<Option<String>, Fallo> {
            let de_mas = ocupara(spec)? - de_base;
            if de_mas <= APRECIABLE_GIB {
                return Ok(None);
            }
            let ahora = cableada.get_or_init(|| self.mundo.registro().and_then(|r| wired(&r)));
            let Some(ahora) = *ahora else {
                return Ok(Some(SIN_MEDIDA.to_owned()));
            };
            let (pedira, origen) =
                estimacion(&self.mundo, &self.ident, base).map_err(|_| Fallo::Original)?;
            Ok(prever::motivo_no_cabe(
                &self.ident,
                ((ahora - libera).max(0.0), "ahora"),
                pedira + de_mas,
                origen,
                Techos::de(base),
            ))
        };
        let condiciones = Condiciones {
            presupuesto: self.presupuesto,
            ocupantes: &self.ocupantes(salientes)?,
            fijados: &self.fijados,
            ram_gib,
            idioma: idioma::resolver(self.mundo.rutas.entorno()),
        };
        let de_mas = Some(DeMas {
            base,
            guardia: &no_cabe,
        });
        let reparto =
            convivencia::repartir(&self.ident, &self.pedida, &condiciones, prevision, de_mas)
                .map_err(|_| Deriva)?;
        let ocupa = ocupara(&reparto.spec).map_err(|_| Deriva)?;
        Ok((reparto, ocupa > de_base + APRECIABLE_GIB))
    }

    /// Cómo entraría ahora, sin apuntarlo: `salientes` son los que se apagarían para hacerle sitio y lo que dejarían libre.
    pub(super) fn consultar(&self, salientes: (&[&str], f64)) -> Result<Reparto, Deriva> {
        self.calcular(&self.prevision()?, salientes)
            .map(|(reparto, _)| reparto)
    }

    /// `_lo_que_ocupa(ident, base)`: lo que ocupará con cada configuración.
    fn prevision(&self) -> Result<Prevision<'_>, Deriva> {
        Prevision::nueva(&self.mundo, &self.ident, &self.base)
    }

    /// `repartir_memoria(ident, spec)`: decide y lo apunta a nombre de este proceso, que será el del
    /// motor en los servicios.
    pub(super) fn apuntar(&mut self) -> Result<&Reparto, Deriva> {
        let rutas = self.mundo.rutas;
        // Antes del turno: si lo que ocupa no se puede prever, no queda ni su cerrojo.
        let prevision = self.prevision()?;
        let turno = convivencia::turno(rutas).map_err(|_| Deriva)?;
        let (reparto, con_mas) = self.calcular(&prevision, (&[], 0.0))?;
        let quien = (std::process::id(), self.puerto);
        convivencia::apuntar(rutas, &self.ident, (&reparto, con_mas), quien).map_err(|_| Deriva)?;
        drop(turno);
        Ok(self.actual.insert(reparto))
    }

    /// `motivo_de_espera(ident)`: por qué no cabe junto a lo que sigue cargado, o `None` si ya cabe.
    /// Se vuelve a mirar cada vez; si falla, decide la guardia de memoria.
    pub(super) fn espera(&mut self) -> Option<String> {
        if self.actual.as_ref()?.estado != Estado::Espera {
            return None;
        }
        let Ok(reparto) = self.apuntar().cloned() else {
            self.mundo.log(&sin_reparto(&self.ident));
            return None;
        };
        reparto.motivo.filter(|_| reparto.estado == Estado::Espera)
    }

    /// `publicar_espera(ident, motivo)`: no se carga y ya no queda nada que apagar: quien lo pidió lo lee
    /// y deja de esperarlo.
    pub(super) fn publicar_espera(&self, motivo: &str, falta: Falta) {
        let (rutas, ident) = (self.mundo.rutas, &self.ident);
        if let Err(error) =
            convivencia::esperar(rutas, ident, (motivo, falta), self.actual.as_ref())
        {
            self.log(&format!(
                "no se pudo publicar la espera de {ident} ({error})"
            ));
        }
    }

    /// [`Self::espera`] dando por apagados los modelos `salientes`, que dejarían libres sus GiB: con alguno solo
    /// se calcula.
    pub(super) fn espera_si_se_van(&mut self, salientes: (&[&str], f64)) -> Option<String> {
        if salientes.0.is_empty() || self.actual.as_ref()?.estado != Estado::Espera {
            return self.espera();
        }
        self.espera_sin(salientes)
    }

    /// `_espera_junto_a_otros(ident, spec, sin, libera)`: el motivo si no cabría junto a los que seguirán
    /// cargados cuando se paren los modelos `salientes` y suelten sus GiB. Reparte igual que el arranque, para
    /// decidir lo mismo. No apunta nada.
    pub(super) fn espera_sin(&self, salientes: (&[&str], f64)) -> Option<String> {
        let reparto = self.prevision().and_then(|prevision| {
            let _turno = convivencia::turno(self.mundo.rutas).map_err(|_| Deriva)?;
            self.calcular(&prevision, salientes)
        });
        let Ok((reparto, _)) = reparto else {
            self.mundo.log(&sin_reparto(&self.ident));
            return None;
        };
        reparto.motivo.filter(|_| reparto.estado == Estado::Espera)
    }
}

/// Lo que se anota cuando no se puede repartir.
pub(super) fn sin_reparto(ident: &str) -> String {
    format!("no se pudo repartir la memoria para {ident}; decide la guardia")
}

/// `_lo_que_ocupa(ident, base)`: la previsión de lo que ocupará cada configuración. Lo medido al
/// cargarlo vale para la del catálogo: lo que otra pida de más se le suma estimado.
struct Prevision<'m> {
    mundo: &'m Mundo<'m>,
    ident: &'m str,
    /// Lo medido y lo que se estima de la configuración que se midió.
    medido: Option<(f64, f64)>,
}

impl<'m> Prevision<'m> {
    fn nueva(mundo: &'m Mundo<'m>, ident: &'m str, base: &Spec) -> Result<Self, Deriva> {
        let (gib, origen) = estimacion(mundo, ident, base)?;
        let medido = if origen.starts_with("medido") && !origen.starts_with("medido KV") {
            let total = memoria::spec_total(base).map_err(|_| Deriva)?;
            Some((gib, sin_medir(mundo, ident, &total)?))
        } else {
            None
        };
        Ok(Self {
            mundo,
            ident,
            medido,
        })
    }

    fn de(&self, spec: &Spec) -> Result<f64, Deriva> {
        match self.medido {
            None => previstos(self.mundo, self.ident, spec),
            Some((medido, de_base)) => {
                Ok(medido + (sin_medir(self.mundo, self.ident, spec)? - de_base).max(0.0))
            }
        }
    }
}

/// [`previstos`] sin contar lo medido al cargar.
fn sin_medir(mundo: &Mundo<'_>, ident: &str, spec: &Spec) -> Result<f64, Deriva> {
    let mut spec = spec.clone();
    spec.insert("medir".into(), false.into());
    previstos(mundo, ident, &spec)
}

/// `_gib_previstos(ident, spec)`: `memoria_estimada_gib` con el contexto como entero.
fn previstos(mundo: &Mundo<'_>, ident: &str, spec: &Spec) -> Result<f64, Deriva> {
    let mut spec = spec.clone();
    let contexto = prever::entero_o(spec.get("contexto"), 0).ok_or(Deriva)?;
    spec.insert("contexto".into(), contexto.into());
    estimacion(mundo, ident, &spec).map(|(gib, _)| gib)
}

/// Los servicios de chat del catálogo, por orden de id, y después los de imagen.
fn vecinos(mundo: &Mundo<'_>, ident: &str) -> Result<Vec<Vecino>, Deriva> {
    let mut lista = Vec::new();
    for otro in compartidos(mundo.catalogo, ident)? {
        let spec = mundo
            .catalogo
            .get(&otro.ident)
            .and_then(Value::as_object)
            .ok_or(Deriva)?;
        let gib = match memoria::tope_propio_gib(spec, prever::ram_gib()) {
            Ok(Some(tope)) => Some(tope),
            Ok(None) => memoria::spec_total(spec)
                .ok()
                .and_then(|total| previstos(mundo, &otro.ident, &total).ok()),
            Err(_) => None,
        };
        lista.push(Vecino {
            ident: otro.ident,
            puerto: otro.puerto,
            ruta: Ruta::Chat(otro.ruta),
            gib,
        });
    }
    let specs = prever::servicios_imagen(mundo.rutas).ok_or(Deriva)?;
    for otra in imagenes(mundo.rutas, ident)? {
        let gib = specs
            .iter()
            .find(|(id, _)| *id == otra.ident)
            .and_then(|(id, spec)| previstos(mundo, id, spec).ok());
        lista.push(Vecino {
            ident: otra.ident,
            puerto: otra.puerto,
            ruta: Ruta::Imagen,
            gib,
        });
    }
    Ok(lista)
}
