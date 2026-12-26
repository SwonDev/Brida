//! CLI para verificar y consumir la cadena versionada de suministro.

use std::io::{self, Write};
use std::path::PathBuf;

use brida_suministro::{
    IDS, anotar_rueda_local, descargar_id, instalar_id, preparar_id, validar_promocion, verificar,
};

fn uso() -> &'static str {
    "Uso:\n  brida-suministro verificar [--root RUTA] [--ids id,id]\n  brida-suministro promover [--root RUTA] [--ids id,id]\n  brida-suministro descargar --id ID --salida ABSOLUTA\n  brida-suministro instalar --id ID --artefacto ABSOLUTA --destino ABSOLUTA\n  brida-suministro preparar --id ID --artefacto ABSOLUTA --destino ABSOLUTA\n  brida-suministro rueda-local --rueda ABSOLUTA --salida ABSOLUTA"
}

fn error_argumento(texto: &str) -> String {
    format!("argumentos: {texto}\n{}", uso())
}

fn opciones(args: &[String]) -> Result<(PathBuf, Vec<String>), String> {
    let mut root = std::env::current_dir()
        .map_err(|e| format!("no se pudo leer el directorio actual: {e}"))?;
    let mut ids = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--root" => {
                i += 1;
                root = PathBuf::from(
                    args.get(i)
                        .ok_or_else(|| error_argumento("falta valor de --root"))?,
                );
            }
            "--ids" => {
                if ids.is_some() {
                    return Err(error_argumento("opción repetida: --ids"));
                }
                i += 1;
                let lista = args
                    .get(i)
                    .ok_or_else(|| error_argumento("falta valor de --ids"))?;
                ids = Some(
                    lista
                        .split(',')
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned)
                        .collect(),
                );
            }
            otro => return Err(error_argumento(&format!("opción desconocida: {otro}"))),
        }
        i += 1;
    }
    let ids = ids.unwrap_or_else(|| IDS.iter().map(|id| (*id).to_owned()).collect());
    Ok((root, ids))
}

fn valor(args: &[String], nombre: &str) -> Result<PathBuf, String> {
    let mut encontrados = args.windows(2).filter(|par| par[0] == nombre);
    let primero = encontrados
        .next()
        .ok_or_else(|| error_argumento(&format!("falta {nombre}")))?;
    if encontrados.next().is_some() {
        return Err(error_argumento(&format!("opción repetida: {nombre}")));
    }
    Ok(PathBuf::from(&primero[1]))
}

fn id(args: &[String]) -> Result<String, String> {
    let mut encontrados = args.windows(2).filter(|par| par[0] == "--id");
    let primero = encontrados
        .next()
        .ok_or_else(|| error_argumento("falta --id"))?;
    if encontrados.next().is_some() {
        return Err(error_argumento("opción repetida: --id"));
    }
    Ok(primero[1].clone())
}

fn imprimir(texto: impl AsRef<str>) -> Result<(), (u8, String)> {
    writeln!(io::stdout().lock(), "{}", texto.as_ref())
        .map_err(|e| (20, format!("no se pudo escribir la salida: {e}")))
}

fn ejecutar() -> Result<(), (u8, String)> {
    let mut args = std::env::args().skip(1);
    let comando = args.next().unwrap_or_else(|| "ayuda".to_owned());
    let args: Vec<String> = args.collect();
    if matches!(comando.as_str(), "-h" | "--help" | "ayuda") {
        imprimir(uso())?;
        return Ok(());
    }
    match comando.as_str() {
        "verificar" => {
            let (root, ids) = opciones(&args).map_err(|m| (2, m))?;
            let informe = verificar(&root, &ids).map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(format!(
                "Verificados {} IDs y {} paquetes; {} licencias desconocidas.",
                informe.ids.len(),
                informe.paquetes,
                informe.licencias_desconocidas
            ))?;
            if informe.licencias_desconocidas > 0 {
                imprimir("Publicación bloqueada por licencias desconocidas.")?;
            }
        }
        "promover" => {
            let (root, ids) = opciones(&args).map_err(|m| (2, m))?;
            let informe = verificar(&root, &ids).map_err(|e| (e.codigo, e.mensaje))?;
            validar_promocion(&informe).map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(format!(
                "Promoción verificada para {} IDs y {} paquetes.",
                informe.ids.len(),
                informe.paquetes
            ))?;
        }
        "descargar" => {
            let motor = id(&args).map_err(|m| (2, m))?;
            let salida = valor(&args, "--salida").map_err(|m| (2, m))?;
            let root = std::env::current_dir().map_err(|e| (2, e.to_string()))?;
            let ruta = descargar_id(&root, &motor, &salida).map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(format!("Artefacto verificado: {}", ruta.display()))?;
        }
        "instalar" => {
            let motor = id(&args).map_err(|m| (2, m))?;
            let archivo = valor(&args, "--artefacto").map_err(|m| (2, m))?;
            let destino = valor(&args, "--destino").map_err(|m| (2, m))?;
            let root = std::env::current_dir().map_err(|e| (2, e.to_string()))?;
            let ruta = instalar_id(&root, &motor, &archivo, &destino)
                .map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(format!(
                "Artefacto extraído desde el archivo verificado: {}",
                ruta.display()
            ))?;
        }
        "preparar" => {
            let motor = id(&args).map_err(|m| (2, m))?;
            let archivo = valor(&args, "--artefacto").map_err(|m| (2, m))?;
            let destino = valor(&args, "--destino").map_err(|m| (2, m))?;
            let root = std::env::current_dir().map_err(|e| (2, e.to_string()))?;
            let ruta = preparar_id(&root, &motor, &archivo, &destino)
                .map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(format!(
                "Artefacto descargado y extraído desde el mismo archivo: {}",
                ruta.display()
            ))?;
        }
        "rueda-local" => {
            let rueda = valor(&args, "--rueda").map_err(|m| (2, m))?;
            let recibo = valor(&args, "--salida").map_err(|m| (2, m))?;
            let valor = anotar_rueda_local(&rueda, &recibo).map_err(|e| (e.codigo, e.mensaje))?;
            imprimir(
                serde_json::to_string(&valor)
                    .map_err(|e| (18, format!("no se pudo mostrar el recibo: {e}")))?,
            )?;
        }
        _ => return Err((2, error_argumento(&format!("orden desconocida: {comando}")))),
    }
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if let Err((codigo, mensaje)) = ejecutar() {
        writeln!(io::stderr().lock(), "{mensaje}")?;
        std::process::exit(i32::from(codigo));
    }
    Ok(())
}
