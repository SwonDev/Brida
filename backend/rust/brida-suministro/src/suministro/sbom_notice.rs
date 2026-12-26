//! Validación de licencias, inventarios SBOM y avisos NOTICE.

use super::{
    BTreeMap, BTreeSet, CoberturaNotice, ErrorSuministro, FUENTE_DESCONOCIDA, IDS, InventarioSbom,
    LICENCIA_DESCONOCIDA, ManifiestoVerificado, Path, PathBuf, Value, campo_str, error, es_sha256,
    json_desde, normalizar_paquete, permiso, ruta_dentro, ruta_relativa, serial_uuid_valido,
};

pub(super) fn ruta_sbom_manifesto(
    root: &Path,
    manifiesto: &Value,
    relativa: &str,
) -> Result<(String, PathBuf), ErrorSuministro> {
    let sbom = manifiesto
        .get("sbom")
        .ok_or_else(|| error(16, relativa, "/sbom", "falta el SBOM"))?;
    let sbom_rel = campo_str(sbom, "ruta", relativa, "/sbom")?;
    if !sbom_rel.starts_with("datos/suministro/sbom/") {
        return Err(error(
            11,
            relativa,
            "/sbom/ruta",
            "el SBOM debe vivir bajo datos/suministro/sbom",
        ));
    }
    let sbom_path = ruta_relativa(root, sbom_rel, relativa, "/sbom/ruta")?;
    Ok((sbom_rel.to_owned(), sbom_path))
}

fn licencia_de_componente(componente: &Value, ruta: &str) -> Result<bool, ErrorSuministro> {
    let licencias = componente
        .get("licenses")
        .and_then(Value::as_array)
        .ok_or_else(|| {
            error(
                16,
                ruta,
                "/components/licenses",
                "falta una lista de licencias",
            )
        })?;
    if licencias.is_empty() {
        return Err(error(
            16,
            ruta,
            "/components/licenses",
            "lista de licencias vacía",
        ));
    }
    let mut desconocida = false;
    for licencia in licencias {
        let texto = licencia
            .get("expression")
            .and_then(Value::as_str)
            .or_else(|| {
                licencia
                    .get("license")
                    .and_then(|l| l.get("id"))
                    .and_then(Value::as_str)
            })
            .or_else(|| {
                licencia
                    .get("license")
                    .and_then(|l| l.get("name"))
                    .and_then(Value::as_str)
            })
            .ok_or_else(|| {
                error(
                    16,
                    ruta,
                    "/components/licenses",
                    "licencia sin expresión SPDX ni LicenseRef",
                )
            })?;
        if texto.eq_ignore_ascii_case("NOASSERTION") {
            return Err(error(
                16,
                ruta,
                "/components/licenses",
                "NOASSERTION no es una licencia cerrada",
            ));
        }
        if texto == LICENCIA_DESCONOCIDA {
            desconocida = true;
        } else if !expresion_spdx_conocida(texto) {
            return Err(error(
                16,
                ruta,
                "/components/licenses",
                "una licencia no reconocida debe declararse LicenseRef-Desconocida",
            ));
        }
    }
    if desconocida {
        let tiene_fuente = componente
            .get("properties")
            .and_then(Value::as_array)
            .is_some_and(|props| {
                props.iter().any(|p| {
                    p.get("name").and_then(Value::as_str) == Some("brida:fuente-licencia")
                        && p.get("value").and_then(Value::as_str) == Some(FUENTE_DESCONOCIDA)
                })
            });
        if !tiene_fuente {
            return Err(error(
                16,
                ruta,
                "/components/properties/brida:fuente-licencia",
                "la licencia desconocida debe bloquear la publicación",
            ));
        }
    }
    Ok(desconocida)
}

const IDENTIFICADORES_SPDX: &[&str] = &[
    "Apache-2.0",
    "MIT",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "ISC",
    "Zlib",
    "PSF-2.0",
    "MPL-2.0",
    "GPL-2.0-only",
    "GPL-2.0-or-later",
    "GPL-3.0-only",
    "GPL-3.0-or-later",
    "LGPL-3.0-only",
    "AGPL-3.0-only",
    "OFL-1.1",
    "CC0-1.0",
    "CC-BY-4.0",
    "CC-BY-SA-4.0",
    "CC-BY-NC-4.0",
    "Unlicense",
    "MIT-0",
    "0BSD",
];

// Excepciones publicadas en SPDX License List 3.29.0; una excepción desconocida no se
// considera válida solo por tener sintaxis de identificador.
const EXCEPCIONES_SPDX: &[&str] = &[
    "389-exception",
    "Asterisk-exception",
    "Asterisk-linking-protocols-exception",
    "Autoconf-exception-2.0",
    "Autoconf-exception-3.0",
    "Autoconf-exception-generic",
    "Autoconf-exception-generic-3.0",
    "Autoconf-exception-macro",
    "Bison-exception-1.24",
    "Bison-exception-2.2",
    "Bootloader-exception",
    "CGAL-linking-exception",
    "Classpath-exception-2.0",
    "Classpath-exception-2.0-short",
    "CLISP-exception-2.0",
    "cryptsetup-OpenSSL-exception",
    "Digia-Qt-LGPL-exception-1.1",
    "DigiRule-FOSS-exception",
    "eCos-exception-2.0",
    "erlang-otp-linking-exception",
    "Fawkes-Runtime-exception",
    "FLTK-exception",
    "fmt-exception",
    "Font-exception-2.0",
    "freertos-exception-2.0",
    "GCC-exception-2.0",
    "GCC-exception-2.0-note",
    "GCC-exception-3.1",
    "Gmsh-exception",
    "GNAT-exception",
    "GNOME-examples-exception",
    "GNU-compiler-exception",
    "gnu-javamail-exception",
    "Google-Patent-WebM",
    "GPL-3.0-389-ds-base-exception",
    "GPL-3.0-interface-exception",
    "GPL-3.0-linking-exception",
    "GPL-3.0-linking-source-exception",
    "GPL-CC-1.0",
    "GStreamer-exception-2005",
    "GStreamer-exception-2008",
    "harbour-exception",
    "i2p-gpl-java-exception",
    "Independent-modules-exception",
    "KiCad-libraries-exception",
    "kvirc-openssl-exception",
    "LGPL-3.0-linking-exception",
    "libpri-OpenH323-exception",
    "Libtool-exception",
    "Linux-syscall-note",
    "LLGPL",
    "LLVM-exception",
    "LZMA-exception",
    "mif-exception",
    "mxml-exception",
    "OCaml-LGPL-linking-exception",
    "OCCT-exception-1.0",
    "OpenJDK-assembly-exception-1.0",
    "openvpn-openssl-exception",
    "PCRE2-exception",
    "polyparse-exception",
    "PS-or-PDF-font-exception-20170817",
    "QPL-1.0-INRIA-2004-exception",
    "Qt-GPL-exception-1.0",
    "Qt-LGPL-exception-1.1",
    "Qwt-exception-1.0",
    "romic-exception",
    "RRDtool-FLOSS-exception-2.0",
    "rsync-linking-exception",
    "SANE-exception",
    "SHL-2.0",
    "SHL-2.1",
    "Simple-Library-Usage-exception",
    "Spelling-Provider-LGPL-exception",
    "sqlitestudio-OpenSSL-exception",
    "stunnel-exception",
    "SWI-exception",
    "Swift-exception",
    "Texinfo-exception",
    "u-boot-exception-2.0",
    "UBDL-exception",
    "Universal-FOSS-exception-1.0",
    "vsftpd-openssl-exception",
    "WxWindows-exception-3.1",
    "x11vnc-openssl-exception",
];

fn tokenizar_spdx(texto: &str) -> Option<Vec<String>> {
    let mut tokens = Vec::new();
    let mut actual = String::new();
    for caracter in texto.chars() {
        if caracter == '(' || caracter == ')' {
            if !actual.is_empty() {
                tokens.push(std::mem::take(&mut actual));
            }
            tokens.push(caracter.to_string());
        } else if caracter.is_whitespace() {
            if !actual.is_empty() {
                tokens.push(std::mem::take(&mut actual));
            }
        } else if caracter.is_ascii_alphanumeric() || matches!(caracter, '-' | '+' | '.') {
            actual.push(caracter);
        } else {
            return None;
        }
    }
    if !actual.is_empty() {
        tokens.push(actual);
    }
    if tokens.is_empty() {
        return None;
    }
    Some(tokens)
}

fn tokens_spdx_validos(tokens: &[String]) -> bool {
    let mut espera_operando = true;
    let mut profundidad = 0_i32;
    let mut indice = 0;
    while indice < tokens.len() {
        let token = tokens[indice].as_str();
        match token {
            "(" if espera_operando => profundidad += 1,
            ")" if !espera_operando && profundidad > 0 => profundidad -= 1,
            "AND" | "OR" if !espera_operando => espera_operando = true,
            "WITH" if !espera_operando => {
                indice += 1;
                let Some(excepcion) = tokens.get(indice) else {
                    return false;
                };
                if !EXCEPCIONES_SPDX.contains(&excepcion.as_str()) {
                    return false;
                }
            }
            identificador if espera_operando && IDENTIFICADORES_SPDX.contains(&identificador) => {
                espera_operando = false;
            }
            _ => return false,
        }
        indice += 1;
    }
    !espera_operando && profundidad == 0
}

fn expresion_spdx_conocida(texto: &str) -> bool {
    tokenizar_spdx(texto).is_some_and(|tokens| tokens_spdx_validos(&tokens))
}

fn validar_cabecera_sbom(sbom: &Value, ruta_relativa: &str) -> Result<(), ErrorSuministro> {
    if sbom.get("bomFormat").and_then(Value::as_str) != Some("CycloneDX")
        || sbom.get("specVersion").and_then(Value::as_str) != Some("1.5")
        || !sbom
            .get("serialNumber")
            .and_then(Value::as_str)
            .is_some_and(serial_uuid_valido)
        || sbom
            .get("version")
            .and_then(Value::as_u64)
            .is_none_or(|v| v == 0)
    {
        return Err(error(16, ruta_relativa, "", "se exige CycloneDX 1.5"));
    }
    Ok(())
}

fn validar_componente_raiz_sbom(
    componente: &Value,
    id: &str,
    datos: &ManifiestoVerificado,
    ruta_relativa: &str,
) -> Result<(), ErrorSuministro> {
    let purl_raiz = format!("pkg:generic/{id}@{}", datos.version);
    if campo_str(componente, "type", ruta_relativa, "/metadata/component")? != "application"
        || campo_str(componente, "name", ruta_relativa, "/metadata/component")? != id
        || campo_str(componente, "version", ruta_relativa, "/metadata/component")? != datos.version
        || campo_str(componente, "purl", ruta_relativa, "/metadata/component")? != purl_raiz
        || campo_str(componente, "bom-ref", ruta_relativa, "/metadata/component")? != purl_raiz
    {
        return Err(error(
            16,
            ruta_relativa,
            "/metadata/component",
            "identidad raíz divergente del manifiesto",
        ));
    }
    let hashes_raiz = componente
        .get("hashes")
        .and_then(Value::as_array)
        .ok_or_else(|| {
            error(
                16,
                ruta_relativa,
                "/metadata/component/hashes",
                "falta el hash del artefacto",
            )
        })?;
    if hashes_raiz.len() != 1
        || hashes_raiz[0].get("alg").and_then(Value::as_str) != Some("SHA-256")
        || hashes_raiz[0].get("content").and_then(Value::as_str) != Some(datos.sha_asset.as_str())
    {
        return Err(error(
            16,
            ruta_relativa,
            "/metadata/component/hashes",
            "sha256_asset del runtime raíz no coincide con el manifiesto",
        ));
    }
    let licencias_raiz = componente
        .get("licenses")
        .and_then(Value::as_array)
        .filter(|licencias| licencias.len() == 1)
        .and_then(|licencias| licencias.first())
        .and_then(|licencia| licencia.get("expression"))
        .and_then(Value::as_str);
    if licencias_raiz != permiso(id).map(|p| p.licencia) {
        return Err(error(
            16,
            ruta_relativa,
            "/metadata/component/licenses",
            "la licencia raíz diverge del catálogo curado",
        ));
    }
    Ok(())
}

fn validar_paquete_sbom(
    componente: &Value,
    ruta_relativa: &str,
) -> Result<(String, String, BTreeSet<String>, bool), ErrorSuministro> {
    let nombre = campo_str(componente, "name", ruta_relativa, "/components")?;
    let version = campo_str(componente, "version", ruta_relativa, "/components")?;
    let clave = normalizar_paquete(nombre);
    if campo_str(componente, "type", ruta_relativa, "/components")? != "library" {
        return Err(error(
            16,
            ruta_relativa,
            "/components/type",
            "cada paquete del lock debe ser una biblioteca",
        ));
    }
    let purl_esperada = format!("pkg:pypi/{clave}@{version}");
    if campo_str(componente, "purl", ruta_relativa, "/components")? != purl_esperada {
        return Err(error(
            16,
            ruta_relativa,
            "/components/purl",
            format!("purl no coincide; se esperaba {purl_esperada}"),
        ));
    }
    let hashes = componente
        .get("hashes")
        .and_then(Value::as_array)
        .ok_or_else(|| {
            error(
                16,
                ruta_relativa,
                "/components/hashes",
                "falta la lista de hashes del paquete",
            )
        })?;
    let mut hashes_sbom = BTreeSet::new();
    for hash in hashes {
        if hash.get("alg").and_then(Value::as_str) != Some("SHA-256") {
            return Err(error(
                16,
                ruta_relativa,
                "/components/hashes",
                "CycloneDX debe inventariar hashes SHA-256",
            ));
        }
        let valor = campo_str(hash, "content", ruta_relativa, "/components/hashes")?;
        if !es_sha256(valor) || !hashes_sbom.insert(valor.to_owned()) {
            return Err(error(
                16,
                ruta_relativa,
                "/components/hashes",
                "hash SHA-256 inválido o duplicado",
            ));
        }
    }
    let desconocida = licencia_de_componente(componente, ruta_relativa)?;
    Ok((clave, version.to_owned(), hashes_sbom, desconocida))
}

fn inventario_sbom(
    componentes: &[Value],
    ruta_relativa: &str,
) -> Result<(InventarioSbom, usize), ErrorSuministro> {
    let mut inventario = BTreeMap::new();
    let mut desconocidas = 0;
    for componente in componentes {
        let nombre = campo_str(componente, "name", ruta_relativa, "/components")?;
        let (clave, version, hashes, desconocida) =
            validar_paquete_sbom(componente, ruta_relativa)?;
        if inventario.insert(clave, (version, hashes)).is_some() {
            return Err(error(
                16,
                ruta_relativa,
                "/components",
                format!("componente duplicado: {nombre}"),
            ));
        }
        desconocidas += usize::from(desconocida);
    }
    Ok((inventario, desconocidas))
}

fn validar_inventario_sbom(
    inventario: &InventarioSbom,
    datos: &ManifiestoVerificado,
    ruta_relativa: &str,
) -> Result<(), ErrorSuministro> {
    let esperado: InventarioSbom = datos
        .paquetes
        .iter()
        .map(|(nombre, (version, hashes))| {
            (
                normalizar_paquete(nombre),
                (version.clone(), hashes.iter().cloned().collect()),
            )
        })
        .collect();
    if inventario != &esperado {
        return Err(error(
            16,
            ruta_relativa,
            "/components",
            "el SBOM no inventaría exactamente el lock",
        ));
    }
    Ok(())
}

fn validar_licencia_paquete_raiz_sbom(
    componentes: &[Value],
    id: &str,
    ruta_relativa: &str,
) -> Result<(), ErrorSuministro> {
    if let Some(paquete_raiz) = permiso(id).and_then(|p| p.paquete_raiz) {
        let clave = normalizar_paquete(paquete_raiz);
        let raiz = componentes.iter().find(|c| {
            c.get("name")
                .and_then(Value::as_str)
                .is_some_and(|n| normalizar_paquete(n) == clave)
        });
        if let Some(raiz) = raiz {
            let expresion = raiz
                .get("licenses")
                .and_then(Value::as_array)
                .and_then(|l| l.first())
                .and_then(|l| l.get("expression"))
                .and_then(Value::as_str);
            if expresion != permiso(id).map(|p| p.licencia) {
                return Err(error(
                    16,
                    ruta_relativa,
                    "/components/licenses",
                    "la licencia del paquete raíz diverge del catálogo curado",
                ));
            }
        }
    }
    Ok(())
}

pub(super) fn validar_sbom(
    root: &Path,
    id: &str,
    datos: &ManifiestoVerificado,
    ruta_relativa: &str,
) -> Result<usize, ErrorSuministro> {
    let ruta = root.join(&datos.sbom_path);
    ruta_dentro(root, &ruta, ruta_relativa, "/sbom/ruta")?;
    let sbom = json_desde(&ruta, ruta_relativa)?;
    validar_cabecera_sbom(&sbom, ruta_relativa)?;
    let componente_raiz = sbom
        .get("metadata")
        .and_then(|metadata| metadata.get("component"))
        .ok_or_else(|| {
            error(
                16,
                ruta_relativa,
                "/metadata/component",
                "falta el runtime raíz",
            )
        })?;
    validar_componente_raiz_sbom(componente_raiz, id, datos, ruta_relativa)?;
    let componentes = sbom
        .get("components")
        .and_then(Value::as_array)
        .ok_or_else(|| {
            error(
                16,
                ruta_relativa,
                "/components",
                "falta la lista de componentes",
            )
        })?;
    let (inventario, desconocidas) = inventario_sbom(componentes, ruta_relativa)?;
    validar_inventario_sbom(&inventario, datos, ruta_relativa)?;
    validar_licencia_paquete_raiz_sbom(componentes, id, ruta_relativa)?;
    Ok(desconocidas)
}

fn seleccionar_filas_notice<'a>(
    componentes: &'a [Value],
    ids: &[String],
    cobertura: CoberturaNotice,
    relativa: &str,
) -> Result<BTreeMap<String, &'a Value>, ErrorSuministro> {
    let mut por_motor: BTreeMap<String, &Value> = BTreeMap::new();
    for componente in componentes {
        let id = componente
            .get("runtime_id")
            .and_then(Value::as_str)
            .or_else(|| componente.get("id").and_then(Value::as_str));
        let Some(id) = id else {
            if cobertura == CoberturaNotice::Subconjunto {
                continue;
            }
            return Err(error(
                17,
                relativa,
                "/componentes/runtime_id",
                "falta el identificador",
            ));
        };
        if !ids.iter().any(|seleccionado| seleccionado.as_str() == id) {
            if cobertura == CoberturaNotice::Completa {
                return Err(error(
                    17,
                    relativa,
                    "/componentes/runtime_id",
                    format!("ID fuera de allowlist: {id}"),
                ));
            }
            continue;
        }
        if permiso(id).is_none() {
            return Err(error(
                17,
                relativa,
                "/componentes/runtime_id",
                format!("ID fuera de allowlist: {id}"),
            ));
        }
        if por_motor.insert(id.to_owned(), componente).is_some() {
            return Err(error(
                17,
                relativa,
                "/componentes/runtime_id",
                format!("fila duplicada: {id}"),
            ));
        }
    }
    Ok(por_motor)
}

fn validar_fila_notice(
    id: &str,
    componente: &Value,
    manifiestos: &BTreeMap<String, ManifiestoVerificado>,
    relativa: &str,
) -> Result<(), ErrorSuministro> {
    let permitido = permiso(id).ok_or_else(|| {
        error(
            17,
            relativa,
            "/componentes",
            format!("ID desconocido: {id}"),
        )
    })?;
    let licencia = campo_str(
        componente,
        "licencia",
        relativa,
        &format!("/componentes/{id}"),
    )?;
    let tipo = campo_str(componente, "tipo", relativa, &format!("/componentes/{id}"))?;
    let distribucion = campo_str(
        componente,
        "distribucion",
        relativa,
        &format!("/componentes/{id}"),
    )?;
    let atribucion = componente
        .get("atribucion")
        .and_then(Value::as_bool)
        .ok_or_else(|| {
            error(
                17,
                relativa,
                format!("/componentes/{id}/atribucion"),
                "falta el indicador de atribución",
            )
        })?;
    let nombre_repo = campo_str(
        componente,
        "fuente",
        relativa,
        &format!("/componentes/{id}"),
    )?;
    let revision = campo_str(
        componente,
        "revision",
        relativa,
        &format!("/componentes/{id}"),
    )?;
    let version = campo_str(
        componente,
        "version",
        relativa,
        &format!("/componentes/{id}"),
    )?;
    let esperado = manifiestos
        .get(id)
        .ok_or_else(|| error(17, relativa, "/componentes", "manifiesto no verificado"))?;
    if licencia != permitido.licencia {
        return Err(error(
            17,
            relativa,
            format!("/componentes/{id}/licencia"),
            format!("se esperaba {}", permitido.licencia),
        ));
    }
    if tipo != "motor-externo" || distribucion != "instalado-por-el-usuario" || !atribucion {
        return Err(error(
            17,
            relativa,
            format!("/componentes/{id}"),
            "la fila debe ser motor-externo, instalado-por-el-usuario y atribuir fuente",
        ));
    }
    if nombre_repo != esperado.repo || revision != esperado.commit || version != esperado.version {
        return Err(error(
            17,
            relativa,
            format!("/componentes/{id}"),
            "fuente, revisión o versión no coincide con el manifiesto",
        ));
    }
    Ok(())
}

pub(super) fn validar_notice(
    root: &Path,
    ids: &[String],
    manifiestos: &BTreeMap<String, ManifiestoVerificado>,
) -> Result<(), ErrorSuministro> {
    let relativa = "datos/suministro/NOTICE.runtimes.json";
    let ruta = root.join(relativa);
    ruta_dentro(root, &ruta, relativa, "")?;
    let notice = json_desde(&ruta, relativa)?;
    if notice.get("version").and_then(Value::as_u64) != Some(1) {
        return Err(error(
            17,
            relativa,
            "/version",
            "se exige el formato de inventario versión 1",
        ));
    }
    let componentes = notice
        .get("componentes")
        .and_then(Value::as_array)
        .ok_or_else(|| error(17, relativa, "/componentes", "falta el inventario"))?;
    let cobertura = if ids.len() == IDS.len() {
        CoberturaNotice::Completa
    } else {
        CoberturaNotice::Subconjunto
    };
    let por_motor = seleccionar_filas_notice(componentes, ids, cobertura, relativa)?;
    for id in ids {
        let componente = por_motor.get(id).ok_or_else(|| {
            error(
                17,
                relativa,
                format!("/componentes/{id}"),
                "falta fila NOTICE",
            )
        })?;
        validar_fila_notice(id, componente, manifiestos, relativa)?;
    }
    if cobertura == CoberturaNotice::Completa && por_motor.len() != IDS.len() {
        return Err(error(
            17,
            relativa,
            "/componentes",
            "NOTICE debe contener exactamente los diez runtimes",
        ));
    }
    Ok(())
}
