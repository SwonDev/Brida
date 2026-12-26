//! `mcode-config`: mantiene `~/.minimax/config.yaml` de mcode con el proveedor local (`local`),
//! sus límites de contexto/salida, visión, dialecto `compat`, herramientas MCP diferidas, fuentes
//! de skills y desactivación de servidores locales ajenos.

pub(crate) mod edicion;

use std::fs;
use std::io::{self, ErrorKind, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::argumentos::{Revision, revisar};
use brida_nucleo::modelo_omision::{self, Uso};
use serde_json::{Map, Value};

use crate::Fila;
use crate::casa::raiz_home_de;
use edicion::{Buscador, Catalogo, ID_PROVEEDOR, Puerto, ResultadoEdicion};

/// Filas de la tabla de órdenes de este grupo (ejecutable entero en Rust).
pub(crate) const FILAS: &[Fila] = &[("mcode-config", None, ejecutar)];

/// Ayuda exacta del CLI (idéntica a la cadena de documentación de `backend/bin/mcode-config`).
const AYUDA: &str = "Deja `config.yaml` de mcode con el proveedor local y sus límites al día.

Por qué existe: mcode **reescribe su `config.yaml`** (se sabe que se lleva por
delante los comentarios y deja los permisos en 644). Si el proveedor desaparece
en una de esas reescrituras, los modelos locales dejan de estar y el síntoma es un
«model unavailable» opaco.

Por eso esto no se ejecuta una vez al conectarlo, sino cada vez que cambian los
modelos: verifica y repara.

Qué escribe, y por qué hacen falta las dos fuentes:

  · **El proveedor** `local` → el puerto de su gestor. Es lo que hace que mcode hable
    con el gestor. El catálogo lo anuncia el propio gestor por `/v1/models`.
  · **El bloque `models:`** con `limit.context` y `attachment` por modelo. El
    descubrimiento NO trae ventana de contexto: mcode busca los límites en
    config.yaml **por id exacto**, y si no los encuentra asume 200.000 — con un
    modelo local de 64k, eso corta la conversación al llenarse.

Los ids del catálogo y las claves de `models:` tienen que coincidir carácter a
carácter o los límites se pierden en silencio; por eso ambos salen del mismo
sitio y hay una comprobación al final.

Solo toca lo que tiene que tocar: si ya está bien, no escribe nada.

Uso:
    mcode-config            repara si hace falta
    mcode-config --ver      enseña qué haría, sin tocar el fichero\n";

/// Modo de ejecución de `mcode-config`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Modo {
    Ver,
    Escribir,
}

/// Lee `~/.minimax/modelos-locales.json`; si falta, no parsea o no es un objeto, devuelve vacío.
fn cargar_catalogo(ruta: &Path) -> Catalogo {
    let Ok(texto) = fs::read_to_string(ruta) else {
        return Catalogo::new();
    };
    let Ok(Value::Object(mapa)) = serde_json::from_str::<Value>(&texto) else {
        return Catalogo::new();
    };
    mapa.into_iter()
        .filter_map(|(k, v)| match v {
            Value::Object(spec) => Some((k, spec)),
            _ => None,
        })
        .collect()
}

/// Comprueba con `saphyr-parser` que `texto` es un único documento YAML sintácticamente válido.
fn validar_yaml(texto: &str) -> bool {
    let mut documentos = 0_usize;
    for evento in saphyr_parser::Parser::new_from_str(texto) {
        let Ok((evento, _)) = evento else {
            return false;
        };
        if matches!(evento, saphyr_parser::Event::DocumentStart(_)) {
            documentos += 1;
            if documentos > 1 {
                return false;
            }
        }
    }
    true
}

/// Describe un error de E/S en español legible.
fn causa_es(error: &io::Error) -> String {
    match error.kind() {
        ErrorKind::PermissionDenied => "permiso denegado".to_owned(),
        ErrorKind::NotFound => "no existe la ruta".to_owned(),
        ErrorKind::ReadOnlyFilesystem => "sistema de archivos de solo lectura".to_owned(),
        ErrorKind::StorageFull => "sin espacio en disco".to_owned(),
        ErrorKind::IsADirectory => "es un directorio".to_owned(),
        ErrorKind::InvalidData => "UTF-8 no válido".to_owned(),
        _ => error.to_string(),
    }
}

/// Escribe `contenido` en el destino real de `destino` (resuelve enlaces, como el original) de forma
/// atómica y con permisos `0600` desde su creación: guarda claves en claro.
pub(crate) fn escribir_atomico_600(destino: &Path, contenido: &[u8]) -> io::Result<()> {
    let destino_real = match fs::canonicalize(destino) {
        Err(error) if error.kind() == ErrorKind::NotFound => destino.to_path_buf(),
        otro => otro?,
    };
    brida_nucleo::escribir_privado(&destino_real, contenido).map_err(|error| match error {
        brida_nucleo::Error::Io { causa, .. } => causa,
        otro => io::Error::other(otro.to_string()),
    })?;
    fs::set_permissions(&destino_real, fs::Permissions::from_mode(0o600))
}

/// `mcp.json`, vacío si no existe; `None` si no se entiende.
fn leer_mcp(ruta: &Path) -> Option<Map<String, Value>> {
    match fs::read_to_string(ruta) {
        Ok(texto) => edicion::leer_mcp(Some(&texto)),
        Err(error) if error.kind() == ErrorKind::NotFound => edicion::leer_mcp(None),
        Err(_) => None,
    }
}

/// Escribe en orden los archivos que traen texto y para en el primero que falla, que dice cuál es.
fn escribir_todos(archivos: &[(&Path, Option<&str>)]) -> bool {
    for (ruta, texto) in archivos {
        if let Some(texto) = texto
            && let Err(error) = escribir_atomico_600(ruta, texto.as_bytes())
        {
            let _ = writeln!(
                io::stderr(),
                "mcode-config: no se pudo escribir {}: {}",
                ruta.display(),
                causa_es(&error)
            );
            return false;
        }
    }
    true
}

/// El catálogo y el texto de `config.yaml`, o con qué salir si no se puede seguir.
fn cargar(raiz_home: &Path, config: &Path) -> Result<(Catalogo, String), ExitCode> {
    if !config.is_file() {
        let _ = writeln!(io::stderr(), "mcode-config: no existe {}", config.display());
        return Err(ExitCode::FAILURE);
    }

    let catalogo = cargar_catalogo(&raiz_home.join(".minimax/modelos-locales.json"));
    if catalogo.is_empty() {
        let _ = writeln!(io::stderr(), "  catálogo vacío o ilegible; no toco nada");
        return Err(ExitCode::SUCCESS);
    }

    let contenido = match fs::read_to_string(config) {
        Ok(texto) => texto,
        Err(error) => {
            let _ = writeln!(
                io::stderr(),
                "mcode-config: no se pudo leer {}: {}",
                config.display(),
                causa_es(&error)
            );
            return Err(ExitCode::FAILURE);
        }
    };
    Ok((catalogo, contenido))
}

/// Ejecuta la reparación sobre un `HOME` concreto (inyectable en pruebas).
fn principal(raiz_home: &Path, modo: Modo) -> ExitCode {
    let config = raiz_home.join(".minimax/config.yaml");
    let (catalogo, contenido) = match cargar(raiz_home, &config) {
        Ok(leido) => leido,
        Err(salida) => return salida,
    };
    let carpeta = raiz_home.join(".minimax");
    let (ruta_mcp, marca) = (carpeta.join("mcp.json"), carpeta.join("brida-buscador"));
    let mcp = leer_mcp(&ruta_mcp);
    let puerto = Puerto::del_gestor(raiz_home);
    let edicion = edicion::aplicar(&contenido, &catalogo, &puerto, mcp.as_ref());
    let (nuevo, mut cambios, descuadran) = match edicion {
        ResultadoEdicion::SinCambios => (None, Vec::new(), Vec::new()),
        ResultadoEdicion::FaltaBloqueModels => {
            let _ = writeln!(
                io::stderr(),
                "  ⚠ el proveedor existe pero no tiene `models:`; no toco nada"
            );
            return ExitCode::FAILURE;
        }
        ResultadoEdicion::Editado {
            nuevo,
            cambios,
            descuadran,
        } => (Some(nuevo), cambios, descuadran),
    };
    if mcp.is_none() {
        let _ = writeln!(
            io::stderr(),
            "  ⚠ mcp.json no se entiende; no toco el buscador web"
        );
    }
    let config_final = nuevo.as_deref().unwrap_or(&contenido);
    // Exa se propone una vez, la primera que mcode se queda sin buscador: si la persona lo quita después, no vuelve.
    let falta = mcp.is_some() && edicion::buscador_apagado(config_final) && !marca.exists();
    let estrena_marca = falta.then(|| "propuesto\n".to_owned());
    let nuevo_mcp = mcp.and_then(|datos| {
        let buscador = if falta {
            Buscador::Falta
        } else {
            Buscador::Resuelto
        };
        edicion::buscador_mcp(datos, buscador)
    });
    if nuevo.is_none() && nuevo_mcp.is_none() && estrena_marca.is_none() {
        return ExitCode::SUCCESS;
    }

    if !validar_yaml(config_final) {
        let _ = writeln!(
            io::stderr(),
            "  ⚠ el resultado no parsea (YAML no válido); no escribo"
        );
        return ExitCode::FAILURE;
    }

    if !descuadran.is_empty() {
        let _ = writeln!(
            io::stderr(),
            "  ⚠ quedan sin declarar: {}",
            descuadran.join(", ")
        );
    }

    let nuevo_mcp = nuevo_mcp.map(|(cambios_mcp, texto)| {
        cambios.extend(cambios_mcp);
        texto
    });
    let resumen = cambios.join(" · ");
    if modo == Modo::Ver {
        if !resumen.is_empty() {
            let _ = writeln!(io::stdout(), "  haría: {resumen}");
        }
        return ExitCode::SUCCESS;
    }

    // Primero Exa y al final `config.yaml`, que apaga el otro buscador: si algo falla, mcode no se queda sin ninguno y la
    // próxima vez se repite.
    if !escribir_todos(&[
        (&ruta_mcp, nuevo_mcp.as_deref()),
        (&marca, estrena_marca.as_deref()),
        (&config, nuevo.as_deref()),
    ]) {
        return ExitCode::FAILURE;
    }
    if !resumen.is_empty() {
        let _ = writeln!(io::stdout(), "  {resumen}");
    }

    let prefijo_local = format!("defaultModel: custom_provider:{ID_PROVEEDOR}/");
    if let Some(nuevo) = nuevo
        && !nuevo.contains(&prefijo_local)
        && let Some(sugerido) = modelo_omision::elegir(&catalogo, Uso::Chat)
        && !nuevo.contains(&format!("defaultModel: {sugerido}"))
    {
        let _ = writeln!(
            io::stdout(),
            "  (el modelo por defecto sigue siendo el que tenías; cámbialo con /model → {sugerido})"
        );
    }
    ExitCode::SUCCESS
}

/// `mcode-config [--ver]`.
pub(crate) fn ejecutar(args: &[String]) -> ExitCode {
    match revisar(args, &["--ver"], &[]) {
        Revision::Ayuda => {
            let _ = writeln!(io::stdout(), "{AYUDA}");
            return ExitCode::SUCCESS;
        }
        Revision::Desconocida(opcion) => {
            let _ = writeln!(io::stderr(), "mcode-config: opción desconocida «{opcion}»");
            let _ = writeln!(io::stdout(), "{AYUDA}");
            return ExitCode::from(2);
        }
        Revision::SinValor(opcion) => {
            let _ = writeln!(io::stderr(), "mcode-config: {opcion} necesita un valor");
            let _ = writeln!(io::stdout(), "{AYUDA}");
            return ExitCode::from(2);
        }
        _ => {}
    }
    let Some(raiz) = raiz_home_de(std::env::var_os("HOME")) else {
        let _ = writeln!(
            io::stderr(),
            "mcode-config: HOME no está definido o no existe; no toco nada"
        );
        return ExitCode::FAILURE;
    };
    let modo = if args.iter().any(|a| a == "--ver") {
        Modo::Ver
    } else {
        Modo::Escribir
    };
    principal(&raiz, modo)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::ffi::OsString;
    use std::os::unix::fs::symlink;
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn home_temporal(nombre: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let ruta = std::env::temp_dir().join(format!(
            "brida-mcode-config-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(ruta.join(".minimax")).unwrap();
        ruta
    }

    #[test]
    fn raiz_home_de_rechaza_ausencia_vacio_e_inexistente() {
        let base = home_temporal("home-valido");
        let inexistente = base.join("no-existe-esta-carpeta");
        assert_eq!(raiz_home_de(None), None, "HOME sin definir");
        assert_eq!(raiz_home_de(Some(OsString::from(""))), None, "HOME vacío");
        assert_eq!(
            raiz_home_de(Some(inexistente.into_os_string())),
            None,
            "HOME inexistente"
        );
        assert_eq!(
            raiz_home_de(Some(base.clone().into_os_string())),
            Some(base.clone()),
            "HOME existente"
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn escribir_deja_modo_600_sin_temporales_y_ver_no_toca_el_archivo() {
        let base = home_temporal("modo600");
        let cfg = base.join(".minimax/config.yaml");
        let cat = base.join(".minimax/modelos-locales.json");
        let inicial = "custom_provider:\nprovider:\n";
        fs::write(&cfg, inicial).unwrap();
        fs::set_permissions(&cfg, fs::Permissions::from_mode(0o644)).unwrap();
        fs::write(
            &cat,
            r#"{"qwen4-35b-a3b": {"nombre": "Qwen/Qwen4", "contexto": 65536}}"#,
        )
        .unwrap();

        assert_eq!(
            principal(&base, Modo::Ver),
            ExitCode::SUCCESS,
            "--ver sale con 0"
        );
        assert_eq!(
            fs::read_to_string(&cfg).unwrap(),
            inicial,
            "--ver no modifica config.yaml"
        );
        assert_eq!(
            fs::metadata(&cfg).unwrap().permissions().mode() & 0o777,
            0o644,
            "--ver no cambia permisos"
        );

        assert_eq!(
            principal(&base, Modo::Escribir),
            ExitCode::SUCCESS,
            "escritura sale con 0"
        );
        assert_eq!(
            fs::metadata(&cfg).unwrap().permissions().mode() & 0o777,
            0o600,
            "config.yaml queda en 0600"
        );
        let archivos: Vec<_> = fs::read_dir(base.join(".minimax"))
            .unwrap()
            .filter_map(Result::ok)
            .collect();
        // Los dos sembrados, `mcp.json`, donde entra el buscador, y la marca de que ya se propuso.
        assert_eq!(
            archivos.len(),
            4,
            "sin archivos temporales sobrantes en .minimax"
        );

        let tras_primera = fs::read_to_string(&cfg).unwrap();
        assert_eq!(
            principal(&base, Modo::Escribir),
            ExitCode::SUCCESS,
            "segunda pasada sale con 0"
        );
        assert_eq!(
            fs::read_to_string(&cfg).unwrap(),
            tras_primera,
            "segunda pasada no altera el contenido"
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn escribir_a_traves_de_enlace_conserva_el_enlace_y_actualiza_el_destino() {
        let base = home_temporal("enlace");
        let real = base.join("real.yaml");
        let cfg = base.join(".minimax/config.yaml");
        let cat = base.join(".minimax/modelos-locales.json");
        fs::write(&real, "custom_provider:\nprovider:\n").unwrap();
        fs::set_permissions(&real, fs::Permissions::from_mode(0o644)).unwrap();
        symlink(&real, &cfg).unwrap();
        fs::write(&cat, r#"{"qwen4-35b-a3b": {"contexto": 65536}}"#).unwrap();

        assert_eq!(
            principal(&base, Modo::Escribir),
            ExitCode::SUCCESS,
            "escritura a través de enlace sale con 0"
        );
        assert!(
            fs::symlink_metadata(&cfg).unwrap().file_type().is_symlink(),
            "config.yaml sigue siendo enlace simbólico"
        );
        let contenido = fs::read_to_string(&real).unwrap();
        assert!(
            contenido.contains("  local:\n") && contenido.contains("      qwen4-35b-a3b:\n"),
            "real.yaml recibe el contenido actualizado"
        );
        assert_eq!(
            fs::metadata(&real).unwrap().permissions().mode() & 0o777,
            0o600,
            "real.yaml queda en modo 0600"
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn yaml_invalido_rechaza_sin_modificar_config() {
        let base = home_temporal("invalido");
        let cfg = base.join(".minimax/config.yaml");
        let cat = base.join(".minimax/modelos-locales.json");
        let roto = "clave: [sin cerrar\n";
        fs::write(&cfg, roto).unwrap();
        fs::write(&cat, r#"{"qwen4-35b-a3b": {"contexto": 65536}}"#).unwrap();

        assert_eq!(
            principal(&base, Modo::Escribir),
            ExitCode::FAILURE,
            "YAML roto devuelve 1"
        );
        assert_eq!(
            fs::read_to_string(&cfg).unwrap(),
            roto,
            "no sobrescribe el config.yaml original"
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn catalogo_no_objeto_o_vacio_no_toca_nada() {
        let base = home_temporal("catalogo-lista");
        let cfg = base.join(".minimax/config.yaml");
        let cat = base.join(".minimax/modelos-locales.json");
        let inicial = "custom_provider:\nprovider:\n";
        fs::write(&cfg, inicial).unwrap();
        fs::write(&cat, "[1, 2, 3]\n").unwrap();

        assert_eq!(
            principal(&base, Modo::Escribir),
            ExitCode::SUCCESS,
            "catálogo no objeto sale con 0"
        );
        assert_eq!(
            fs::read_to_string(&cfg).unwrap(),
            inicial,
            "no modifica config.yaml"
        );
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn validar_yaml_rechaza_multidocumento_y_alias_desconocido() {
        assert!(validar_yaml("a: 1\nb: [2, 3]\n"), "YAML válido");
        assert!(
            !validar_yaml("---\na: 1\n---\nb: 2\n"),
            "multidocumento rechazado como safe_load"
        );
        assert!(
            !validar_yaml("a: *noexiste\n"),
            "alias desconocido rechazado"
        );
    }
}
