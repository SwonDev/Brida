//! Lo que un programa dice que está haciendo (OSC 7501), como viaja entre la sesión, el panel y la app.

use stencil_term::{
    Screen,
    status::{Blocker, Record, State},
};

/// El estado en una línea: `estado novedad motivo progreso frase`, con `-` en lo que no dice. Vacío, si no dice nada.
///
/// La frase va al final porque puede llevar espacios; el núcleo ya rechaza las que llevan caracteres de control o invisibles.
#[must_use]
pub fn en_linea(registro: Option<&Record>, novedad: bool) -> String {
    let Some(r) = registro else {
        return String::new();
    };
    let fase = match r.state {
        State::Idle => "quieto",
        State::Working => "trabajando",
        State::Done => "terminado",
        State::Blocked => "espera",
        State::Error => "fallo",
    };
    let motivo = match r.blocker {
        Some(Blocker::Permission) => "permiso",
        Some(Blocker::Question) => "pregunta",
        Some(Blocker::Auth) => "cuenta",
        None => "-",
    };
    let progreso = r.progress.map_or_else(|| "-".to_owned(), |p| p.to_string());
    let frase = r.msg.as_deref().or(r.title.as_deref()).unwrap_or_default();
    format!("{fase} {} {motivo} {progreso} {frase}", u8::from(novedad))
}

/// Lo que dice ahora el programa de esta pantalla, sin contarlo como novedad.
#[must_use]
pub fn actual(pantalla: &Screen) -> String {
    en_linea(pantalla.status().current(), false)
}

#[cfg(test)]
mod pruebas {
    use stencil_term::{Config, Event};

    use super::*;

    /// Lo que la app recibiría si el programa escribiera esto.
    fn dicho(pantalla: &mut Screen, salida: &[u8]) -> Vec<String> {
        pantalla.feed(salida);
        let cambios = pantalla.take_events().into_iter();
        cambios
            .filter_map(|e| match e {
                Event::Status(c) => Some(en_linea(c.record.as_ref(), c.entered)),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn llega_como_lo_lee_la_app() {
        let mut p = Screen::with_config(80, 24, Config::default());
        let permiso =
            b"\x1b]7501;state=blocked:kind=permission:app=omp:msg=wr9FZGl0YXIgZWwgYXJjaGl2bz8=\x07";
        assert_eq!(
            dicho(&mut p, b"\x1b]7501;state=working:app=omp\x07"),
            ["trabajando 1 - - "]
        );
        assert_eq!(
            dicho(&mut p, b"\x1b]7501;state=working:app=omp:progress=40\x07"),
            ["trabajando 0 - 40 "]
        );
        assert_eq!(
            dicho(&mut p, permiso),
            ["espera 1 permiso - ¿Editar el archivo?"]
        );
        assert_eq!(dicho(&mut p, permiso), [""; 0], "repetirlo no es un cambio");
        assert_eq!(actual(&p), "espera 0 permiso - ¿Editar el archivo?");
        p.program_exited();
        assert_eq!(dicho(&mut p, b""), [""], "al acabar deja de esperar");
    }
}
