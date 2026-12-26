//! `brida_mcp/firma.py`: verificación Ed25519 (RFC 8032) de las decisiones de confirmación. El
//! servidor solo verifica; la clave privada vive en el Llavero de la app.
//!
//! Es el mismo verificador que el original, con la misma aritmética: decodifica `A` y `R` (con
//! `y < p` y sin el `x = 0` de signo 1), exige `s < L` y compara las codificaciones de `[s]B` y de
//! `R + [k]A`, sin cofactor. Así acepta y rechaza exactamente lo mismo, también con claves o firmas
//! raras. Solo trata datos públicos: no necesita tiempo constante.

use std::sync::LazyLock;

use num_bigint::BigUint;
use sha2::{Digest, Sha512};

/// Las constantes de la curva: `p`, `L`, `d`, `√-1` y el punto base.
struct Curva {
    p: BigUint,
    l: BigUint,
    d: BigUint,
    raiz_menos_uno: BigUint,
    base: Punto,
}

/// Un punto en coordenadas extendidas `(X, Y, Z, T)`.
#[derive(Clone)]
struct Punto(BigUint, BigUint, BigUint, BigUint);

static CURVA: LazyLock<Curva> = LazyLock::new(|| {
    let p = (BigUint::from(1_u8) << 255_u32) - BigUint::from(19_u8);
    let l = (BigUint::from(1_u8) << 252_u32)
        + "27742317777372353535851937790883648493"
            .parse::<BigUint>()
            .unwrap_or_default();
    // d = -121665 / 121666 (mod p)
    let d = resta(
        &BigUint::default(),
        &(BigUint::from(121_665_u32) * inversa(&BigUint::from(121_666_u32), &p)),
        &p,
    );
    let raiz_menos_uno = BigUint::from(2_u8).modpow(&((&p - 1_u8) >> 2_u32), &p);
    let mut curva = Curva {
        p,
        l,
        d,
        raiz_menos_uno,
        base: Punto(
            BigUint::default(),
            BigUint::default(),
            BigUint::from(1_u8),
            BigUint::default(),
        ),
    };
    let y = BigUint::from(4_u8) * inversa(&BigUint::from(5_u8), &curva.p) % &curva.p;
    let x = recuperar_x(&curva, &y, false).unwrap_or_default();
    let t = &x * &y % &curva.p;
    curva.base = Punto(x, y, BigUint::from(1_u8), t);
    curva
});

/// `pow(x, p - 2, p)`.
fn inversa(x: &BigUint, p: &BigUint) -> BigUint {
    x.modpow(&(p - 2_u8), p)
}

/// `(a - b) % p` con el resto no negativo de Python.
fn resta(a: &BigUint, b: &BigUint, p: &BigUint) -> BigUint {
    (a % p + p - b % p) % p
}

/// `_recuperar_x(y, signo)`.
#[expect(
    clippy::fn_params_excessive_bools,
    reason = "el bit de signo de x codificado en la clave, como el original"
)]
fn recuperar_x(curva: &Curva, y: &BigUint, signo: bool) -> Option<BigUint> {
    let p = &curva.p;
    if y >= p {
        return None;
    }
    let yy = y * y % p;
    let x2 = resta(&yy, &BigUint::from(1_u8), p) * inversa(&((&curva.d * &yy + 1_u8) % p), p) % p;
    if x2 == BigUint::default() {
        return (!signo).then(BigUint::default);
    }
    let mut x = x2.modpow(&((p + 3_u8) >> 3_u32), p);
    if resta(&(&x * &x), &x2, p) != BigUint::default() {
        x = x * &curva.raiz_menos_uno % p;
    }
    if resta(&(&x * &x), &x2, p) != BigUint::default() {
        return None;
    }
    if x.bit(0) != signo {
        x = p - x;
    }
    Some(x)
}

/// `sumar(p, q)`.
#[expect(
    clippy::many_single_char_names,
    reason = "las letras de la suma de puntos de RFC 8032, como el original"
)]
fn sumar(curva: &Curva, uno: &Punto, otro: &Punto) -> Punto {
    let p = &curva.p;
    let Punto(x1, y1, z1, t1) = uno;
    let Punto(x2, y2, z2, t2) = otro;
    let a = resta(y1, x1, p) * resta(y2, x2, p) % p;
    let b = (y1 + x1) * (y2 + x2) % p;
    let c = t1 * 2_u8 * &curva.d * t2 % p;
    let d = z1 * 2_u8 * z2 % p;
    let (e, f, g, h) = (
        resta(&b, &a, p),
        resta(&d, &c, p),
        (&d + &c) % p,
        (&b + &a) % p,
    );
    Punto(&e * &f % p, &g * &h % p, &f * &g % p, &e * &h % p)
}

/// `multiplicar(p, escalar)`: doblar y sumar.
fn multiplicar(curva: &Curva, punto: &Punto, escalar: &BigUint) -> Punto {
    let mut q = Punto(
        BigUint::default(),
        BigUint::from(1_u8),
        BigUint::from(1_u8),
        BigUint::default(),
    );
    let mut p = punto.clone();
    for bit in 0..escalar.bits() {
        if escalar.bit(bit) {
            q = sumar(curva, &q, &p);
        }
        p = sumar(curva, &p, &p);
    }
    q
}

/// `codificar(p)`: `y` en 255 bits y el bit bajo de `x` arriba, en little endian.
fn codificar(curva: &Curva, punto: &Punto) -> [u8; 32] {
    let Punto(x, y, z, _) = punto;
    let zi = inversa(z, &curva.p);
    let x = x * &zi % &curva.p;
    let mut valor = y * &zi % &curva.p;
    if x.bit(0) {
        valor.set_bit(255, true);
    }
    let mut bytes = [0_u8; 32];
    for (destino, origen) in bytes.iter_mut().zip(valor.to_bytes_le()) {
        *destino = origen;
    }
    bytes
}

/// `decodificar(valor)`.
fn decodificar(curva: &Curva, valor: &[u8]) -> Option<Punto> {
    if valor.len() != 32 {
        return None;
    }
    let mut y = BigUint::from_bytes_le(valor);
    let signo = y.bit(255);
    y.set_bit(255, false);
    let x = recuperar_x(curva, &y, signo)?;
    let t = &x * &y % &curva.p;
    Some(Punto(x, y, BigUint::from(1_u8), t))
}

/// `mensaje_decision(...)`: el texto firmado (v2), que liga la decisión a la confirmación, a la
/// herramienta, a la huella de sus argumentos y a su caducidad en milisegundos.
pub(super) fn mensaje_decision(
    cid: &str,
    herramienta: &str,
    huella: &str,
    expira_ms: i128,
    decision: &str,
) -> Vec<u8> {
    format!("brida-decision/v2|{cid}|{herramienta}|{huella}|{expira_ms}|{decision}").into_bytes()
}

/// `verificar(clave_publica, mensaje, firma)`: `true` solo si `firma` es la firma Ed25519 de
/// `mensaje` con la clave privada de `clave_publica`.
pub(super) fn verificar(clave_publica: &[u8], mensaje: &[u8], firma: &[u8]) -> bool {
    if clave_publica.len() != 32 || firma.len() != 64 {
        return false;
    }
    let curva = &*CURVA;
    let (bytes_r, bytes_s) = firma.split_at(32);
    let (Some(punto_a), Some(punto_r)) = (
        decodificar(curva, clave_publica),
        decodificar(curva, bytes_r),
    ) else {
        return false;
    };
    let s = BigUint::from_bytes_le(bytes_s);
    if s >= curva.l {
        return false;
    }
    let digesto = Sha512::new()
        .chain_update(bytes_r)
        .chain_update(clave_publica)
        .chain_update(mensaje)
        .finalize();
    let k = BigUint::from_bytes_le(&digesto) % &curva.l;
    codificar(curva, &multiplicar(curva, &curva.base, &s))
        == codificar(
            curva,
            &sumar(curva, &punto_r, &multiplicar(curva, &punto_a, &k)),
        )
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn hex(texto: &str) -> Vec<u8> {
        (0..texto.len())
            .step_by(2)
            .filter_map(|i| u8::from_str_radix(texto.get(i..i + 2)?, 16).ok())
            .collect()
    }

    const PUBLICA: &str = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c";
    const FIRMA: &str = "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da\
                         085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00";

    #[test]
    fn vectores_de_la_rfc_8032() {
        assert!(
            verificar(
                &hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"),
                b"",
                &hex(
                    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555\
                     fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
                ),
            ),
            "TEST 1"
        );
        assert!(verificar(&hex(PUBLICA), &[0x72], &hex(FIRMA)), "TEST 2");
    }

    #[test]
    fn rechazos() {
        let publica = hex(PUBLICA);
        let firma = hex(FIRMA);
        assert!(!verificar(&publica, b"rx", &firma), "mensaje alterado");
        let mut alterada = firma.clone();
        alterada[10] ^= 1;
        assert!(!verificar(&publica, &[0x72], &alterada), "firma alterada");
        // s + L: mismo punto, pero fuera de rango.
        let s = BigUint::from_bytes_le(&firma[32..]) + &CURVA.l;
        let mut fuera = firma[..32].to_vec();
        fuera.extend(s.to_bytes_le());
        fuera.resize(64, 0);
        assert!(!verificar(&publica, &[0x72], &fuera), "s fuera de rango");
        assert!(!verificar(&publica[..31], &[0x72], &firma), "clave corta");
        assert!(!verificar(&publica, &[0x72], &firma[..63]), "firma corta");
        assert!(!verificar(&[0; 32], &[0x72], &firma), "clave nula");
        // y = p (no canónica) en la clave.
        let mut no_canonica = [0xff_u8; 32];
        no_canonica[0] = 0xed;
        no_canonica[31] = 0x7f;
        assert!(!verificar(&no_canonica, &[0x72], &firma), "y = p");
    }

    #[test]
    fn mensaje_v2() {
        assert_eq!(
            mensaje_decision("abc", "ui_filtrar", "bb", 1_700_000_000_000, "aprobada"),
            b"brida-decision/v2|abc|ui_filtrar|bb|1700000000000|aprobada".to_vec()
        );
    }
}
