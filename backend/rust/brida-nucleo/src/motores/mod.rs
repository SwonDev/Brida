//! Núcleo de motores de Brida (`gestor_modelos/motores.py`): catálogo y registro, etiquetas y
//! versiones, estado y vetos con fallo cerrado, detección de binarios/destinos y primitivas de
//! instalación, todo sobre [`crate::RutasBrida`] y [`crate::Entorno`] inyectables.
//!
//! Módulos por responsabilidad:
//! - [`barra`]: el estado de cada motor para el menú de la barra (`anotar_estado`).
//! - [`error`]: [`ErrorMotor`] (`SinMotor`, `Aplazada`, `VetosIlegibles`, `NoPortado`).
//! - [`versiones`]: etiquetas, semver, canales, congelaciones, identidad compuesta, notas, pines y locks.
//! - [`catalogo`]: carga de `motores.json` + motores integrados, alias, modalidades, mantenimiento y esquema.
//! - [`estado`]: `motores-instalados.json`, `motores-malos.json` con fallo cerrado, pines y huella del backend.
//! - [`codigo`]: el código de un commit sin git, comprobado contra su árbol.
//! - [`decisiones`]: lo que la persona decidió usar pese a un veto y qué frena a cada motor.
//! - [`desinstalados`]: los que quitó la persona, que nada automático repone.
//! - [`deteccion`]: confianza del volumen, guardas de destino, carpetas, binarios, modalidades y candidatos.
//! - [`red`]: resolución de versiones por red (GitHub, `PyPI`, uzu) sobre una [`red::Red`] inyectable.
//! - [`resolucion`]: herramientas externas del manifiesto de dependencias (candidatas, humo, OSV y juicio).
//! - [`instalacion`]: enlaces atómicos, huellas anti-TOCTOU, activación bajo cerrojo, limpieza y selección pura.
//! - [`paquete`]: descarga verificada, desempaquetado seguro y atestaciones.
//! - [`externo`]: órdenes externas tras un [`externo::Ejecutor`] inyectable.
//! - [`instalar`]: la instalación por fases sobre un [`instalar::Contexto`].
//! - [`entorno_python`]: el entorno de un motor que es un proyecto de Python, con su lock de hashes.
//! - [`uzu`]: el encierro de uzu (entorno cerrado y sin más red que loopback).

pub mod barra;
pub mod binario;
pub mod catalogo;
pub mod codigo;
pub mod decisiones;
pub mod desinstalados;
pub mod deteccion;
pub mod entorno_python;
pub mod error;
pub mod estado;
pub mod externo;
pub mod instalacion;
pub mod instalar;
pub mod instalar_motor;
pub mod legado;
pub mod paquete;
pub mod procedencia;
pub mod red;
pub mod resolucion;
pub mod reversible;
pub(crate) mod seguimiento;
pub mod siempre_ultima;
pub mod uzu;
pub mod versiones;

/// `modalidades.ruta_salud(motor)`: la ruta que demuestra que el motor atiende peticiones. mlx-audio,
/// lmstudio, uzu y acemusic no tienen `/health`.
#[must_use]
pub fn ruta_salud(motor: Option<&str>) -> &'static str {
    match motor {
        Some("mlx-audio" | "lmstudio" | "uzu") => "/v1/models",
        Some("acemusic") => "/api/info",
        _ => "/health",
    }
}

/// Compila una expresión regular literal del código.
///
/// # Panics
///
/// Si el patrón no es válido: son constantes que cubren las pruebas, así que solo puede pasar al
/// escribir uno nuevo mal.
pub(crate) fn compilar_regex(patron: &str) -> regex::Regex {
    match regex::Regex::new(patron) {
        Ok(re) => re,
        // INFALLIBLE: los patrones son constantes literales comprobadas por las pruebas.
        Err(error) => panic!("expresión regular literal inválida ({patron}): {error}"),
    }
}

/// `time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())`: la fecha y hora UTC con que se anotan
/// instalaciones, rehabilitaciones y reversiones para que no se desplacen al cambiar de huso.
pub(crate) fn fecha_utc() -> String {
    jiff::Timestamp::now()
        .strftime("%Y-%m-%dT%H:%M:%SZ")
        .to_string()
}

pub use catalogo::{
    ARCHIVO_INTEGRADOS, EstadoIntegrados, RAIZ_DEDICADOS, ResolucionAlias, SUBTIPOS_VOZ,
    canal_estable_excepcional, es_dedicado, esquema, instalable, instalable_spec,
    leer_motores_integrados, mantenimiento, modalidades, modalidades_por_tipo,
    motivo_no_instalable, motivo_sin_automatico, preferencia_modalidad, registro, registro_desde,
    resolver, solo_manual,
};
pub use deteccion::{
    CandidatoMotor, accesible, actual_legado, aislado_para, ausentes_necesarios, binario,
    binario_activo, binario_instalado, candidatos, carpeta, destino_instalable,
    destino_runtime_disponible, en_nvme, en_raiz_nvme, en_volumen_de_datos, entorno_aislado,
    entorno_instalacion, exigir_destino, identidad_nvme, instalado, migrar_ficha_volumen,
    no_responde, no_responde_enlace, nvme_montado, para_modalidad, raices_del_volumen,
    ruta_registro, sin_respuesta, version_instalada, version_legada, volumen_confiable,
};
pub use error::ErrorMotor;
pub use estado::{
    ARCHIVO_CANDADO_VETOS, ARCHIVO_INSTALADOS, ARCHIVO_MALOS, ARCHIVO_MARCADOR_VETOS,
    ARCHIVO_REVERSIONES_PIN, ARCHIVO_UBICACIONES, CAUSAS_VETO, OrigenRehabilitacion, UsoCandado,
    VETO_DIAS, anotar_malo, asegurar_vetos, documento_vetos, fuentes_pines, huella_backend, malas,
    pin_revertido, pines_identidad, rehabilitar_version, restaurar_pin, retirar_version,
    revertir_pin, ruta_candado_vetos, ruta_instalados, ruta_malos, ruta_marcador_vetos,
    ruta_reversiones_pin, sin_frenos, ubicaciones, validar_vetos, version_verificada,
    versiones_malas, versiones_propias, vetada, vetos, vetos_vencidos,
};
pub use instalacion::{
    FotoEnlaces, HuellaDestino, activar, archivos_identidad, asset_con_digest, commit_instalado,
    digest_archivo, digest_esperado_pypi, enlazar, exigir_congelada, exigir_requisitos,
    foto_enlaces, huella_destino, info_asset, limpiar, restaurar_enlaces, revertir_pin_si_toca,
    rueda_pypi, seleccionar_release_estable, validar_origen_legado, version_anterior_buena,
    versiones_en_uso, versiones_instaladas,
};
pub use versiones::{
    AdmitePrerelease, CANAL_CONGELADA, CANAL_ESTABLE, CANAL_FIJADA, CANAL_VERIFICADA, CANALES,
    CONDICION_MINIMA, ClaveVersion, ENTORNO_PYTHON, MAX_NOTAS, MOTIVO_MINIMO, ModoCanal,
    NumeroVersion, TIPOS_ORIGEN, VERSIONADO_COMPILACIONES, VERSIONADOS_PERMITIDOS,
    attestacion_pep740_esperada, base_identidad, canal, canal_movil, clave_version,
    comprobar_lock_rueda, congelacion, congelada, descarte, es_commit, es_compilacion,
    es_nombre_seguro, es_posterior, es_pre_release, es_sha256, es_version_estable, esta_fijado,
    estable_o_compilacion, etiqueta_estable, exigir_pin_release, fecha_iso, fijacion,
    identidad_version, leer_lock, lock_cumple_requisitos, lock_del_registro, motivo_fijacion,
    nombre_seguro, nombre_version, normalizar_paquete, notas_release, numero_version, pin_coincide,
    pines_dependencias, release_es_estable, requisitos_lista, requisitos_pypi,
    resumen_notas_release, retrocede_de_previa, sdist_permitidos, sha256_rueda_fijada,
    sin_servidor, sin_v, ultima_verificada_de, version_cumple, version_de_etiqueta,
    version_del_canal, version_fijada_de,
};

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeSet;
    use std::os::unix::fs::{PermissionsExt as _, symlink};
    use std::path::Path;

    use serde_json::{Map, json};

    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    #[test]
    fn versiones_etiquetas_y_canales_coinciden_con_python() {
        assert!(es_version_estable("v1.2.3"), "semver estable con v");
        assert!(!es_version_estable("1.2.3rc1"), "rc no es estable");
        assert!(etiqueta_estable("prism-b12178-03ec600"), "build fijada");
        assert!(!etiqueta_estable("atomic-v0.1.66-pre.2026"), "marca pre");
        assert!(!etiqueta_estable("dev-12"), "marca dev");
        assert_eq!(nombre_version("versiones/v0.3.4-b5f30899"), "0.3.4");
        assert_eq!(es_posterior("b5400", "b5399"), Some(true));
        assert_eq!(es_posterior("v0.8.5", "0.8.4"), Some(true));
        assert_eq!(es_posterior("b5400", "0.8.4"), None);
        assert!(retrocede_de_previa("0.9.0rc1", "0.8.5"));
        assert!(!retrocede_de_previa("0.9.0rc1", "0.9.0"));
        assert_eq!(base_identidad("c-8db7003+t2.15"), "c-8db7003");
        assert_eq!(base_identidad("v1.2.3"), "v1.2.3");
        assert!(fecha_iso(Some(&json!("2026-02-28")), "f").is_ok());
        assert!(fecha_iso(Some(&json!("2026-02-30")), "f").is_err());
    }

    #[test]
    fn una_carpeta_de_cache_o_a_medias_no_es_una_version() {
        let tmp = TempDir::nuevo("version-en-disco");
        let rutas = rutas_prueba(&tmp.ruta);
        let mut reg = Map::new();
        reg.insert(
            "demo".to_owned(),
            json!({"nombre": "Demo", "gestion": "registro"}),
        );
        let base = deteccion::carpeta(&rutas, &reg, "demo").expect("carpeta");
        for nombre in [".cache", "notas", "9.0.0.incoming"] {
            std::fs::create_dir_all(Path::new(&base).join(nombre)).expect("crear");
        }
        let en_disco = || deteccion::version_en_disco(&rutas, &reg, "demo").expect("leer");
        assert_eq!(en_disco(), None);
        std::fs::create_dir(Path::new(&base).join("3.0.0")).expect("crear");
        assert_eq!(en_disco().as_deref(), Some("3.0.0"));
    }

    #[test]
    fn vetos_fallan_cerrado_con_marcador_y_protegen_cve() {
        let tmp = TempDir::nuevo("vetos");
        let rutas = rutas_prueba(&tmp.ruta);
        let mut reg = Map::new();
        reg.insert(
            "demo".to_owned(),
            json!({
                "nombre": "Demo",
                "gestion": "registro",
                "binario": "demo-bin",
                "origen": {
                    "tipo": "github-commit",
                    "repo": "org/demo",
                    "commit": "0123456789abcdef0123456789abcdef01234567",
                    "requisitos_lista": ["torch==2.8.0"]
                }
            }),
        );
        // Estado limpio sin archivo ni marca: vacío legítimo.
        assert!(vetos(&rutas, "demo").expect("vacío legítimo").is_empty());

        // Anotamos un veto de versión y verificamos marca y relectura.
        anotar_malo(
            &rutas,
            &reg,
            "demo",
            "v1.0.0",
            Some("fallo humo"),
            "version",
        )
        .expect("anotar veto");
        assert!(
            Path::new(&ruta_marcador_vetos(&rutas)).exists(),
            "marca creada"
        );
        assert!(
            versiones_malas(&rutas, "demo")
                .expect("leer malos")
                .contains("v1.0.0")
        );

        // Si borran motores-malos.json manteniendo la marca, falla cerrado con VetosIlegibles.
        std::fs::remove_file(ruta_malos(&rutas)).expect("borrar malos");
        let err = vetos(&rutas, "demo").expect_err("debe fallar cerrado");
        assert!(matches!(err, ErrorMotor::VetosIlegibles(_)));
        assert_eq!(err.codigo(), Some("vetos"));

        // Veto CVE con paquetes sobre base: protege identidad con torch 2.8 y no se rehabilita.
        std::fs::write(
            ruta_malos(&rutas),
            serde_json::to_string(&json!({
                "demo": [{
                    "version": "c-0123456",
                    "motivo": "CVE-2026-0001",
                    "fecha": "2026-01-01T00:00:00Z",
                    "backend": "abc",
                    "causa": "cve",
                    "cve": ["CVE-2026-0001"],
                    "paquetes": {"torch": "2.8.0"}
                }]
            }))
            .expect("serializar"),
        )
        .expect("escribir cve");
        let malos = versiones_malas(&rutas, "demo").expect("leer cve");
        assert!(vetada(&rutas, &reg, "c-0123456", &malos, Some("demo")).expect("desnuda vetada"));
        assert!(
            vetada(&rutas, &reg, "c-0123456+t2.15", &malos, Some("demo"))
                .expect("registro aún fija torch 2.8.0")
        );
        assert!(
            rehabilitar_version(
                &rutas,
                &reg,
                "demo",
                "c-0123456",
                "intento",
                OrigenRehabilitacion::Manual,
            )
            .is_err(),
            "CVE no se rehabilita"
        );
        // Si el registro sube a torch 2.15.0, la identidad compuesta +t2.15 queda libre.
        reg.insert(
            "demo".to_owned(),
            json!({
                "nombre": "Demo",
                "gestion": "registro",
                "binario": "demo-bin",
                "origen": {
                    "tipo": "github-commit",
                    "repo": "org/demo",
                    "commit": "0123456789abcdef0123456789abcdef01234567",
                    "requisitos_lista": ["torch==2.15.0"]
                }
            }),
        );
        assert!(
            !vetada(&rutas, &reg, "c-0123456+t2.15", &malos, Some("demo"))
                .expect("identidad reparada libre")
        );
        rutas.limpiar_scratch_aislado();
    }

    #[test]
    fn activacion_detecta_toctou_y_enlaces_se_restauran() {
        let tmp = TempDir::nuevo("activar");
        let rutas = rutas_prueba(&tmp.ruta);
        let mut reg = Map::new();
        reg.insert(
            "demo".to_owned(),
            json!({
                "nombre": "Demo",
                "gestion": "registro",
                "binario": "demo-bin",
                "origen": {"tipo": "github-release", "repo": "org/demo", "asset": ".*"}
            }),
        );
        let base = carpeta(&rutas, &reg, "demo").expect("carpeta");
        let v1 = Path::new(&base).join("v1.0.0");
        let v2 = Path::new(&base).join("v2.0.0");
        std::fs::create_dir_all(&v1).expect("crear v1");
        std::fs::create_dir_all(&v2).expect("crear v2");
        let bin1 = v1.join("demo-bin");
        let bin2 = v2.join("demo-bin");
        std::fs::write(&bin1, b"#!/bin/sh\necho v1\n").expect("bin1");
        std::fs::write(&bin2, b"#!/bin/sh\necho v2\n").expect("bin2");
        std::fs::set_permissions(&bin1, std::fs::Permissions::from_mode(0o755)).expect("chmod1");
        std::fs::set_permissions(&bin2, std::fs::Permissions::from_mode(0o755)).expect("chmod2");

        activar(
            &rutas,
            &reg,
            "demo",
            "v1.0.0",
            None,
            None,
            UsoCandado::Tomar,
        )
        .expect("activar v1");
        assert_eq!(
            version_instalada(&rutas, &reg, "demo")
                .expect("version instalada")
                .as_deref(),
            Some("v1.0.0")
        );
        assert!(instalado(&rutas, &reg, "demo"));

        // Huella de v2 antes de alterarla: modificar el binario hace fallar activar (TOCTOU).
        let huella = huella_destino(&rutas, &reg, "demo", "v2.0.0").expect("huella v2");
        let foto = foto_enlaces(&base);
        std::fs::write(&bin2, b"#!/bin/sh\necho alterado\n").expect("alterar bin2");
        assert!(
            activar(
                &rutas,
                &reg,
                "demo",
                "v2.0.0",
                Some(&huella),
                None,
                UsoCandado::Tomar,
            )
            .is_err(),
            "debe rechazar el binario alterado"
        );
        assert_eq!(foto_enlaces(&base), foto, "enlaces intactos tras rechazo");

        // Enlazar v2 y restaurar vuelve a v1.
        enlazar(&base, "v2.0.0").expect("enlazar v2");
        assert_eq!(foto_enlaces(&base).actual.as_deref(), Some("v2.0.0"));
        assert_eq!(foto_enlaces(&base).anterior.as_deref(), Some("v1.0.0"));
        restaurar_enlaces(&base, &foto).expect("restaurar");
        assert_eq!(foto_enlaces(&base), foto);

        // Limpiar con salida_ps = None falla cerrado y conserva todo.
        let v0 = Path::new(&base).join("v0.9.0");
        std::fs::create_dir_all(&v0).expect("crear v0");
        let _ = symlink("v1.0.0", Path::new(&base).join("extra-link"));
        crate::util::guardar_json(
            Path::new(&ruta_instalados(&rutas)),
            &json!({"demo": {"version": "v1.0.0", "versiones": ["v0.9.0", "v1.0.0"]}}),
            None,
        )
        .expect("guardar instalados");
        let conservar: BTreeSet<String> = ["v1.0.0".to_owned()].into_iter().collect();
        limpiar(&rutas, &reg, "demo", &conservar, None).expect("limpiar fail-closed");
        assert!(v0.is_dir(), "sin ps no borra nada");
        limpiar(&rutas, &reg, "demo", &conservar, Some("")).expect("limpiar con ps vacío");
        assert!(!v0.exists(), "v0.9.0 propia sin uso retirada");
        assert!(v1.is_dir(), "v1.0.0 conservada");
        rutas.limpiar_scratch_aislado();
    }

    #[test]
    fn locks_y_ruedas_pypi_validan_estrictamente() {
        let sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        let lock_ok = format!("torch==2.15.0 \\\n    --hash=sha256:{sha}\n");
        let mapa = leer_lock(&lock_ok).expect("lock válido");
        lock_cumple_requisitos(&mapa, &["torch==2.15.0".to_owned()]).expect("cumple");
        assert!(lock_cumple_requisitos(&mapa, &["torch==2.16.0".to_owned()]).is_err());

        let lock_rueda = format!(
            "/tmp/omlx-0.1.0-py3-none-any.whl \\\n    --hash=sha256:{sha}\n\
             mi-fork @ git+https://github.com/org/repo@0123456789abcdef0123456789abcdef01234567\n\
             httpx==0.28.1 \\\n    --hash=sha256:{sha}\n"
        );
        comprobar_lock_rueda(&lock_rueda, sha).expect("lock rueda válido");
        assert!(comprobar_lock_rueda(&lock_rueda, &"f".repeat(64)).is_err());
    }
}
