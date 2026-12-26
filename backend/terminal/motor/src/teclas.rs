//! De los códigos de tecla de macOS (`kVK_*`) a las teclas del documento.

use stencil_ui::{Code, Key};

/// Códigos `kVK_*` de `HIToolbox/Events.h` por su posición; los huecos no son teclas.
const NOMBRES: [&str; 127] = [
    "KeyA",
    "KeyS",
    "KeyD",
    "KeyF",
    "KeyH",
    "KeyG",
    "KeyZ",
    "KeyX",
    "KeyC",
    "KeyV",
    "IntlBackslash",
    "KeyB",
    "KeyQ",
    "KeyW",
    "KeyE",
    "KeyR",
    "KeyY",
    "KeyT",
    "Digit1",
    "Digit2",
    "Digit3",
    "Digit4",
    "Digit6",
    "Digit5",
    "Equal",
    "Digit9",
    "Digit7",
    "Minus",
    "Digit8",
    "Digit0",
    "BracketRight",
    "KeyO",
    "KeyU",
    "BracketLeft",
    "KeyI",
    "KeyP",
    "Enter",
    "KeyL",
    "KeyJ",
    "Quote",
    "KeyK",
    "Semicolon",
    "Backslash",
    "Comma",
    "Slash",
    "KeyN",
    "KeyM",
    "Period",
    "Tab",
    "Space",
    "Backquote",
    "Backspace",
    "",
    "Escape",
    "MetaRight",
    "MetaLeft",
    "ShiftLeft",
    "CapsLock",
    "AltLeft",
    "ControlLeft",
    "ShiftRight",
    "AltRight",
    "ControlRight",
    "Fn",
    "F17",
    "NumpadDecimal",
    "",
    "NumpadMultiply",
    "",
    "NumpadAdd",
    "",
    "NumLock",
    "AudioVolumeUp",
    "AudioVolumeDown",
    "AudioVolumeMute",
    "NumpadDivide",
    "NumpadEnter",
    "",
    "NumpadSubtract",
    "F18",
    "F19",
    "NumpadEqual",
    "Numpad0",
    "Numpad1",
    "Numpad2",
    "Numpad3",
    "Numpad4",
    "Numpad5",
    "Numpad6",
    "Numpad7",
    "F20",
    "Numpad8",
    "Numpad9",
    "IntlYen",
    "IntlRo",
    "NumpadComma",
    "F5",
    "F6",
    "F7",
    "F3",
    "F8",
    "F9",
    "Lang2",
    "F11",
    "Lang1",
    "F13",
    "F16",
    "F14",
    "",
    "F10",
    "ContextMenu",
    "F12",
    "",
    "F15",
    "Insert",
    "Home",
    "PageUp",
    "Delete",
    "F4",
    "End",
    "F2",
    "PageDown",
    "F1",
    "ArrowLeft",
    "ArrowRight",
    "ArrowDown",
    "ArrowUp",
];

pub(crate) fn codigo(mac: u16) -> Code {
    NOMBRES
        .get(usize::from(mac))
        .and_then(|n| Code::from_name(n))
        .unwrap_or(Code::Unidentified)
}

/// El primer carácter si es el de una tecla que escribe: ni control ni las de función de AppKit (U+F700…).
pub(crate) fn imprimible(texto: &str) -> Option<char> {
    texto
        .chars()
        .next()
        .filter(|c| !c.is_control() && !('\u{f700}'..='\u{f8ff}').contains(c))
}

pub(crate) fn tecla(codigo: Code, escribe: &str) -> Key {
    match codigo {
        Code::Enter | Code::NumpadEnter => Key::Enter,
        Code::Escape => Key::Escape,
        Code::Tab => Key::Tab,
        Code::Backspace => Key::Backspace,
        Code::Delete => Key::Delete,
        Code::ArrowLeft => Key::Left,
        Code::ArrowRight => Key::Right,
        Code::ArrowUp => Key::Up,
        Code::ArrowDown => Key::Down,
        Code::Home => Key::Home,
        Code::End => Key::End,
        Code::PageUp => Key::PageUp,
        Code::PageDown => Key::PageDown,
        Code::Space => Key::Space,
        _ => imprimible(escribe)
            .map_or_else(|| Key::from(codigo), Key::Char)
            .lowercase(),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn cada_nombre_existe() {
        for (i, nombre) in NOMBRES.iter().enumerate().filter(|(_, n)| !n.is_empty()) {
            assert!(Code::from_name(nombre).is_some(), "{i}: {nombre}");
        }
        assert_eq!(codigo(0x7E), Code::ArrowUp);
        assert_eq!(codigo(0x31), Code::Space);
        assert_eq!(tecla(codigo(0x29), "ñ"), Key::Char('ñ'));
    }
}
