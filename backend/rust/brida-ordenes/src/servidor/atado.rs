//! `atado.py`: un motor no sobrevive a quien lo arrancó, aunque muera con `kill -9`.

use std::process::{Child, Command, Stdio};
use std::sync::Mutex;

/// El guion que comparten los dos lados.
const VIGIA: &str = include_str!("../../../../gestor_modelos/plantillas/vigia_hijo.sh");

/// Los vigías en marcha con el PID que vigila cada uno. Mientras están aquí, su entrada sigue abierta.
static VIGIAS: Mutex<Vec<(u32, Child)>> = Mutex::new(Vec::new());

/// Deja un vigía que para `hijo`, con los suyos, en cuanto muera este proceso.
pub(super) fn atar(hijo: &Child) -> std::io::Result<()> {
    let mut orden = Command::new("/bin/sh");
    orden
        .args(["-c", VIGIA, "vigia", &hijo.id().to_string()])
        .env_clear()
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let vigia = super::probar::en_su_sesion(&mut orden).spawn()?;
    soltar_acabados();
    vigias().push((hijo.id(), vigia));
    Ok(())
}

/// Despide a los vigías de los motores que ya acabaron.
pub(super) fn soltar_acabados() {
    let acabados: Vec<_> = vigias().extract_if(.., |(pid, _)| !en_pie(*pid)).collect();
    for (_, mut vigia) in acabados {
        drop(vigia.stdin.take());
        // Aparte: quien suelta un motor no espera a su vigía.
        std::thread::spawn(move || vigia.wait());
    }
}

fn vigias() -> std::sync::MutexGuard<'static, Vec<(u32, Child)>> {
    VIGIAS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Uno que existe y no se deja señalar también está en pie: soltar su vigía lo pararía.
fn en_pie(pid: u32) -> bool {
    libc::pid_t::try_from(pid).is_ok_and(|pid| {
        // SAFETY: la señal 0 solo comprueba que el proceso existe.
        let existe = unsafe { libc::kill(pid, 0) } == 0;
        existe || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
    })
}

#[cfg(test)]
mod pruebas {
    use std::io::BufRead as _;
    use std::time::{Duration, Instant};

    use super::*;

    /// El padre: esta misma prueba, en otro proceso, que ata un hijo, dice su PID y se queda.
    #[test]
    fn padre_de_mentira() {
        if std::env::var_os("BRIDA_PRUEBA_PADRE").is_none() {
            return;
        }
        let mut orden = Command::new("/bin/sleep");
        let mut hijo = super::super::probar::en_su_sesion(orden.arg("60"))
            .spawn()
            .expect("hijo");
        atar(&hijo).expect("vigía");
        eprintln!("hijo {}", hijo.id());
        let _ = hijo.wait();
    }

    /// El 1 es de root: existe y no se deja señalar.
    #[test]
    fn el_que_no_se_deja_senalar_sigue_en_pie() {
        assert!(en_pie(1));
        assert!(!en_pie(u32::MAX));
    }

    #[test]
    fn el_motor_muere_con_quien_lo_arranco_tambien_con_kill_9() {
        let mut padre = Command::new(std::env::current_exe().expect("prueba"))
            .args([
                "--exact",
                "servidor::atado::pruebas::padre_de_mentira",
                "--nocapture",
            ])
            .env("BRIDA_PRUEBA_PADRE", "1")
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .expect("padre");
        let salida = std::io::BufReader::new(padre.stderr.take().expect("salida"));
        let hijo: u32 = salida
            .lines()
            .map_while(Result::ok)
            .find_map(|l| l.strip_prefix("hijo ")?.parse().ok())
            .expect("pid");
        // El vigía tarda un instante en apuntar a quién vigila.
        std::thread::sleep(Duration::from_millis(500));
        assert!(en_pie(hijo));
        padre.kill().expect("kill -9");
        padre.wait().expect("padre");
        let limite = Instant::now() + Duration::from_secs(8);
        while en_pie(hijo) && Instant::now() < limite {
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(!en_pie(hijo), "queda un motor sin padre");
    }
}
