//! La entrada estándar que una orden en Rust ya leyó. Si después declina, la puerta se la pasa
//! entera al original ([`entrada_consumida`]), que la lee igual que si nadie la hubiera tocado.

use std::io::Read as _;
use std::sync::OnceLock;

static LEIDA: OnceLock<Vec<u8>> = OnceLock::new();

/// Lo que se leyó de la entrada estándar en esta ejecución, si se leyó algo.
#[must_use]
pub fn entrada_consumida() -> Option<Vec<u8>> {
    LEIDA.get().cloned()
}

/// Lee la entrada estándar una sola vez, hasta `maximo` bytes, y la guarda para el original.
pub(crate) fn leer(maximo: usize) -> &'static [u8] {
    LEIDA.get_or_init(|| {
        let mut bytes = Vec::new();
        let tope = u64::try_from(maximo).unwrap_or(u64::MAX);
        let _ = std::io::stdin().lock().take(tope).read_to_end(&mut bytes);
        bytes
    })
}

/// `stdin.read(limite + 1)` de un flujo de texto UTF-8: `Ok(Some(texto))` si cabe, `Ok(None)` si
/// pasa de `limite` caracteres y `Err(())` si no es UTF-8 válido (lo resuelve el original).
pub(crate) fn texto_limitado(limite: usize) -> Result<Option<&'static str>, ()> {
    // Un carácter ocupa como mucho 4 bytes: con esto siempre se ven `limite + 1` caracteres.
    let tope = limite.saturating_add(1).saturating_mul(4);
    let bytes = leer(tope);
    let texto = match std::str::from_utf8(bytes) {
        Ok(texto) => texto,
        // Cortado a mitad de un carácter en el tope: vale lo leído hasta ahí.
        Err(e) if e.error_len().is_none() && bytes.len() >= tope => bytes
            .get(..e.valid_up_to())
            .and_then(|b| std::str::from_utf8(b).ok())
            .ok_or(())?,
        Err(_) => return Err(()),
    };
    Ok((texto.chars().count() <= limite).then_some(texto))
}
