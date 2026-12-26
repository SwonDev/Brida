//! `modelos-sincronizar`: espera a que la carpeta de modelos se estabilice, regenera el catálogo,
//! los servicios y la configuración de todos los harnesses y avisa al panel.

use std::fs;
use std::io::{self, BufRead as _, BufReader, Write as _};
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};
use std::time::Duration;

use brida_nucleo::almacenamiento::almacen_conectado;
use brida_nucleo::{Entorno, RutasBrida, montajes};

use crate::Fila;
use crate::casa::home_crudo;
use crate::paquete::{lib_brida, orden_vecina};

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("modelos-sincronizar", None, ejecutar)];

/// Herramientas de configuración de harnesses que se propagan con prefijo `  [<nombre>] `.
const HERRAMIENTAS_HARNESS: &[&str] = &[
    "mcode-config",
    "omp-modelos",
    "gentle-shell-config",
    "programar-modelos",
    "modelos-harness-extra",
];

const AYUDA: &str = "\
Uso: modelos-sincronizar        busca modelos nuevos o borrados y lo propaga a todo

Lo dispara ai.gestor-modelos-app.modelos-autodetectar al cambiar <raíz>/models o los
overrides. Con -h, --help o help muestra esta ayuda y no hace nada.
Sin argumentos hace la sincronización completa (idempotente).";

/// Resultado de resolver la carpeta `models/` efectiva.
#[derive(Debug, PartialEq, Eq)]
enum EstadoModelos {
    Lista(String),
    Inaccesible,
    SinConectar,
    SinResolver,
}

fn ejecutar(argumentos: &[String]) -> ExitCode {
    match argumentos.first().map(String::as_str) {
        Some("-h" | "--help" | "help") => {
            let _ = writeln!(io::stdout().lock(), "{AYUDA}");
            return ExitCode::SUCCESS;
        }
        None | Some("") => {}
        Some(otro) => {
            let mut stderr = io::stderr().lock();
            let _ = writeln!(
                stderr,
                "modelos-sincronizar: argumento desconocido «{otro}»"
            );
            let _ = writeln!(stderr, "Uso: modelos-sincronizar | -h | --help | help");
            return ExitCode::from(2);
        }
    }

    let casa = home_crudo();
    let casa_txt = casa.to_string_lossy();
    let ruta_path =
        format!("{casa_txt}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin");

    let modelos = match resolver_carpeta_models() {
        EstadoModelos::Inaccesible => {
            return omitir("el almacenamiento de la raíz de modelos no responde");
        }
        EstadoModelos::SinConectar => {
            return omitir("el almacén de modelos no está conectado; sin modelos que catalogar");
        }
        EstadoModelos::SinResolver => {
            return omitir(
                "no se pudo resolver la raíz de modelos (falta el paquete de Brida junto a esta orden)",
            );
        }
        EstadoModelos::Lista(ruta) => ruta,
    };
    // Los modelos que descarga Brida no están en esta carpeta: sin ella se catalogan igual, sin nada que esperar.
    if Path::new(&modelos).is_dir() {
        // Espera a que termine de copiarse/descargarse (tamaño estable 20 s).
        let antes = tamano_kb(&modelos, &ruta_path);
        esperar_estabilizacion(&ruta_path);
        let despues = tamano_kb(&modelos, &ruta_path);
        if antes.is_none() || antes != despues {
            return omitir(&format!(
                "el tamaño de {modelos} no se pudo medir o sigue cambiando"
            ));
        }
    }

    // Se vuelve a comprobar tras la espera: el almacenamiento pudo dejar de responder o cambiar.
    if resolver_carpeta_models() != EstadoModelos::Lista(modelos.clone()) {
        return omitir("la raíz de modelos cambió durante la espera");
    }

    if hay_descargas_incompletas(Path::new(&modelos)) {
        return omitir(&format!(
            "hay descargas incompletas en {modelos}; se catalogará en la próxima pasada"
        ));
    }

    let _ = writeln!(
        io::stdout().lock(),
        "{} sincronizando modelos",
        ahora_local()
    );
    let _ = Command::new(orden_vecina("mcode-catalogo"))
        .env("PATH", &ruta_path)
        .status();
    let _ = Command::new(orden_vecina("modelos-servicios"))
        .env("PATH", &ruta_path)
        .status();
    for herramienta in HERRAMIENTAS_HARNESS {
        ejecutar_con_prefijo(&orden_vecina(herramienta), &[], &ruta_path, herramienta);
    }

    let _ = Command::new(orden_vecina("modelos-panel"))
        .arg("modelos-sincronizar")
        .env("PATH", &ruta_path)
        .stderr(Stdio::null())
        .status();

    ExitCode::SUCCESS
}

pub(crate) fn ahora_local() -> String {
    jiff::ZonedDateTime::now().strftime("%F %T").to_string()
}

fn omitir(motivo: &str) -> ExitCode {
    let _ = writeln!(io::stdout().lock(), "{} omitido: {motivo}", ahora_local());
    ExitCode::SUCCESS
}

fn resolver_carpeta_models() -> EstadoModelos {
    let Ok(entorno) = Entorno::del_proceso() else {
        return EstadoModelos::SinResolver;
    };
    let lib = lib_brida(&entorno);
    let Ok(rutas) = RutasBrida::resolver(&entorno.con_backend(lib)) else {
        return EstadoModelos::SinResolver;
    };
    let modelos = format!("{}/models", rutas.nvme().trim_end_matches('/'));
    if montajes::inaccesible(
        &modelos,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    ) {
        return EstadoModelos::Inaccesible;
    }
    if !Path::new(&modelos).is_dir()
        && !almacen_conectado(
            rutas.nvme(),
            rutas.entorno().home_para_expandir(),
            rutas.entorno().cwd(),
        )
    {
        return EstadoModelos::SinConectar;
    }
    EstadoModelos::Lista(modelos)
}

fn tamano_kb(carpeta: &str, ruta_path: &str) -> Option<String> {
    let salida = Command::new("du")
        .args(["-sk", carpeta])
        .env("PATH", ruta_path)
        .stderr(Stdio::null())
        .output()
        .ok()?;
    let texto = String::from_utf8_lossy(&salida.stdout);
    let campo = texto.split('\t').next()?.trim();
    (!campo.is_empty()).then(|| campo.to_owned())
}

fn esperar_estabilizacion(ruta_path: &str) {
    // Usa `sleep 20` del PATH igual que el script original, lo que permite dobles deterministas
    // en `$HOME/.local/bin/sleep` sin esperar 20 s reales en pruebas ni cambiar el comportamiento real.
    if Command::new("sleep")
        .arg("20")
        .env("PATH", ruta_path)
        .status()
        .is_err()
    {
        std::thread::sleep(Duration::from_secs(20));
    }
}

/// Equivale al glob `"$MODELOS"/*/.cache/huggingface/download/*.incomplete` (omite nombres ocultos).
fn hay_descargas_incompletas(modelos: &Path) -> bool {
    let Ok(entradas) = fs::read_dir(modelos) else {
        return false;
    };
    for entrada in entradas.flatten() {
        let nombre = entrada.file_name();
        if nombre.to_string_lossy().starts_with('.') {
            continue;
        }
        let descargas = entrada.path().join(".cache/huggingface/download");
        let Ok(archivos) = fs::read_dir(descargas) else {
            continue;
        };
        for archivo in archivos.flatten() {
            let n = archivo.file_name();
            let texto = n.to_string_lossy();
            if !texto.starts_with('.') && texto.ends_with(".incomplete") {
                return true;
            }
        }
    }
    false
}

/// Ejecuta `programa args…` con stdout y stderr combinados (`2>&1`) y antepone `  [<etiqueta>] `
/// a cada línea, igual que `sed "s/^/  [$etiqueta] /"`.
pub(crate) fn ejecutar_con_prefijo(
    programa: &Path,
    args: &[&str],
    ruta_path: &str,
    etiqueta: &str,
) {
    let Ok((lector, escritor)) = io::pipe() else {
        return;
    };
    let Ok(escritor_err) = escritor.try_clone() else {
        return;
    };
    let mut orden = Command::new(programa);
    orden
        .args(args)
        .env("PATH", ruta_path)
        .stdout(Stdio::from(escritor))
        .stderr(Stdio::from(escritor_err));
    let Ok(mut hijo) = orden.spawn() else {
        return;
    };
    drop(orden);
    let mut stdout = io::stdout().lock();
    for linea in BufReader::new(lector).lines().map_while(Result::ok) {
        let _ = writeln!(stdout, "  [{etiqueta}] {linea}");
    }
    let _ = hijo.wait();
}

#[cfg(test)]
mod pruebas {
    use super::hay_descargas_incompletas;
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn dir_temporal(etiqueta: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let ruta = std::env::temp_dir().join(format!(
            "brida-sincronizar-{etiqueta}-{}-{nanos}",
            std::process::id()
        ));
        assert!(fs::create_dir_all(&ruta).is_ok(), "crear temporal");
        ruta
    }

    #[test]
    fn detecta_descargas_incompletas_y_omite_ocultos() {
        let base = dir_temporal("incompletas");
        assert!(
            !hay_descargas_incompletas(&base),
            "carpeta vacía no tiene descargas incompletas"
        );
        let oculto = base.join(".oculto/.cache/huggingface/download");
        assert!(fs::create_dir_all(&oculto).is_ok(), "crear oculto");
        assert!(
            fs::write(oculto.join("peso.incomplete"), b"").is_ok(),
            "escribir en carpeta oculta"
        );
        assert!(
            !hay_descargas_incompletas(&base),
            "las carpetas ocultas no casan con el glob *"
        );

        let descargas = base.join("modelo-a/.cache/huggingface/download");
        assert!(fs::create_dir_all(&descargas).is_ok(), "crear descargas");
        assert!(
            fs::write(descargas.join(".archivo.incomplete"), b"").is_ok(),
            "escribir archivo oculto"
        );
        assert!(
            !hay_descargas_incompletas(&base),
            "archivos que empiezan por punto no casan con *.incomplete"
        );
        assert!(
            fs::write(descargas.join("peso.safetensors.incomplete"), b"").is_ok(),
            "escribir descarga incompleta"
        );
        assert!(
            hay_descargas_incompletas(&base),
            "debe detectar el archivo .incomplete visible"
        );
        let _ = fs::remove_dir_all(&base);
    }
}
