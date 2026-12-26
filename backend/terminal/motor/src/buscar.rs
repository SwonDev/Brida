//! Buscar en lo que hay en el terminal: las celdas con su historial y la conversación nativa.
//!
//! El orden y la forma de saltar siguen a `app/tern/src/view/find.rs` y a `find_hits`, de `app/tern/src/view/surface.rs`, de Tern
//! (MIT, Stencil Labs, Inc.).

use stencil_term::{Marker, SurfaceId, SurfaceMode, Terminal, searchable_text};
use tern_surface::find::{Hit, Query};

/// Dónde está lo que se busca.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Hallazgo {
    /// Fila, primera columna y cuántas, como los da `Screen::marker_hits`.
    Celdas(i64, u16, u16),
    Nodo {
        clave: SurfaceId,
        /// La fila en la que empieza su superficie, para ordenarlo entre las celdas.
        fila: i64,
        hit: Hit,
    },
}

impl Hallazgo {
    const fn fila(&self) -> i64 {
        match self {
            Self::Celdas(fila, ..) | Self::Nodo { fila, .. } => *fila,
        }
    }
}

/// Lo que se está buscando y cuál se mira.
#[derive(Default)]
pub(crate) struct Busqueda {
    texto: String,
    hallados: Vec<Hallazgo>,
    actual: Option<usize>,
    /// La conversación aún no ha medido dónde está: se salta a él cuando lo sepa.
    pub(crate) pendiente: Option<SurfaceId>,
}

impl Busqueda {
    /// Busca `texto` y elige: con otro texto, el más reciente; con el mismo, `paso` más allá (negativo, hacia lo más antiguo), dando
    /// la vuelta. La salida que haya llegado entre medias cuenta.
    pub(crate) fn buscar(
        &mut self,
        term: &mut Terminal,
        texto: &str,
        paso: i32,
    ) -> Option<Hallazgo> {
        let nuevo = texto != self.texto;
        let marcas = (!texto.is_empty())
            .then(|| Marker::itext(texto, 1).ok())
            .flatten();
        let pantalla = term.screen_mut();
        if nuevo {
            if let Some(marcas) = &marcas {
                pantalla.unfold_matches(marcas);
            }
            pantalla.set_marker(marcas);
            texto.clone_into(&mut self.texto);
        }
        self.pendiente = None;
        self.hallados = hallar(term, texto);
        let cuantos = self.hallados.len();
        self.actual = match self.actual.filter(|_| !nuevo) {
            _ if cuantos == 0 => None,
            None => Some(cuantos - 1),
            Some(aqui) => {
                let aqui = i64::try_from(aqui.min(cuantos - 1)).unwrap_or(0) + i64::from(paso);
                usize::try_from(aqui.rem_euclid(i64::try_from(cuantos).unwrap_or(1))).ok()
            }
        };
        self.hallados.get(self.actual?).cloned()
    }

    /// Cuál se mira, desde 1, y cuántos hay. Cero, si ninguno.
    pub(crate) fn cuenta(&self) -> (u32, u32) {
        let n = |v: usize| u32::try_from(v).unwrap_or(u32::MAX);
        (self.actual.map_or(0, |a| n(a + 1)), n(self.hallados.len()))
    }
}

/// Todos, del más antiguo al más reciente.
fn hallar(term: &Terminal, texto: &str) -> Vec<Hallazgo> {
    let Some(query) = Query::new(texto) else {
        return Vec::new();
    };
    let pantalla = term.screen();
    let mut hallados: Vec<_> = pantalla
        .marker_hits()
        .into_iter()
        .map(|(fila, columna, cuantas)| Hallazgo::Celdas(fila, columna, cuantas))
        .collect();
    for (fila, clave) in pantalla.anchors() {
        let Some(superficie) = pantalla
            .surfaces()
            .get(clave)
            .filter(|s| s.mode() != SurfaceMode::Block)
        else {
            continue;
        };
        let documento = superficie.doc();
        let mut por_ver: Vec<_> = documento.get("main").into_iter().collect();
        while let Some(nodo) = por_ver.pop() {
            for cual in 0..query.find_in(&searchable_text(nodo)).count() {
                hallados.push(Hallazgo::Nodo {
                    clave,
                    fila,
                    hit: Hit {
                        id: nodo.id().to_owned(),
                        occurrence: Some((query.clone(), cual)),
                    },
                });
            }
            let hijos = por_ver.len();
            por_ver.extend(documento.children(nodo));
            por_ver[hijos..].reverse();
        }
    }
    // Estable: dentro de cada fila queda el orden en que se leen.
    hallados.sort_by_key(Hallazgo::fila);
    hallados
}

#[cfg(test)]
mod pruebas {
    use serde_json::{Value, json};
    use stencil_term::{Config, Inbox, Link, Screen};

    use super::*;

    struct Nadie;

    impl Link for Nadie {
        fn write(&mut self, _: &[u8]) {}
        fn resize(&mut self, _: u16, _: u16, _: u16, _: u16) {}
        fn paste(&mut self, _: &str, _: Vec<(String, Vec<u8>)>) {}
        fn exit_status(&mut self) -> Option<i32> {
            None
        }
        fn clear(&mut self) {}
    }

    fn con(salida: &[u8]) -> Terminal {
        let config = Config {
            surfaces: true,
            scrollback_lines: 1000,
            ..Config::default()
        };
        let mut pantalla = Screen::with_config(40, 4, config);
        pantalla.feed(salida);
        Terminal::remote(pantalla, Nadie, &Inbox::new())
    }

    #[test]
    fn va_del_mas_reciente_al_mas_antiguo_y_da_la_vuelta() {
        let lineas: String = (0..20).map(|i| format!("Canción {i}\r\n")).collect();
        let mut term = con(lineas.as_bytes());
        let mut b = Busqueda::default();
        let ultimo = b.buscar(&mut term, "canción", 0);
        assert_eq!(
            b.cuenta(),
            (20, 20),
            "también en el historial, sin distinguir mayúsculas"
        );
        let anterior = b.buscar(&mut term, "canción", -1);
        assert_ne!(ultimo, anterior);
        assert_eq!(b.cuenta().0, 19);
        b.buscar(&mut term, "canción", 1);
        b.buscar(&mut term, "canción", 1);
        assert_eq!(b.cuenta().0, 1, "después del último, el primero");
        term.screen_mut().feed("otra canción\r\n".as_bytes());
        b.buscar(&mut term, "canción", -1);
        assert_eq!(b.cuenta(), (21, 21), "cuenta lo que acaba de llegar");
        assert_eq!(b.buscar(&mut term, "no está", 1), None);
        assert_eq!(b.cuenta(), (0, 0));
        b.buscar(&mut term, "", 0);
        assert!(!term.screen().has_marker(), "vacío, quita las marcas");
    }

    #[test]
    fn encuentra_en_la_conversacion_nativa() {
        let manda = |tipo: &str, cuerpo: Value| format!("\x1b_tsp;{tipo};{cuerpo}\x1b\\");
        let mut term = con(manda("o", json!({"id": "c", "mode": "inline"})).as_bytes());
        let ops = json!([
            ["add", "main", "c", null, {"id": "main", "k": "col"}],
            ["add", "t", "main", null, {"id": "t", "k": "text", "p": {"text": "el faro y otro FARO"}}],
        ]);
        let marco = manda("f", json!({"sf": "c", "s": 1, "ops": ops}));
        term.screen_mut().feed(marco.as_bytes());
        let mut b = Busqueda::default();
        let hallado = b.buscar(&mut term, "faro", 0);
        assert_eq!(b.cuenta(), (2, 2));
        assert!(
            matches!(hallado, Some(Hallazgo::Nodo { hit, .. }) if hit.occurrence.as_ref().is_some_and(|o| o.1 == 1))
        );
    }
}
