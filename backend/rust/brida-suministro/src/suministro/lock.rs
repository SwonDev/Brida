//! Lectura y validación de locks de dependencias con hashes.

use super::{
    ArtefactoVerificado, ErrorSuministro, ManifiestoCargado, PaquetesLock, Path, Permiso, Value,
    campo_str, digest_archivo, error, es_sha256, fs, leer_lock, normalizar_paquete, ruta_dentro,
    ruta_relativa,
};

fn sin_vcs(texto: &str) -> Option<&str> {
    texto.lines().find(|linea| {
        let l = linea.trim().to_ascii_lowercase();
        !l.is_empty()
            && !l.starts_with('#')
            && (l.contains("git+")
                || l.contains("hg+")
                || l.contains("svn+")
                || l.contains("bzr+")
                || l.starts_with("-e ")
                || l.starts_with("--editable ")
                || l.contains(" @ git"))
    })
}

fn leer_lock_verificado(
    root: &Path,
    id: &str,
    manifiesto: &Value,
    datos: &ManifiestoCargado,
    artefacto: &ArtefactoVerificado,
) -> Result<(String, String), ErrorSuministro> {
    let lock = manifiesto
        .get("lock")
        .ok_or_else(|| error(12, &datos.relativa, "/lock", "falta el lock"))?;
    let lock_rel = campo_str(lock, "ruta", &datos.relativa, "/lock")?;
    if !lock_rel.starts_with("datos/suministro/locks/") {
        return Err(error(
            11,
            &datos.relativa,
            "/lock/ruta",
            "el lock debe vivir bajo datos/suministro/locks",
        ));
    }
    let lock_sha = campo_str(lock, "sha256", &datos.relativa, "/lock")?;
    if !es_sha256(lock_sha) {
        return Err(error(
            13,
            &datos.relativa,
            "/lock/sha256",
            "SHA-256 inválido",
        ));
    }
    let ruta_lock = ruta_relativa(root, lock_rel, &datos.relativa, "/lock/ruta")?;
    if !ruta_lock.is_file() {
        return Err(error(12, lock_rel, "", "lock ausente"));
    }
    ruta_dentro(root, &ruta_lock, lock_rel, "")?;
    let real_lock_sha = digest_archivo(&ruta_lock)
        .ok_or_else(|| error(12, lock_rel, "", "no se puede calcular SHA-256 del lock"))?;
    if real_lock_sha != lock_sha {
        return Err(error(
            13,
            lock_rel,
            "/sha256",
            "el lock cambió sin actualizar el manifiesto",
        ));
    }
    let lock_texto = fs::read_to_string(&ruta_lock)
        .map_err(|e| error(12, lock_rel, "", format!("lock no UTF-8 o ilegible: {e}")))?;
    if let Some(linea) = sin_vcs(&lock_texto) {
        return Err(error(
            14,
            lock_rel,
            "",
            format!("dependencia VCS rechazada: {}", linea.trim()),
        ));
    }
    let cabecera = format!(
        "# brida-raiz id={id} sha256_asset={} bytes={}",
        artefacto.sha_asset, artefacto.bytes
    );
    if !lock_texto.lines().any(|linea| linea.trim() == cabecera) {
        return Err(error(
            15,
            lock_rel,
            "/brida-raiz",
            "digest raíz divergente del artefacto",
        ));
    }
    Ok((lock_rel.to_owned(), lock_texto))
}

fn parsear_paquetes_lock(
    lock_texto: &str,
    lock_rel: &str,
) -> Result<PaquetesLock, ErrorSuministro> {
    // `uv pip compile --generate-hashes` puede terminar cada línea `--hash` con `\`.
    // El parser compartido interpreta el formato de lock, pero conserva ese separador como
    // parte del digest; se elimina solo en la vista entregada al parser, nunca en el archivo.
    let lock_para_lectura = lock_texto
        .lines()
        .map(|linea| {
            let linea = linea.trim_end();
            linea.strip_suffix('\\').unwrap_or(linea)
        })
        .collect::<Vec<_>>()
        .join("\n");
    let lineas_paquete = lock_texto
        .lines()
        .filter(|linea| {
            let limpia = linea.trim();
            !limpia.is_empty()
                && !limpia.starts_with('#')
                && !linea.chars().next().is_some_and(char::is_whitespace)
        })
        .count();
    let paquetes = leer_lock(&lock_para_lectura)
        .map_err(|e| error(14, lock_rel, "", format!("lock inválido: {e}")))?;
    if paquetes.len() != lineas_paquete {
        return Err(error(
            14,
            lock_rel,
            "",
            "el lock contiene paquetes duplicados",
        ));
    }
    for (nombre, (_, hashes)) in &paquetes {
        if hashes.iter().any(|hash| !es_sha256(hash)) {
            return Err(error(
                14,
                lock_rel,
                "",
                format!("hash incompleto para {nombre}"),
            ));
        }
    }
    Ok(paquetes)
}

fn validar_paquete_raiz_lock(
    manifiesto: &Value,
    permiso: Permiso,
    version: &str,
    sha_asset: &str,
    paquetes: &PaquetesLock,
    relativa: &str,
    lock_rel: &str,
) -> Result<(), ErrorSuministro> {
    if let Some(raiz) = manifiesto.get("raiz") {
        let paquete = campo_str(raiz, "paquete", relativa, "/raiz")?;
        let version_raiz = campo_str(raiz, "version", relativa, "/raiz")?;
        let clave = normalizar_paquete(paquete);
        let en_lock = raiz
            .get("en_lock")
            .and_then(Value::as_bool)
            .ok_or_else(|| {
                error(
                    15,
                    relativa,
                    "/raiz/en_lock",
                    "falta el indicador de paquete raíz en el lock",
                )
            })?;
        if version_raiz != version {
            return Err(error(
                15,
                lock_rel,
                "/raiz",
                "versión raíz divergente del manifiesto",
            ));
        }
        if let Some((version_lock, hashes)) = paquetes.get(&clave) {
            if !en_lock || version_lock != version_raiz {
                return Err(error(
                    15,
                    lock_rel,
                    "/raiz",
                    "el paquete raíz del lock contradice el manifiesto",
                ));
            }
            if !hashes.iter().any(|h| h == sha_asset) {
                return Err(error(
                    15,
                    lock_rel,
                    "/raiz",
                    "sha256_asset no está fijado en el hash del paquete raíz",
                ));
            }
        } else if en_lock {
            return Err(error(
                15,
                lock_rel,
                "/raiz",
                "el manifiesto declara el paquete raíz en el lock, pero falta",
            ));
        }
        if permiso.paquete_raiz != Some(paquete) {
            return Err(error(
                11,
                relativa,
                "/raiz/paquete",
                "paquete raíz fuera de allowlist",
            ));
        }
    } else if permiso.paquete_raiz.is_some() {
        return Err(error(
            15,
            relativa,
            "/raiz",
            "falta el paquete raíz publicado",
        ));
    }
    Ok(())
}

pub(super) fn validar_lock_manifesto(
    root: &Path,
    id: &str,
    manifiesto: &Value,
    datos: &ManifiestoCargado,
    artefacto: &ArtefactoVerificado,
) -> Result<PaquetesLock, ErrorSuministro> {
    let (lock_rel, lock_texto) = leer_lock_verificado(root, id, manifiesto, datos, artefacto)?;
    let paquetes = parsear_paquetes_lock(&lock_texto, &lock_rel)?;
    validar_paquete_raiz_lock(
        manifiesto,
        datos.permiso,
        &datos.version,
        &artefacto.sha_asset,
        &paquetes,
        &datos.relativa,
        &lock_rel,
    )?;
    Ok(paquetes)
}
