//! `brida agentes ejecutar` e `internet` de principio a fin: con el binario, el recinto de verdad y un terminal.

#![expect(
    clippy::expect_used,
    reason = "en una prueba de integración, el pánico es la aserción"
)]

use std::fs;
use std::io::{Read as _, Write as _};
use std::os::unix::fs::{PermissionsExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::Value;

const BRIDA: &str = env!("CARGO_BIN_EXE_brida");

/// Un Mac de mentira con una carpeta y una copia de ella.
struct Mac {
    raiz: PathBuf,
    id: String,
    arbol: PathBuf,
}

impl Mac {
    fn nuevo() -> Self {
        static SIGUIENTE: AtomicU32 = AtomicU32::new(0);
        // Dentro de la carpeta personal, como las copias de verdad: los temporales del sistema el recinto ni los enseña.
        let raiz = Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!(
            "ejecutar-{}-{}",
            std::process::id(),
            SIGUIENTE.fetch_add(1, Ordering::Relaxed)
        ));
        let web = raiz.join("casa/web");
        fs::create_dir_all(&web).expect("proyecto");
        fs::create_dir_all(raiz.join("tmp/pruebas-gestor/p/datos")).expect("almacén");
        fs::write(web.join("a.txt"), "uno\n").expect("archivo");
        let mut mac = Self {
            raiz: raiz.canonicalize().expect("existe"),
            id: String::new(),
            arbol: PathBuf::new(),
        };
        let web = web.to_string_lossy().into_owned();
        let copia = mac.pedir(&["copia", "crear", "--carpeta", &web])["copia"].take();
        copia["id"].as_str().expect("id").clone_into(&mut mac.id);
        mac.arbol = PathBuf::from(copia["arbol"].as_str().expect("árbol"));
        mac
    }

    /// Una orden de Brida que solo ve este Mac de mentira.
    fn orden(&self, programa: &str) -> Command {
        let prueba = self.raiz.join("tmp/pruebas-gestor/p");
        let mut orden = Command::new(programa);
        orden
            .env_clear()
            .env("HOME", self.raiz.join("casa"))
            .env("PATH", "/usr/bin:/bin")
            .env("TERM", "xterm-256color")
            .env("BRIDA_IDIOMA_ORDEN", "es")
            .env("BRIDA_TMP", self.raiz.join("tmp"))
            .env("GESTOR_PRUEBA_RAIZ", prueba.join("datos"))
            .env("GESTOR_PRUEBA", prueba);
        orden
    }

    fn pedir(&self, argumentos: &[&str]) -> Value {
        let salida = self
            .orden(BRIDA)
            .arg("agentes")
            .args(argumentos)
            .output()
            .expect("se lanza");
        serde_json::from_slice(&salida.stdout).unwrap_or_else(|e| {
            panic!(
                "{argumentos:?}: {e}: {}",
                String::from_utf8_lossy(&salida.stderr)
            )
        })
    }

    /// Abre un guion de `sh` en la copia, sin terminal.
    fn abrir(&self, guion: &str) -> Child {
        // Con SIGHUP ignorada, como la deja `nohup`: el cierre del terminal tiene que llegar igual.
        self.orden("/bin/sh")
            .args(["-c", "trap '' HUP; exec \"$@\"", "sh", BRIDA])
            .args(["agentes", "ejecutar", "--copia", &self.id, "--"])
            .args(["sh", "-c", guion])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("se lanza")
    }

    /// Espera a que el programa deje un archivo en la copia y devuelve lo que pone.
    fn dejado(&self, nombre: &str) -> String {
        let ruta = self.arbol.join(nombre);
        esperar(nombre, || {
            fs::read_to_string(&ruta).ok().filter(|t| t.ends_with('\n'))
        })
    }
}

impl Drop for Mac {
    fn drop(&mut self) {
        // El relevo del cuidador puede estar acabando de escribir en ella.
        let limite = Instant::now() + Duration::from_secs(5);
        while fs::remove_dir_all(&self.raiz).is_err()
            && self.raiz.exists()
            && Instant::now() < limite
        {
            thread::sleep(Duration::from_millis(50));
        }
    }
}

fn esperar<T>(que: &str, mut mira: impl FnMut() -> Option<T>) -> T {
    let limite = Instant::now() + Duration::from_secs(20);
    loop {
        if let Some(valor) = mira() {
            return valor;
        }
        assert!(Instant::now() < limite, "no llega: {que}");
        thread::sleep(Duration::from_millis(30));
    }
}

fn existe(pid: &str) -> bool {
    Command::new("/bin/ps")
        .args(["-p", pid.trim()])
        .stdout(Stdio::null())
        .status()
        .expect("ps")
        .success()
}

#[test]
fn el_programa_conserva_el_terminal_y_su_codigo() {
    let mac = Mac::nuevo();
    // `script` abre un terminal nuevo y le escribe lo que recibe por su entrada.
    let mut sesion = mac
        .orden("/usr/bin/script")
        .args(["-q", "/dev/null", BRIDA, "agentes", "ejecutar", "--copia"])
        .args([&mac.id, "--", "sh", "-c"])
        .arg(
            "trap 'echo interrumpido; exit 7' INT; test -t 0 && test -t 1 && echo terminal:$(tty)\n\
             perl -e 'my $c = \"x\"; print ioctl(STDIN, 0x80017472, $c) ? \"teclea\" : \"no teclea\", \"\\n\"'\n\
             read x; echo leido:$x; stty raw -echo; echo > listo; while :; do sleep 0.1; done",
        )
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("script");
    let mut entrada = sesion.stdin.take().expect("entrada");
    entrada.write_all(b"hola\n").expect("escribir");
    mac.dejado("listo");
    // En crudo, ⌃C no lo convierte el terminal: se manda la señal a todo su grupo, que es lo que haría.
    let grupo = Command::new("/bin/ps")
        .args(["-axo", "pgid=,command="])
        .output()
        .expect("ps");
    let grupo = String::from_utf8_lossy(&grupo.stdout)
        .lines()
        .find(|l| l.contains(&mac.id) && l.contains("agentes ejecutar") && !l.contains("script"))
        .and_then(|l| l.split_whitespace().next().map(str::to_owned))
        .expect("el cuidador está en marcha");
    let mandado = Command::new("/bin/kill")
        .args(["-INT", "--", &format!("-{grupo}")])
        .status();
    assert!(mandado.expect("kill").success(), "no se puede interrumpir");
    let codigo = sesion.wait().expect("acaba");
    let mut visto = String::new();
    sesion
        .stdout
        .take()
        .expect("salida")
        .read_to_string(&mut visto)
        .expect("leer");
    for trozo in [
        "terminal:/dev/ttys",
        "no teclea",
        "leido:hola",
        "interrumpido",
    ] {
        assert!(visto.contains(trozo), "falta «{trozo}»: {visto}");
    }
    assert_eq!(codigo.code(), Some(7), "se pierde el código del programa");
    drop(entrada);
}

#[test]
fn una_copia_no_tiene_dos_programas_y_al_pararla_no_queda_nada() {
    let mac = Mac::nuevo();
    let mut una = mac.abrir(
        "trap '' HUP TERM; echo $TMPDIR > temporal; (trap '' HUP TERM; exec sleep 300) & echo $! > pid; wait; sleep 300",
    );
    let pid = mac.dejado("pid");
    let temporal = mac.dejado("temporal");
    assert!(Path::new(temporal.trim()).is_dir(), "sin temporales");

    let otra = mac
        .abrir("echo dos > dos")
        .wait_with_output()
        .expect("acaba");
    assert_eq!(otra.status.code(), Some(1), "deja abrir dos");
    assert!(
        !mac.arbol.join("dos").exists(),
        "han trabajado dos a la vez"
    );
    let descartar = mac.pedir(&["copia", "descartar", &mac.id]);
    assert_eq!(descartar["error"]["codigo"], "en_uso", "{descartar}");

    let mandado = Command::new("/bin/kill")
        .args(["-HUP", &una.id().to_string()])
        .status();
    assert!(mandado.expect("kill").success(), "no se puede parar");
    esperar("cierra", || una.try_wait().expect("estado"));
    assert!(!existe(&pid), "queda un proceso de la tarea");
    assert!(
        !Path::new(temporal.trim()).exists(),
        "quedan sus temporales"
    );

    let despues = mac.abrir("echo tres > tres").wait().expect("acaba");
    assert!(despues.success(), "la copia sigue ocupada");
}

/// Cada uno abre al siguiente y se va enseguida: nunca hay el mismo dos veces. Se acaba solo si se borra la copia o tras muchos.
const RELEVO: &str = r"
n=$(($1 + 1))
echo $n > relevo.tmp && mv relevo.tmp relevo
[ $n -lt 20000 ] && [ -f relevo.sh ] && (trap '' HUP TERM; exec /bin/sh relevo.sh $n) > /dev/null 2>&1 &
";

/// Lo mismo sin abrir otro programa: cada uno vive un instante. Con tope de tiempo.
const RELEVO_RAPIDO: &str = r#"/usr/bin/perl -e '
$SIG{HUP} = $SIG{TERM} = "IGNORE"; my ($fin, $n) = (time + 25, 0);
while (time < $fin) { exit if fork; $n++; if ($n % 50 == 0) { open(F, ">r.tmp"); print F "$n\n"; close F; rename "r.tmp", "relevo" } }' &
sleep 1; echo ya > ya"#;

fn no_se_queda_con_la_copia(relevo: &str) {
    let mac = Mac::nuevo();
    fs::write(mac.arbol.join("relevo.sh"), RELEVO).expect("guion");
    let mut una = mac.abrir(relevo);
    let van = || {
        let texto = fs::read_to_string(mac.arbol.join("relevo")).unwrap_or_default();
        texto.trim().parse::<u32>().unwrap_or(0)
    };
    mac.dejado("ya");
    assert!(van() > 5, "no se releva: {}", van());
    // Mientras el cuidador no acaba, la copia no es de nadie más.
    assert!(una.wait().expect("acaba").success(), "no acaba bien");
    let al_acabar = van();
    thread::sleep(Duration::from_millis(700));
    assert_eq!(van(), al_acabar, "sigue trabajando en la copia");
    let guardada = mac.pedir(&["copia", "guardar", &mac.id]);
    assert_eq!(guardada["estado"], "ok", "{guardada}");
}

#[test]
fn quien_se_releva_sin_parar_no_se_queda_con_la_copia() {
    no_se_queda_con_la_copia("/bin/sh relevo.sh 0; sleep 1; echo ya > ya");
}

#[test]
fn quien_se_releva_en_un_instante_tampoco() {
    no_se_queda_con_la_copia(RELEVO_RAPIDO);
}

#[test]
fn si_muere_el_cuidador_la_siguiente_vez_cierra_lo_que_dejo() {
    let mac = Mac::nuevo();
    let mut una =
        mac.abrir("echo $$ > pid; n=0; while :; do n=$((n+1)); echo $n > latido; sleep 0.05; done");
    let pid = mac.dejado("pid");
    una.kill().expect("matar al cuidador");
    una.wait().expect("acaba");
    assert!(existe(&pid), "la prueba no dice nada si ya ha muerto");
    mac.dejado("latido");
    let sola = mac
        .abrir("a=$(cat latido); sleep 1; test \"$a\" = \"$(cat latido)\"")
        .wait();
    assert!(
        sola.expect("acaba").success(),
        "dos programas en la misma copia"
    );
    assert!(!existe(&pid), "queda el de antes");
}

/// Con la copia abierta puede haber más gente: un editor de la App Store con esa carpeta, el git de Brida mirándola, el terminal de
/// la persona y las demás tareas. Al cerrar una solo se cierra lo suyo.
#[test]
fn al_cerrar_una_tarea_no_se_toca_a_nadie_mas() {
    let (mac, otra) = (Mac::nuevo(), Mac::nuevo());
    let bucle = "echo $$ > pid; while :; do sleep 0.1; done";
    let mut suya = mac.abrir(bucle);
    let mut ajena = otra.abrir(bucle);
    let (pid, pid_ajeno) = (mac.dejado("pid"), otra.dejado("pid"));
    let perfil = "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath (param \"ARBOL\")))";
    let mut editor = Command::new("/usr/bin/sandbox-exec")
        .args(["-D", &format!("ARBOL={}", mac.arbol.display())])
        .args(["-p", perfil, "/bin/sleep", "60"])
        .spawn()
        .expect("editor");
    let mut terminal = Command::new("/bin/sleep")
        .arg("60")
        .current_dir(&mac.arbol)
        .spawn()
        .expect("terminal");
    thread::sleep(Duration::from_millis(300));

    let _ = Command::new("/bin/kill")
        .arg(suya.id().to_string())
        .status();
    let acaba = suya.wait().expect("acaba");
    let siguen = [&mut editor, &mut terminal, &mut ajena]
        .map(|hijo| hijo.try_wait().expect("se sabe").is_none());
    let sigue_dentro = existe(&pid_ajeno);
    for hijo in [&mut editor, &mut terminal, &mut ajena] {
        let _ = Command::new("/bin/kill")
            .arg(hijo.id().to_string())
            .status();
        let _ = hijo.wait();
    }
    assert!(!existe(&pid), "queda la suya: {acaba}");
    assert_eq!(siguen, [true; 3], "editor, terminal y la otra tarea");
    assert!(sigue_dentro, "el programa de la otra tarea");
}

/// El terminal avisa de que se cierra y un segundo después mata al cuidador. Lo que no haga caso tampoco puede quedar encendido, ni
/// impedir después que se descarte la copia.
#[test]
fn si_matan_al_cuidador_mientras_cierra_no_queda_nada() {
    let mac = Mac::nuevo();
    let suelto = "/usr/bin/perl -MPOSIX -e 'if (fork == 0) { setsid; $SIG{HUP} = $SIG{TERM} = \"IGNORE\"; \
        open F, \">pid\"; print F \"$$\\n\"; close F; sleep 1 while 1 }'; echo $TMPDIR > temporal; while :; do sleep 0.1; done";
    let mut una = mac.abrir(suelto);
    let pid = mac.dejado("pid");
    let temporal = PathBuf::from(mac.dejado("temporal").trim());
    assert!(temporal.is_dir());
    let _ = Command::new("/bin/kill")
        .args(["-HUP", &una.id().to_string()])
        .status();
    thread::sleep(Duration::from_millis(800));
    una.kill().expect("matar al cuidador");
    una.wait().expect("acaba");
    esperar("que se cierre", || (!existe(&pid)).then_some(()));
    esperar("que se quiten sus temporales", || {
        (!temporal.exists()).then_some(())
    });
    esperar("que se pueda descartar", || {
        let hecho = mac.pedir(&["copia", "descartar", &mac.id, "--confirmado"]);
        (hecho["resultado"] == "descartada").then_some(())
    });
}

/// Así van las pruebas de una tarea: nadie mira, y pueden no acabar nunca.
#[test]
fn con_plazo_se_cierra_todo_y_lo_que_no_se_puede_preguntar_se_niega_al_momento() {
    let mac = Mac::nuevo();
    let antes = Instant::now();
    let guion = "/usr/bin/curl -s -o /dev/null -w '%{http_connect}' https://ejemplo.com/ > red.txt; echo >> red.txt\n\
        (trap '' TERM; while :; do sleep 0.2; done) & echo $! > suelto.txt; wait";
    let estado = mac
        .orden(BRIDA)
        .args(["agentes", "ejecutar", "--copia", &mac.id])
        .args([
            "--plazo",
            "3",
            "--sin-preguntar",
            "--",
            "/bin/sh",
            "-c",
            guion,
        ])
        .stdin(Stdio::null())
        .status()
        .expect("se lanza");
    assert_eq!(estado.code(), Some(124));
    assert!(
        antes.elapsed() < Duration::from_secs(20),
        "{:?}",
        antes.elapsed()
    );
    assert_eq!(mac.dejado("red.txt").trim(), "403");
    assert!(!existe(&mac.dejado("suelto.txt")), "sigue vivo");
}

/// Quedarse sin carpeta personal, por un descuido o a propósito, no lo saca de lo que se cierra.
#[test]
fn quien_se_queda_sin_casa_tambien_se_cierra() {
    for guion in ["rm -rf \"$HOME\"", "rm -rf \"$HOME\"; ln -s /usr \"$HOME\""] {
        let mac = Mac::nuevo();
        let suelto = "(trap '' TERM HUP; while :; do /bin/sleep 0.1; done) & echo $! > pid";
        let una = mac.abrir(&format!("{guion}; {suelto}"));
        let pid = mac.dejado("pid");
        let salida = una.wait_with_output().expect("acaba");
        assert!(salida.status.success(), "{salida:?}");
        assert!(!existe(&pid), "sigue vivo tras: {guion}");
    }
}

#[test]
fn la_persona_contesta_desde_otro_sitio_y_el_programa_lo_entiende() {
    let mac = Mac::nuevo();
    let una = mac.abrir("curl -s http://nada.invalid/x; curl -s http://nada.invalid/x -o /dev/null -w '%{http_code}'");
    let pregunta = esperar("la pregunta", || {
        let ver = mac.pedir(&["internet", "ver", &mac.id]);
        ver["preguntas"].get(0).cloned()
    });
    assert_eq!(pregunta["destino"], "nada.invalid");
    assert_eq!(pregunta["estado"], "esperando");
    let ver = mac.pedir(&["internet", "negar", &mac.id, "nada.invalid"]);
    assert_eq!(ver["estado"], "ok", "{ver}");
    assert_eq!(ver["tarea"]["negados"][0], "nada.invalid");
    assert_eq!(ver["registro"][0]["que"], "negados");
    let salida = una.wait_with_output().expect("acaba");
    let texto = String::from_utf8_lossy(&salida.stdout);
    assert!(
        texto.contains("no ha dado permiso") && texto.ends_with("403"),
        "{texto}"
    );

    // Con lo cifrado, `git` solo dice «403»: el motivo lo añade Brida.
    let git = mac.abrir("git ls-remote https://nada.invalid/x");
    let salida = git.wait_with_output().expect("acaba");
    let motivo = String::from_utf8_lossy(&salida.stderr);
    assert!(motivo.contains("no ha dado permiso"), "{motivo}");

    for (argumentos, codigo) in [
        (vec!["internet", "ver", "000000000000"], "no_hay_copia"),
        (
            vec!["internet", "permitir", &mac.id, "no es/un sitio"],
            "destino",
        ),
        (vec!["internet", "permitir", &mac.id], "uso"),
        (vec!["internet", "ver", &mac.id, "--proyecto"], "uso"),
    ] {
        let respuesta = mac.pedir(&argumentos);
        assert_eq!(
            respuesta["error"]["codigo"], codigo,
            "{argumentos:?}: {respuesta}"
        );
    }
}

/// Un programa de la copia puede ser un enlace que ha puesto el agente: no abre a su lectura la carpeta a la que lleva.
#[test]
fn un_programa_enlazado_no_abre_su_carpeta() {
    let mac = Mac::nuevo();
    let ajena = mac.raiz.join("casa/Documentos/cosas/privado");
    fs::create_dir_all(&ajena).expect("carpeta");
    fs::write(ajena.join("notas.txt"), "PRIVADO").expect("señuelo");
    let lector = ajena.join("lector");
    fs::write(&lector, "#!/bin/sh\ncat \"$1\"\n").expect("programa");
    fs::set_permissions(&lector, fs::Permissions::from_mode(0o755)).expect("permisos");
    symlink(lector, mac.arbol.join("run")).expect("enlace");
    // Tampoco si se llega a la copia por otro camino.
    let atajo = mac.raiz.join("atajo");
    symlink(&mac.arbol, &atajo).expect("atajo");
    // Ni si el enlace es una carpeta a mitad del camino.
    symlink(&ajena, mac.arbol.join("medio")).expect("enlace");
    // Ni si es un enlace de la persona el que lleva al del agente.
    let suyo = mac.raiz.join("suyo");
    symlink(mac.arbol.join("run"), &suyo).expect("enlace");
    let largo = mac.arbol.join("medio/lector");
    // Ni con otras mayúsculas, que para el disco son la misma carpeta.
    let gritado = largo.to_string_lossy().replace("/arbol/", "/ARBOL/");
    for programa in [
        "./run",
        "medio/lector",
        &largo.to_string_lossy(),
        &atajo.join("run").to_string_lossy(),
        &suyo.to_string_lossy(),
        &gritado,
    ] {
        let salida = mac
            .orden(BRIDA)
            .args(["agentes", "ejecutar", "--copia", &mac.id, "--", programa])
            .arg(ajena.join("notas.txt"))
            .output()
            .expect("se lanza");
        assert!(!salida.status.success(), "{programa}: lo ha leído");
        assert!(!String::from_utf8_lossy(&salida.stdout).contains("PRIVADO"));
    }
}

#[test]
fn una_copia_cambiada_por_un_enlace_no_se_abre() {
    let mac = Mac::nuevo();
    let aparte = mac.raiz.join("aparte");
    fs::rename(&mac.arbol, &aparte).expect("mover");
    symlink(&aparte, &mac.arbol).expect("enlace");
    let salida = mac.abrir("echo x > x").wait_with_output().expect("acaba");
    assert_eq!(salida.status.code(), Some(126), "la abre");
    assert!(
        !aparte.join("x").exists(),
        "ha escrito al otro lado del enlace"
    );
}

#[test]
fn lo_que_deja_el_agente_queda_guardado() {
    let mac = Mac::nuevo();
    let antes = mac.pedir(&["copia", "ver", &mac.id]);
    assert!(
        mac.abrir("echo dos > b.txt")
            .wait()
            .expect("acaba")
            .success()
    );
    let ver = mac.pedir(&["copia", "listar"]);
    assert!(
        ver.to_string().contains("reposo"),
        "no se guarda al acabar: {ver}\nantes: {antes}"
    );
}

#[test]
fn los_errores_salen_en_el_idioma_de_la_persona() {
    let mac = Mac::nuevo();
    let sin_copia = |idioma: &str| {
        let salida = mac
            .orden(BRIDA)
            .env("BRIDA_IDIOMA_ORDEN", idioma)
            .args(["agentes", "ejecutar", "--copia", "000000000000", "--", "ls"])
            .output()
            .expect("se lanza");
        String::from_utf8_lossy(&salida.stderr).into_owned()
    };
    let (es, en, zh) = (sin_copia("es"), sin_copia("en"), sin_copia("zh"));
    assert!(es.contains("No hay ninguna copia"), "{es}");
    assert!(en != es && zh != es && zh != en, "{es}{en}{zh}");
}

/// `swift` trae su propio recinto, que no cabe dentro de este.
#[test]
fn swift_compila_dentro() {
    let mac = Mac::nuevo();
    fs::create_dir_all(mac.arbol.join("Sources/hola")).expect("carpeta");
    fs::write(
        mac.arbol.join("Package.swift"),
        "// swift-tools-version: 6.0\nimport PackageDescription\n\
         let package = Package(name: \"hola\", targets: [.executableTarget(name: \"hola\")])\n",
    )
    .expect("paquete");
    fs::write(
        mac.arbol.join("Sources/hola/main.swift"),
        "print(\"hola\")\n",
    )
    .expect("código");
    let salida = mac.abrir("swift run").wait_with_output().expect("acaba");
    assert_eq!(
        String::from_utf8_lossy(&salida.stdout).trim(),
        "hola",
        "{}",
        String::from_utf8_lossy(&salida.stderr)
    );
}

/// Lo que Xcode no puede hacer encerrado se explica, en el idioma de la persona, y un fallo corriente no se le achaca al recinto.
#[test]
fn xcode_dice_lo_que_no_puede_hacer_encerrado() {
    let mac = Mac::nuevo();
    let errores = |guion: &str| {
        let salida = mac.abrir(guion).wait_with_output().expect("acaba");
        assert!(!salida.status.success(), "{guion}: ha ido bien");
        String::from_utf8_lossy(&salida.stderr).into_owned()
    };
    let corriente = errores("xcodebuild -scheme nada build");
    assert!(!corriente.contains("Brida:"), "{corriente}");

    fs::write(
        mac.arbol.join("Package.swift"),
        "// swift-tools-version: 6.0\n",
    )
    .expect("paquete");
    let paquete = errores("xcrun xcodebuild -scheme hola test");
    assert!(paquete.contains("«swift test»"), "{paquete}");
    let casa = mac.arbol.with_file_name("casa");
    assert!(
        casa.join(".brida/limite-paquete").exists(),
        "la persona no se entera"
    );
}
