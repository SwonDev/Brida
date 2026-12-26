//! Rutas temporales confinadas y extracción de artefactos ya verificados.

use super::{
    Component, CrearCarpetaTemporal, ErrorSuministro, Ordering, Path, PathBuf, SECUENCIA_TEMP,
    UsoRutaTemporal, digest_archivo, error, fs, paquete,
};

fn carpeta_temporal(
    root: &Path,
    relativa: &Path,
    informe: &str,
    campo: &str,
    crear: CrearCarpetaTemporal,
    creadas: &mut Vec<PathBuf>,
) -> Result<PathBuf, ErrorSuministro> {
    let mut actual = root.to_path_buf();
    for componente in relativa.components() {
        let Component::Normal(nombre) = componente else {
            return Err(error(
                18,
                informe,
                campo,
                "la ruta debe estar normalizada y no puede contener '..'",
            ));
        };
        actual.push(nombre);
        match fs::symlink_metadata(&actual) {
            Ok(meta) if meta.file_type().is_symlink() || !meta.is_dir() => {
                return Err(error(
                    18,
                    informe,
                    campo,
                    "las carpetas de BRIDA_TMP deben ser directorios reales, no enlaces",
                ));
            }
            Ok(_) => {}
            Err(e)
                if e.kind() == std::io::ErrorKind::NotFound
                    && crear == CrearCarpetaTemporal::SiFalta =>
            {
                fs::create_dir(&actual).map_err(|crear_error| {
                    error(
                        18,
                        informe,
                        campo,
                        format!("no se puede preparar la carpeta temporal: {crear_error}"),
                    )
                })?;
                creadas.push(actual.clone());
                let meta = fs::symlink_metadata(&actual).map_err(|comprobar_error| {
                    error(
                        18,
                        informe,
                        campo,
                        format!("no se puede comprobar la carpeta temporal: {comprobar_error}"),
                    )
                })?;
                if meta.file_type().is_symlink() || !meta.is_dir() {
                    return Err(error(
                        18,
                        informe,
                        campo,
                        "la carpeta temporal creada no es un directorio real",
                    ));
                }
            }
            Err(e) => {
                return Err(error(
                    18,
                    informe,
                    campo,
                    format!("carpeta de salida inaccesible: {e}"),
                ));
            }
        }
        actual = actual.canonicalize().map_err(|e| {
            error(
                18,
                informe,
                campo,
                format!("carpeta de salida inaccesible: {e}"),
            )
        })?;
        if !actual.starts_with(root) {
            return Err(error(
                18,
                informe,
                campo,
                "la ruta de salida sale del scratch asignado en BRIDA_TMP",
            ));
        }
    }
    Ok(actual)
}

fn raiz_temporal_canonica(informe: &str, campo: &str) -> Result<PathBuf, ErrorSuministro> {
    let brida_tmp = std::env::var_os("BRIDA_TMP")
        .map(PathBuf::from)
        .ok_or_else(|| error(18, informe, campo, "BRIDA_TMP es obligatorio"))?;
    let canon_tmp = brida_tmp.canonicalize().map_err(|e| {
        error(
            18,
            informe,
            campo,
            format!("BRIDA_TMP no está disponible: {e}"),
        )
    })?;
    if !canon_tmp.is_dir() {
        return Err(error(
            18,
            informe,
            campo,
            "BRIDA_TMP debe ser un directorio",
        ));
    }
    Ok(canon_tmp)
}

pub(super) fn retirar_directorios_vacios(creados: &[PathBuf]) -> Result<(), String> {
    let mut errores = Vec::new();
    for directorio in creados.iter().rev() {
        match fs::remove_dir(directorio) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => errores.push(error.to_string()),
        }
    }
    if errores.is_empty() {
        Ok(())
    } else {
        Err(errores.join("; "))
    }
}

pub(super) fn ruta_temporal_asignada(
    destino: &Path,
    informe: &str,
    campo: &str,
    uso: UsoRutaTemporal,
) -> Result<PathBuf, ErrorSuministro> {
    ruta_temporal_asignada_con_creadas(destino, informe, campo, uso).map(|(ruta, _)| ruta)
}

fn ruta_temporal_bajo_raiz(
    destino: &Path,
    informe: &str,
    campo: &str,
    uso: UsoRutaTemporal,
    creadas: &mut Vec<PathBuf>,
) -> Result<(PathBuf, PathBuf), ErrorSuministro> {
    if !destino.is_absolute() {
        return Err(error(
            18,
            informe,
            campo,
            "--salida debe ser una ruta absoluta bajo BRIDA_TMP",
        ));
    }
    let canon_tmp = raiz_temporal_canonica(informe, campo)?;
    let relativa = destino.strip_prefix(&canon_tmp).map_err(|_| {
        error(
            18,
            informe,
            campo,
            "la ruta de salida sale del scratch asignado en BRIDA_TMP",
        )
    })?;
    if relativa
        .components()
        .any(|parte| !matches!(parte, Component::Normal(_)))
    {
        return Err(error(
            18,
            informe,
            campo,
            "la ruta debe estar normalizada y no puede contener '..'",
        ));
    }
    let nombre = relativa
        .file_name()
        .ok_or_else(|| error(18, informe, campo, "falta el nombre de archivo"))?;
    let padre_relativo = relativa.parent().unwrap_or_else(|| Path::new(""));
    let crear_padre = if uso == UsoRutaTemporal::CrearNueva {
        CrearCarpetaTemporal::SiFalta
    } else {
        CrearCarpetaTemporal::ExigirExistente
    };
    let canon_padre = carpeta_temporal(
        &canon_tmp,
        padre_relativo,
        informe,
        campo,
        crear_padre,
        creadas,
    )?;
    Ok((canon_tmp, canon_padre.join(nombre)))
}

pub(super) fn ruta_temporal_asignada_con_creadas(
    destino: &Path,
    informe: &str,
    campo: &str,
    uso: UsoRutaTemporal,
) -> Result<(PathBuf, Vec<PathBuf>), ErrorSuministro> {
    let mut creadas = Vec::new();
    let resultado = (|| {
        let (canon_tmp, ruta) =
            ruta_temporal_bajo_raiz(destino, informe, campo, uso, &mut creadas)?;
        match fs::symlink_metadata(&ruta) {
            Ok(_) if uso == UsoRutaTemporal::CrearNueva => {
                return Err(error(
                    18,
                    informe,
                    campo,
                    "la ruta de salida ya existe; no se sobrescribe",
                ));
            }
            Ok(meta) if meta.file_type().is_symlink() || !meta.is_file() => {
                return Err(error(
                    18,
                    informe,
                    campo,
                    "la entrada debe ser un archivo regular, no un enlace",
                ));
            }
            Ok(_) => {
                let canon_ruta = ruta.canonicalize().map_err(|e| {
                    error(
                        18,
                        informe,
                        campo,
                        format!("archivo de entrada inaccesible: {e}"),
                    )
                })?;
                if !canon_ruta.starts_with(&canon_tmp) {
                    return Err(error(
                        18,
                        informe,
                        campo,
                        "la ruta de entrada sale del scratch asignado en BRIDA_TMP",
                    ));
                }
                return Ok(canon_ruta);
            }
            Err(e)
                if e.kind() == std::io::ErrorKind::NotFound
                    && uso == UsoRutaTemporal::CrearNueva => {}
            Err(e) => {
                return Err(error(
                    18,
                    informe,
                    campo,
                    format!("archivo de entrada inaccesible: {e}"),
                ));
            }
        }
        Ok(ruta)
    })();

    match resultado {
        Ok(ruta) => Ok((ruta, creadas)),
        Err(mut error) => {
            if let Err(limpieza) = retirar_directorios_vacios(&creadas) {
                error
                    .mensaje
                    .push_str("; no se pudieron retirar carpetas temporales: ");
                error.mensaje.push_str(&limpieza);
            }
            Err(error)
        }
    }
}

pub(super) fn ruta_temporal_unica(destino: &Path, etiqueta: &str) -> PathBuf {
    let secuencia = SECUENCIA_TEMP.fetch_add(1, Ordering::Relaxed);
    let nombre = destino.file_name().unwrap_or_default().to_string_lossy();
    destino.with_file_name(format!(
        ".{nombre}.{etiqueta}.{}.{secuencia}",
        std::process::id()
    ))
}

pub(super) fn publicar_sin_sobrescribir(
    temporal: &Path,
    destino: &Path,
    informe: &str,
) -> Result<(), ErrorSuministro> {
    fs::hard_link(temporal, destino).map_err(|e| {
        error(
            18,
            informe,
            "",
            format!("no se pudo publicar el archivo verificado sin sobrescribir: {e}"),
        )
    })?;
    fs::remove_file(temporal).map_err(|e| {
        error(
            18,
            informe,
            "",
            format!("archivo publicado, pero no se pudo retirar el temporal: {e}"),
        )
    })
}

/// Extrae una descarga ya verificada; vuelve a calcular SHA y bytes sobre el mismo archivo.
///
/// # Errors
///
/// Rechaza archivos ajenos al scratch y cualquier divergencia antes de extraerlos.
pub fn extraer_verificado(
    archivo: &Path,
    sha256: &str,
    bytes: u64,
    destino: &Path,
) -> Result<PathBuf, ErrorSuministro> {
    let fuente = ruta_temporal_asignada(
        archivo,
        "artefacto",
        "--artefacto",
        UsoRutaTemporal::LeerExistente,
    )?;
    let digest = digest_archivo(&fuente).ok_or_else(|| {
        error(
            15,
            "artefacto",
            "",
            "no se pudo calcular SHA-256 del archivo local",
        )
    })?;
    let tam = fs::metadata(&fuente)
        .map_err(|e| {
            error(
                15,
                "artefacto",
                "",
                format!("no se puede leer el archivo local: {e}"),
            )
        })?
        .len();
    if digest != sha256 || tam != bytes {
        return Err(error(
            15,
            "artefacto",
            "",
            "el archivo local no coincide con sha256_asset y bytes",
        ));
    }
    let destino =
        ruta_temporal_asignada(destino, "extraer", "--destino", UsoRutaTemporal::CrearNueva)?;
    let etapa = ruta_temporal_unica(&destino, "extraccion");
    fs::create_dir(&etapa).map_err(|e| {
        error(
            18,
            "destino",
            "",
            format!("no se pudo crear la carpeta de extracción: {e}"),
        )
    })?;
    match paquete::extraer_paquete(&fuente, &etapa) {
        Ok(()) => {
            if let Err(e) = fs::rename(&etapa, &destino) {
                let _ = fs::remove_dir_all(&etapa);
                return Err(error(
                    18,
                    "destino",
                    "",
                    format!("no se pudo publicar la extracción: {e}"),
                ));
            }
            Ok(destino)
        }
        Err(e) => {
            let limpieza = fs::remove_dir_all(&etapa);
            let detalle = match limpieza {
                Ok(()) => format!("extracción fallida: {e}"),
                Err(limpieza) => {
                    format!("extracción fallida: {e}; no se pudo limpiar la etapa: {limpieza}")
                }
            };
            Err(error(20, "artefacto", "", detalle))
        }
    }
}

/// Lee la identidad del artefacto desde un manifiesto local validado y lo extrae desde disco.
///
/// # Errors
///
/// Devuelve un diagnóstico si la cadena o el archivo no valida, o si falla la extracción segura.
pub fn instalar_id(
    root: &Path,
    id: &str,
    archivo: &Path,
    destino: &Path,
) -> Result<PathBuf, ErrorSuministro> {
    let manifiesto = super::manifiesto_para_consumo(root, id)?;
    extraer_verificado(
        archivo,
        &manifiesto.sha_asset,
        manifiesto.bytes_asset,
        destino,
    )
}
