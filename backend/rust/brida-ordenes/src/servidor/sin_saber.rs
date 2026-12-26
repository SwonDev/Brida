//! Con el Mac apretado, que `lsof`, `ps` o `launchctl` no contesten no dice que el servidor de un modelo sea otro
//! programa, ni que esté apagado: se le pide igual, o se dice que no se ha podido comprobar.
//!
//! Cada prueba se relanza a sí misma con un `launchctl` y un `ps` de mentira en el PATH: los de verdad no se tocan. El
//! `lsof` del [`Banco`] no contesta nunca. Los motores simulados escuchan en este proceso.

#[cfg(test)]
mod pruebas {
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::PathBuf;
    use std::process::{Child, Command};
    use std::time::{Duration, Instant};

    use brida_nucleo::{Cerrojo, convivencia};
    use serde_json::{Value, json};

    use super::super::banco::{Banco, Contesta, Motor, escuchar, hasta, pedir, peticion_a};

    /// La carpeta de los programas de mentira, en la prueba ya relanzada.
    const FALSOS: &str = "BRIDA_PRUEBA_SIN_SABER";

    /// `launchctl list <servicio>` dice lo que haya en `launchctl/<servicio>`: un PID, `parado`, `tarda` o `falla`; sin
    /// archivo, no conoce el servicio. Lo demás (`kickstart`…) lo apunta y lo acepta.
    const LAUNCHCTL: &str = r#"#!/bin/sh
cd "$BRIDA_PRUEBA_SIN_SABER/launchctl.d" || exit 9
[ "$1" = list ] || { echo "$*" >> ../pedido; exit 0; }
[ -e "$2" ] || exit 113
read -r dicho < "$2"
case "$dicho" in
    parado) echo '{};' ;;
    tarda) exec /bin/sleep 30 ;;
    falla) echo 'Input/output error' >&2; exit 5 ;;
    *) printf '{\n\t"PID" = %s;\n};\n' "$dicho" ;;
esac
"#;

    /// Los programas de mentira de una prueba.
    struct Falsos(PathBuf);

    impl Falsos {
        fn launchd(&self, ident: &str, dicho: &str) {
            let archivo = self
                .0
                .join("launchctl.d")
                .join(format!("ai.prueba.{ident}"));
            std::fs::write(archivo, format!("{dicho}\n")).expect("launchctl");
        }

        /// launchd tiene su proceso en marcha: es este, donde escuchan los motores.
        fn en_marcha(&self, ident: &str) {
            self.launchd(ident, &std::process::id().to_string());
        }

        /// Lo que se le ha pedido a launchd además de preguntar.
        fn pedido(&self) -> String {
            std::fs::read_to_string(self.0.join("pedido")).unwrap_or_default()
        }
    }

    /// Ejecuta `prueba`, la de nombre `nombre`, en otro proceso con los programas de mentira en el PATH.
    fn con_falsos(nombre: &str, prueba: impl FnOnce(&Falsos)) {
        if let Some(carpeta) = std::env::var_os(FALSOS) {
            return prueba(&Falsos(carpeta.into()));
        }
        let base = std::env::var_os("BRIDA_TMP").map_or_else(std::env::temp_dir, PathBuf::from);
        let carpeta = base.join(format!("sin-saber-{}-{nombre}", std::process::id()));
        std::fs::create_dir_all(carpeta.join("launchctl.d")).expect("carpeta");
        for (programa, texto) in [
            ("launchctl", LAUNCHCTL),
            ("ps", "#!/bin/sh\nexec /bin/sleep 30\n"),
        ] {
            let ruta = carpeta.join(programa);
            std::fs::write(&ruta, texto).expect(programa);
            std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755))
                .expect("permiso");
        }
        let hija = Command::new(std::env::current_exe().expect("prueba"))
            .args([
                "--exact",
                &format!("servidor::sin_saber::pruebas::{nombre}"),
            ])
            .args(["--include-ignored", "--nocapture"])
            .env(FALSOS, &carpeta)
            .env("PATH", format!("{}:/usr/bin:/bin", carpeta.display()))
            .output()
            .expect("prueba hija");
        let _ = std::fs::remove_dir_all(&carpeta);
        let salida = String::from_utf8_lossy(&hija.stdout);
        assert!(
            hija.status.success() && salida.contains("1 passed"),
            "{salida}\n{}",
            String::from_utf8_lossy(&hija.stderr)
        );
    }

    /// Un modelo con su servidor en `puerto` y su servicio.
    fn servicio(ident: &str, puerto: u16, espera_s: u64) -> Value {
        json!({"motor": "llamacpp", "contexto": 4096, "espera_s": espera_s,
           "compartido": {"puerto": puerto, "servicio": format!("ai.prueba.{ident}")}})
    }

    /// Lo que contesta el gestor a una petición de `ident`, y cuánto tarda.
    fn preguntar(puerto: u16, ident: &str) -> (u16, String, Duration) {
        let inicio = Instant::now();
        let (codigo, cuerpo) = pedir(puerto, "/v1/completions", &peticion_a(ident));
        (codigo, cuerpo, inicio.elapsed())
    }

    /// El cerrojo de cargas del Mac, que tiene otro programa que enciende `ident`.
    fn encendiendo(banco: &Banco, ident: &str) -> (convivencia::Cargando, Cerrojo) {
        let ruta = banco
            .gestor
            .home()
            .join(".config/modelos-locales/carga.lock");
        std::fs::create_dir_all(ruta.parent().expect("carpeta")).expect("carpeta del cerrojo");
        let cerrojo = Cerrojo::intentar(&ruta).expect("el cerrojo libre");
        let rutas = banco.gestor.rutas();
        let cargando = convivencia::cargando(rutas, ident, Duration::ZERO).expect("cargando");
        (cargando, cerrojo)
    }

    fn sin_culpar_a_otro(banco: &Banco, cuerpo: &str) {
        let registro = banco.registro();
        assert!(!registro.contains("otro programa"), "{registro}");
        assert!(!cuerpo.contains("otro programa"), "{cuerpo}");
    }

    #[test]
    fn sin_lsof_ni_ps_el_modelo_encendido_contesta() {
        con_falsos("sin_lsof_ni_ps_el_modelo_encendido_contesta", |falsos| {
            let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::ZERO));
            falsos.en_marcha("alfa");
            let banco = Banco::nuevo(
                &json!({"alfa": servicio("alfa", alfa.puerto, 3)}),
                Vec::new(),
            );
            let (codigo, cuerpo, tardo) = preguntar(banco.escuchar("mcode").puerto, "alfa");
            assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
            assert!(tardo < Duration::from_secs(3), "{tardo:?}");
            sin_culpar_a_otro(&banco, &cuerpo);
            assert_eq!(falsos.pedido(), "", "no hay nada que encender");
        });
    }

    #[test]
    fn sin_launchctl_vale_lo_que_anuncia_el_servidor() {
        con_falsos("sin_launchctl_vale_lo_que_anuncia_el_servidor", |falsos| {
            for dicho in ["tarda", "falla"] {
                let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::ZERO));
                falsos.launchd("alfa", dicho);
                let catalogo = json!({"alfa": servicio("alfa", alfa.puerto, 3)});
                let banco = Banco::nuevo(&catalogo, Vec::new());
                let (codigo, cuerpo, _) = preguntar(banco.escuchar("mcode").puerto, "alfa");
                assert_eq!(codigo, 200, "{dicho}: {cuerpo}\n{}", banco.registro());
                sin_culpar_a_otro(&banco, &cuerpo);
            }
            assert_eq!(falsos.pedido(), "", "no hay nada que encender");
        });
    }

    /// Ni launchd contesta ni el servidor dice qué modelo sirve: no se sabe. Ni se le manda, ni se enciende otro, ni se culpa
    /// a nadie; se dice que no se ha podido comprobar.
    #[test]
    fn sin_poder_comprobarlo_se_dice_y_no_se_enciende_nada() {
        con_falsos(
            "sin_poder_comprobarlo_se_dice_y_no_se_enciende_nada",
            |falsos| {
                let mut callado = Contesta::modelo("alfa", Duration::ZERO);
                callado.salud = json!({"status": "ok"});
                let alfa = Motor::nuevo(callado);
                falsos.launchd("alfa", "falla");
                let banco = Banco::nuevo(
                    &json!({"alfa": servicio("alfa", alfa.puerto, 2)}),
                    Vec::new(),
                );
                let puerto = banco.escuchar("mcode").puerto;
                let (codigo, cuerpo, _) = preguntar(puerto, "alfa");
                assert_eq!(codigo, 503, "{cuerpo}");
                assert!(cuerpo.contains("no se puede comprobar"), "{cuerpo}");
                sin_culpar_a_otro(&banco, &cuerpo);
                assert_eq!(
                    falsos.pedido(),
                    "",
                    "no se enciende sin saber si ya lo está"
                );
                assert!(alfa.pedidas.lock().expect("pedidas").is_empty());
                // En cuanto launchd contesta, la siguiente petición le llega.
                falsos.en_marcha("alfa");
                assert_eq!(preguntar(puerto, "alfa").0, 200);
            },
        );
    }

    /// Su servidor vive y tarda en contestar mientras otro programa enciende otro modelo: se le espera a él, no al cerrojo.
    #[test]
    fn a_un_modelo_encendido_que_tarda_se_le_espera_sin_el_cerrojo_de_cargas() {
        let nombre = "a_un_modelo_encendido_que_tarda_se_le_espera_sin_el_cerrojo_de_cargas";
        con_falsos(nombre, |falsos| {
            let mut lento = Contesta::modelo("alfa", Duration::ZERO);
            lento.tarda = Duration::from_secs(3);
            lento.tarda_hasta = Some(Instant::now() + Duration::from_secs(4));
            let alfa = Motor::nuevo(lento);
            falsos.en_marcha("alfa");
            let banco = Banco::nuevo(
                &json!({"alfa": servicio("alfa", alfa.puerto, 20)}),
                Vec::new(),
            );
            let _otra = encendiendo(&banco, "beta");
            let (codigo, cuerpo, _) = preguntar(banco.escuchar("mcode").puerto, "alfa");
            assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
            assert_eq!(falsos.pedido(), "", "ya estaba encendido");
        });
    }

    /// Un motor que responde a una petición y hasta acabar no contesta a nada más: la segunda también es suya.
    #[test]
    fn el_que_calla_mientras_responde_a_otro_recibe_tambien_la_segunda() {
        let nombre = "el_que_calla_mientras_responde_a_otro_recibe_tambien_la_segunda";
        con_falsos(nombre, |falsos| {
            let mut lento = Contesta::modelo("alfa", Duration::from_secs(8));
            lento.tarda_desde = Some(Instant::now() + Duration::from_secs(2));
            lento.tarda = Duration::from_secs(20);
            let alfa = Motor::nuevo(lento);
            falsos.en_marcha("alfa");
            let catalogo = json!({"alfa": servicio("alfa", alfa.puerto, 3)});
            let banco = Banco::nuevo(&catalogo, Vec::new());
            let puerto = banco.escuchar("mcode").puerto;
            std::thread::scope(|hilos| {
                let primera = hilos.spawn(|| preguntar(puerto, "alfa").0);
                std::thread::sleep(Duration::from_millis(2500));
                let (codigo, cuerpo, _) = preguntar(puerto, "alfa");
                assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
                assert_eq!(primera.join().expect("la primera"), 200);
            });
            assert_eq!(falsos.pedido(), "", "ya estaba encendido");
        });
    }

    /// Un modelo cuyo servicio launchd acepta y que nunca abre su puerto, y otro ya encendido.
    fn uno_atascado_y_otro_encendido(falsos: &Falsos) -> (Banco, Motor) {
        let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::ZERO));
        falsos.en_marcha("alfa");
        falsos.en_marcha("beta");
        let cerrado = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = cerrado.local_addr().expect("dirección").port();
        drop(cerrado);
        let catalogo =
            json!({"alfa": servicio("alfa", alfa.puerto, 5), "beta": servicio("beta", puerto, 8)});
        (Banco::nuevo(&catalogo, Vec::new()), alfa)
    }

    #[test]
    fn con_un_gestor_atascado_encendiendo_el_otro_sirve_lo_que_ya_estaba() {
        let nombre = "con_un_gestor_atascado_encendiendo_el_otro_sirve_lo_que_ya_estaba";
        con_falsos(nombre, |falsos| {
            let (banco, _alfa) = uno_atascado_y_otro_encendido(falsos);
            let atascado = escuchar(&banco.otro_gestor("omp"), "omp").puerto;
            let puerto = banco.escuchar("mcode").puerto;
            std::thread::scope(|hilos| {
                let beta = hilos.spawn(|| preguntar(atascado, "beta"));
                hasta(|| falsos.pedido().contains("kickstart"));
                for _ in 0..3 {
                    let (codigo, cuerpo, tardo) = preguntar(puerto, "alfa");
                    assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
                    assert!(tardo < Duration::from_secs(2), "{tardo:?}");
                }
                assert!(!beta.is_finished(), "el otro seguía atascado");
                assert_eq!(beta.join().expect("beta").0, 503);
            });
        });
    }

    /// Lo mismo dentro de un solo gestor: ni su cola ni sus cerrojos retienen al que ya está encendido.
    #[test]
    fn en_el_mismo_gestor_el_encendido_no_espera_al_que_se_atasca() {
        let nombre = "en_el_mismo_gestor_el_encendido_no_espera_al_que_se_atasca";
        con_falsos(nombre, |falsos| {
            let (banco, _alfa) = uno_atascado_y_otro_encendido(falsos);
            let puerto = banco.escuchar("mcode").puerto;
            std::thread::scope(|hilos| {
                let beta = hilos.spawn(|| preguntar(puerto, "beta"));
                hasta(|| falsos.pedido().contains("kickstart"));
                // Y mientras carga su modelo propio, que retiene la operación del gestor.
                let (tomada, espera) = std::sync::mpsc::channel();
                let gestor = &banco.gestor;
                hilos.spawn(move || {
                    let _operacion = gestor.operar();
                    tomada.send(()).expect("avisar");
                    std::thread::sleep(Duration::from_secs(4));
                });
                espera.recv().expect("la operación");
                let (codigo, cuerpo, tardo) = preguntar(puerto, "alfa");
                assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
                assert!(tardo < Duration::from_secs(3), "{tardo:?}");
                assert!(!beta.is_finished(), "el otro seguía atascado");
                let _ = beta.join();
            });
        });
    }

    /// Un hijo de la prueba, que se cierra al acabar.
    struct Hijo(Child);

    impl Hijo {
        fn nuevo(programa: &str, argumentos: &[&str]) -> Self {
            let mut orden = Command::new(programa);
            orden.args(argumentos).stdout(std::process::Stdio::null());
            Self(orden.spawn().expect(programa))
        }
    }

    impl Drop for Hijo {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }

    /// Un ajeno de verdad: launchd tiene el servicio en otro proceso, y en su puerto contesta este.
    #[test]
    fn a_otro_programa_de_verdad_sigue_sin_mandarsele_nada() {
        con_falsos(
            "a_otro_programa_de_verdad_sigue_sin_mandarsele_nada",
            |falsos| {
                let ajeno = Motor::nuevo(Contesta::modelo("alfa", Duration::ZERO));
                let suyo = Hijo::nuevo("/bin/sleep", &["60"]);
                for dicho in [suyo.0.id().to_string(), "parado".to_owned()] {
                    falsos.launchd("alfa", &dicho);
                    let catalogo = json!({"alfa": servicio("alfa", ajeno.puerto, 2)});
                    let banco = Banco::nuevo(&catalogo, Vec::new());
                    let (codigo, cuerpo, _) = preguntar(banco.escuchar("mcode").puerto, "alfa");
                    assert_eq!(codigo, 503, "{dicho}: {cuerpo}");
                    let registro = banco.registro();
                    assert!(registro.contains("contesta otro programa"), "{registro}");
                }
                assert!(ajeno.pedidas.lock().expect("pedidas").is_empty());
            },
        );
    }

    /// Un proceso que solo gasta CPU, con poca prioridad. Acaba solo si muere quien lo lanzó, aunque sea de golpe, o a los
    /// dos minutos.
    fn relleno() -> Hijo {
        let gastar = "alarm 120; my $p = getppid; 1 while getppid == $p";
        Hijo::nuevo(
            "/usr/bin/nice",
            &["-n", "10", "/usr/bin/perl", "-e", gastar],
        )
    }

    /// Un minuto con 24 procesos de relleno. Cada petición va por un gestor nuevo, que no recuerda al servidor.
    #[test]
    #[ignore = "un minuto con el Mac cargado: se pide a mano"]
    fn con_el_mac_cargado_nunca_es_otro_programa() {
        con_falsos("con_el_mac_cargado_nunca_es_otro_programa", |falsos| {
            let alfa = Motor::nuevo(Contesta::modelo("alfa", Duration::ZERO));
            falsos.en_marcha("alfa");
            let relleno: Vec<Hijo> = (0..24).map(|_| relleno()).collect();
            let fin = Instant::now() + Duration::from_secs(60);
            let (mut peticiones, mut peor) = (0, Duration::ZERO);
            while Instant::now() < fin {
                let catalogo = json!({"alfa": servicio("alfa", alfa.puerto, 60)});
                let banco = Banco::nuevo(&catalogo, Vec::new());
                let (codigo, cuerpo, tardo) = preguntar(banco.escuchar("mcode").puerto, "alfa");
                assert_eq!(codigo, 200, "{cuerpo}\n{}", banco.registro());
                sin_culpar_a_otro(&banco, &cuerpo);
                peticiones += 1;
                peor = peor.max(tardo);
                // Cada gestor deja su puerto y su hilo hasta que acabe la prueba.
                std::thread::sleep(Duration::from_millis(100));
            }
            drop(relleno);
            assert_eq!(falsos.pedido(), "", "ya estaba encendido");
            let dicho = format!("{peticiones} peticiones; la que más tardó, {peor:?}\n");
            if let Some(archivo) = std::env::var_os("BRIDA_PRUEBA_CARGA_INFORME") {
                std::fs::write(archivo, dicho).expect("informe");
            }
        });
    }
}
