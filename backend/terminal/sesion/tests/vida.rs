//! Cuándo acaba una sesión y qué se cuenta al acabar: nunca queda un programa perdido ni se pierde lo último que dijo.

mod comun;

use std::{
    fs,
    os::{
        fd::{AsRawFd, OwnedFd},
        unix::{net::UnixStream, process::CommandExt},
    },
    process::{Command, Stdio},
    thread,
    time::Duration,
};

use brida_terminal_protocolo::{Aviso, Medida, Motivo, Peticion, conectar, entrar};
use comun::{AYUDANTE, Casa, hasta, saludar, vive};

/// Lo que llega hasta que se corta: cuánta salida y con qué código acabó.
fn escuchar(mut conexion: UnixStream) -> (usize, Option<i32>) {
    let (mut salida, mut fin) = (0, None);
    while let Ok(aviso) = Aviso::recibir(&mut conexion) {
        match aviso {
            Aviso::Salida(bytes) => salida += bytes.len(),
            Aviso::Fin(codigo) => fin = Some(codigo),
            _ => {}
        }
    }
    (salida, fin)
}

#[test]
fn terminar_acaba_tambien_con_el_que_no_hace_caso() {
    let casa = Casa::nueva("terminar");
    casa.abrir("trap '' HUP; echo $$ > \"$P\"; while :; do /bin/sleep 1; done");
    let programa = casa.programa();
    let panel = saludar(&casa.socket());

    assert!(casa.terminar("una").success());
    assert!(!vive(programa), "vuelve cuando ya no está");
    assert!(!casa.socket().exists());
    assert_eq!(escuchar(panel).1, Some(129), "el panel sabe que ha acabado");
}

#[test]
fn lo_que_falla_nada_mas_abrirse_se_puede_leer() {
    let casa = Casa::nueva("enseguida");
    casa.abrir("echo $$ > \"$P\"; echo roto; exit 7");
    let programa = casa.programa();
    assert!(hasta(5, || !vive(programa)));
    thread::sleep(Duration::from_millis(500));
    assert_eq!(escuchar(saludar(&casa.socket())).1, Some(7));
    assert!(
        hasta(5, || !casa.socket().exists()),
        "ya se ha leído: no espera más"
    );
}

#[test]
fn un_panel_lento_recibe_el_final() {
    let casa = Casa::nueva("lento");
    casa.abrir("read x; /usr/bin/head -c 8000000 /dev/zero | /usr/bin/tr '\\0' a; exit 5");
    let mut panel = saludar(&casa.socket());
    Peticion::Escribir(b"\n".to_vec())
        .enviar(&mut panel)
        .expect("escribe");
    thread::sleep(Duration::from_secs(2));
    let (salida, fin) = escuchar(panel);
    assert!(salida >= 8_000_000, "solo han llegado {salida}");
    assert_eq!(fin, Some(5));
}

#[test]
fn un_panel_que_se_va_a_medias_no_retiene_la_sesion() {
    let casa = Casa::nueva("medias");
    casa.abrir("read x; /usr/bin/head -c 8000000 /dev/zero | /usr/bin/tr '\\0' a; exit 5");
    let mut panel = saludar(&casa.socket());
    Peticion::Escribir(b"\n".to_vec())
        .enviar(&mut panel)
        .expect("escribe");
    thread::sleep(Duration::from_secs(2));
    assert!(casa.socket().exists(), "espera a que lo lea");
    drop(panel);
    assert!(hasta(3, || !casa.socket().exists()), "ya no hay a quién");
}

#[test]
fn sin_su_socket_no_queda_en_marcha() {
    let casa = Casa::nueva("perdida");
    casa.abrir("echo $$ > \"$P\"; exec /bin/sleep 60");
    let programa = casa.programa();
    fs::remove_dir_all(casa.0.join("sesiones")).expect("se borra");
    assert!(
        hasta(15, || !vive(programa)),
        "nadie puede volver a él y sigue"
    );
}

#[test]
fn una_respuesta_de_interfaz_no_se_escribe_en_quien_lee_lineas() {
    let casa = Casa::nueva("lineas");
    casa.abrir("read x; printf %s \"$x\" > \"$P\"");
    let mut panel = saludar(&casa.socket());
    for bytes in [&b"\x1b_tsp;{}\x1b\\"[..], b"123\n"] {
        Peticion::Escribir(bytes.to_vec())
            .enviar(&mut panel)
            .expect("escribe");
    }
    assert_eq!(casa.programa(), 123);
}

#[test]
fn a_otra_version_se_le_dice_y_el_programa_sigue() {
    let casa = Casa::nueva("version");
    casa.abrir("echo $$ > \"$P\"; exec /bin/sleep 60");
    let programa = casa.programa();
    let mut otra = entrar(&casa.socket()).expect("contesta");
    Peticion::OtraVersion.enviar(&mut otra).expect("saluda");
    assert_eq!(
        Aviso::recibir(&mut otra).expect("contesta"),
        Aviso::Adios(Motivo::OtraVersion)
    );
    assert!(Aviso::recibir(&mut otra).is_err(), "y corta");
    assert!(vive(programa));
    assert!(casa.terminar("una").success(), "terminarla sí puede");
    assert!(!vive(programa));
}

#[test]
fn lo_escrito_antes_del_reto_no_vale() {
    let casa = Casa::nueva("reto");
    casa.abrir("read x; printf 1 > \"$P\"; exec /bin/sleep 60");
    let mut conexion = conectar(&casa.socket()).expect("contesta");
    let medida = Medida {
        columnas: 80,
        filas: 24,
        celda_ancho: 8,
        celda_alto: 17,
    };
    let oscuro = false;
    for peticion in [
        Peticion::Saludo { medida, oscuro },
        Peticion::Escribir(b"\n".to_vec()),
        Peticion::Terminar,
    ] {
        peticion.enviar(&mut conexion).expect("cabe");
    }
    let vistos: Vec<_> = std::iter::from_fn(|| Aviso::recibir(&mut conexion).ok()).collect();
    assert!(matches!(
        vistos[..],
        [Aviso::Reto(_), Aviso::Adios(Motivo::Ajeno)]
    ));
    assert!(
        !casa.0.join("programa").exists(),
        "no ha llegado al programa"
    );
    assert_eq!(casa.vivas().len(), 1, "ni lo ha terminado");
    assert!(casa.terminar("una").success());
}

#[test]
fn la_ensena_un_solo_panel_el_ultimo() {
    let casa = Casa::nueva("dos");
    casa.abrir("exec /bin/cat");
    let mut primero = saludar(&casa.socket());
    assert!(matches!(
        Aviso::recibir(&mut primero),
        Ok(Aviso::Instantanea { .. })
    ));
    assert_eq!(casa.vivas().len(), 1, "preguntar no echa a nadie");
    let mut segundo = saludar(&casa.socket());
    let ultimo = std::iter::from_fn(|| Aviso::recibir(&mut primero).ok()).last();
    assert_eq!(ultimo, Some(Aviso::Adios(Motivo::AbiertaEnOtro)));
    Peticion::Escribir(b"canto\n".to_vec())
        .enviar(&mut segundo)
        .expect("escribe");
    let eco = std::iter::from_fn(|| Aviso::recibir(&mut segundo).ok())
        .find(|a| matches!(a, Aviso::Salida(s) if s.starts_with(b"canto")));
    assert!(eco.is_some(), "el segundo la maneja");
}

#[test]
fn quien_se_retrasa_recibe_la_pantalla_de_nuevo_y_el_final() {
    let casa = Casa::nueva("retraso");
    casa.abrir(
        "read x; /usr/bin/head -c 60000000 /dev/zero | /usr/bin/tr '\\0' a; echo 1 > \"$P\"; /bin/sleep 2; echo ultimo; exit 6",
    );
    let mut panel = saludar(&casa.socket());
    Peticion::Escribir(b"\n".to_vec())
        .enviar(&mut panel)
        .expect("escribe");
    casa.programa();
    // Ya lo ha escrito todo, y la sesión lo ha leído sin esperar a este panel.
    thread::sleep(Duration::from_millis(500));
    let (mut pantallas, mut salida, mut fin) = (0, 0, None);
    while let Ok(aviso) = Aviso::recibir(&mut panel) {
        match aviso {
            Aviso::Instantanea { .. } => pantallas += 1,
            Aviso::Salida(bytes) => salida += bytes.len(),
            Aviso::Fin(codigo) => fin = Some(codigo),
            _ => {}
        }
    }
    assert!(pantallas >= 2, "una al llegar y otra al ponerse al día");
    assert!(salida < 40_000_000, "se le han guardado {salida}");
    assert_eq!(fin, Some(6));
}

#[test]
fn la_orden_de_quien_no_lo_ha_lanzado_no_vale() {
    let casa = Casa::nueva("prestada");
    // Entre quien da la orden y el ayudante hay otro proceso: es lo que pasa si alguien le presta a Brida su extremo del socket.
    let mut otro = Command::new("/bin/sh");
    otro.args(["-c", "\"$0\" --abrir; exit $?", AYUDANTE]);
    let estado = casa
        .lanzar_con(&mut otro, "una", "echo $$ > \"$P\"; sleep 60", &[])
        .wait()
        .expect("acaba");
    assert_eq!(estado.code(), Some(6));
    assert!(casa.vivas().is_empty());
    assert!(!casa.0.join("programa").exists(), "no ha ejecutado nada");
}

#[test]
fn convertirse_en_otro_programa_tras_lanzarlo_no_vale() {
    let casa = Casa::nueva("convertido");
    // Lanza al ayudante y, con el mismo número de proceso, pasa a ser otro programa que contesta al reto y da la orden.
    let guion = r#"
        exec 4<&0
        "$0" --abrir 0<&3 3<&- 4<&- &
        exec 3<&-
        exec /usr/bin/perl -e '
            open(my $s, "+<&=", 4); my $orden = do { local $/; open(my $f, "<", $ARGV[0]); <$f> };
            sysread($s, my $reto, 16); syswrite($s, $reto . $orden); shutdown($s, 1);
            wait; exit($? >> 8);
        ' "$1"
    "#;
    let orden = casa.0.join("orden");
    fs::write(&orden, casa.orden("una", "echo $$ > \"$P\"; sleep 60").to_string()).expect("se escribe");
    let (suyo, del_ayudante) = UnixStream::pair().expect("se crea");
    let mut intruso = Command::new("/bin/sh");
    let numero = del_ayudante.as_raw_fd();
    // SAFETY: `dup2` se puede llamar entre `fork` y `exec`.
    unsafe {
        intruso.pre_exec(move || match libc::dup2(numero, 3) {
            3 => Ok(()),
            _ => Err(std::io::Error::last_os_error()),
        });
    }
    let estado = intruso
        .args(["-c", guion, AYUDANTE])
        .arg(&orden)
        .env("P", casa.0.join("programa"))
        .stdin(Stdio::from(OwnedFd::from(suyo)))
        .status()
        .expect("arranca");
    assert_eq!(estado.code(), Some(6));
    assert!(casa.vivas().is_empty());
}

#[test]
fn dos_arranques_a_la_vez_dejan_una_sola_sesion() {
    let casa = Casa::nueva("carrera");
    for vuelta in 0..5 {
        let nombre = format!("n{vuelta}");
        let guion = "echo $$ >> \"$P\"; exec /bin/sleep 60";
        let lanzadas: Vec<_> = (0..4).map(|_| casa.lanzar(&nombre, guion, &[])).collect();
        let mut codigos: Vec<_> = lanzadas
            .into_iter()
            .map(|mut l| l.wait().expect("acaba").code())
            .collect();
        codigos.sort_unstable();
        assert_eq!(codigos, [Some(0), Some(3), Some(3), Some(3)]);
    }
    assert!(hasta(5, || {
        fs::read_to_string(casa.0.join("programa")).is_ok_and(|p| p.lines().count() == 5)
    }));
    let programas = fs::read_to_string(casa.0.join("programa")).expect("se lee");
    assert_eq!(casa.vivas().len(), 5);
    for vuelta in 0..5 {
        assert!(casa.terminar(&format!("n{vuelta}")).success());
    }
    for programa in programas.lines() {
        assert!(!vive(programa.parse().expect("es un número")), "perdido");
    }
}

/// Muchos programas dejan la imagen en un archivo temporal que se borra al leerlo: solo puede leerlo uno, y es la sesión.
#[test]
fn una_imagen_en_un_archivo_llega_ya_leida() {
    let casa = Casa::nueva("imagen");
    let imagen = casa.0.join("tty-graphics-protocol-prueba");
    fs::write(&imagen, [10, 20, 30, 255]).expect("se escribe");
    casa.abrir(
        "read -r _; printf '\\033_Ga=T,t=t,i=7,f=32,s=1,v=1,q=2;%s\\033\\\\fin' \"$(printf %s \"$HOME/tty-graphics-protocol-prueba\" | /usr/bin/base64)\"; sleep 30",
    );
    let mut panel = saludar(&casa.socket());
    Peticion::Escribir(b"ya\n".to_vec()).enviar(&mut panel).expect("se manda");
    let (mut vista, mut salida) = (None, Vec::new());
    while !salida.ends_with(b"fin") {
        match Aviso::recibir(&mut panel).expect("sigue") {
            Aviso::Imagen(i) => vista = Some((i.width, i.height, i.pixels.to_vec(), salida.len())),
            Aviso::Salida(bytes) => salida.extend(bytes),
            _ => {}
        }
    }
    let (ancho, alto, pixeles, antes) = vista.expect("no llega la imagen");
    assert_eq!((ancho, alto, pixeles), (1, 1, vec![10, 20, 30, 255]));
    assert!(antes < salida.len(), "llega delante de la salida que se refiere a ella");
    let dicho = String::from_utf8_lossy(&salida);
    assert!(!dicho.contains("t=t"), "el panel no recibe la ruta: {dicho:?}");
}

/// Un programa puede enseñar una imagen más grande que un mensaje: se pierde ella, no la pantalla.
#[test]
fn una_imagen_que_no_cabe_no_deja_la_pantalla_vacia() {
    let casa = Casa::nueva("enorme");
    // Es casi todo hueco: no ocupa disco.
    let lado = 8200;
    let imagen = casa.0.join("tty-graphics-protocol-enorme");
    fs::File::create(&imagen).and_then(|f| f.set_len(lado * lado * 4)).expect("se crea");
    casa.abrir(&format!(
        "read -r _; printf '\\033_Ga=T,t=t,i=7,f=32,s={lado},v={lado};%s\\033\\\\fin' \"$(printf %s \"$HOME/tty-graphics-protocol-enorme\" | /usr/bin/base64)\"; sleep 30",
    ));
    let mut panel = saludar(&casa.socket());
    let pantalla = |panel: &mut UnixStream| loop {
        panel.set_read_timeout(Some(Duration::from_secs(20))).expect("se pone");
        if let Aviso::Instantanea { pantalla, .. } = Aviso::recibir(panel).expect("sigue") {
            return pantalla;
        }
    };
    let antes = pantalla(&mut panel).len();
    Peticion::Escribir(b"ya\n".to_vec()).enviar(&mut panel).expect("se manda");
    assert!(pantalla(&mut panel).len() > antes, "quien miraba se pone al día sin ella");
    assert!(!imagen.exists(), "la sesión la ha leído");
    assert!(pantalla(&mut saludar(&casa.socket())).len() > antes, "y quien llega después ve la pantalla");
}

#[test]
fn un_programa_que_deja_a_otro_detras_tambien_acaba() {
    let casa = Casa::nueva("detras");
    casa.abrir("/bin/sleep 30 & echo $! > \"$P\"; exit 4");
    let detras = casa.programa();
    assert_eq!(escuchar(saludar(&casa.socket())).1, Some(4));
    assert!(hasta(5, || !casa.socket().exists()));
    // SAFETY: es el que ha dejado esta prueba.
    unsafe { libc::kill(detras, libc::SIGKILL) };
}

#[test]
fn vivas_dice_donde_estan_y_que_hacen() {
    let casa = Casa::nueva("lista");
    let trabaja = "printf '\\033]7501;state=working:progress=40\\007'; exec /bin/sleep 60";
    for (nombre, guion) in [("zeta", "exec /bin/sleep 60"), ("alfa", trabaja)] {
        assert!(
            casa.lanzar(nombre, guion, &[])
                .wait()
                .expect("acaba")
                .success()
        );
    }
    fs::write(casa.0.join("sesiones/muerta.sock"), "").expect("se escribe");
    let mut vivas = Vec::new();
    hasta(5, || {
        vivas = casa.vivas();
        vivas.len() == 2 && vivas[1]["estado"] != ""
    });
    let nombres: Vec<_> = vivas.iter().map(|v| v["nombre"].as_str()).collect();
    assert_eq!(
        nombres,
        [Some("zeta"), Some("alfa")],
        "por orden de apertura"
    );
    assert_eq!(vivas[0]["carpeta"].as_str(), casa.0.to_str());
    assert_eq!(vivas[0]["estado"], "");
    assert_eq!(vivas[1]["estado"], "trabajando 0 - 40 ");
    assert_eq!(vivas[1]["seEntiende"], true);
    assert!(
        casa.0.join("sesiones/muerta.sock").exists(),
        "no borra nada"
    );
    for nombre in ["zeta", "alfa"] {
        assert!(casa.terminar(nombre).success());
    }
}

/// Para la sesión, como se queda en un Mac ahogado.
fn senal(pid: libc::pid_t, senal: libc::c_int) {
    // SAFETY: es un proceso de esta prueba.
    assert_eq!(unsafe { libc::kill(pid, senal) }, 0);
}

fn padre(pid: libc::pid_t) -> libc::pid_t {
    let salida = Command::new("/bin/ps")
        .args(["-o", "ppid=", "-p", &pid.to_string()])
        .output()
        .expect("se ejecuta");
    String::from_utf8_lossy(&salida.stdout)
        .trim()
        .parse()
        .expect("tiene padre")
}

#[test]
fn la_que_no_contesta_no_se_da_por_acabada_y_se_puede_matar() {
    let casa = Casa::nueva("muda");
    casa.abrir(
        "trap '' HUP; /bin/sh -c 'trap \"\" HUP; echo $$ > \"$P.hijo\"; while :; do /bin/sleep 1; done' & echo $$ > \"$P\"; wait; while :; do /bin/sleep 1; done",
    );
    let programa = casa.programa();
    let sesion = padre(programa);
    let mut hijo = 0;
    assert!(hasta(5, || {
        hijo = fs::read_to_string(casa.0.join("programa.hijo"))
            .ok()
            .and_then(|p| p.trim().parse().ok())
            .unwrap_or(0);
        hijo > 0
    }));

    senal(sesion, libc::SIGSTOP);
    assert!(!casa.terminar("una").success(), "no ha contestado");
    assert!(vive(programa) && vive(sesion));
    assert_eq!(casa.vivas().len(), 1, "sigue contando");

    let matar = Command::new(AYUDANTE)
        .arg("--matar")
        .arg(casa.socket())
        .status()
        .expect("arranca");
    assert!(matar.success());
    for pid in [sesion, programa, hijo] {
        assert!(!vive(pid), "{pid} sigue en marcha");
    }
    assert!(!casa.socket().exists());
    casa.abrir("exec /bin/sleep 60");
    assert!(casa.terminar("una").success(), "el nombre vale otra vez");
}

#[test]
fn con_la_cola_llena_tampoco_se_abre_otra_con_su_nombre() {
    let casa = Casa::nueva("cola");
    casa.abrir("echo $$ > \"$P\"; exec /bin/sleep 60");
    let programa = casa.programa();
    let sesion = padre(programa);
    senal(sesion, libc::SIGSTOP);
    let llegan = (0..400).take_while(|_| conectar(&casa.socket()).is_ok()).count();
    assert!(llegan < 400, "macOS deja de contestar");

    assert_eq!(casa.vivas().len(), 1, "sigue contando");
    assert!(!casa.terminar("una").success(), "no se da por acabada");
    let otra = casa.lanzar("una", "exec /bin/sleep 60", &[]).wait().expect("acaba");
    assert_eq!(otra.code(), Some(3), "el nombre está cogido");
    assert!(vive(programa) && vive(sesion));

    let matar = Command::new(AYUDANTE)
        .arg("--matar")
        .arg(casa.socket())
        .status()
        .expect("arranca");
    assert!(matar.success() && !vive(programa) && !vive(sesion));
    assert!(
        !casa.socket().exists() && !casa.socket().with_extension("viva").exists(),
        "no deja nada en la carpeta"
    );
}

#[test]
fn la_que_tarda_en_contestar_acaba_de_verdad() {
    let casa = Casa::nueva("tarda");
    casa.abrir("echo $$ > \"$P\"; exec /bin/sleep 60");
    let programa = casa.programa();
    let sesion = padre(programa);
    senal(sesion, libc::SIGSTOP);
    let vuelve = thread::spawn(move || {
        thread::sleep(Duration::from_secs(2));
        senal(sesion, libc::SIGCONT);
    });
    assert!(casa.terminar("una").success());
    assert!(!vive(programa) && !vive(sesion));
    vuelve.join().expect("sigue");
}

#[test]
fn matar_una_que_no_esta_no_hace_nada() {
    let casa = Casa::nueva("nadie");
    casa.abrir("exit 0");
    escuchar(saludar(&casa.socket()));
    assert!(hasta(5, || !casa.socket().exists()));
    let matar = Command::new(AYUDANTE)
        .arg("--matar")
        .arg(casa.socket())
        .status()
        .expect("arranca");
    assert!(matar.success());
}
