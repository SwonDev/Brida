//! Las cifras de memoria del sistema que `gestor_modelos/procesos.py` lee por `ctypes`, sin lanzar
//! procesos: la RAM y el wired de `sysctl`, el nivel de presión del kernel y la huella de un
//! proceso de `proc_pid_rusage` (la de `footprint`, con los búferes de Metal).

use crate::estado::Fallo;
use crate::json_py;
use crate::libproc::{self, Tabla, descendientes};
use crate::memoria::exacto;
use crate::{RutasBrida, sistema};

/// Bytes en un GiB.
const BYTES_POR_GIB: f64 = 1_073_741_824.0;

/// `ram_total_gib()`: la RAM en GiB enteros (0 si no se puede leer).
#[must_use]
pub fn ram_total_gib() -> u64 {
    sistema::sysctl_u64(c"hw.memsize").unwrap_or(0) >> 30
}

/// `wired_gib()`: la memoria cableada (`vm.page_wired_count` por el tamaño de página) en GiB con
/// un decimal, o `None` si no se puede leer.
#[must_use]
pub fn wired_gib() -> Option<f64> {
    let paginas = sistema::sysctl_u64(c"vm.page_wired_count")?;
    let pagina = sistema::sysctl_u64(c"hw.pagesize")
        .filter(|p| *p != 0)
        .unwrap_or(16_384);
    let bytes = i64::try_from(paginas.checked_mul(pagina)?).ok()?;
    Some(json_py::redondear(exacto(bytes)? / BYTES_POR_GIB, 1))
}

/// `memoria_usada_gib()`: la memoria en uso de todo el Mac, con la cuenta del Monitor de Actividad: lo de las apps, lo fijado
/// y lo comprimido. La caché de archivos no cuenta: macOS la suelta en cuanto hace falta.
#[must_use]
pub fn memoria_usada_gib() -> Option<f64> {
    let vm = sistema::estadisticas_vm()?;
    let de_apps = vm.internal_page_count.saturating_sub(vm.purgeable_count);
    let paginas =
        u64::from(de_apps) + u64::from(vm.wire_count) + u64::from(vm.compressor_page_count);
    let pagina = sistema::sysctl_u64(c"hw.pagesize").unwrap_or(16_384);
    let bytes = i64::try_from(paginas.checked_mul(pagina)?).ok()?;
    Some(json_py::redondear(exacto(bytes)? / BYTES_POR_GIB, 1))
}

/// `presion_memoria()`: 1 normal, 2 aviso, 4 crítica (`kern.memorystatus_vm_pressure_level`).
///
/// En una prueba aislada, `BRIDA_PRESION_PRUEBA` (1, 2 o 4) fija el nivel; fuera de ella o con
/// cualquier otro valor se mide el kernel.
#[must_use]
pub fn presion_memoria(rutas: &RutasBrida) -> Option<u64> {
    if let Some(nivel) = presion_de_prueba(rutas) {
        return Some(nivel);
    }
    sistema::sysctl_u64(c"kern.memorystatus_vm_pressure_level").map(|v| v & 0xFFFF_FFFF)
}

/// Nivel de presión fijado por una prueba aislada con `BRIDA_PRESION_PRUEBA`.
fn presion_de_prueba(rutas: &RutasBrida) -> Option<u64> {
    if !rutas.aislado() {
        return None;
    }
    match rutas.entorno().var_no_vacia("BRIDA_PRESION_PRUEBA")? {
        "1" => Some(1),
        "2" => Some(2),
        "4" => Some(4),
        _ => None,
    }
}

/// `huella_gib(pid)`: la memoria física del proceso en GiB con un decimal, o `None` si no existe.
///
/// # Errors
///
/// [`Fallo::Original`] con un PID que no cabe en un `int` de C (`ctypes` lanza) o una huella que
/// no se convierte exacta.
pub fn huella_gib(pid: i64) -> Result<Option<f64>, Fallo> {
    let pid = i32::try_from(pid).map_err(|_| Fallo::Original)?;
    let Some(bytes) = sistema::huella_bytes(pid) else {
        return Ok(None);
    };
    let bytes = i64::try_from(bytes)
        .ok()
        .and_then(exacto)
        .ok_or(Fallo::Original)?;
    Ok(Some(json_py::redondear(bytes / BYTES_POR_GIB, 1)))
}

/// `MOTORES_HUELLA_ARBOL`: su backend es un adaptador o un lanzador, y la memoria vive en otros
/// procesos de su árbol.
const MOTORES_HUELLA_ARBOL: [&str; 4] = ["magnitude", "megakernel", "ollama", "splash"];

/// `huella_motor_gib(pid, motor)`: la huella del backend de un motor, la de su PID o, en
/// `MOTORES_HUELLA_ARBOL`, la suma de su árbol de procesos. `None` si no se puede leer ninguno.
///
/// # Errors
///
/// Los de [`huella_gib`].
pub fn huella_motor_gib(pid: i64, motor: Option<&str>) -> Result<Option<f64>, Fallo> {
    if !motor.is_some_and(|m| MOTORES_HUELLA_ARBOL.contains(&m)) {
        return huella_gib(pid);
    }
    let pid = i32::try_from(pid).map_err(|_| Fallo::Original)?;
    let tabla = libproc::tabla();
    huella_de_arbol(raiz_del_grupo(pid, &tabla), &tabla)
}

/// `huella_arbol_gib(pid)`: la memoria de un proceso y de todo lo que ha arrancado, o `None` si
/// ninguno se deja leer.
///
/// # Errors
///
/// Los de [`huella_motor_gib`].
pub fn huella_arbol_gib(pid: i64) -> Result<Option<f64>, Fallo> {
    let pid = i32::try_from(pid).map_err(|_| Fallo::Original)?;
    huella_de_arbol(pid, &libproc::tabla())
}

fn huella_de_arbol(raiz: i32, tabla: &Tabla) -> Result<Option<f64>, Fallo> {
    let mut huellas = descendientes(raiz, tabla)
        .into_iter()
        .filter_map(sistema::huella_bytes)
        .peekable();
    if huellas.peek().is_none() {
        return Ok(None);
    }
    let bytes = i64::try_from(huellas.sum::<u64>())
        .ok()
        .and_then(exacto)
        .ok_or(Fallo::Original)?;
    Ok(Some(json_py::redondear(bytes / BYTES_POR_GIB, 1)))
}

/// `_raiz_del_grupo(pid)`: el líder de su grupo de procesos si `pid` desciende de él (el gestor
/// arranca cada backend en su propia sesión); si no, `pid`. Nunca launchd ni un grupo ajeno.
fn raiz_del_grupo(pid: i32, tabla: &Tabla) -> i32 {
    match sistema::grupo(pid) {
        Some(lider) if lider > 1 && descendientes(lider, tabla).contains(&pid) => lider,
        _ => pid,
    }
}

/// `inicio(pid)`: la marca de inicio del proceso (`ri_proc_start_abstime`), o `None` si no existe.
///
/// # Errors
///
/// [`Fallo::Original`] con un PID que no cabe en un `int` de C (`ctypes` lanza).
pub fn inicio(pid: i64) -> Result<Option<u64>, Fallo> {
    let pid = i32::try_from(pid).map_err(|_| Fallo::Original)?;
    Ok(sistema::inicio_abstime(pid))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::Entorno;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    #[test]
    fn el_arbol_reune_a_los_descendientes_y_no_a_los_demas() {
        let tabla = Tabla::from([(10, (1, 10)), (11, (10, 10)), (12, (11, 10)), (20, (1, 20))]);
        assert!(descendientes(10, &tabla).into_iter().eq([10, 11, 12]));
        assert!(descendientes(12, &tabla).into_iter().eq([12]));
        assert!(descendientes(99, &tabla).is_empty(), "ya no está");
    }

    #[test]
    fn la_huella_de_un_motor_con_arbol_suma_a_sus_hijos() {
        let mut hijo = std::process::Command::new("/bin/sleep")
            .arg("30")
            .spawn()
            .expect("un hijo de la prueba");
        let propio = i32::try_from(std::process::id()).expect("PID");
        let del_hijo = i32::try_from(hijo.id()).expect("PID");
        let arbol = descendientes(propio, &libproc::tabla());
        let medida = huella_motor_gib(i64::from(propio), Some("splash"));
        hijo.kill()
            .and_then(|()| hijo.wait())
            .expect("fin del hijo");
        assert!(arbol.contains(&del_hijo));
        assert!(matches!(medida, Ok(Some(_))));
        assert!(matches!(
            huella_motor_gib(i64::from(i32::MAX), Some("splash")),
            Ok(None)
        ));
    }

    fn con_entorno(tmp: &std::path::Path, valor: Option<&str>) -> RutasBrida {
        let base = rutas_prueba(tmp);
        let mut vars = base.entorno().variables().clone();
        if let Some(v) = valor {
            vars.insert("BRIDA_PRESION_PRUEBA".to_owned(), v.to_owned());
        }
        let home = vars.get("HOME").cloned().unwrap_or_default();
        RutasBrida::resolver(&Entorno::nuevo(vars, home)).expect("rutas de la prueba")
    }

    fn sin_prueba_aislada(tmp: &std::path::Path, valor: Option<&str>) -> RutasBrida {
        let base = rutas_prueba(tmp);
        let mut vars = base.entorno().variables().clone();
        vars.remove("GESTOR_PRUEBA");
        vars.remove("GESTOR_PRUEBA_RAIZ");
        if let Some(v) = valor {
            vars.insert("BRIDA_PRESION_PRUEBA".to_owned(), v.to_owned());
        }
        let home = vars.get("HOME").cloned().unwrap_or_default();
        RutasBrida::resolver(&Entorno::nuevo(vars, home)).expect("rutas de la prueba")
    }

    fn presion_real() -> Option<u64> {
        sistema::sysctl_u64(c"kern.memorystatus_vm_pressure_level").map(|v| v & 0xFFFF_FFFF)
    }

    #[test]
    fn las_cifras_del_sistema_tienen_sentido() {
        let tmp = TempDir::nuevo("memoria-sistema");
        let ram = ram_total_gib();
        assert!(ram > 0, "la RAM se lee");
        assert!(
            wired_gib().is_some_and(|w| w > 0.0 && w < 1024.0 * 1024.0),
            "el wired se lee en GB"
        );
        assert!(
            presion_memoria(&sin_prueba_aislada(&tmp.ruta, None))
                .is_some_and(|p| matches!(p, 1 | 2 | 4)),
            "la presión es uno de los tres niveles"
        );
        let propio = i64::from(std::process::id());
        assert!(
            matches!(huella_gib(propio), Ok(Some(_))),
            "la huella propia se lee"
        );
        assert!(
            matches!(inicio(propio), Ok(Some(marca)) if marca > 0),
            "el proceso propio tiene marca de inicio"
        );
        assert_eq!(
            inicio(i64::MAX),
            Err(Fallo::Original),
            "ctypes no admite ese PID"
        );
        assert_eq!(
            huella_gib(i64::MAX),
            Err(Fallo::Original),
            "ctypes no admite ese PID"
        );
    }

    #[test]
    fn la_presion_de_prueba_solo_vale_en_una_prueba_aislada() {
        let tmp = TempDir::nuevo("presion-prueba");
        for (valor, esperado) in [("1", 1), ("2", 2), ("4", 4)] {
            assert_eq!(
                presion_memoria(&con_entorno(&tmp.ruta, Some(valor))),
                Some(esperado),
                "en prueba aislada manda BRIDA_PRESION_PRUEBA={valor}"
            );
        }
        let real = presion_real();
        let otro = if real == Some(4) { "2" } else { "4" };
        assert_eq!(
            presion_memoria(&sin_prueba_aislada(&tmp.ruta, Some(otro))),
            real,
            "sin GESTOR_PRUEBA la variable se ignora"
        );
        assert_eq!(
            presion_memoria(&con_entorno(&tmp.ruta, Some("3"))),
            real,
            "un valor que no es 1, 2 ni 4 se ignora también en prueba"
        );
        assert_eq!(presion_memoria(&con_entorno(&tmp.ruta, None)), real);
        assert_eq!(presion_memoria(&sin_prueba_aislada(&tmp.ruta, None)), real);
    }
}
