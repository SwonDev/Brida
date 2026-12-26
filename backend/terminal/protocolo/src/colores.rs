//! Los colores del terminal, los mismos para lo que se dibuja y para lo que se contesta al programa que los pregunta (OSC 4, 10, 11 y
//! 12). Contesta la sesión, que no ve ninguna hoja de estilos.

use stencil_term::Theme;

/// Rojo, verde y azul.
pub type Color = [u8; 3];

/// Fondo, texto, cursor, selección y los dieciséis de siempre, en su orden.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Colores {
    pub fondo: Color,
    pub texto: Color,
    pub cursor: Color,
    pub seleccion: Color,
    pub ansi: [Color; 16],
}

impl Colores {
    /// Lo que ocupan en un mensaje.
    pub const LARGO: usize = 20 * 3;

    #[must_use]
    pub fn bytes(&self) -> Vec<u8> {
        [self.fondo, self.texto, self.cursor, self.seleccion]
            .iter()
            .chain(&self.ansi)
            .flatten()
            .copied()
            .collect()
    }

    /// Al revés que [`Self::bytes`]. Nada si no son [`Self::LARGO`].
    #[must_use]
    pub fn leer(bytes: &[u8]) -> Option<Self> {
        let (todos, []) = bytes.as_chunks::<3>() else {
            return None;
        };
        let (&[fondo, texto, cursor, seleccion], ansi) = todos.split_first_chunk()?;
        Some(Self {
            fondo,
            texto,
            cursor,
            seleccion,
            ansi: ansi.try_into().ok()?,
        })
    }

    /// Para la pantalla de Tern. El texto seleccionado y el de debajo del cursor conservan su color.
    #[must_use]
    pub fn tema(&self) -> Theme {
        let mut tema = Theme::default();
        tema.background.0 = self.fondo;
        tema.foreground.0 = self.texto;
        for (hueco, color) in [
            (&mut tema.cursor, self.cursor),
            (&mut tema.selection_background, self.seleccion),
        ] {
            let mut nuevo = tema.background;
            nuevo.0 = color;
            *hueco = Some(nuevo);
        }
        tema.cursor_text = None;
        tema.selection_foreground = None;
        for (hueco, color) in tema.palette.iter_mut().zip(self.ansi) {
            hueco.0 = color;
        }
        tema
    }
}
