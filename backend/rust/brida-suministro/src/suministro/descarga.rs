//! Descarga, registro de ruedas y preparación de artefactos.

use super::extraccion::{
    publicar_sin_sobrescribir, retirar_directorios_vacios, ruta_temporal_asignada,
    ruta_temporal_asignada_con_creadas, ruta_temporal_unica,
};
use super::{
    ErrorSuministro, OpenOptions, Path, PathBuf, Red, RedReal, UsoRutaTemporal, Value, Write,
    digest_archivo, error, es_sha256, fs, paquete,
};

/// Descarga un artefacto en un archivo temporal y publica la ruta solo tras validar digest y tamaño.
///
/// # Errors
///
/// Falla con un diagnóstico de URL, scratch, red o integridad; un error no deja archivo de salida.
pub fn descargar_verificado(
    red: &dyn Red,
    url: &str,
    sha256: &str,
    bytes: u64,
    salida: &Path,
) -> Result<PathBuf, ErrorSuministro> {
    if !es_sha256(sha256) || bytes == 0 {
        return Err(error(
            15,
            "artefacto",
            "/sha256_asset",
            "digest o tamaño inválido",
        ));
    }
    let (destino, directorios_creados) = ruta_temporal_asignada_con_creadas(
        salida,
        "descargar",
        "--salida",
        UsoRutaTemporal::CrearNueva,
    )?;
    let temporal = ruta_temporal_unica(&destino, "parcial");
    let resultado = paquete::descargar(red, url, &temporal, Some(sha256), bytes)
        .map_err(|e| error(19, "artefacto", "", format!("descarga fallida: {e}")))
        .and_then(|digest| {
            let tam = fs::metadata(&temporal)
                .map_err(|e| {
                    error(
                        19,
                        "artefacto",
                        "",
                        format!("no se puede medir la descarga: {e}"),
                    )
                })?
                .len();
            if digest != sha256 || tam != bytes {
                return Err(error(
                    15,
                    "artefacto",
                    "/sha256_asset",
                    format!("integridad divergente: SHA {digest}, bytes {tam}"),
                ));
            }
            publicar_sin_sobrescribir(&temporal, &destino, "artefacto")?;
            Ok(destino.clone())
        });
    match resultado {
        Ok(ruta) => Ok(ruta),
        Err(mut original) => {
            let _ = fs::remove_file(&temporal);
            if let Err(limpieza) = retirar_directorios_vacios(&directorios_creados) {
                original
                    .mensaje
                    .push_str("; no se pudieron retirar las carpetas temporales creadas: ");
                original.mensaje.push_str(&limpieza);
            }
            Err(original)
        }
    }
}

/// Descarga y extrae exactamente el mismo archivo validado, sin resolver ni obtener otra fuente.
///
/// # Errors
///
/// Devuelve el primer error de validación, descarga o extracción.
pub fn descargar_y_extraer(
    red: &dyn Red,
    url: &str,
    sha256: &str,
    bytes: u64,
    archivo: &Path,
    destino: &Path,
) -> Result<PathBuf, ErrorSuministro> {
    let descargado = descargar_verificado(red, url, sha256, bytes, archivo)?;
    super::extraccion::extraer_verificado(&descargado, sha256, bytes, destino)
}

/// Registra la evidencia local de una rueda construida fuera de una descarga reproducible.
///
/// # Errors
///
/// Falla si la rueda no puede leerse o si el recibo no puede publicarse sin sobrescribir dentro de
/// `BRIDA_TMP`.
pub fn anotar_rueda_local(rueda: &Path, recibo: &Path) -> Result<Value, ErrorSuministro> {
    let ruta_rueda =
        ruta_temporal_asignada(rueda, "rueda", "--rueda", UsoRutaTemporal::LeerExistente)?;
    let sha256 = digest_archivo(&ruta_rueda)
        .ok_or_else(|| error(15, "rueda", "", "no se pudo calcular SHA-256 de la rueda"))?;
    let bytes = fs::metadata(&ruta_rueda)
        .map_err(|e| error(18, "rueda", "", format!("no se pudo medir la rueda: {e}")))?
        .len();
    let valor = serde_json::json!({"metodo":"rueda-local","reproducible":false,"sha256":sha256,"bytes":bytes});
    let salida = ruta_temporal_asignada(recibo, "recibo", "--salida", UsoRutaTemporal::CrearNueva)?;
    let temporal = ruta_temporal_unica(&salida, "parcial");
    let escritura = (|| {
        let mut archivo = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporal)
            .map_err(|e| {
                error(
                    18,
                    "recibo",
                    "",
                    format!("no se pudo crear el recibo temporal: {e}"),
                )
            })?;
        archivo
            .write_all(&serde_json::to_vec_pretty(&valor).map_err(|e| {
                error(
                    18,
                    "recibo",
                    "",
                    format!("no se pudo serializar el recibo: {e}"),
                )
            })?)
            .map_err(|e| {
                error(
                    18,
                    "recibo",
                    "",
                    format!("no se pudo escribir el recibo: {e}"),
                )
            })?;
        archivo.sync_all().map_err(|e| {
            error(
                18,
                "recibo",
                "",
                format!("no se pudo sincronizar el recibo: {e}"),
            )
        })?;
        publicar_sin_sobrescribir(&temporal, &salida, "recibo")?;
        Ok(valor.clone())
    })();
    if escritura.is_err() {
        let _ = fs::remove_file(&temporal);
    }
    escritura
}

/// Descarga un ID desde los datos versionados, tras verificar toda su cadena local.
///
/// # Errors
///
/// Devuelve un diagnóstico si la cadena local no valida, la red falla o la descarga no coincide
/// con el digest y tamaño fijados.
pub fn descargar_id(root: &Path, id: &str, salida: &Path) -> Result<PathBuf, ErrorSuministro> {
    let manifiesto = super::manifiesto_para_consumo(root, id)?;
    descargar_verificado(
        &RedReal,
        &manifiesto.url,
        &manifiesto.sha_asset,
        manifiesto.bytes_asset,
        salida,
    )
}

/// Descarga y extrae desde la identidad de artefacto leída durante su validación.
///
/// # Errors
///
/// Devuelve un diagnóstico si la cadena, descarga o extracción segura falla.
pub fn preparar_id(
    root: &Path,
    id: &str,
    archivo: &Path,
    destino: &Path,
) -> Result<PathBuf, ErrorSuministro> {
    let manifiesto = super::manifiesto_para_consumo(root, id)?;
    descargar_y_extraer(
        &RedReal,
        &manifiesto.url,
        &manifiesto.sha_asset,
        manifiesto.bytes_asset,
        archivo,
        destino,
    )
}
