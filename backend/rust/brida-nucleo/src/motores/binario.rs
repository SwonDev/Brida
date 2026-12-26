//! El ejecutable de un motor de descriptor (`motores_descriptor.preparar_binario` y
//! `es_macho_arm64`): muchos paquetes lo traen dentro de una carpeta, y solo vale si es código
//! arm64.

use std::io::Read as _;
use std::os::unix::fs::symlink;
use std::path::Path;

use super::error::ErrorMotor;
use crate::posix;

/// `CPU_TYPE_ARM64` de las cabeceras Mach-O.
const ARM64: u64 = 0x0100_000C;
/// Lo que se lee del principio del archivo.
const CABECERA: u64 = 4096;
/// Hasta qué profundidad se busca el ejecutable: `relpath(carpeta).count(sep) < 3`.
const PROFUNDIDAD: usize = 3;
/// Cuántas arquitecturas de un binario universal se miran.
const MAX_ARQUITECTURAS: u64 = 8;

/// `int.from_bytes(trozo, "big")`: un trozo corto (o vacío) también vale, como en el original.
fn entero_be<'b>(bytes: impl Iterator<Item = &'b u8>) -> u64 {
    bytes.fold(0_u64, |valor, b| (valor << 8) | u64::from(*b))
}

/// Los primeros ocho bytes de `trozo` (o menos).
fn ocho(trozo: &[u8]) -> &[u8] {
    trozo.get(..8).unwrap_or(trozo)
}

/// `cabecera[desde:hasta]`, vacío si el archivo no llega.
fn trozo(cabecera: &[u8], desde: usize, hasta: usize) -> &[u8] {
    cabecera
        .get(desde.min(cabecera.len())..hasta.min(cabecera.len()))
        .unwrap_or_default()
}

/// `es_macho_arm64(ruta)`: ejecutable Mach-O con código arm64. Un script o un binario x86 no
/// valen, diga lo que diga el nombre.
///
/// # Errors
///
/// [`ErrorMotor::Sistema`] si el archivo no se puede leer.
pub fn es_macho_arm64(ruta: &Path) -> Result<bool, ErrorMotor> {
    let mut cabecera = Vec::new();
    std::fs::File::open(ruta)
        .and_then(|f| f.take(CABECERA).read_to_end(&mut cabecera))
        .map_err(|e| ErrorMotor::sistema(format!("OSError: {e}")))?;
    let magia = trozo(&cabecera, 0, 4);
    if magia == b"\xcf\xfa\xed\xfe" {
        return Ok(entero_be(ocho(trozo(&cabecera, 4, 8)).iter().rev()) == ARM64);
    }
    let paso = match magia {
        b"\xca\xfe\xba\xbe" => 20,
        b"\xca\xfe\xba\xbf" => 32,
        _ => return Ok(false),
    };
    let cuantas = entero_be(ocho(trozo(&cabecera, 4, 8)).iter()).min(MAX_ARQUITECTURAS);
    Ok((0..usize::try_from(cuantas).unwrap_or_default()).any(|i| {
        let desde = 8 + i * paso;
        entero_be(trozo(&cabecera, desde, desde + 4).iter()) == ARM64
    }))
}

/// Las rutas `carpeta/nombre` de un recorrido como el de `os.walk(raiz)` (sin seguir enlaces a
/// carpetas) hasta [`PROFUNDIDAD`] tramos bajo la raíz. Un enlace a una carpeta cuenta como
/// carpeta; un enlace a un archivo o uno roto, como archivo.
fn buscar(carpeta: &str, nombre: &str, tramos: usize, hallados: &mut Vec<String>) {
    let Ok(entradas) = std::fs::read_dir(carpeta) else {
        return;
    };
    for entrada in entradas.flatten() {
        let ruta = posix::unir(carpeta, &[&entrada.file_name().to_string_lossy()]);
        let es_carpeta = Path::new(&ruta).is_dir();
        let es_enlace = entrada.file_type().is_ok_and(|t| t.is_symlink());
        if !es_carpeta {
            if entrada.file_name() == nombre {
                hallados.push(ruta);
            }
        } else if !es_enlace && tramos < PROFUNDIDAD {
            buscar(&ruta, nombre, tramos + 1, hallados);
        }
    }
}

/// `preparar_binario(etapa, nombre)`: deja el ejecutable del paquete en `etapa/nombre` y exige
/// arm64. Si el paquete trae una carpeta con ese nombre, se aparta a `nombre.d`.
///
/// # Errors
///
/// `SinMotor` si no hay exactamente un ejecutable con ese nombre (o es un enlace) o no es de Apple
/// Silicon; [`ErrorMotor::Sistema`] si falla el disco.
pub fn preparar_binario(etapa: &str, nombre: &str) -> Result<(), ErrorMotor> {
    let arriba = posix::unir(etapa, &[nombre]);
    let sistema = |e: std::io::Error| ErrorMotor::sistema(format!("OSError: {e}"));
    if Path::new(&arriba).is_dir() {
        std::fs::rename(&arriba, format!("{arriba}.d")).map_err(sistema)?;
    }
    let mut hallados = Vec::new();
    buscar(etapa, nombre, 0, &mut hallados);
    let unico = match hallados.as_slice() {
        [uno] if !Path::new(uno).is_symlink() => uno,
        _ => {
            return Err(ErrorMotor::sin_motor(format!(
                "el paquete no trae un único ejecutable «{nombre}»"
            )));
        }
    };
    if !es_macho_arm64(Path::new(unico))? {
        return Err(ErrorMotor::sin_motor(format!(
            "«{nombre}» no es un binario de Apple Silicon"
        )));
    }
    if *unico != arriba {
        let relativa = unico
            .strip_prefix(&format!("{etapa}/"))
            .unwrap_or(unico.as_str());
        symlink(relativa, &arriba).map_err(sistema)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn escribir(ruta: &Path, datos: &[u8]) {
        std::fs::create_dir_all(ruta.parent().expect("padre")).expect("carpeta");
        std::fs::write(ruta, datos).expect("archivo");
    }

    fn macho(arq: u32) -> Vec<u8> {
        let mut v = b"\xcf\xfa\xed\xfe".to_vec();
        v.extend(arq.to_le_bytes());
        v
    }

    fn universal(magia: &[u8], paso: usize, arqs: &[u32]) -> Vec<u8> {
        let mut v = magia.to_vec();
        v.extend(u32::try_from(arqs.len()).expect("pocas").to_be_bytes());
        for arq in arqs {
            let mut entrada = arq.to_be_bytes().to_vec();
            entrada.resize(paso, 0);
            v.extend(entrada);
        }
        v
    }

    #[test]
    fn reconoce_arm64_simple_y_universal() {
        let dir = std::env::temp_dir().join(format!("binario-{}", std::process::id()));
        let casos: [(&str, Vec<u8>, bool); 6] = [
            ("arm64", macho(0x0100_000C), true),
            ("x86", macho(0x0100_0007), false),
            (
                "fat",
                universal(b"\xca\xfe\xba\xbe", 20, &[0x0100_0007, 0x0100_000C]),
                true,
            ),
            (
                "fat64",
                universal(b"\xca\xfe\xba\xbf", 32, &[0x0100_000C]),
                true,
            ),
            ("guion", b"#!/bin/sh\n".to_vec(), false),
            ("corto", b"\xcf\xfa\xed\xfe\x0c".to_vec(), false),
        ];
        for (nombre, datos, esperado) in casos {
            let ruta = dir.join(nombre);
            escribir(&ruta, &datos);
            assert_eq!(es_macho_arm64(&ruta).expect("leer"), esperado, "{nombre}");
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn prepara_el_unico_ejecutable_hasta_tres_tramos() {
        let base = std::env::temp_dir().join(format!("preparar-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let etapa = base.join("bien");
        escribir(&etapa.join("eje/dentro/eje"), &macho(0x0100_000C));
        preparar_binario(&etapa.to_string_lossy(), "eje").expect("prepara");
        assert_eq!(
            std::fs::read_link(etapa.join("eje")).expect("enlace"),
            Path::new("eje.d/dentro/eje")
        );
        let hondo = base.join("hondo");
        escribir(&hondo.join("a/b/c/d/eje"), &macho(0x0100_000C));
        assert!(preparar_binario(&hondo.to_string_lossy(), "eje").is_err());
        let dos = base.join("dos");
        escribir(&dos.join("a/eje"), &macho(0x0100_000C));
        escribir(&dos.join("b/eje"), &macho(0x0100_000C));
        assert!(preparar_binario(&dos.to_string_lossy(), "eje").is_err());
        let _ = std::fs::remove_dir_all(base);
    }
}
