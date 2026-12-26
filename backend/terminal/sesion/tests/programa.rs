//! Lo que recibe un programa abierto en una sesión: el entorno de quien lo abre y ningún permiso suyo.

mod comun;

use std::fs;

use brida_terminal_protocolo::{Peticion, colores::Colores};
use comun::{Casa, hasta, saludar};

unsafe extern "C" {
    /// De libSystem, privada: el proceso cuyos permisos usa `pid`.
    fn responsibility_get_pid_responsible_for_pid(pid: libc::pid_t) -> libc::pid_t;
}

fn responsable(pid: libc::pid_t) -> libc::pid_t {
    // SAFETY: es una consulta por número de proceso; no recibe memoria.
    unsafe { responsibility_get_pid_responsible_for_pid(pid) }
}

#[test]
fn ni_el_entorno_ni_los_permisos_de_quien_la_lanza() {
    let casa = Casa::nueva("programa");
    let (escrito, listo) = (casa.0.join("escrito"), casa.0.join("listo"));
    let guion = format!(
        "{{ echo $$; /usr/bin/env; }} > '{0}'; /bin/mv '{0}' '{1}'; exec /bin/sleep 30",
        escrito.display(),
        listo.display()
    );
    let entorno = [
        ("TERM", "xterm-256color"),
        ("LANG", "es_ES.UTF-8"),
        ("SHELL", "/bin/zsh"),
        ("MIA", "canción"),
    ];
    let estado = casa.lanzar("una", &guion, &entorno).wait().expect("acaba");
    assert!(estado.success());
    assert!(hasta(10, || listo.exists()));
    let texto = fs::read_to_string(&listo).expect("el programa ha escrito");
    let mut lineas = texto.lines();
    let pid: libc::pid_t = lineas
        .next()
        .and_then(|l| l.parse().ok())
        .expect("su número");
    let suyo = responsable(pid);
    // SAFETY: es el programa que acaba de abrir esta prueba.
    unsafe { libc::kill(pid, libc::SIGKILL) };

    let yo = libc::pid_t::try_from(std::process::id()).expect("cabe");
    assert_ne!(suyo, responsable(yo), "usa los permisos de quien lo lanzó");
    let entorno: Vec<&str> = lineas.collect();
    assert!(entorno.contains(&"MIA=canción"), "{entorno:?}");
    assert!(entorno.contains(&"TERM=xterm-256color"), "{entorno:?}");
    // Lo que añaden el terminal, para describirse, y el intérprete de la prueba.
    let conocidas = [
        "HOME",
        "P",
        "TERM",
        "LANG",
        "SHELL",
        "MIA",
        "COLORTERM",
        "TERM_PROGRAM",
        "TERM_PROGRAM_VERSION",
        "PWD",
        "OLDPWD",
        "SHLVL",
        "_",
        "__CF_USER_TEXT_ENCODING",
    ];
    let ajenas: Vec<&&str> = entorno
        .iter()
        .filter(|l| {
            let clave = l.split('=').next().unwrap_or_default();
            !conocidas.contains(&clave) && !clave.starts_with("KITTY_")
        })
        .collect();
    assert!(ajenas.is_empty(), "{ajenas:?}");
}

#[test]
fn quien_pregunta_los_colores_recibe_los_de_brida() {
    let casa = Casa::nueva("colores");
    let (nacer, despues) = (casa.0.join("nacer"), casa.0.join("despues"));
    // Pregunta nada más nacer, sin ningún panel delante, y otra vez cuando existe `sigue`.
    let guion = format!(
        r#"/bin/stty raw -echo; pregunta() {{ printf '\033]11;?\007\033]4;1;?\007'; /bin/dd bs=1 count=49 of="$1.parte" 2>/dev/null; /bin/mv "$1.parte" "$1"; }}
        pregunta '{}'; while [ ! -e "$HOME/sigue" ]; do /bin/sleep 0.05; done; pregunta '{}'; /bin/sleep 30"#,
        nacer.display(),
        despues.display()
    );
    casa.abrir(&guion);
    assert!(hasta(10, || nacer.exists()), "nadie contesta");
    let dicho = fs::read_to_string(&nacer).expect("ha contestado");
    // La orden de la prueba numera los valores desde 100: el fondo es 100, 101 y 102, y el rojo, 115, 116 y 117.
    assert!(dicho.contains("11;rgb:6464/6565/6666"), "{dicho:?}");
    assert!(dicho.contains("4;1;rgb:7373/7474/7575"), "{dicho:?}");

    let mut panel = saludar(&casa.socket());
    let otros = Colores::leer(&(1..61).collect::<Vec<u8>>()).expect("son los justos");
    Peticion::Colores(Box::new(otros))
        .enviar(&mut panel)
        .expect("se mandan");
    // Detrás de los colores: cuando se cierre esta conexión ya los tiene.
    Peticion::Limpiar.enviar(&mut panel).expect("se manda");
    std::thread::sleep(std::time::Duration::from_millis(200));
    fs::write(casa.0.join("sigue"), "").expect("se escribe");
    assert!(hasta(10, || despues.exists()), "nadie contesta");
    let dicho = fs::read_to_string(&despues).expect("ha contestado");
    assert!(dicho.contains("11;rgb:0101/0202/0303"), "{dicho:?}");
}
