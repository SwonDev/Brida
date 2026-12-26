//! Lectura y validación de manifiestos, catálogo y artefactos declarados.

use super::{
    ArtefactoVerificado, ErrorSuministro, ManifiestoCargado, Path, Permiso, ResolverValidado,
    VERSION_ESQUEMA, Value, campo_str, campo_u64, error, es_sha256, json_desde, normalizar_paquete,
    permiso, ruta_dentro,
};

fn url_permitida(tipo: &str, repo: &str, tag: &str, commit: &str, url: &str) -> bool {
    if url.contains('@') || url.contains('#') || url.contains('?') {
        return false;
    }
    match tipo {
        "pypi" => url.starts_with("https://files.pythonhosted.org/packages/"),
        "github-release" => url.starts_with(&format!(
            "https://github.com/{repo}/releases/download/{tag}/"
        )),
        "github-tag" | "github-commit" => {
            url == format!("https://codeload.github.com/{repo}/tar.gz/{commit}")
        }
        _ => false,
    }
}

fn leer_resolver_validado<'a>(
    id: &str,
    permitido: Permiso,
    resolver: &'a Value,
    ruta_manifest: &str,
) -> Result<ResolverValidado<'a>, ErrorSuministro> {
    let tipo = campo_str(resolver, "tipo", ruta_manifest, "/resolver")?;
    let repo = campo_str(resolver, "repo", ruta_manifest, "/resolver")?;
    let version = campo_str(resolver, "version", ruta_manifest, "/resolver")?;
    let commit = campo_str(resolver, "commit", ruta_manifest, "/resolver")?;
    if tipo != permitido.tipo || repo != permitido.repo {
        return Err(error(
            11,
            ruta_manifest,
            "/resolver",
            format!("origen fuera de allowlist: {tipo} {repo}"),
        ));
    }
    if commit.len() != 40 || !commit.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(error(
            11,
            ruta_manifest,
            "/resolver/commit",
            "se exige commit completo de 40 hexadecimales",
        ));
    }
    let tag = resolver.get("tag").and_then(Value::as_str).unwrap_or("");
    if tag.is_empty() {
        let motivo = resolver
            .get("motivo_sin_tag")
            .and_then(Value::as_str)
            .unwrap_or("");
        if id != "megakernel" || motivo.trim().is_empty() {
            return Err(error(
                11,
                ruta_manifest,
                "/resolver/tag",
                "falta etiqueta inmutable; solo megakernel admite ausencia documentada",
            ));
        }
    } else if matches!(
        tag.to_ascii_lowercase().as_str(),
        "main" | "master" | "latest" | "head"
    ) || tag.contains("refs/heads/")
    {
        return Err(error(
            11,
            ruta_manifest,
            "/resolver/tag",
            "etiqueta flotante rechazada",
        ));
    }

    Ok(ResolverValidado {
        tipo,
        repo,
        version,
        commit,
        tag,
    })
}

const RUTA_CATALOGO: &str = "backend/gestor_modelos/motores.json";

fn validar_licencia_catalogo(
    id: &str,
    motor: &Value,
    permitido: Permiso,
) -> Result<(), ErrorSuministro> {
    let licencia = campo_str(motor, "licencia", RUTA_CATALOGO, &format!("/{id}"))?;
    if licencia != permitido.licencia {
        return Err(error(
            17,
            RUTA_CATALOGO,
            format!("/{id}/licencia"),
            format!("la licencia del catálogo debe ser {}", permitido.licencia),
        ));
    }
    Ok(())
}

fn validar_origen_catalogo(
    id: &str,
    origen: &Value,
    resolver: ResolverValidado<'_>,
) -> Result<(), ErrorSuministro> {
    let tipo = campo_str(origen, "tipo", RUTA_CATALOGO, &format!("/{id}/origen"))?;
    let repo = campo_str(origen, "repo", RUTA_CATALOGO, &format!("/{id}/origen"))?;
    if tipo != resolver.tipo || repo != resolver.repo {
        return Err(error(
            11,
            RUTA_CATALOGO,
            format!("/{id}/origen"),
            "el resolver diverge del catálogo vigente",
        ));
    }
    Ok(())
}

fn validar_pin_suministro(
    id: &str,
    origen: &Value,
    resolver: ResolverValidado<'_>,
) -> Result<(), ErrorSuministro> {
    let ruta = format!("/{id}/origen/suministro");
    let suministro = origen.get("suministro").ok_or_else(|| {
        error(
            11,
            RUTA_CATALOGO,
            ruta.clone(),
            format!("motor {id}: falta el pin de suministro del catálogo"),
        )
    })?;
    let version = campo_str(suministro, "version", RUTA_CATALOGO, &ruta)?;
    if version != resolver.version {
        return Err(error(
            11,
            RUTA_CATALOGO,
            format!("{ruta}/version"),
            format!(
                "motor {id}: versión del catálogo {version} y versión del manifiesto {}",
                resolver.version
            ),
        ));
    }
    let commit = campo_str(suministro, "commit", RUTA_CATALOGO, &ruta)?;
    if commit != resolver.commit {
        return Err(error(
            11,
            RUTA_CATALOGO,
            format!("{ruta}/commit"),
            format!(
                "motor {id}: commit del catálogo {commit} y commit del manifiesto {}",
                resolver.commit
            ),
        ));
    }
    Ok(())
}

fn validar_campos_fijados(
    id: &str,
    origen: &Value,
    resolver: ResolverValidado<'_>,
) -> Result<(), ErrorSuministro> {
    for clave in ["commit", "version_fijada", "ultima_verificada", "etiqueta"] {
        let Some(fijo) = origen.get(clave).and_then(Value::as_str) else {
            continue;
        };
        let declarado = match clave {
            "commit" => resolver.commit,
            "etiqueta" => resolver.tag,
            _ => resolver.version,
        };
        if fijo == declarado {
            continue;
        }
        let detalle = if clave == "commit" {
            format!(
                "motor {id}: commit del catálogo {fijo} y commit del manifiesto {}",
                resolver.commit
            )
        } else {
            format!(
                "motor {id}: versión del catálogo {fijo} y versión del manifiesto {}",
                resolver.version
            )
        };
        return Err(error(
            11,
            RUTA_CATALOGO,
            format!("/{id}/origen/{clave}"),
            detalle,
        ));
    }
    Ok(())
}

fn validar_resolver_catalogo(
    root: &Path,
    id: &str,
    permitido: Permiso,
    resolver: ResolverValidado<'_>,
) -> Result<(), ErrorSuministro> {
    let ruta = root.join(RUTA_CATALOGO);
    ruta_dentro(root, &ruta, RUTA_CATALOGO, "")?;
    let catalogo = json_desde(&ruta, RUTA_CATALOGO)?;
    let origen = catalogo
        .get(id)
        .and_then(|motor| motor.get("origen"))
        .ok_or_else(|| {
            error(
                11,
                RUTA_CATALOGO,
                format!("/{id}/origen"),
                "motor ausente del catálogo",
            )
        })?;
    let motor = catalogo.get(id).ok_or_else(|| {
        error(
            11,
            RUTA_CATALOGO,
            format!("/{id}"),
            "motor ausente del catálogo",
        )
    })?;
    validar_licencia_catalogo(id, motor, permitido)?;
    validar_origen_catalogo(id, origen, resolver)?;
    validar_pin_suministro(id, origen, resolver)?;
    validar_campos_fijados(id, origen, resolver)
}

fn validar_catalogo(
    root: &Path,
    id: &str,
    permitido: Permiso,
    resolver: &Value,
    ruta_manifest: &str,
) -> Result<(String, String, String), ErrorSuministro> {
    let resolver = leer_resolver_validado(id, permitido, resolver, ruta_manifest)?;
    validar_resolver_catalogo(root, id, permitido, resolver)?;
    Ok((
        resolver.version.to_owned(),
        resolver.repo.to_owned(),
        resolver.commit.to_owned(),
    ))
}

pub(super) fn cargar_manifiesto_validado(
    root: &Path,
    id: &str,
) -> Result<ManifiestoCargado, ErrorSuministro> {
    let permitido = permiso(id).ok_or_else(|| {
        error(
            11,
            "datos/suministro/manifiestos",
            id,
            "ID fuera de allowlist",
        )
    })?;
    let relativa = format!("datos/suministro/manifiestos/{id}.json");
    let ruta_manifest = root.join(&relativa);
    ruta_dentro(root, &ruta_manifest, &relativa, "")?;
    let manifest = json_desde(&ruta_manifest, &relativa)?;
    if campo_str(&manifest, "schema", &relativa, "")? != VERSION_ESQUEMA {
        return Err(error(
            10,
            &relativa,
            "/schema",
            format!("se exige {VERSION_ESQUEMA}"),
        ));
    }
    if campo_str(&manifest, "id", &relativa, "")? != id {
        return Err(error(
            10,
            &relativa,
            "/id",
            "el nombre del manifiesto no coincide con el ID",
        ));
    }
    let resolver = manifest
        .get("resolver")
        .ok_or_else(|| error(10, &relativa, "/resolver", "falta el resolver"))?;
    let (version, repo, commit) = validar_catalogo(root, id, permitido, resolver, &relativa)?;
    let licencia = campo_str(&manifest, "licencia", &relativa, "")?;
    if licencia != permitido.licencia {
        return Err(error(
            17,
            &relativa,
            "/licencia",
            format!("se esperaba {}", permitido.licencia),
        ));
    }

    Ok(ManifiestoCargado {
        valor: manifest,
        permiso: permitido,
        relativa,
        version,
        repo,
        commit,
    })
}

fn nombre_artefacto_python_valido(nombre: &str) -> bool {
    let Some((antes_extension, extension)) = nombre.rsplit_once('.') else {
        return false;
    };
    if extension.eq_ignore_ascii_case("whl") {
        return true;
    }
    if !extension.eq_ignore_ascii_case("gz") {
        return false;
    }
    antes_extension
        .rsplit_once('.')
        .is_some_and(|(_, extension)| extension.eq_ignore_ascii_case("tar"))
}

fn validar_nombre_artefacto_pypi(
    manifiesto: &Value,
    url: &str,
    relativa: &str,
) -> Result<(), ErrorSuministro> {
    let nombre = manifiesto
        .get("raiz")
        .and_then(|r| r.get("paquete"))
        .and_then(Value::as_str)
        .ok_or_else(|| {
            error(
                11,
                relativa,
                "/raiz/paquete",
                "un artefacto PyPI debe declarar su paquete raíz",
            )
        })?;
    let version = manifiesto
        .get("raiz")
        .and_then(|r| r.get("version"))
        .and_then(Value::as_str)
        .ok_or_else(|| {
            error(
                11,
                relativa,
                "/raiz/version",
                "un artefacto PyPI debe declarar su versión raíz",
            )
        })?;
    let archivo = url.rsplit('/').next().unwrap_or_default();
    let prefijo = format!(
        "{}-{}",
        normalizar_paquete(nombre).replace('-', "_"),
        version
    );
    let prefijo_guion = format!("{}-{}", normalizar_paquete(nombre), version);
    if !(archivo
        .to_ascii_lowercase()
        .starts_with(&prefijo.to_ascii_lowercase())
        || archivo
            .to_ascii_lowercase()
            .starts_with(&prefijo_guion.to_ascii_lowercase()))
        || !nombre_artefacto_python_valido(archivo)
    {
        return Err(error(
            11,
            relativa,
            "/artefacto/url",
            "el nombre del artefacto PyPI no coincide con el paquete y versión raíz",
        ));
    }
    Ok(())
}

pub(super) fn validar_artefacto(
    manifiesto: &Value,
    datos: &ManifiestoCargado,
) -> Result<ArtefactoVerificado, ErrorSuministro> {
    let artefacto = manifiesto
        .get("artefacto")
        .ok_or_else(|| error(10, &datos.relativa, "/artefacto", "falta el artefacto"))?;
    let url = campo_str(artefacto, "url", &datos.relativa, "/artefacto")?;
    let sha_asset = campo_str(artefacto, "sha256_asset", &datos.relativa, "/artefacto")?;
    if !es_sha256(sha_asset) {
        return Err(error(
            15,
            &datos.relativa,
            "/artefacto/sha256_asset",
            "SHA-256 inválido",
        ));
    }
    let bytes = campo_u64(artefacto, "bytes", &datos.relativa, "/artefacto")?;
    let resolver = manifiesto
        .get("resolver")
        .ok_or_else(|| error(10, &datos.relativa, "/resolver", "falta el resolver"))?;
    let tipo = campo_str(resolver, "tipo", &datos.relativa, "/resolver")?;
    let tag = resolver.get("tag").and_then(Value::as_str).unwrap_or("");
    if !url_permitida(tipo, &datos.repo, tag, &datos.commit, url) {
        return Err(error(
            11,
            &datos.relativa,
            "/artefacto/url",
            "host, repositorio o ruta fuera de allowlist",
        ));
    }
    if tipo == "pypi" {
        validar_nombre_artefacto_pypi(manifiesto, url, &datos.relativa)?;
    }

    Ok(ArtefactoVerificado {
        url: url.to_owned(),
        sha_asset: sha_asset.to_owned(),
        bytes,
    })
}
