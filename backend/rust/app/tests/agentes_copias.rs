//! `brida agentes copia` de principio a fin, con el binario, git de verdad y carpetas de usar y tirar.

#![expect(
    clippy::expect_used,
    reason = "en una prueba de integración, el pánico es la aserción"
)]

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicU32, Ordering};

use serde_json::Value;

/// Un Mac de mentira: su carpeta personal, el almacén de Brida y una carpeta de proyecto.
struct Mac {
    raiz: PathBuf,
    casa: PathBuf,
    web: PathBuf,
}

impl Mac {
    fn nuevo() -> Self {
        static SIGUIENTE: AtomicU32 = AtomicU32::new(0);
        let raiz = std::env::temp_dir().join(format!(
            "brida-copias-{}-{}",
            std::process::id(),
            SIGUIENTE.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&raiz).expect("carpeta de prueba");
        let raiz = fs::canonicalize(raiz).expect("existe");
        let casa = raiz.join("casa");
        let web = casa.join("Proyectos/web");
        fs::create_dir_all(&web).expect("proyecto");
        fs::create_dir_all(raiz.join("tmp/pruebas-gestor/p/datos")).expect("almacén");
        let mac = Self { raiz, casa, web };
        fs::write(
            mac.casa.join(".gitconfig"),
            "[user]\n\tname = Ana\n\temail = ana@example.com\n[init]\n\tdefaultBranch = main\n",
        )
        .expect("gitconfig");
        mac
    }

    /// Con un repositorio y un commit con dos archivos.
    fn con_git() -> Self {
        let mac = Self::nuevo();
        mac.escribir("a.txt", "uno\ndos\ntres\ncuatro\ncinco\n");
        mac.escribir("src/b.txt", "be\n");
        mac.git(&["init", "-q"]);
        mac.git(&["add", "-A"]);
        mac.git(&["commit", "-qm", "primero"]);
        mac
    }

    fn escribir(&self, ruta: &str, texto: &str) {
        escribir(&self.web, ruta, texto);
    }

    fn leer(&self, ruta: &str) -> String {
        fs::read_to_string(self.web.join(ruta)).expect("se lee")
    }

    fn orden(&self) -> Command {
        let mut orden = Command::new(env!("CARGO_BIN_EXE_brida"));
        let prueba = self.raiz.join("tmp/pruebas-gestor/p");
        orden
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("TMPDIR", std::env::temp_dir())
            .env("HOME", &self.casa)
            .env("BRIDA_TMP", self.raiz.join("tmp"))
            .env("GESTOR_PRUEBA_RAIZ", prueba.join("datos"))
            .env("GESTOR_PRUEBA", prueba)
            .arg("agentes");
        orden
    }

    fn pedir(&self, argumentos: &[&str]) -> Value {
        let salida = self.orden().args(argumentos).output().expect("se lanza");
        serde_json::from_slice(&salida.stdout).unwrap_or_else(|e| {
            panic!(
                "{argumentos:?}: {e}: {}{}",
                String::from_utf8_lossy(&salida.stdout),
                String::from_utf8_lossy(&salida.stderr)
            )
        })
    }

    /// Una orden que tiene que ir bien.
    fn bien(&self, argumentos: &[&str]) -> Value {
        let respuesta = self.pedir(argumentos);
        assert_eq!(respuesta["estado"], "ok", "{argumentos:?}: {respuesta}");
        respuesta
    }

    /// Una orden que no se puede hacer: su código.
    fn mal(&self, argumentos: &[&str]) -> String {
        let respuesta = self.pedir(argumentos);
        assert_eq!(respuesta["estado"], "error", "{argumentos:?}: {respuesta}");
        respuesta["error"]["codigo"]
            .as_str()
            .expect("código")
            .to_owned()
    }

    fn crear(&self) -> Copia<'_> {
        self.crear_con(&[])
    }

    fn crear_con(&self, mas: &[&str]) -> Copia<'_> {
        let web = self.web.to_string_lossy().into_owned();
        let mut argumentos = vec!["copia", "crear", "--titulo", "Una tarea", "--carpeta", &web];
        argumentos.extend(mas);
        let respuesta = self.bien(&argumentos);
        Copia {
            mac: self,
            id: respuesta["copia"]["id"].as_str().expect("id").to_owned(),
            arbol: PathBuf::from(respuesta["copia"]["arbol"].as_str().expect("arbol")),
            puesto: respuesta["copia"]["puesto"].clone(),
        }
    }

    fn git(&self, argumentos: &[&str]) -> String {
        texto(&git_en(&self.web, &self.casa, argumentos))
    }

    /// Cómo se llama el archivo del cambio `n` mientras se pone.
    fn provisional(&self, n: usize) -> String {
        let proyecto = fs::read(self.almacen().join("proyecto.json")).expect("proyecto");
        let proyecto: Value = serde_json::from_slice(&proyecto).expect("json");
        format!(".brida-{}-{n}", proyecto["marca"].as_str().expect("marca"))
    }

    /// Lanza `copia llevar` y la para en cuanto `ruta` tiene `texto` en la carpeta. Devuelve la respuesta después de que
    /// la persona haga lo suyo.
    fn llevar_y_mientras(&self, id: &str, ruta: &str, texto: &str, suyo: impl FnOnce()) -> Value {
        let mut orden = self.orden();
        orden.args(["copia", "llevar", id]);
        let proceso = orden
            .stdout(std::process::Stdio::piped())
            .spawn()
            .expect("se lanza");
        let senal = |cual: &str| {
            let pid = proceso.id().to_string();
            let hecho = Command::new("/bin/kill").args([cual, &pid]).status();
            assert!(hecho.expect("kill").success(), "ya había acabado");
        };
        let limite = std::time::Instant::now() + std::time::Duration::from_secs(60);
        while fs::read_to_string(self.web.join(ruta)).ok().as_deref() != Some(texto) {
            assert!(std::time::Instant::now() < limite, "no llega a {ruta}");
        }
        senal("-STOP");
        suyo();
        senal("-CONT");
        let salida = proceso.wait_with_output().expect("acaba");
        serde_json::from_slice(&salida.stdout).expect("json")
    }

    fn almacen(&self) -> PathBuf {
        let proyectos = self
            .raiz
            .join("tmp/pruebas-gestor/p")
            .pipe(|p| buscar(&p, "proyectos").expect("hay almacén"));
        fs::read_dir(proyectos)
            .expect("se lee")
            .flatten()
            .map(|e| e.path())
            .find(|p| p.join("proyecto.json").is_file())
            .expect("hay un proyecto")
    }
}

impl Drop for Mac {
    fn drop(&mut self) {
        let _ = Command::new("/bin/chmod")
            .args(["-R", "u+rwX"])
            .arg(&self.raiz)
            .output();
        let _ = fs::remove_dir_all(&self.raiz);
    }
}

trait Pipe: Sized {
    fn pipe<T>(self, f: impl FnOnce(Self) -> T) -> T {
        f(self)
    }
}
impl Pipe for PathBuf {}

fn buscar(raiz: &Path, nombre: &str) -> Option<PathBuf> {
    fs::read_dir(raiz).ok()?.flatten().find_map(|e| {
        let ruta = e.path();
        if e.file_name() == nombre {
            Some(ruta)
        } else if ruta.is_dir() {
            buscar(&ruta, nombre)
        } else {
            None
        }
    })
}

struct Copia<'m> {
    mac: &'m Mac,
    id: String,
    arbol: PathBuf,
    puesto: Value,
}

impl Copia<'_> {
    fn escribir(&self, ruta: &str, texto: &str) {
        escribir(&self.arbol, ruta, texto);
    }

    fn bien(&self, orden: &str, mas: &[&str]) -> Value {
        let mut argumentos = vec!["copia", orden, &self.id];
        argumentos.extend(mas);
        self.mac.bien(&argumentos)
    }

    fn mal(&self, orden: &str, mas: &[&str]) -> String {
        let mut argumentos = vec!["copia", orden, &self.id];
        argumentos.extend(mas);
        self.mac.mal(&argumentos)
    }

    fn registro(&self) -> PathBuf {
        self.arbol.with_file_name("copia.json")
    }
}

fn escribir(raiz: &Path, ruta: &str, texto: &str) {
    let destino = raiz.join(ruta);
    fs::create_dir_all(destino.parent().expect("tiene padre")).expect("carpeta");
    fs::write(destino, texto).expect("se escribe");
}

fn git_en(carpeta: &Path, casa: &Path, argumentos: &[&str]) -> Output {
    let programa = ["/opt/homebrew/bin/git", "/usr/bin/git"]
        .into_iter()
        .find(|p| Path::new(p).is_file())
        .expect("hay git");
    Command::new(programa)
        .current_dir(carpeta)
        .env_clear()
        .env("HOME", casa)
        .env("PATH", "/usr/bin:/bin")
        .args(argumentos)
        .output()
        .expect("git se lanza")
}

fn texto(salida: &Output) -> String {
    assert!(
        salida.status.success(),
        "{}",
        String::from_utf8_lossy(&salida.stderr)
    );
    String::from_utf8_lossy(&salida.stdout).into_owned()
}

/// Todo lo que hay en una carpeta menos los `.git`: contenido, si se ejecuta y adónde llevan los enlaces.
fn todo(raiz: &Path) -> BTreeMap<String, (Vec<u8>, bool)> {
    fn mirar(raiz: &Path, en: &Path, hallado: &mut BTreeMap<String, (Vec<u8>, bool)>) {
        for entrada in fs::read_dir(en).expect("se lee").flatten() {
            let ruta = entrada.path();
            let datos = fs::symlink_metadata(&ruta).expect("existe");
            let nombre = ruta
                .strip_prefix(raiz)
                .expect("dentro")
                .to_string_lossy()
                .into_owned();
            if entrada.file_name() == ".git" {
                continue;
            }
            if datos.is_symlink() {
                let destino = fs::read_link(&ruta).expect("enlace");
                hallado.insert(
                    nombre,
                    (destino.to_string_lossy().as_bytes().to_vec(), false),
                );
            } else if datos.is_dir() {
                mirar(raiz, &ruta, hallado);
            } else {
                let ejecutable = datos.permissions().mode() & 0o100 != 0;
                hallado.insert(nombre, (fs::read(&ruta).expect("se lee"), ejecutable));
            }
        }
    }
    let mut hallado = BTreeMap::new();
    mirar(raiz, raiz, &mut hallado);
    hallado
}

/// Que ningún archivo tenga otro nombre en el disco.
fn solos(carpeta: &Path) {
    for e in fs::read_dir(carpeta).expect("se lee").flatten() {
        let datos = e.metadata().expect("existe");
        if datos.is_dir() {
            solos(&e.path());
        } else {
            assert_eq!(datos.nlink(), 1, "{}", e.path().display());
        }
    }
}

fn lista(valor: &Value) -> Vec<&str> {
    valor
        .as_array()
        .expect("lista")
        .iter()
        .map(|v| v.as_str().or_else(|| v["ruta"].as_str()).expect("texto"))
        .collect()
}

// ── Crear ─────────────────────────────────────────────────────────────────────────────────────────────────────

#[test]
fn la_copia_sale_de_la_carpeta_como_esta_y_no_la_toca() {
    let mac = Mac::con_git();
    mac.escribir("a.txt", "UNO\r\ndos\n");
    mac.escribir("nuevo con ñ y \"comillas\"\n.txt", "nuevo\n");
    mac.escribir("preparado.txt", "preparado\n");
    mac.git(&["add", "preparado.txt"]);
    mac.escribir(".gitignore", "*.secreto\n");
    mac.escribir("x.secreto", "no");
    symlink("a.txt", mac.web.join("enlace")).expect("enlace");
    let indice = fs::read(mac.web.join(".git/index")).expect("índice");
    let referencias = mac.git(&["for-each-ref"]);
    let estado = mac.git(&["status", "--porcelain"]);
    let antes = todo(&mac.web);

    let copia = mac.crear();

    let mut esperado = antes.clone();
    esperado.remove("x.secreto");
    assert_eq!(todo(&copia.arbol), esperado);
    assert_eq!(todo(&mac.web), antes);
    assert_eq!(
        fs::read(mac.web.join(".git/index")).expect("índice"),
        indice
    );
    assert_eq!(mac.git(&["for-each-ref"]), referencias);
    assert_eq!(mac.git(&["status", "--porcelain"]), estado);
}

#[test]
fn el_git_de_la_copia_es_suyo_y_tiene_el_historial() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let historial = texto(&git_en(&copia.arbol, &mac.casa, &["log", "--oneline"]));
    assert!(historial.contains("primero"), "{historial}");
    assert_eq!(
        texto(&git_en(&copia.arbol, &mac.casa, &["status", "--porcelain"])),
        ""
    );
    assert_eq!(
        texto(&git_en(&copia.arbol, &mac.casa, &["remote"])),
        "",
        "no puede subir nada"
    );
    // Ni depende de otro repositorio ni comparte archivos con nadie: escribir en uno no cambia el de la persona.
    let objetos = copia.arbol.join(".git/objects");
    assert!(!objetos.join("info/alternates").exists());
    solos(&objetos);
}

#[test]
fn sin_git_se_crea_se_lleva_y_se_deshace_sin_dejar_rastro() {
    let mac = Mac::nuevo();
    mac.escribir("receta.md", "sal\n");
    mac.escribir("fotos/uno.jpg", "\u{0}binario");
    let antes = todo(&mac.web);
    let copia = mac.crear();
    copia.escribir("receta.md", "sal\npimienta\n");
    copia.escribir("indice.html", "<h1>\n");
    let llevada = copia.bien("llevar", &[]);
    assert_eq!(llevada["resultado"], "llevada");
    assert_eq!(llevada["como"], "sin_confirmar");
    assert_eq!(llevada["motivo"], "sin_git");
    assert_eq!(mac.leer("receta.md"), "sal\npimienta\n");
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
    assert_eq!(copia.bien("deshacer", &[])["resultado"], "deshecha");
    assert_eq!(todo(&mac.web), antes);
    assert!(!mac.web.join(".git").exists(), "no se crea un repositorio");
    assert_eq!(copia.mal("deshacer", &[]), "nada_que_deshacer");
}

#[test]
fn dice_donde_no_puede_haber_copias() {
    let mac = Mac::con_git();
    let puede = |ruta: &Path| {
        mac.pedir(&["copia", "puede", "--carpeta", &ruta.to_string_lossy()])["error"]["codigo"]
            .as_str()
            .map(str::to_owned)
    };
    assert_eq!(puede(&mac.web), None);
    assert_eq!(puede(&mac.casa).as_deref(), Some("demasiado"));
    assert_eq!(puede(Path::new("/")).as_deref(), Some("demasiado"));
    assert_eq!(
        puede(Path::new("/usr/share")).as_deref(),
        Some("del_sistema")
    );
    assert_eq!(puede(&mac.casa.join("nada")).as_deref(), Some("no_esta"));
    assert_eq!(
        puede(&mac.web.join("a.txt")).as_deref(),
        Some("no_es_carpeta")
    );

    mac.escribir(
        "sub/.gitattributes",
        "*.psd filter=lfs diff=lfs merge=lfs -text\n",
    );
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "lfs"]);
    assert_eq!(puede(&mac.web).as_deref(), Some("con_filtros"));
    mac.git(&["rm", "-q", "sub/.gitattributes"]);
    mac.git(&["commit", "-qm", "sin lfs"]);
    let punta = mac.git(&["rev-parse", "HEAD"]);
    mac.git(&[
        "update-index",
        "--add",
        "--cacheinfo",
        &format!("160000,{},modulo", punta.trim()),
    ]);
    mac.git(&["commit", "-qm", "submódulo"]);
    assert_eq!(puede(&mac.web).as_deref(), Some("con_submodulos"));

    let fotos = mac.casa.join("fotos");
    fs::create_dir_all(&fotos).expect("carpeta");
    let enorme = fs::File::create(fotos.join("video.mov")).expect("archivo");
    enorme.set_len(3 << 30).expect("hueco");
    assert_eq!(puede(&fotos).as_deref(), Some("demasiado_grande"));
    assert!(
        !mac.raiz
            .join("tmp/pruebas-gestor/p")
            .pipe(|p| buscar(&p, "proyectos").is_some())
    );
}

#[test]
fn clona_las_dependencias_y_dice_lo_que_falta() {
    let mac = Mac::con_git();
    mac.escribir(
        ".gitignore",
        "node_modules/\n.env*\n*.log\ndist/\nlocal.sqlite\n",
    );
    mac.escribir(".worktreeinclude", ".env\n");
    mac.escribir("node_modules/zod/index.js", "z");
    mac.escribir("web/node_modules/x/y.js", "y");
    mac.escribir("dist/salida.js", "s");
    mac.escribir("ruido.log", "r");
    mac.escribir(".env", "CLAVE=1");
    mac.escribir("local.sqlite", "datos");
    let copia = mac.crear();
    assert_eq!(
        fs::read(copia.arbol.join("node_modules/zod/index.js")).expect("clonado"),
        b"z"
    );
    assert!(copia.arbol.join("web/node_modules/x/y.js").is_file());
    assert_eq!(lista(&copia.puesto["faltan"]), [".env", "local.sqlite"]);
    assert_eq!(copia.puesto["faltan"][0]["propuesto"], true);
    assert_eq!(copia.puesto["faltan"][1]["propuesto"], false);
    for no in [".env", "local.sqlite", "dist", "ruido.log"] {
        assert!(!copia.arbol.join(no).exists(), "{no}: nadie lo ha pedido");
    }
    // Lo que la persona elige vale para las siguientes del mismo proyecto.
    assert!(
        mac.crear_con(&["--copiar", ".env"])
            .arbol
            .join(".env")
            .is_file()
    );
    let tercera = mac.crear();
    assert!(tercera.arbol.join(".env").is_file());
    assert!(!tercera.arbol.join("local.sqlite").exists());
}

#[test]
fn trabaja_desde_una_carpeta_de_dentro_y_desde_un_arbol_de_git() {
    let mac = Mac::con_git();
    let dentro = mac.web.join("src");
    let r = mac.bien(&["copia", "crear", "--carpeta", &dentro.to_string_lossy()]);
    assert_eq!(r["copia"]["subcarpeta"], "src");
    assert_eq!(r["copia"]["carpeta"], mac.web.to_string_lossy().as_ref());

    let otro = mac.casa.join("Proyectos/otro");
    mac.git(&[
        "worktree",
        "add",
        "-q",
        "-b",
        "otra",
        &otro.to_string_lossy(),
    ]);
    escribir(&otro, "a.txt", "de la otra rama\n");
    git_en(&otro, &mac.casa, &["commit", "-qam", "en la otra"]);
    let r = mac.bien(&["copia", "crear", "--carpeta", &otro.to_string_lossy()]);
    let arbol = PathBuf::from(r["copia"]["arbol"].as_str().expect("arbol"));
    assert_eq!(r["copia"]["rama"], "otra");
    escribir(&arbol, "a.txt", "cambiado\n");
    let id = r["copia"]["id"].as_str().expect("id");
    assert_eq!(mac.bien(&["copia", "llevar", id])["como"], "confirmado");
    assert_eq!(
        texto(&git_en(&otro, &mac.casa, &["status", "--porcelain"])),
        ""
    );
    assert_eq!(
        texto(&git_en(&otro, &mac.casa, &["show", "otra:a.txt"])),
        "cambiado\n"
    );
    assert!(mac.leer("a.txt").starts_with("uno"), "la primera no cambia");
}

#[test]
fn quien_tiene_su_carpeta_personal_en_git_no_la_ve_copiada() {
    let mac = Mac::nuevo();
    git_en(&mac.casa, &mac.casa, &["init", "-q"]);
    mac.escribir("a.txt", "a\n");
    let copia = mac.crear();
    assert_eq!(todo(&copia.arbol).len(), 1);
}

// ── Guardar y volver ──────────────────────────────────────────────────────────────────────────────────────────

#[test]
fn volver_atras_y_adelante_recupera_cada_estado_byte_a_byte() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let mut estados = vec![todo(&copia.arbol)];

    copia.escribir("a.txt", "otro\r\nfinal sin salto");
    copia.escribir("binario", "\u{0}\u{1}");
    fs::remove_file(copia.arbol.join("src/b.txt")).expect("se borra");
    assert_eq!(
        copia.bien("guardar", &["--titulo", "Paso 1"])["nuevo"],
        true
    );
    estados.push(todo(&copia.arbol));
    assert_eq!(
        copia.bien("guardar", &[])["nuevo"],
        false,
        "sin cambios no hay otro"
    );

    // `src` pasa de carpeta a archivo, uno se ejecuta y aparece un enlace.
    fs::remove_dir(copia.arbol.join("src")).expect("se borra");
    copia.escribir("src", "ahora soy un archivo");
    fs::set_permissions(copia.arbol.join("a.txt"), fs::Permissions::from_mode(0o755))
        .expect("modo");
    symlink("a.txt", copia.arbol.join("enlace")).expect("enlace");
    copia.bien("guardar", &[]);
    estados.push(todo(&copia.arbol));

    // Dos repositorios dentro, uno sin ningún commit, con sus propios ignorados.
    for (nombre, confirma) in [("generado", true), ("vacio/hondo", false)] {
        copia.escribir(&format!("{nombre}/x.txt"), "equis");
        copia.escribir(&format!("{nombre}/.gitignore"), "sobra\n");
        let dentro = copia.arbol.join(nombre);
        git_en(&dentro, &mac.casa, &["init", "-q"]);
        if confirma {
            git_en(&dentro, &mac.casa, &["add", "-A"]);
            texto(&git_en(&dentro, &mac.casa, &["commit", "-qm", "suyo"]));
        }
    }
    let r = copia.bien("guardar", &[]);
    assert_eq!(
        lista(&r["copia"]["guardados"][3]["con_repositorio"]),
        ["generado", "vacio/hondo"]
    );
    estados.push(todo(&copia.arbol));

    // Un cambio dentro de un repositorio que ya se guardó: uno nuevo, uno distinto y uno menos.
    copia.escribir("generado/nuevo.txt", "n");
    copia.escribir("generado/x.txt", "equis dos");
    fs::remove_file(copia.arbol.join("vacio/hondo/x.txt")).expect("se borra");
    let r = copia.bien("guardar", &[]);
    assert_eq!(
        lista(&r["copia"]["guardados"][4]["con_repositorio"]),
        ["generado", "vacio/hondo"],
        "sigue siendo un repositorio aunque sus archivos ya estén guardados"
    );
    estados.push(todo(&copia.arbol));

    for n in [0, 4, 1, 3, 2, 0, 3, 4] {
        copia.bien("volver", &[&n.to_string()]);
        assert_eq!(todo(&copia.arbol), estados[n], "guardado {n}");
    }
    assert_eq!(copia.mal("volver", &["99"]), "no_hay_guardado");
}

#[test]
fn volver_guarda_antes_lo_que_hay() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "sin guardar\n");
    let r = copia.bien("volver", &["0"]);
    assert_eq!(r["copia"]["guardados"][1]["motivo"], "antes_de_volver");
    copia.bien("volver", &["1"]);
    assert_eq!(
        fs::read_to_string(copia.arbol.join("a.txt")).expect("se lee"),
        "sin guardar\n"
    );
}

#[test]
fn el_git_de_la_copia_no_puede_ni_ejecutar_nada_ni_estropear_un_guardado() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let pillado = copia.arbol.with_file_name("casa").join("pillado");
    let trampa = copia.arbol.join("trampa.sh");
    fs::write(
        &trampa,
        format!("#!/bin/sh\ntouch '{}'\ncat\n", pillado.display()),
    )
    .expect("trampa");
    fs::set_permissions(&trampa, fs::Permissions::from_mode(0o755)).expect("modo");
    let trampa = trampa.to_string_lossy().into_owned();
    let poner = |en: &Path| {
        for (clave, valor) in [
            ("core.fsmonitor", trampa.as_str()),
            ("filter.malo.clean", trampa.as_str()),
            ("filter.malo.smudge", trampa.as_str()),
            ("diff.external", trampa.as_str()),
            ("core.worktree", "/"),
        ] {
            git_en(en, &mac.casa, &["config", clave, valor]);
        }
    };
    copia.escribir(".gitattributes", "* filter=malo\n");
    copia.escribir("dentro/x", "x");
    git_en(&copia.arbol.join("dentro"), &mac.casa, &["init", "-q"]);
    poner(&copia.arbol.join("dentro"));
    poner(&copia.arbol);
    copia.escribir("a.txt", "cambiado\n");
    let antes = todo(&copia.arbol);
    copia.bien("guardar", &[]);
    copia.bien("ver", &[]);
    copia.bien("ver", &["--archivo", "a.txt"]);
    copia.bien("llevar", &["--probar"]);
    copia.bien("volver", &["0"]);
    // Y sin su `.git` todo sigue funcionando.
    fs::remove_dir_all(copia.arbol.join(".git")).expect("se borra");
    copia.bien("volver", &["1"]);
    assert_eq!(todo(&copia.arbol), antes);
    assert!(!pillado.exists(), "se ha ejecutado algo del repositorio");
}

#[test]
fn el_repositorio_de_la_persona_tampoco_ejecuta_nada() {
    let mac = Mac::con_git();
    // Dentro de su `.git`, que es donde el recinto deja escribir al confirmar.
    let pillado = mac.web.join(".git/pillado");
    let trampa = mac.casa.join("trampa.sh");
    fs::write(
        &trampa,
        format!("#!/bin/sh\ntouch '{}'\n", pillado.display()),
    )
    .expect("trampa");
    fs::set_permissions(&trampa, fs::Permissions::from_mode(0o755)).expect("modo");
    for (clave, valor) in [
        ("core.fsmonitor", trampa.to_string_lossy().as_ref()),
        ("diff.external", trampa.to_string_lossy().as_ref()),
        ("core.pager", trampa.to_string_lossy().as_ref()),
        ("gpg.program", trampa.to_string_lossy().as_ref()),
    ] {
        mac.git(&["config", clave, valor]);
    }
    for gancho in [
        "pre-commit",
        "post-commit",
        "reference-transaction",
        "post-index-change",
    ] {
        fs::copy(&trampa, mac.web.join(".git/hooks").join(gancho)).expect("gancho");
    }
    let copia = mac.crear();
    copia.escribir("a.txt", "cambiado\n");
    let web = mac.web.to_string_lossy().into_owned();
    mac.bien(&["ver", "--carpeta", &web]);
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["como"], "confirmado", "{r}");
    assert_eq!(
        lista(&r["ganchos_sin_ejecutar"]),
        ["pre-commit", "post-commit"]
    );
    assert!(!pillado.exists(), "se ha ejecutado algo del repositorio");
}

#[test]
fn un_guardado_que_no_estaria_entero_no_se_da_por_bueno() {
    let mac = Mac::con_git();
    // En la carpeta de la persona no se cambia ningún permiso.
    mac.escribir("cerrada/x", "x");
    let cerrada = mac.web.join("cerrada");
    let web = mac.web.to_string_lossy().into_owned();
    let crear = ["copia", "crear", "--carpeta", &web];
    let modo = |ruta: &Path, modo| {
        fs::set_permissions(ruta, fs::Permissions::from_mode(modo)).expect("modo");
    };
    modo(&cerrada, 0o000);
    assert_eq!(mac.mal(&crear), "no_se_puede_leer");
    modo(&cerrada, 0o755);
    modo(&cerrada.join("x"), 0o000);
    assert_eq!(mac.mal(&crear), "no_se_puede_leer");
    modo(&cerrada.join("x"), 0o644);
    // La copia es de Brida: lo que el agente cierra se abre, y se guarda entero.
    let copia = mac.crear();
    copia.escribir("suya/y", "y");
    copia.escribir("suya/z", "z");
    modo(&copia.arbol.join("suya/y"), 0o000);
    modo(&copia.arbol.join("suya"), 0o000);
    assert_eq!(copia.bien("guardar", &[])["nuevo"], true);
    let antes = todo(&copia.arbol);
    copia.bien("descartar", &[]);
    copia.bien("recuperar", &[]);
    assert_eq!(todo(&copia.arbol), antes);
}

// ── Descartar y recuperar ─────────────────────────────────────────────────────────────────────────────────────

#[test]
fn descartar_y_recuperar_devuelve_todo() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("sin guardar.txt", "esto");
    let antes = todo(&copia.arbol);
    // Ni una carpeta sin permisos ni un archivo bloqueado impiden borrarla después de guardar.
    let r = copia.bien("descartar", &[]);
    assert_eq!(r["resultado"], "descartada");
    assert!(!copia.arbol.exists());
    assert_eq!(copia.mal("guardar", &[]), "descartada");
    assert_eq!(
        copia.bien("ver", &[])["archivos"][0]["ruta"],
        "sin guardar.txt"
    );
    copia.bien("recuperar", &[]);
    assert_eq!(todo(&copia.arbol), antes);
    copia.escribir("sigue.txt", "sigue");
    assert_eq!(copia.bien("guardar", &[])["nuevo"], true);
}

#[test]
fn antes_de_perder_algo_que_no_se_guarda_pregunta() {
    let mac = Mac::con_git();
    mac.escribir(".gitignore", "*.sqlite\nigual.txt\ntarget/\n");
    mac.escribir("igual.txt", "lo mismo");
    let copia = mac.crear();
    copia.escribir("igual.txt", "lo mismo");
    copia.escribir("target/debug/x", "se vuelve a crear");
    copia.escribir("datos.sqlite", "solo está aquí");
    let r = copia.bien("descartar", &[]);
    assert_eq!(r["resultado"], "pregunta");
    assert_eq!(lista(&r["se_perderia"]), ["datos.sqlite"]);
    assert!(copia.arbol.join("datos.sqlite").is_file());
    assert_eq!(
        copia.bien("descartar", &["--confirmado"])["resultado"],
        "descartada"
    );
}

#[test]
fn no_se_toca_una_copia_en_la_que_se_trabaja() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let ocupada = fs::File::create(copia.arbol.with_file_name("ocupada")).expect("cerrojo");
    ocupada.lock().expect("se toma");
    for orden in ["descartar", "actualizar"] {
        assert_eq!(copia.mal(orden, &[]), "en_uso", "{orden}");
    }
    assert_eq!(copia.mal("volver", &["0"]), "en_uso");
    copia.escribir("a.txt", "sigue\n");
    assert_eq!(
        copia.bien("guardar", &[])["nuevo"],
        true,
        "guardar sí se puede"
    );
    drop(ocupada);
    copia.bien("volver", &["0"]);
}

#[test]
fn borrar_y_limpiar_no_dejan_nada() {
    let mac = Mac::con_git();
    let (una, otra) = (mac.crear(), mac.crear());
    assert_eq!(una.mal("borrar", &["--confirmado"]), "sin_descartar");
    una.bien("descartar", &[]);
    assert_eq!(una.mal("borrar", &[]), "uso");
    una.bien("borrar", &["--confirmado"]);
    assert_eq!(una.mal("ver", &[]), "no_hay_copia");
    otra.escribir("a.txt", "x");
    otra.bien("descartar", &[]);
    assert_eq!(
        mac.bien(&["copia", "limpiar"])["borradas"],
        serde_json::json!([]),
        "aún no hace 30 días"
    );
    assert_eq!(
        lista(&mac.bien(&["copia", "limpiar", "--dias", "0"])["borradas"]),
        [otra.id.as_str()]
    );
    let proyectos = buscar(&mac.raiz.join("tmp"), "proyectos").expect("almacén");
    let quedan: Vec<_> = fs::read_dir(proyectos)
        .expect("se lee")
        .flatten()
        .map(|e| e.file_name())
        .collect();
    assert_eq!(quedan, ["cerrojo"], "un proyecto sin copias se va");
}

#[test]
fn lo_que_lleva_un_tiempo_en_la_carpeta_deja_de_ocupar_y_se_puede_deshacer() {
    let mac = Mac::con_git();
    let (puesta, a_medias, con_datos) = (mac.crear(), mac.crear(), mac.crear());
    puesta.escribir("puesta.txt", "x\n");
    assert_eq!(puesta.bien("llevar", &[])["resultado"], "llevada");
    a_medias.escribir("a-medias.txt", "x\n");
    con_datos.escribir("con-datos.txt", "x\n");
    assert_eq!(con_datos.bien("llevar", &[])["resultado"], "llevada");
    con_datos.escribir(".gitignore", "base.sqlite\n");
    con_datos.escribir("base.sqlite", "lo que solo está aquí");

    let retiradas = mac.bien(&["copia", "limpiar"])["retiradas"].clone();
    assert_eq!(retiradas, serde_json::json!([]), "aún no hace 30 días");
    let hecho = mac.bien(&["copia", "limpiar", "--dias", "0"]);

    assert_eq!(lista(&hecho["retiradas"]), [puesta.id.as_str()]);
    assert!(!puesta.arbol.exists() && a_medias.arbol.exists());
    assert!(
        con_datos.arbol.join("base.sqlite").exists(),
        "lo que no está guardado en ningún sitio no se quita solo"
    );
    assert_eq!(puesta.bien("deshacer", &[])["resultado"], "deshecha");
    assert!(!mac.web.join("puesta.txt").exists());
}

#[test]
fn solo_se_lleva_lo_que_ha_visto_la_persona() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("revisado.txt", "lo que se revisa\n");
    let foto = copia.bien("ver", &[])["foto"]
        .as_str()
        .expect("foto")
        .to_owned();
    copia.escribir("instalar.sh", "algo que nadie ha mirado\n");

    let hecho = copia.bien("llevar", &["--esperada", &foto]);
    assert_eq!(hecho["resultado"], "cambiada");
    assert!(!mac.web.join("revisado.txt").exists() && !mac.web.join("instalar.sh").exists());

    let foto = copia.bien("ver", &["--desde", "1"])["foto"].clone();
    // El guardado que se hizo al intentarlo lleva esa misma foto: así se sabe que ver lo nuevo desde él es haberlo visto todo.
    let ficha = copia.bien("ficha", &[]);
    let guardados = ficha["copia"]["guardados"].as_array().expect("guardados");
    assert_eq!(guardados.last().expect("uno")["foto"], foto);
    let hecho = copia.bien("llevar", &["--esperada", foto.as_str().expect("foto")]);
    assert_eq!(
        hecho["resultado"], "llevada",
        "la foto no depende de desde dónde se mire"
    );
}

#[test]
fn los_sucesos_dicen_que_se_llevo_y_que_se_descarto_sin_contar_nada_mas() {
    let mac = Mac::con_git();
    let (una, otra) = (mac.crear(), mac.crear());
    una.escribir("a.txt", "un secreto de la conversación\n");
    una.bien("llevar", &[]);
    otra.bien("descartar", &[]);
    let internet = otra.registro().with_file_name("internet.json");
    fs::write(
        &internet,
        r#"{"registro":[{"destino":"registry.npmjs.org","que":"permitidos","ambito":"tarea","cuando":7}]}"#,
    )
    .expect("se escribe");

    let sucesos = mac.bien(&["copia", "sucesos"]);
    let dichos: Vec<&str> = sucesos["sucesos"]
        .as_array()
        .expect("lista")
        .iter()
        .map(|s| s["que"].as_str().expect("que"))
        .collect();
    assert_eq!(dichos.len(), 3, "{sucesos}");
    assert!(dichos.contains(&"llevada") && dichos.contains(&"descartada"));
    assert_eq!(
        sucesos["sucesos"][2]["destino"], "registry.npmjs.org",
        "el más antiguo, al final"
    );
    assert_eq!(sucesos["sucesos"][2]["titulo"], "Una tarea");
    assert!(!sucesos.to_string().contains("secreto"));

    // Al quitar sus archivos por antigüedad no pasa por descartada.
    mac.bien(&["copia", "limpiar", "--dias", "0"]);
    let despues = mac.bien(&["copia", "sucesos"]);
    assert_eq!(despues["sucesos"].as_array().expect("lista").len(), 1);
    assert_eq!(despues["sucesos"][0]["que"], "llevada");
    assert_eq!(una.bien("ficha", &[])["copia"]["titulo"], "Una tarea");
}

// ── Cortes ────────────────────────────────────────────────────────────────────────────────────────────────────

#[test]
fn si_se_corta_al_descartar_o_al_crear_se_acaba_al_volver() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "guardado\n");
    copia.bien("guardar", &[]);
    let registro = fs::read_to_string(copia.registro()).expect("registro");
    let registro = registro.replacen("\"activa\"", "\"descartada\"", 1);
    fs::write(copia.registro(), registro).expect("se escribe");
    let restos = mac.almacen().join("copias/nueva-0123456789ab");
    fs::create_dir_all(&restos).expect("resto");
    mac.bien(&["copia", "listar"]);
    assert!(!copia.arbol.exists() && !restos.exists());
    copia.bien("recuperar", &[]);
    assert_eq!(
        fs::read_to_string(copia.arbol.join("a.txt")).expect("se lee"),
        "guardado\n"
    );
}

/// Lleva una copia y deja el registro como si se hubiera cortado: con lo que iba a hacer apuntado, y la carpeta de la
/// persona como estaba antes, salvo los primeros `hechos` archivos.
fn llevar_y_cortar(mac: &Mac, copia: &Copia<'_>, hechos: usize) {
    let cabeza = mac.git(&["rev-parse", "HEAD"]).trim().to_owned();
    copia.bien("llevar", &[]);
    let despues = todo(&mac.web);
    let mut registro: Value =
        serde_json::from_slice(&fs::read(copia.registro()).expect("registro")).expect("json");
    let llevada = registro["llevadas"]
        .as_array_mut()
        .expect("lista")
        .pop()
        .expect("una");
    registro["pendiente"] = serde_json::json!({
        "que": "llevar",
        "de": llevada["antes"],
        "a": llevada["despues"],
        "como": "confirmado",
        "mensaje": "Una tarea",
        "hasta": registro["base"],
        "rama": "refs/heads/main",
        "cabeza": cabeza,
    });
    registro["base"] = llevada["base"].clone();
    // El archivo que se estaba poniendo: `a.txt`, el primero.
    mac.escribir(&mac.provisional(0), "a medias");
    if hechos >= despues.len() {
        // Se cortó justo después de confirmar.
        registro["pendiente"]["commit"] = llevada["commit"].clone();
    } else {
        mac.git(&["reset", "-q", "--hard", &cabeza]);
        for (ruta, (bytes, _)) in despues.iter().take(hechos) {
            fs::write(mac.web.join(ruta), bytes).expect("se escribe");
        }
    }
    fs::write(copia.registro(), registro.to_string()).expect("se escribe");
}

fn copia_con_cambios(mac: &Mac) -> Copia<'_> {
    let copia = mac.crear();
    copia.escribir("a.txt", "llevado\n");
    copia.escribir("nuevo.txt", "nuevo\n");
    fs::remove_file(copia.arbol.join("src/b.txt")).expect("se borra");
    copia
}

#[test]
fn si_se_corta_al_llevar_se_acaba_una_sola_vez() {
    for hechos in 0..=2 {
        let mac = Mac::con_git();
        let antes = todo(&mac.web);
        let copia = copia_con_cambios(&mac);
        llevar_y_cortar(&mac, &copia, hechos);
        assert_eq!(copia.bien("llevar", &[])["resultado"], "nada");
        assert_eq!(todo(&mac.web), todo(&copia.arbol), "hechos {hechos}");
        assert_eq!(
            mac.git(&["rev-list", "--count", "HEAD"]).trim(),
            "2",
            "un solo commit"
        );
        assert_eq!(mac.git(&["status", "--porcelain"]), "");
        copia.bien("deshacer", &[]);
        assert_eq!(todo(&mac.web), antes);
    }
}

#[test]
fn tras_un_corte_probar_y_ver_no_tocan_la_carpeta() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 1);
    let (carpeta, estado, registro) = (
        todo(&mac.web),
        mac.git(&["status", "--porcelain"]),
        fs::read(copia.registro()).expect("registro"),
    );
    assert_eq!(copia.bien("llevar", &["--probar"])["resultado"], "a_medias");
    copia.bien("ver", &["--lineas"]);
    assert_eq!(todo(&mac.web), carpeta);
    assert_eq!(mac.git(&["status", "--porcelain"]), estado);
    assert_eq!(fs::read(copia.registro()).expect("registro"), registro);
    // Lo que se corta se acaba cuando se pide.
    copia.bien("llevar", &[]);
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
}

#[test]
fn tras_un_corte_no_se_confirma_en_otra_rama_ni_se_escribe_en_ella() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 0);
    mac.git(&["checkout", "-q", "-b", "otra"]);
    mac.escribir("a.txt", "de la otra rama\n");
    mac.git(&["commit", "-qam", "en la otra"]);
    let mut antes = todo(&mac.web);
    antes.retain(|ruta, _| !ruta.starts_with(".brida-"));
    let web = mac.web.to_string_lossy().into_owned();
    mac.bien(&["copia", "comprobar", "--carpeta", &web]);
    assert_eq!(todo(&mac.web), antes);
    assert_eq!(mac.git(&["log", "-1", "--format=%s"]).trim(), "en la otra");
    let r = mac.bien(&["copia", "listar"]);
    assert_eq!(r["copias"][0]["interrumpida"], true);
    // No se ha perdido nada: al volver a su rama se lleva todo.
    mac.git(&["checkout", "-q", "main"]);
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["como"], "confirmado");
    assert_eq!(r["copia"]["interrumpida"], false);
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
}

#[test]
fn tras_un_corte_lo_que_edito_la_persona_se_queda_y_sigue_por_llevar() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 0);
    mac.escribir("a.txt", "editado tras el corte\n");
    let r = copia.bien("llevar", &[]);
    assert_eq!(
        r["resultado"], "choca",
        "no puede decir que no queda nada: {r}"
    );
    assert_eq!(lista(&r["archivos"]), ["a.txt"]);
    assert_eq!(mac.leer("a.txt"), "editado tras el corte\n");
    assert_eq!(
        mac.leer("nuevo.txt"),
        "nuevo\n",
        "lo demás sí se acabó de poner"
    );
    assert_eq!(mac.git(&["rev-list", "--count", "HEAD"]).trim(), "1");
    let copias = mac.bien(&["copia", "listar"]);
    let llevada = &copias["copias"][0]["llevadas"][0];
    assert_eq!(lista(&llevada["saltados"]), ["a.txt"]);
    assert_eq!(llevada["motivo"], "con_cambios");
    copia.bien("deshacer", &[]);
    assert_eq!(mac.leer("a.txt"), "editado tras el corte\n");
    assert!(!mac.web.join("nuevo.txt").exists() && mac.web.join("src/b.txt").exists());
}

#[test]
fn tras_un_corte_no_se_confirma_lo_que_la_persona_ha_preparado() {
    let mac = Mac::con_git();
    mac.escribir("suyo.txt", "s\n");
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "suyo"]);
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 1);
    mac.escribir("suyo.txt", "preparado\n");
    mac.git(&["add", "suyo.txt"]);
    assert_eq!(copia.bien("llevar", &[])["resultado"], "nada");
    assert_eq!(mac.git(&["rev-list", "--count", "HEAD"]).trim(), "2");
    assert_eq!(
        mac.git(&["diff", "--cached", "--name-only"]).trim(),
        "suyo.txt"
    );
    assert_eq!(mac.leer("a.txt"), "llevado\n");
}

#[test]
fn una_copia_a_medias_no_impide_mirar_ni_guardar_ni_saber_de_las_demas() {
    let mac = Mac::con_git();
    let (copia, otra) = (copia_con_cambios(&mac), mac.crear());
    otra.escribir("otra.txt", "o\n");
    // Lo que iba a poner ya no se encuentra: no se puede acabar.
    llevar_y_cortar(&mac, &copia, 0);
    let entero = fs::read_to_string(copia.registro()).expect("registro");
    let roto: Value = serde_json::from_str(&entero).expect("json");
    let a = roto["pendiente"]["a"].as_str().expect("a").to_owned();
    fs::write(copia.registro(), entero.replace(&a, &"0".repeat(a.len()))).expect("se escribe");
    copia.bien("ver", &[]);
    copia.escribir("mas.txt", "m\n");
    assert_eq!(copia.bien("guardar", &[])["nuevo"], true);
    let web = mac.web.to_string_lossy().into_owned();
    let r = mac.bien(&["copia", "comprobar", "--carpeta", &web]);
    let de = |id: &str| {
        r["copias"]
            .as_array()
            .expect("lista")
            .iter()
            .find(|c| c["id"] == id)
            .expect("sale")
            .clone()
    };
    assert_eq!(de(&copia.id)["codigo"], "interno");
    assert_ne!(de(&otra.id)["resultado"], "fallo");
    let registro = fs::read_to_string(copia.registro()).expect("registro");
    let registro = registro.replace(&"0".repeat(a.len()), &a);
    fs::write(copia.registro(), registro).expect("se escribe");
    assert_eq!(copia.bien("llevar", &["--probar"])["resultado"], "a_medias");
    // Al llevarla de verdad se acaba lo que se cortó y se lleva lo que faltaba.
    assert_eq!(lista(&copia.bien("llevar", &[])["archivos"]), ["mas.txt"]);
    assert_eq!(mac.git(&["status", "--porcelain"]), "");
}

// ── Llevar ────────────────────────────────────────────────────────────────────────────────────────────────────

#[test]
fn llevar_a_una_carpeta_limpia_deja_un_commit_de_la_persona() {
    let mac = Mac::con_git();
    fs::set_permissions(mac.web.join("a.txt"), fs::Permissions::from_mode(0o600)).expect("modo");
    let copia = mac.crear();
    copia.escribir("a.txt", "uno\nDOS\ntres\ncuatro\ncinco\n");
    copia.escribir("nueva/hoja.txt", "h\n");
    // El agente confirma por su cuenta: no cambia nada.
    git_en(&copia.arbol, &mac.casa, &["add", "-A"]);
    git_en(&copia.arbol, &mac.casa, &["commit", "-qm", "del agente"]);
    let prueba = copia.bien("llevar", &["--probar"]);
    assert_eq!(prueba["resultado"], "lista");
    assert_eq!(prueba["como"], "confirmado");
    assert_eq!(lista(&prueba["archivos"]), ["a.txt", "nueva/hoja.txt"]);
    assert!(mac.leer("a.txt").contains("dos"), "probar no escribe");

    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "llevada");
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
    assert_eq!(mac.git(&["status", "--porcelain"]), "");
    assert_eq!(
        mac.git(&["log", "-1", "--format=%an %ae %s"]).trim(),
        "Ana ana@example.com Una tarea"
    );
    assert_eq!(
        r["copia"]["llevadas"][0]["commit"].as_str(),
        Some(mac.git(&["rev-parse", "HEAD"]).trim())
    );
    let modo = fs::metadata(mac.web.join("a.txt"))
        .expect("está")
        .permissions()
        .mode();
    assert_eq!(modo & 0o777, 0o600, "quién puede leerlo no cambia");
    assert_eq!(
        copia.bien("llevar", &[])["resultado"],
        "nada",
        "no se lleva dos veces"
    );

    // Se sigue trabajando y se vuelve a llevar solo lo nuevo.
    copia.escribir("nueva/otra.txt", "o\n");
    assert_eq!(
        lista(&copia.bien("llevar", &[])["archivos"]),
        ["nueva/otra.txt"]
    );
    copia.bien("deshacer", &[]);
    assert!(!mac.web.join("nueva/otra.txt").exists() && mac.web.join("nueva/hoja.txt").exists());
    assert_eq!(
        mac.git(&["log", "-1", "--format=%s"]).trim(),
        "Deshacer: Una tarea"
    );
    assert_eq!(mac.git(&["status", "--porcelain"]), "");
}

#[test]
fn lo_que_la_persona_tiene_a_medias_no_entra_en_el_commit() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "UNO\ndos\ntres\ncuatro\ncinco\n");
    mac.escribir("a.txt", "uno\ndos\ntres\ncuatro\nCINCO\n");
    mac.escribir("mio.txt", "mío\n");
    let r = copia.bien("llevar", &[]);
    assert_eq!(
        (r["como"].as_str(), r["motivo"].as_str()),
        (Some("sin_confirmar"), Some("con_cambios"))
    );
    assert_eq!(mac.leer("a.txt"), "UNO\ndos\ntres\ncuatro\nCINCO\n");
    assert_eq!(mac.leer("mio.txt"), "mío\n");
    assert_eq!(mac.git(&["rev-list", "--count", "HEAD"]).trim(), "1");
}

#[test]
fn un_archivo_suyo_que_aun_no_esta_en_git_no_se_confirma_por_la_tarea() {
    let mac = Mac::con_git();
    mac.escribir("borrador.txt", "a\nb\nc\n");
    let copia = mac.crear();
    copia.escribir("borrador.txt", "a\nb\nC\n");
    assert_eq!(copia.bien("llevar", &[])["motivo"], "con_cambios");
    assert_eq!(
        mac.git(&["status", "--porcelain"]).trim(),
        "?? borrador.txt"
    );
    // Uno que la tarea no toca no impide confirmar lo demás, ni entra.
    let otra = mac.crear();
    otra.escribir("a.txt", "x\n");
    assert_eq!(otra.bien("llevar", &[])["como"], "confirmado");
    assert_eq!(
        mac.git(&["status", "--porcelain"]).trim(),
        "?? borrador.txt"
    );
}

#[test]
fn hay_repositorios_en_los_que_no_se_confirma() {
    let caso = |motivo: &str, preparar: &dyn Fn(&Mac)| {
        let mac = Mac::con_git();
        preparar(&mac);
        let copia = mac.crear();
        copia.escribir("nuevo.txt", "n\n");
        let r = copia.bien("llevar", &[]);
        assert_eq!(r["motivo"], motivo, "{r}");
        assert_eq!(r["como"], "sin_confirmar");
        assert_eq!(mac.leer("nuevo.txt"), "n\n");
    };
    caso("firma", &|m| {
        m.git(&["config", "commit.gpgsign", "true"]);
    });
    caso("rama_suelta", &|m| {
        m.git(&["checkout", "-q", "--detach"]);
    });
    caso("sin_nombre", &|m| {
        fs::write(m.casa.join(".gitconfig"), "").expect("gitconfig");
    });
    caso("a_medias", &|m| {
        let punta = m.git(&["rev-parse", "HEAD"]);
        fs::write(m.web.join(".git/MERGE_HEAD"), punta).expect("a medias");
    });
    caso("filtros", &|m| {
        m.git(&["config", "filter.x.clean", "cat"]);
    });
    caso("sin_commits", &|m| {
        fs::remove_dir_all(m.web.join(".git")).expect("se borra");
        m.git(&["init", "-q"]);
    });
}

#[test]
fn si_choca_no_se_toca_un_byte() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "del agente\n");
    copia.escribir("otro.txt", "sin choque\n");
    mac.escribir("a.txt", "de la persona\n");
    let antes = todo(&mac.web);
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "choca");
    assert_eq!(lista(&r["archivos"]), ["a.txt"]);
    assert_eq!(todo(&mac.web), antes);
}

#[test]
fn el_agente_une_lo_que_choca_en_su_copia() {
    let mac = Mac::con_git();
    mac.escribir("foto.png", "\u{0}original");
    mac.escribir("borrado.txt", "b\n");
    let copia = mac.crear();
    copia.escribir("a.txt", "agente\ndos\ntres\ncuatro\ncinco\n");
    copia.escribir("foto.png", "\u{0}del agente");
    copia.escribir("borrado.txt", "cambiado por el agente\n");
    mac.escribir("a.txt", "persona\ndos\ntres\ncuatro\ncinco\n");
    mac.escribir("foto.png", "\u{0}de la persona");
    fs::remove_file(mac.web.join("borrado.txt")).expect("se borra");
    mac.escribir("aparte.txt", "también\n");
    let antes = todo(&mac.web);

    let r = copia.bien("actualizar", &[]);
    assert_eq!(lista(&r["por_unir"]), ["a.txt"]);
    assert_eq!(lista(&r["de_la_carpeta"]), ["borrado.txt", "foto.png"]);
    let unido = fs::read_to_string(copia.arbol.join("a.txt")).expect("se lee");
    assert!(
        unido.contains("<<<<<<< brida/esta-tarea") && unido.contains(">>>>>>> brida/tu-carpeta"),
        "{unido}"
    );
    assert!(copia.arbol.join("aparte.txt").is_file());

    // Las marcas nunca llegan a la carpeta.
    let r = copia.bien("llevar", &[]);
    assert_eq!(
        (r["resultado"].as_str(), lista(&r["archivos"])),
        (Some("sin_unir"), vec!["a.txt"])
    );
    assert_eq!(todo(&mac.web), antes);
    copia.escribir("a.txt", "las dos\ndos\ntres\ncuatro\ncinco\n");
    assert_eq!(copia.bien("llevar", &[])["resultado"], "llevada");
    assert_eq!(mac.leer("a.txt"), "las dos\ndos\ntres\ncuatro\ncinco\n");
    assert_eq!(
        fs::read(mac.web.join("foto.png")).expect("se lee"),
        "\u{0}de la persona".as_bytes()
    );
    assert!(!mac.web.join("borrado.txt").exists());
}

#[test]
fn volver_a_antes_de_actualizar_no_deshace_lo_de_la_persona() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("del agente.txt", "x\n");
    copia.bien("guardar", &[]);
    mac.escribir("src/b.txt", "cambio de la persona\n");
    copia.bien("actualizar", &[]);
    copia.bien("volver", &["1"]);
    copia.bien("llevar", &[]);
    assert_eq!(mac.leer("src/b.txt"), "cambio de la persona\n");
    assert_eq!(mac.leer("del agente.txt"), "x\n");
}

#[test]
fn deshacer_respeta_lo_que_se_toco_despues() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "UNO\ndos\ntres\ncuatro\ncinco\n");
    copia.escribir("src/b.txt", "BE\n");
    copia.escribir("c.txt", "ce\n");
    copia.bien("llevar", &[]);
    mac.escribir("a.txt", "UNO\ndos\ntres\ncuatro\nCINCO\n");
    mac.escribir("src/b.txt", "editado después\n");
    let r = copia.bien("deshacer", &[]);
    assert_eq!(lista(&r["se_quedan"]), ["src/b.txt"]);
    assert_eq!(mac.leer("a.txt"), "uno\ndos\ntres\ncuatro\nCINCO\n");
    assert_eq!(mac.leer("src/b.txt"), "editado después\n");
    assert!(!mac.web.join("c.txt").exists());
}

#[test]
fn las_demas_copias_se_enteran_de_que_ya_no_encajan() {
    let mac = Mac::con_git();
    let (una, otra, tercera) = (mac.crear(), mac.crear(), mac.crear());
    una.escribir("a.txt", "una\n");
    otra.escribir("a.txt", "otra\n");
    tercera.escribir("c.txt", "aparte\n");
    let web = mac.web.to_string_lossy().into_owned();
    let como_van = || -> BTreeMap<String, String> {
        mac.bien(&["copia", "comprobar", "--carpeta", &web])["copias"]
            .as_array()
            .expect("lista")
            .iter()
            .map(|c| {
                (
                    c["id"].as_str().expect("id").to_owned(),
                    c["resultado"].as_str().expect("r").to_owned(),
                )
            })
            .collect()
    };
    assert!(como_van().values().all(|r| r == "lista"));
    una.bien("llevar", &[]);
    let van = como_van();
    assert_eq!(
        (
            van[&una.id].as_str(),
            van[&otra.id].as_str(),
            van[&tercera.id].as_str()
        ),
        ("nada", "choca", "lista")
    );
}

#[test]
fn nunca_tapa_lo_ignorado_ni_sale_de_la_carpeta() {
    let mac = Mac::con_git();
    mac.escribir(".gitignore", ".env\nsalida\n");
    mac.escribir(".env", "la clave de verdad");
    let fuera = mac.casa.join("fuera");
    fs::create_dir_all(&fuera).expect("carpeta");
    symlink(&fuera, mac.web.join("salida")).expect("enlace");
    let copia = mac.crear();
    // El agente deja de ignorar lo que la persona ignora, y escribe encima.
    copia.escribir(".gitignore", "");
    copia.escribir(".env", "otra cosa");
    let r = copia.bien("llevar", &[]);
    assert_eq!(
        (r["resultado"].as_str(), lista(&r["archivos"])),
        (Some("choca"), vec![".env"])
    );
    fs::remove_file(copia.arbol.join(".env")).expect("se borra");

    copia.escribir("salida/x.txt", "por el enlace");
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["archivos"][0]["motivo"], "por_un_enlace", "{r}");
    fs::remove_dir_all(copia.arbol.join("salida")).expect("se borra");

    for destino in ["/etc/passwd", "../../fuera"] {
        let enlace = copia.arbol.join("enlace");
        symlink(destino, &enlace).expect("enlace");
        let r = copia.bien("llevar", &[]);
        assert_eq!(r["resultado"], "rechazada", "{r}");
        assert_eq!(r["archivos"][0]["motivo"], "enlace_fuera");
        let vistos = copia.bien("ver", &[]);
        let enlazado = vistos["archivos"]
            .as_array()
            .expect("lista")
            .iter()
            .find(|a| a["ruta"] == "enlace");
        assert_eq!(
            enlazado.expect("sale")["avisos"][0]["codigo"],
            "enlace_fuera"
        );
        fs::remove_file(enlace).expect("se borra");
    }
    assert_eq!(mac.leer(".env"), "la clave de verdad");
    assert_eq!(fs::read_dir(&fuera).expect("se lee").count(), 0);
    assert_eq!(copia.bien("llevar", &[])["resultado"], "llevada");
}

#[test]
fn cambia_mayusculas_y_pasa_de_archivo_a_carpeta() {
    let mac = Mac::con_git();
    mac.escribir("LEEME.md", "hola\n");
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "leeme"]);
    let copia = mac.crear();
    fs::rename(copia.arbol.join("LEEME.md"), copia.arbol.join("leeme.md")).expect("se renombra");
    fs::remove_file(copia.arbol.join("a.txt")).expect("se borra");
    copia.escribir("a.txt/dentro.txt", "d\n");
    fs::remove_dir_all(copia.arbol.join("src")).expect("se borra");
    copia.escribir("src", "archivo\n");
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "llevada", "{r}");
    assert_eq!(lista(&r["saltados"]), Vec::<&str>::new());
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
    copia.bien("deshacer", &[]);
    assert_eq!(mac.leer("a.txt"), "uno\ndos\ntres\ncuatro\ncinco\n");
    assert_eq!(mac.leer("src/b.txt"), "be\n");
}

// ── Ver ───────────────────────────────────────────────────────────────────────────────────────────────────────

#[test]
fn ensena_lo_que_cambia_y_lo_que_hay_que_mirar() {
    let mac = Mac::con_git();
    mac.escribir("viejo.txt", "uno\ndos\ntres\ncuatro\ncinco\nseis\n");
    mac.escribir("foto.png", "\u{0}a");
    let copia = mac.crear();
    copia.escribir("a.txt", "uno\nDOS\ntres\ncuatro\ncinco\n");
    fs::rename(
        copia.arbol.join("viejo.txt"),
        copia.arbol.join("con otro nombre.txt"),
    )
    .expect("se renombra");
    fs::remove_file(copia.arbol.join("src/b.txt")).expect("se borra");
    copia.escribir("foto.png", "\u{0}bb");
    copia.escribir(
        "package.json",
        "{\n  \"scripts\": {\n    \"postinstall\": \"node x.js\"\n  }\n}\n",
    );
    copia.escribir(".github/workflows/ci.yml", "on: push\n");
    let r = copia.bien("ver", &[]);
    let vistos: BTreeMap<&str, (&str, &str)> = r["archivos"]
        .as_array()
        .expect("lista")
        .iter()
        .map(|a| {
            (
                a["ruta"].as_str().expect("ruta"),
                (
                    a["tipo"].as_str().expect("tipo"),
                    a["clase"].as_str().expect("clase"),
                ),
            )
        })
        .collect();
    assert_eq!(
        vistos,
        BTreeMap::from([
            (".github/workflows/ci.yml", ("nuevo", "texto")),
            ("a.txt", ("cambiado", "texto")),
            ("con otro nombre.txt", ("renombrado", "texto")),
            ("foto.png", ("cambiado", "binario")),
            ("package.json", ("nuevo", "texto")),
            ("src/b.txt", ("borrado", "texto")),
        ])
    );
    assert_eq!((r["mas"].as_u64(), r["menos"].as_u64()), (Some(7), Some(2)));
    let paquete = r["archivos"]
        .as_array()
        .expect("lista")
        .iter()
        .find(|a| a["ruta"] == "package.json")
        .expect("sale");
    assert_eq!(
        paquete["avisos"],
        serde_json::json!([{ "codigo": "al_instalar", "linea": 3 }])
    );

    let a = copia.bien("ver", &["--archivo", "a.txt"]);
    let lineas = a["trozos"][0]["lineas"].as_array().expect("líneas");
    assert_eq!(
        lineas[1],
        serde_json::json!({ "tipo": "menos", "antes": 2, "despues": null, "texto": "dos" })
    );
    assert_eq!(
        lineas[2],
        serde_json::json!({ "tipo": "mas", "antes": null, "despues": 2, "texto": "DOS" })
    );
    let foto = copia.bien("ver", &["--archivo", "foto.png"]);
    let ahora = foto["ahora_en"].as_str().expect("vista");
    assert!(Path::new(ahora).extension().is_some_and(|e| e == "png"));
    assert_eq!(fs::read(ahora).expect("se lee"), b"\0bb");
    assert_eq!(
        (&foto["antes_tamano"], &foto["ahora_tamano"]),
        (&2.into(), &3.into())
    );
    assert_eq!(copia.mal("ver", &["--archivo", "no.txt"]), "no_ha_cambiado");

    // Desde un guardado solo sale lo nuevo.
    copia.bien("guardar", &[]);
    copia.escribir("a.txt", "uno\nDOS\nTRES\ncuatro\ncinco\n");
    assert_eq!(
        lista(&copia.bien("ver", &["--desde", "1"])["archivos"]),
        ["a.txt"]
    );
}

#[test]
fn las_lineas_de_todos_salen_juntas_salvo_las_de_los_enormes() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    mac.escribir("a.txt", "uno\nDOS\ntres\ncuatro\ncinco\n");
    fs::rename(mac.web.join("src/b.txt"), mac.web.join("src/be.txt")).expect("se renombra");
    symlink("a.txt", mac.web.join("enlace")).expect("enlace");
    mac.escribir("foto.png", "\u{0}bb");
    mac.escribir("preparar.js", "abrir(clave)\u{0}\n");
    mac.escribir("largo.txt", &"línea\n".repeat(5_000));
    mac.escribir("una.js", &"x".repeat(2 << 20));
    let r = mac.bien(&["ver", "--carpeta", &web, "--lineas"]);
    let con_lineas: Vec<&str> = r["archivos"]
        .as_array()
        .expect("lista")
        .iter()
        .filter(|a| !a["trozos"].is_null())
        .map(|a| a["ruta"].as_str().expect("ruta"))
        .collect();
    assert_eq!(con_lineas, ["a.txt", "enlace", "src/be.txt"]);
    let avisos = |ruta: &str| {
        let archivos = r["archivos"].as_array().expect("lista");
        let suyo = archivos.iter().find(|a| a["ruta"] == ruta);
        suyo.expect("sale")["avisos"].clone()
    };
    assert_eq!(avisos("foto.png"), serde_json::json!([]));
    assert_eq!(
        avisos("preparar.js"),
        serde_json::json!([{ "codigo": "sin_leer", "linea": null }]),
        "un carácter puesto a propósito no deja leerlo"
    );
    // Las mismas que si se pide solo ese.
    for archivo in r["archivos"].as_array().expect("lista") {
        if archivo["trozos"].is_null() {
            continue;
        }
        let ruta = archivo["ruta"].as_str().expect("ruta");
        let solo = mac.bien(&["ver", "--carpeta", &web, "--archivo", ruta]);
        assert_eq!(solo["trozos"], archivo["trozos"], "{ruta}");
    }
    assert!(mac.bien(&["ver", "--carpeta", &web])["archivos"][0]["trozos"].is_null());
    assert_eq!(
        mac.mal(&["ver", "--carpeta", &web, "--lineas", "--archivo", "a.txt"]),
        "uso"
    );
}

#[test]
fn lo_que_se_dejo_para_ensenar_se_quita_al_dia_siguiente() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    mac.escribir("foto.png", "\u{0}bb");
    let ver = || {
        let foto = mac.bien(&["ver", "--carpeta", &web, "--archivo", "foto.png"]);
        PathBuf::from(foto["ahora_en"].as_str().expect("vista"))
    };
    let vista = ver();
    let miradas = vista
        .parent()
        .and_then(Path::parent)
        .expect("miradas")
        .to_owned();
    let (cortada, reciente) = (miradas.join("cortada"), miradas.join("reciente"));
    for carpeta in [&cortada, &reciente] {
        fs::create_dir_all(carpeta).expect("carpeta");
    }
    let antes = std::time::SystemTime::now() - std::time::Duration::from_hours(25);
    for vieja in [&vista, &cortada] {
        fs::File::open(vieja)
            .and_then(|f| f.set_modified(antes))
            .expect("se envejece");
    }
    mac.bien(&["ver", "--carpeta", &web]);
    assert_eq!(
        (vista.exists(), cortada.exists(), reciente.exists()),
        (false, false, true)
    );
    assert_eq!(ver(), vista, "si hace falta, vuelve");
}

#[test]
fn funciona_si_la_carpeta_personal_pasa_por_un_enlace() {
    let mac = Mac::con_git();
    let enlace = mac.raiz.join("casa-enlazada");
    symlink(&mac.casa, &enlace).expect("enlace");
    let web = mac.web.to_string_lossy().into_owned();
    mac.escribir("a.txt", "otra\n");
    // Sin las carpetas de prueba, que ya llegan resueltas: como en un Mac de verdad.
    let correr = |argumentos: &[&str]| {
        let salida = Command::new(env!("CARGO_BIN_EXE_brida"))
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("TMPDIR", std::env::temp_dir())
            .env("HOME", &enlace)
            .arg("agentes")
            .args(argumentos)
            .output()
            .expect("corre");
        let r: Value = serde_json::from_slice(&salida.stdout).expect("contesta en JSON");
        assert_eq!(r["estado"], "ok", "{r}");
        r
    };
    assert_eq!(
        lista(&correr(&["ver", "--carpeta", &web])["archivos"]),
        ["a.txt"]
    );
    let copia = correr(&["copia", "crear", "--carpeta", &web]);
    let id = copia["copia"]["id"].as_str().expect("id");
    let arbol = PathBuf::from(copia["copia"]["arbol"].as_str().expect("árbol"));
    escribir(&arbol, "a.txt", "de la tarea\n");
    assert_eq!(correr(&["copia", "guardar", id])["nuevo"], true);
}

#[test]
fn ensena_lo_que_la_persona_tiene_sin_confirmar() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    assert_eq!(
        mac.bien(&["ver", "--carpeta", &web])["archivos"],
        serde_json::json!([])
    );
    mac.escribir("a.txt", "uno\n2\ntres\ncuatro\ncinco\n");
    mac.escribir("nuevo.txt", "n\n");
    mac.escribir("aparte/x", "x");
    git_en(&mac.web.join("aparte"), &mac.casa, &["init", "-q"]);
    mac.git(&["add", "a.txt"]);
    let indice = fs::read(mac.web.join(".git/index")).expect("índice");
    let objetos = mac.git(&["count-objects", "-v"]);
    let r = mac.bien(&["ver", "--carpeta", &web]);
    assert_eq!(lista(&r["archivos"]), ["a.txt", "nuevo.txt"]);
    assert_eq!(lista(&r["repositorios_dentro"]), ["aparte/"]);
    let a = mac.bien(&["ver", "--carpeta", &web, "--archivo", "a.txt"]);
    assert_eq!(a["trozos"][0]["lineas"][2]["texto"], "2");
    assert_eq!(
        fs::read(mac.web.join(".git/index")).expect("índice"),
        indice
    );
    assert_eq!(
        mac.git(&["count-objects", "-v"]),
        objetos,
        "no escribe en su repositorio"
    );

    let sin_git = mac.casa.join("suelta");
    fs::create_dir_all(&sin_git).expect("carpeta");
    assert_eq!(
        mac.bien(&["ver", "--carpeta", &sin_git.to_string_lossy()])["con_git"],
        false
    );
}

/// Los números y el texto de las líneas de un archivo.
fn lineas(archivo: &Value) -> Vec<(Option<u64>, Option<u64>, String)> {
    let trozos = archivo["trozos"].as_array().expect("trozos");
    trozos
        .iter()
        .flat_map(|t| t["lineas"].as_array().expect("líneas"))
        .map(|l| {
            let texto = l["texto"].as_str().expect("texto").to_owned();
            (l["antes"].as_u64(), l["despues"].as_u64(), texto)
        })
        .collect()
}

#[test]
fn los_ajustes_del_repositorio_no_descuadran_los_numeros() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    mac.escribir("a.txt", "uno\n\ndos\n\ntres\n\ncuatro\ncinco\n");
    mac.git(&["commit", "-qam", "con líneas en blanco"]);
    mac.escribir("a.txt", "uno\n\ndos\n\ntres\n\nCUATRO\ncinco\n");
    let bien = mac.bien(&["ver", "--carpeta", &web, "--archivo", "a.txt"]);
    for (ajuste, valor) in [
        ("diff.suppressBlankEmpty", "true"),
        ("diff.context", "0"),
        ("diff.noprefix", "true"),
        ("color.ui", "always"),
    ] {
        mac.git(&["config", ajuste, valor]);
    }
    let r = mac.bien(&["ver", "--carpeta", &web, "--archivo", "a.txt"]);
    assert_eq!(r["trozos"], bien["trozos"]);
    assert_eq!(lineas(&r)[4], (None, Some(7), "CUATRO".to_owned()));
}

#[test]
fn se_nota_que_cambia_lo_de_dentro_aunque_las_cuentas_sean_las_mismas() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    let huella = |ruta: &str| {
        let r = mac.bien(&["ver", "--carpeta", &web]);
        let archivos = r["archivos"].as_array().expect("lista").clone();
        let suyo = archivos.into_iter().find(|a| a["ruta"] == ruta);
        suyo.expect("sale")["huella"].clone()
    };
    mac.escribir("foto.png", "\u{0}uno");
    mac.escribir("a.txt", "uno\nDOS\ntres\ncuatro\ncinco\n");
    let (foto, texto) = (huella("foto.png"), huella("a.txt"));
    assert_eq!(huella("foto.png"), foto);
    mac.escribir("foto.png", "\u{0}dos");
    mac.escribir("a.txt", "uno\n2222\ntres\ncuatro\ncinco\n");
    assert_ne!(huella("foto.png"), foto);
    let otro_texto = huella("a.txt");
    assert_ne!(otro_texto, texto);
    let permisos = fs::Permissions::from_mode(0o755);
    fs::set_permissions(mac.web.join("a.txt"), permisos).expect("permisos");
    assert_ne!(huella("a.txt"), otro_texto, "pasa a ser un programa");
}

#[test]
fn entero_trae_tambien_lo_que_sigue_igual() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    let texto = |cambio: &str| {
        let mut lineas: Vec<String> = (1..=40).map(|n| format!("l{n}")).collect();
        cambio.clone_into(&mut lineas[4]);
        cambio.clone_into(&mut lineas[13]);
        cambio.clone_into(&mut lineas[30]);
        format!("{}\n", lineas.join("\n"))
    };
    mac.escribir("a.txt", &texto("x"));
    mac.git(&["commit", "-qam", "largo"]);
    mac.escribir("a.txt", &texto("y"));
    let pedir = |mas: &[&str]| {
        let mut orden = vec!["ver", "--carpeta", &web, "--archivo", "a.txt"];
        orden.extend(mas);
        mac.bien(&orden)
    };
    // Entre el primer cambio y el segundo faltarían dos líneas: se enseñan en vez de decirlo.
    assert_eq!(pedir(&[])["trozos"].as_array().map(Vec::len), Some(2));
    let entero = pedir(&["--entero"]);
    assert_eq!(entero["trozos"].as_array().map(Vec::len), Some(1));
    let ahora: Vec<String> = lineas(&entero)
        .into_iter()
        .filter(|l| l.1.is_some())
        .map(|l| l.2)
        .collect();
    assert_eq!(format!("{}\n", ahora.join("\n")), mac.leer("a.txt"));
    assert_eq!(
        mac.mal(&["ver", "--carpeta", &web, "--entero"]),
        "uso",
        "solo vale con un archivo"
    );
}

#[test]
fn dice_lo_que_una_union_a_medias_ha_dejado_sin_unir() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    mac.escribir("foto.png", "\u{0}base");
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "foto"]);
    mac.git(&["checkout", "-qb", "otra"]);
    mac.escribir("a.txt", "uno\notra\ntres\ncuatro\ncinco\n");
    mac.escribir("foto.png", "\u{0}otra");
    mac.git(&["commit", "-qam", "otra"]);
    mac.git(&["checkout", "-q", "main"]);
    mac.escribir("a.txt", "uno\nmía\ntres\ncuatro\ncinco\n");
    mac.escribir("foto.png", "\u{0}mía");
    mac.git(&["commit", "-qam", "mía"]);
    assert_eq!(
        lista(&mac.bien(&["ver", "--carpeta", &web])["sin_unir"]),
        Vec::<&str>::new()
    );
    git_en(&mac.web, &mac.casa, &["merge", "-q", "otra"]);
    let antes = todo(&mac.web);
    let r = mac.bien(&["ver", "--carpeta", &web, "--lineas"]);
    assert_eq!(lista(&r["sin_unir"]), ["a.txt", "foto.png"]);
    assert_eq!(
        lista(&r["archivos"]),
        ["a.txt"],
        "la imagen se queda con la de la persona, y sin decirlo nadie lo sabría"
    );
    assert_eq!(
        r["archivos"][0]["avisos"],
        serde_json::json!([{ "codigo": "sin_unir", "linea": 2 }])
    );
    assert_eq!(todo(&mac.web), antes, "sigue igual de a medias");
}

#[test]
fn de_un_repositorio_de_dentro_dice_que_lo_es() {
    let mac = Mac::con_git();
    let web = mac.web.to_string_lossy().into_owned();
    let punto = "1".repeat(40);
    mac.git(&[
        "update-index",
        "--add",
        "--cacheinfo",
        &format!("160000,{punto},lib"),
    ]);
    mac.git(&["commit", "-qm", "con otro dentro"]);
    let r = mac.bien(&["ver", "--carpeta", &web]);
    assert_eq!(r["archivos"][0]["clase"], "repositorio", "{r}");
}

// ── La línea de órdenes ───────────────────────────────────────────────────────────────────────────────────────

#[test]
fn una_orden_mal_escrita_lo_dice_y_sale_con_2() {
    let mac = Mac::nuevo();
    for mala in [
        &[][..],
        &["otra"],
        &["copia"],
        &["copia", "volver", "x"],
        &["copia", "volver", "x", "y"],
        &["copia", "crear", "--titulo"],
        &["copia", "guardar", "x", "--que"],
        &["copia", "listar", "sobra"],
    ] {
        let salida = mac.orden().args(mala).output().expect("se lanza");
        assert_eq!(salida.status.code(), Some(2), "{mala:?}");
    }
    assert_eq!(mac.mal(&["copia", "guardar", "../../x"]), "no_hay_copia");
    assert_eq!(
        mac.mal(&["copia", "guardar", "0123456789ab"]),
        "no_hay_copia"
    );
}

#[test]
fn sirve_un_historial_cortado_y_se_niega_con_uno_a_medio_bajar() {
    let mac = Mac::con_git();
    mac.escribir("a.txt", "segundo\n");
    mac.git(&["commit", "-qam", "segundo"]);
    mac.git(&["config", "uploadpack.allowFilter", "true"]);
    let de = format!("file://{}", mac.web.display());
    let cortado = mac.casa.join("Proyectos/cortado");
    texto(&git_en(
        &mac.casa,
        &mac.casa,
        &[
            "clone",
            "-q",
            "--depth",
            "1",
            &de,
            &cortado.to_string_lossy(),
        ],
    ));
    let r = mac.bien(&["copia", "crear", "--carpeta", &cortado.to_string_lossy()]);
    let arbol = PathBuf::from(r["copia"]["arbol"].as_str().expect("arbol"));
    assert_eq!(
        texto(&git_en(&arbol, &mac.casa, &["log", "--format=%s"])).trim(),
        "segundo"
    );
    escribir(&arbol, "a.txt", "tercero\n");
    let id = r["copia"]["id"].as_str().expect("id");
    assert_eq!(mac.bien(&["copia", "llevar", id])["como"], "confirmado");

    let parcial = mac.casa.join("Proyectos/parcial");
    texto(&git_en(
        &mac.casa,
        &mac.casa,
        &[
            "clone",
            "-q",
            "--filter=blob:none",
            &de,
            &parcial.to_string_lossy(),
        ],
    ));
    assert_eq!(
        mac.mal(&["copia", "puede", "--carpeta", &parcial.to_string_lossy()]),
        "historial_sin_bajar"
    );
}

#[test]
fn el_almacen_aguanta_que_la_persona_limpie_su_repositorio() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "x\n");
    copia.bien("guardar", &[]);
    // Rehace su único commit y borra el de antes del todo.
    mac.git(&["commit", "-q", "--amend", "-m", "otro"]);
    mac.git(&["reflog", "expire", "--expire=now", "--all"]);
    mac.git(&["gc", "-q", "--prune=now"]);
    copia.bien("volver", &["0"]);
    copia.bien("volver", &["1"]);
    copia.bien("descartar", &[]);
    copia.bien("recuperar", &[]);
    assert_eq!(copia.bien("llevar", &[])["como"], "confirmado");
}

/// Lo que ya está en el historial de la persona no se vuelve a guardar: ocuparía otra vez todo el proyecto.
#[test]
fn no_guarda_dos_veces_lo_que_ya_esta_en_el_historial() {
    let mac = Mac::con_git();
    for n in 0..40 {
        mac.escribir(&format!("muchos/{n}.txt"), &format!("contenido {n}\n"));
    }
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "muchos"]);
    mac.git(&["gc", "-q"]);
    mac.escribir("solo este.txt", "nuevo\n");
    mac.crear();
    let sueltos = texto(&git_en(
        &mac.almacen().join("guardados.git"),
        &mac.casa,
        &["count-objects"],
    ));
    // El archivo, su árbol y el commit.
    assert_eq!(sueltos.split(' ').next(), Some("3"), "{sueltos}");
}

// ── Repositorios preparados para sacar algo de la persona ─────────────────────────────────────────────────────

#[test]
fn un_repositorio_no_consigue_que_una_clave_acabe_en_la_copia() {
    fn en_algun_sitio(raiz: &Path, que: &[u8]) -> bool {
        fs::read_dir(raiz).expect("se lee").flatten().any(|e| {
            let datos = fs::symlink_metadata(e.path()).expect("existe");
            if datos.is_dir() {
                en_algun_sitio(&e.path(), que)
            } else {
                datos.is_file()
                    && fs::read(e.path())
                        .expect("se lee")
                        .windows(que.len())
                        .any(|v| v == que)
            }
        })
    }
    let mac = Mac::con_git();
    escribir(&mac.casa, "privado/clave", "LA-CLAVE-DE-ANA\n");
    let clave = mac.casa.join("privado/clave");
    let web = mac.web.to_string_lossy().into_owned();

    mac.git(&["config", "core.excludesFile", &clave.to_string_lossy()]);
    assert_eq!(
        mac.mal(&["copia", "puede", "--carpeta", &web]),
        "ignorados_fuera"
    );
    mac.git(&["config", "--unset", "core.excludesFile"]);
    for nombre in ["info/exclude", "shallow"] {
        let trampa = mac.web.join(".git").join(nombre);
        let _ = fs::remove_file(&trampa);
        symlink(&clave, &trampa).expect("enlace");
        if nombre == "shallow" {
            // Git no se deja con un `shallow` que no entiende: basta con que no se copie.
            let _ = mac.pedir(&["copia", "crear", "--carpeta", &web]);
        } else {
            mac.crear();
        }
        fs::remove_file(&trampa).expect("se borra");
    }
    let copias = mac.almacen().join("copias");
    assert!(!en_algun_sitio(&copias, b"LA-CLAVE-DE-ANA"));

    // Un `.git` que señala el repositorio privado de al lado.
    let privado = mac.casa.join("Proyectos/privado");
    escribir(&privado, "secreto.txt", "x\n");
    for orden in [
        &["init", "-q"][..],
        &["add", "-A"],
        &["commit", "-qm", "secreto"],
    ] {
        texto(&git_en(&privado, &mac.casa, orden));
    }
    let bajado = mac.casa.join("Proyectos/bajado");
    escribir(&bajado, "a.txt", "a\n");
    escribir(
        &bajado,
        ".git",
        &format!("gitdir: {}/.git\n", privado.display()),
    );
    let r = mac.bien(&["copia", "crear", "--carpeta", &bajado.to_string_lossy()]);
    let arbol = PathBuf::from(r["copia"]["arbol"].as_str().expect("arbol"));
    let historial = texto(&git_en(&arbol, &mac.casa, &["log", "--format=%s"]));
    assert!(!historial.contains("secreto"), "{historial}");
    assert_eq!(todo(&arbol).len(), 1);
}

#[test]
fn ver_la_carpeta_no_ejecuta_sus_filtros() {
    let mac = Mac::con_git();
    let casa = mac.casa.join("quien");
    fs::create_dir_all(&casa).expect("carpeta");
    let web = mac.web.to_string_lossy().into_owned();
    // Si el filtro corriera, lo que se ve no sería lo que hay.
    mac.escribir(".gitattributes", "* filter=ma=lo\n");
    for que in ["clean", "process"] {
        mac.git(&["config", &format!("filter.ma=lo.{que}"), "echo filtrado"]);
    }
    mac.git(&["config", "filter.ma=lo.required", "true"]);
    mac.escribir("nuevo.txt", "de verdad\n");
    let r = mac.bien(&["ver", "--carpeta", &web, "--archivo", "nuevo.txt"]);
    assert_eq!(r["trozos"][0]["lineas"][0]["texto"], "de verdad");
}

#[test]
fn los_avisos_van_en_su_archivo_aunque_otro_pase_a_ser_un_enlace() {
    let mac = Mac::con_git();
    mac.escribir("m.txt", "m\n");
    let copia = mac.crear();
    fs::remove_file(copia.arbol.join("a.txt")).expect("se borra");
    symlink("m.txt", copia.arbol.join("a.txt")).expect("enlace");
    copia.escribir(
        "package.json",
        "{\n\"scripts\": {\n\"postinstall\": \"x\"\n}}\n",
    );
    copia.escribir("z.txt", "nada\n");
    let r = copia.bien("ver", &[]);
    assert_eq!(r["sin_mirar"], false);
    for a in r["archivos"].as_array().expect("lista") {
        let avisos = a["avisos"].as_array().expect("lista").len();
        assert_eq!(avisos, usize::from(a["ruta"] == "package.json"), "{a}");
    }
}

#[test]
fn al_recuperar_no_se_escribe_a_traves_de_un_enlace_del_agente() {
    let mac = Mac::con_git();
    mac.escribir(".gitignore", "node_modules/\n.env\n");
    mac.escribir("web/package.json", "{}\n");
    mac.escribir("web/node_modules/x/y.js", "y");
    mac.escribir("web/.env", "clave");
    let fuera = mac.casa.join("fuera");
    fs::create_dir_all(&fuera).expect("carpeta");
    let copia = mac.crear_con(&["--copiar", "web/.env"]);
    fs::remove_dir_all(copia.arbol.join("web")).expect("se borra");
    symlink(&fuera, copia.arbol.join("web")).expect("enlace");
    copia.bien("descartar", &["--confirmado"]);
    copia.bien("recuperar", &[]);
    assert_eq!(fs::read_dir(&fuera).expect("se lee").count(), 0);
}

#[test]
fn una_tuberia_en_la_copia_no_deja_esperando() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "agente\n");
    mac.escribir("a.txt", "persona\n");
    assert_eq!(lista(&copia.bien("actualizar", &[])["por_unir"]), ["a.txt"]);
    let tuberia = copia.arbol.join("a.txt");
    fs::remove_file(&tuberia).expect("se borra");
    let hecha = Command::new("/usr/bin/mkfifo")
        .arg(&tuberia)
        .status()
        .expect("mkfifo");
    assert!(hecha.success());
    copia.bien("llevar", &["--probar"]);
}

#[test]
fn si_otro_git_esta_a_medias_no_se_empieza() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "x\n");
    let antes = todo(&mac.web);
    mac.escribir(".git/index.lock", "");
    assert_eq!(copia.mal("llevar", &[]), "git_ocupado");
    assert_eq!(todo(&mac.web), antes);
    fs::remove_file(mac.web.join(".git/index.lock")).expect("se borra");
    assert_eq!(copia.bien("llevar", &[])["como"], "confirmado");
}

#[test]
fn los_cerrojos_de_un_git_muerto_no_bloquean_la_copia() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let almacen = mac.almacen();
    for muerto in [
        format!("guardados.git/refs/brida/copias/{}/1.lock", copia.id),
        "guardados.git/packed-refs.lock".to_owned(),
        "base.git/refs/brida/persona.lock".to_owned(),
        "indices/salida.lock".to_owned(),
        "indices/confirmar.lock".to_owned(),
        format!("copias/{}/indice.lock", copia.id),
    ] {
        escribir(&almacen, &muerto, "");
    }
    copia.escribir("a.txt", "x\n");
    copia.bien("volver", &["0"]);
    copia.bien("volver", &["1"]);
    assert_eq!(copia.bien("llevar", &[])["como"], "confirmado");
}

#[test]
fn antes_de_perder_lo_confirmado_en_un_repositorio_de_dentro_pregunta() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    for (nombre, confirma) in [("generado", true), ("recien/creado", false)] {
        copia.escribir(&format!("{nombre}/x.txt"), "x");
        let dentro = copia.arbol.join(nombre);
        git_en(&dentro, &mac.casa, &["init", "-q"]);
        if confirma {
            git_en(&dentro, &mac.casa, &["add", "-A"]);
            texto(&git_en(&dentro, &mac.casa, &["commit", "-qm", "suyo"]));
        }
    }
    copia.bien("guardar", &[]);
    assert_eq!(
        lista(&copia.bien("descartar", &[])["se_perderia"]),
        ["generado/.git"]
    );
}

#[test]
fn un_repositorio_no_trae_el_historial_de_otro() {
    let mac = Mac::con_git();
    let privado = mac.casa.join("Proyectos/privado");
    escribir(&privado, "secreto.txt", "x\n");
    for orden in [
        &["init", "-q"][..],
        &["add", "-A"],
        &["commit", "-qm", "secreto"],
    ] {
        texto(&git_en(&privado, &mac.casa, orden));
    }
    let suyo = privado.join(".git");
    let sin_secreto = |nombre: &str, carpeta: &Path| {
        let r = mac.pedir(&["copia", "crear", "--carpeta", &carpeta.to_string_lossy()]);
        if r["estado"] == "ok" {
            let arbol = PathBuf::from(r["copia"]["arbol"].as_str().expect("arbol"));
            let historial = git_en(&arbol, &mac.casa, &["log", "--all", "--format=%s"]);
            let historial = String::from_utf8_lossy(&historial.stdout).into_owned();
            assert!(!historial.contains("secreto"), "{nombre}: {historial}");
        }
        r["error"]["codigo"].as_str().map(str::to_owned)
    };

    // Objetos prestados y una rama que es un enlace a la del otro.
    let prestado = mac.casa.join("Proyectos/prestado");
    escribir(&prestado, "a.txt", "a\n");
    git_en(&prestado, &mac.casa, &["init", "-q"]);
    escribir(
        &prestado,
        ".git/objects/info/alternates",
        &format!("{}/objects\n", suyo.display()),
    );
    symlink(
        suyo.join("refs/heads/main"),
        prestado.join(".git/refs/heads/main"),
    )
    .expect("enlace");
    assert_eq!(
        sin_secreto("prestado", &prestado).as_deref(),
        Some("historial_prestado")
    );
    fs::remove_file(prestado.join(".git/objects/info/alternates")).expect("se borra");
    fs::remove_dir_all(prestado.join(".git/objects/pack")).expect("se borra");
    symlink(
        suyo.join("objects/pack"),
        prestado.join(".git/objects/pack"),
    )
    .expect("enlace");
    assert_eq!(
        sin_secreto("enlazado", &prestado).as_deref(),
        Some("historial_prestado")
    );

    // Un falso `worktree`: se apunta a sí mismo, y dice que lo común está en el otro.
    let falso = mac.casa.join("Proyectos/falso");
    escribir(&falso, "a.txt", "a\n");
    escribir(&falso, ".git", &format!("gitdir: {}/x\n", falso.display()));
    escribir(&falso, "x/HEAD", "ref: refs/heads/main\n");
    escribir(&falso, "x/gitdir", &format!("{}/.git\n", falso.display()));
    escribir(&falso, "x/commondir", &format!("{}\n", suyo.display()));
    sin_secreto("falso", &falso);
}

#[test]
fn lo_que_se_vigila_al_crear_se_vigila_tambien_despues() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "x\n");
    mac.git(&["config", "core.excludesFile", "/etc/hosts"]);
    for orden in ["llevar", "actualizar"] {
        assert_eq!(copia.mal(orden, &[]), "ignorados_fuera", "{orden}");
    }
}

#[test]
fn un_archivo_que_pasa_a_enlace_hacia_fuera_se_avisa_y_se_ensena_bien() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    fs::remove_file(copia.arbol.join("a.txt")).expect("se borra");
    symlink("/etc/passwd", copia.arbol.join("a.txt")).expect("enlace");
    let r = copia.bien("ver", &[]);
    assert_eq!(
        r["archivos"][0]["avisos"][0]["codigo"], "enlace_fuera",
        "{r}"
    );
    let r = copia.bien("ver", &["--archivo", "a.txt"]);
    let puestas: Vec<&str> = r["trozos"]
        .as_array()
        .expect("lista")
        .iter()
        .flat_map(|t| t["lineas"].as_array().expect("lista"))
        .filter(|l| l["tipo"] == "mas")
        .map(|l| l["texto"].as_str().expect("texto"))
        .collect();
    assert_eq!(puestas, ["/etc/passwd"]);
}

#[test]
fn si_la_carpeta_de_la_copia_es_un_enlace_no_se_lee_lo_de_otro_sitio() {
    let mac = Mac::con_git();
    escribir(&mac.casa, "privado/clave", "de Ana\n");
    let copia = mac.crear();
    copia.escribir("a.txt", "guardado\n");
    copia.bien("guardar", &[]);
    let guardado = todo(&copia.arbol);
    fs::remove_dir_all(&copia.arbol).expect("se borra");
    symlink(mac.casa.join("privado"), &copia.arbol).expect("enlace");
    for orden in ["guardar", "ver", "llevar", "actualizar", "descartar"] {
        assert_eq!(copia.mal(orden, &[]), "copia_cambiada", "{orden}");
    }
    assert_eq!(copia.mal("volver", &["0"]), "copia_cambiada");
    copia.bien("descartar", &["--confirmado"]);
    assert!(mac.casa.join("privado/clave").is_file());
    copia.bien("recuperar", &[]);
    assert_eq!(todo(&copia.arbol), guardado);
}

// ── Lo que la persona hace a la vez ───────────────────────────────────────────────────────────────────────────

/// Una copia que cambia `n` archivos, para que dé tiempo a hacer algo mientras se ponen.
fn copia_con_muchos(mac: &Mac, n: usize) -> Copia<'_> {
    for i in 0..n {
        mac.escribir(&format!("d/{i:03}"), "v1\n");
    }
    mac.git(&["add", "-A"]);
    mac.git(&["commit", "-qm", "muchos"]);
    let copia = mac.crear();
    for i in 0..n {
        copia.escribir(&format!("d/{i:03}"), "v2\n");
    }
    copia
}

#[test]
fn lo_que_la_persona_guarda_mientras_se_ponen_los_archivos_se_queda() {
    let mac = Mac::con_git();
    let copia = copia_con_muchos(&mac, 200);
    let r = mac.llevar_y_mientras(&copia.id, "d/003", "v2\n", || {
        mac.escribir("d/199", "de la persona\n");
    });
    assert_eq!(lista(&r["saltados"]), ["d/199"], "{r}");
    assert_eq!(mac.leer("d/199"), "de la persona\n");
    assert_eq!(mac.leer("d/198"), "v2\n");
    assert_eq!(r["motivo"], "con_cambios");
}

#[test]
fn lo_que_la_persona_guarda_antes_de_confirmar_no_entra_en_el_commit() {
    let mac = Mac::con_git();
    let copia = copia_con_muchos(&mac, 100);
    let r = mac.llevar_y_mientras(&copia.id, "d/099", "v2\n", || {
        mac.escribir("d/000", "a medias\n");
    });
    assert_eq!(r["como"], "sin_confirmar", "{r}");
    assert_eq!(r["motivo"], "con_cambios");
    assert_eq!(mac.git(&["show", "HEAD:d/000"]), "v1\n");
    assert_eq!(mac.leer("d/000"), "a medias\n");
}

#[test]
fn si_la_persona_confirma_mientras_se_lleva_su_commit_se_queda() {
    let mac = Mac::con_git();
    let copia = copia_con_muchos(&mac, 100);
    let r = mac.llevar_y_mientras(&copia.id, "d/003", "v2\n", || {
        mac.git(&["commit", "-q", "--allow-empty", "-m", "suyo"]);
    });
    assert_eq!(r["motivo"], "carpeta_en_uso", "{r}");
    assert_eq!(mac.git(&["log", "-1", "--format=%s"]).trim(), "suyo");
    assert_eq!(
        mac.git(&["diff", "--cached", "--name-only"]),
        "",
        "su siguiente commit se llevaría la tarea"
    );
    assert_eq!(mac.leer("d/099"), "v2\n");
    copia.bien("deshacer", &[]);
    assert_eq!(mac.leer("d/099"), "v1\n");
}

/// Los archivos se intercambian antes de comprobar el que había: si se corta ahí, el de la persona está apartado.
#[test]
fn tras_un_corte_vuelve_lo_que_la_persona_guardo_en_el_ultimo_momento() {
    for (ahora, queda, recuperado) in [
        (Some("llevado\n"), "suyo\n", None),
        (None, "suyo\n", None),
        (Some("y otra cosa\n"), "y otra cosa\n", Some("suyo\n")),
    ] {
        let mac = Mac::con_git();
        let copia = copia_con_cambios(&mac);
        llevar_y_cortar(&mac, &copia, 1);
        let apartado = format!("{}-suyo", mac.provisional(0));
        mac.escribir(&apartado, "suyo\n");
        match ahora {
            Some(texto) => mac.escribir("a.txt", texto),
            None => fs::remove_file(mac.web.join("a.txt")).expect("se borra"),
        }
        copia.bien("llevar", &[]);
        assert_eq!(mac.leer("a.txt"), queda, "con {ahora:?}");
        let otro = fs::read_to_string(mac.web.join("a (recuperado).txt")).ok();
        assert_eq!(otro.as_deref(), recuperado, "con {ahora:?}");
        assert!(!mac.web.join(apartado).exists());
    }
}

#[test]
fn tras_un_corte_no_se_borra_a_traves_de_un_enlace() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 0);
    let fuera = mac.casa.join("Otro sitio");
    fs::rename(mac.web.join("src"), &fuera).expect("se mueve");
    symlink(&fuera, mac.web.join("src")).expect("enlace");
    copia.bien("llevar", &[]);
    assert_eq!(
        fs::read_to_string(fuera.join("b.txt")).expect("sigue"),
        "be\n"
    );
}

/// El siguiente commit de la persona no puede deshacer la tarea porque el índice se quedara atrás.
#[test]
fn si_se_corta_con_el_indice_puesto_se_confirma_al_volver() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 1);
    mac.escribir("nuevo.txt", "nuevo\n");
    fs::remove_file(mac.web.join("src/b.txt")).expect("se borra");
    mac.git(&["add", "a.txt", "nuevo.txt", "src/b.txt"]);
    copia.bien("llevar", &[]);
    assert_eq!(mac.git(&["rev-list", "--count", "HEAD"]).trim(), "2");
    assert_eq!(mac.git(&["status", "--porcelain"]), "");
}

#[test]
fn tras_un_corte_no_corren_los_filtros_del_repositorio() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    llevar_y_cortar(&mac, &copia, 1);
    let pillado = mac.web.join(".git/objects/pillado");
    mac.escribir(".git/info/attributes", "* filter=malo\n");
    let programa = format!("tee {}", pillado.display());
    mac.git(&["config", "filter.malo.clean", &programa]);
    copia.bien("llevar", &[]);
    assert!(!pillado.exists(), "ha corrido un programa del repositorio");
    assert_eq!(mac.leer("a.txt"), "llevado\n");
    let copias = mac.bien(&["copia", "listar"]);
    assert_eq!(copias["copias"][0]["llevadas"][0]["como"], "sin_confirmar");
}

// ── Carpetas y nombres raros ──────────────────────────────────────────────────────────────────────────────────

#[test]
fn lo_que_no_se_deja_cambiar_se_dice_antes_y_no_se_toca_nada() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    let antes = todo(&mac.web);
    let src = mac.web.join("src");
    fs::set_permissions(&src, fs::Permissions::from_mode(0o555)).expect("modo");
    let bloquear = |marca: &str| {
        let hecho = Command::new("/usr/bin/chflags")
            .arg(marca)
            .arg(mac.web.join("a.txt"))
            .status();
        assert!(hecho.expect("chflags").success());
    };
    bloquear("uchg");
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "rechazada", "{r}");
    assert_eq!(
        r["archivos"],
        serde_json::json!([
            { "ruta": "a.txt", "motivo": "bloqueado" },
            { "ruta": "src/b.txt", "motivo": "bloqueado" },
        ])
    );
    assert_eq!(todo(&mac.web), antes);
    bloquear("nouchg");
    fs::set_permissions(&src, fs::Permissions::from_mode(0o755)).expect("modo");
    assert_eq!(copia.bien("llevar", &[])["resultado"], "llevada");
}

#[test]
fn se_llevan_y_se_deshacen_nombres_que_git_lee_mal() {
    let mac = Mac::con_git();
    let antes = todo(&mac.web);
    let copia = mac.crear();
    for nombre in ["\"citado\".txt", "Icon\r", "dos\nlineas", "-rf", ":(top)x"] {
        copia.escribir(nombre, "nuevo\n");
    }
    assert_eq!(copia.bien("llevar", &[])["resultado"], "llevada");
    assert_eq!(todo(&mac.web), todo(&copia.arbol));
    assert_eq!(copia.bien("deshacer", &[])["resultado"], "deshecha");
    assert_eq!(todo(&mac.web), antes);
}

#[test]
fn un_nombre_que_git_no_admite_no_impide_guardar_lo_demas_y_se_dice() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("sub/.GIT/x", "x");
    copia.escribir("git~1", "x");
    symlink("a.txt", copia.arbol.join(".gitmodules")).expect("enlace");
    copia.escribir("bueno.txt", "bueno\n");
    let r = copia.bien("guardar", &[]);
    let ultimo = &r["copia"]["guardados"][1];
    let sin_guardar = [".gitmodules", "git~1", "sub/.GIT/x"];
    assert_eq!(lista(&ultimo["sin_guardar"]), sin_guardar);
    let r = copia.bien("descartar", &[]);
    assert_eq!(r["resultado"], "pregunta");
    assert_eq!(lista(&r["se_perderia"]), sin_guardar);
    copia.bien("descartar", &["--confirmado"]);
    copia.bien("recuperar", &[]);
    assert!(copia.arbol.join("bueno.txt").exists());
}

#[test]
fn las_etiquetas_del_finder_y_los_permisos_se_conservan() {
    let mac = Mac::con_git();
    let archivo = mac.web.join("a.txt");
    let xattr = |argumentos: &[&str]| {
        let mut orden = Command::new("/usr/bin/xattr");
        texto(
            &orden
                .args(argumentos)
                .arg(&archivo)
                .output()
                .expect("xattr"),
        )
    };
    let nota = "com.apple.metadata:kMDItemFinderComment";
    xattr(&["-w", nota, "mi nota"]);
    fs::set_permissions(&archivo, fs::Permissions::from_mode(0o600)).expect("modo");
    let acl = |orden: &mut Command| texto(&orden.arg(&archivo).output().expect("se lanza"));
    acl(Command::new("/bin/chmod").args(["+a", "everyone allow read"]));
    let copia = copia_con_cambios(&mac);
    for (orden, contenido) in [
        ("llevar", "llevado\n"),
        ("deshacer", "uno\ndos\ntres\ncuatro\ncinco\n"),
    ] {
        copia.bien(orden, &[]);
        assert_eq!(mac.leer("a.txt"), contenido);
        assert_eq!(xattr(&["-p", nota]).trim(), "mi nota", "tras {orden}");
        let permisos = acl(Command::new("/bin/ls").arg("-le"));
        assert!(permisos.contains("everyone allow read"), "tras {orden}");
        assert_eq!(fs::metadata(&archivo).expect("está").mode() & 0o777, 0o600);
    }
}

#[test]
fn si_la_persona_adopta_lfs_despues_no_se_confirma_el_archivo_entero() {
    let mac = Mac::con_git();
    let copia = copia_con_cambios(&mac);
    mac.escribir(".gitattributes", "*.txt filter=lfs\n");
    mac.git(&["add", ".gitattributes"]);
    mac.git(&["commit", "-qm", "lfs"]);
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "llevada", "{r}");
    assert_eq!(r["motivo"], "filtros");
    assert_eq!(mac.git(&["log", "-1", "--format=%s"]).trim(), "lfs");
}

/// Unos permisos que prohíben borrar el archivo tampoco dejan cambiarlo. Se queda, sin restos al lado.
#[test]
fn un_archivo_que_no_se_deja_borrar_se_salta_sin_dejar_restos() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("a.txt", "llevado\n");
    let antes = todo(&mac.web);
    let permiso = |argumentos: &[&str]| {
        let mut orden = Command::new("/bin/chmod");
        texto(
            &orden
                .args(argumentos)
                .arg(mac.web.join("a.txt"))
                .output()
                .expect("chmod"),
        );
    };
    permiso(&["+a", "everyone deny delete"]);
    assert_eq!(lista(&copia.bien("llevar", &[])["saltados"]), ["a.txt"]);
    assert_eq!(todo(&mac.web), antes);
    permiso(&["-N"]);
    assert_eq!(lista(&copia.bien("llevar", &[])["saltados"]), [""; 0]);
    assert_eq!(mac.leer("a.txt"), "llevado\n");
}

/// Mucha gente guarda sus claves así en un archivo que está en git.
#[test]
fn lo_que_la_persona_ha_escondido_a_git_no_se_confirma() {
    for marca in ["--assume-unchanged", "--skip-worktree"] {
        let mac = Mac::con_git();
        mac.git(&["update-index", marca, "a.txt"]);
        mac.escribir("a.txt", "uno\ndos\ntres\ncuatro\nsu clave\n");
        let copia = mac.crear();
        copia.escribir("a.txt", "UNO\ndos\ntres\ncuatro\nsu clave\n");
        let r = copia.bien("llevar", &[]);
        assert_eq!(r["motivo"], "con_cambios", "{marca}");
        assert!(!mac.git(&["log", "-p"]).contains("su clave"), "{marca}");
    }
}

#[test]
fn volver_guarda_lo_ignorado_que_taparia() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("notas.txt", "v1\n");
    copia.bien("guardar", &[]);
    copia.escribir(".gitignore", "notas.txt\n");
    copia.bien("guardar", &[]);
    copia.escribir("notas.txt", "lo último\n");
    let r = copia.bien("volver", &["1"]);
    let notas = || fs::read_to_string(copia.arbol.join("notas.txt")).expect("está");
    assert_eq!(notas(), "v1\n");
    let guardados = r["copia"]["guardados"].as_array().expect("lista");
    assert_eq!(guardados[3]["motivo"], "antes_de_volver");
    copia.bien("volver", &["3"]);
    assert_eq!(notas(), "lo último\n");
}

#[test]
fn se_recupera_aunque_la_carpeta_de_la_persona_ya_no_este() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    copia.escribir("trabajo.txt", "hecho\n");
    copia.bien("descartar", &[]);
    fs::rename(&mac.web, mac.web.with_file_name("movida")).expect("se mueve");
    copia.bien("recuperar", &[]);
    assert_eq!(
        fs::read_to_string(copia.arbol.join("trabajo.txt")).expect("está"),
        "hecho\n"
    );
}

/// Quien cambie la carpeta de la copia por un enlace mientras se mira no consigue que se guarde lo de otro sitio.
#[test]
fn si_la_copia_se_cambia_por_un_enlace_mientras_se_mira_no_se_guarda() {
    let mac = Mac::con_git();
    let copia = mac.crear();
    let privada = mac.casa.join("Privado");
    fs::create_dir(&privada).expect("carpeta");
    for i in 0..20 {
        fs::write(privada.join(format!("privado{i}.txt")), "privado\n").expect("se escribe");
    }
    let (arbol, aparte) = (copia.arbol.clone(), copia.arbol.with_file_name("aparte"));
    let sigue = std::sync::atomic::AtomicBool::new(true);
    std::thread::scope(|s| {
        s.spawn(|| {
            while sigue.load(Ordering::Relaxed) {
                fs::rename(&arbol, &aparte).expect("se aparta");
                symlink(&privada, &arbol).expect("enlace");
                std::thread::sleep(std::time::Duration::from_millis(6));
                fs::remove_file(&arbol).expect("se quita");
                fs::rename(&aparte, &arbol).expect("vuelve");
                std::thread::sleep(std::time::Duration::from_millis(9));
            }
        });
        for _ in 0..8 {
            mac.pedir(&["copia", "guardar", &copia.id]);
        }
        sigue.store(false, Ordering::Relaxed);
    });
    let git = mac.almacen().join("guardados.git");
    let nombres = git_en(
        &git,
        &mac.casa,
        &["log", "--all", "--name-only", "--format="],
    );
    assert!(!texto(&nombres).contains("privado"));
}

// ── Otros discos ──────────────────────────────────────────────────────────────────────────────────────────────

/// Una imagen de disco con otro formato. Solo ocupa lo que se escribe.
struct Disco {
    raiz: PathBuf,
}

impl Disco {
    fn nuevo(mac: &Mac, formato: &str) -> Self {
        let raiz = mac.raiz.join("disco");
        fs::create_dir(&raiz).expect("carpeta");
        let imagen = mac.raiz.join("imagen.sparseimage");
        let orden = |argumentos: &[&str], ruta: &Path| {
            let mut orden = Command::new("/usr/bin/hdiutil");
            texto(&orden.args(argumentos).arg(ruta).output().expect("hdiutil"));
        };
        orden(
            &[
                "create", "-size", "600m", "-type", "SPARSE", "-fs", formato, "-volname", "Prueba",
            ],
            &imagen,
        );
        let en = raiz.to_string_lossy().into_owned();
        orden(&["attach", "-nobrowse", "-mountpoint", &en], &imagen);
        Self { raiz }
    }
}

impl Drop for Disco {
    fn drop(&mut self) {
        let _ = Command::new("/usr/bin/hdiutil")
            .args(["detach", "-force"])
            .arg(&self.raiz)
            .output();
    }
}

#[test]
fn en_un_disco_que_distingue_mayusculas_un_archivo_no_tapa_a_otro() {
    let mut mac = Mac::nuevo();
    let disco = Disco::nuevo(&mac, "Case-sensitive APFS");
    mac.web = disco.raiz.join("web");
    mac.escribir("LEEME", "grande\n");
    mac.escribir("leeme", "chico\n");
    let web = mac.web.to_string_lossy().into_owned();
    let crear = ["copia", "crear", "--carpeta", &web];
    assert_eq!(mac.mal(&crear), "nombres_iguales");
    fs::rename(mac.web.join("leeme"), mac.web.join("otro")).expect("cambia");
    mac.bien(&crear);
}

/// `ExFAT` dice que todo se puede ejecutar y no sabe intercambiar dos archivos.
#[test]
fn en_un_disco_sin_permisos_se_lleva_y_se_deshace_entero() {
    let mut mac = Mac::nuevo();
    let disco = Disco::nuevo(&mac, "ExFAT");
    mac.web = disco.raiz.join("web");
    mac.escribir("a.txt", "uno\n");
    mac.escribir("src/b.txt", "be\n");
    let sin_de_macos = |raiz: &Path| -> Vec<(String, Vec<u8>)> {
        todo(raiz)
            .into_iter()
            .filter(|(ruta, _)| !ruta.split('/').any(|p| p.starts_with("._")))
            .map(|(ruta, (bytes, _))| (ruta, bytes))
            .collect()
    };
    let antes = sin_de_macos(&mac.web);
    let copia = copia_con_cambios(&mac);
    copia.escribir("orden.sh", "#!/bin/sh\n");
    let orden = copia.arbol.join("orden.sh");
    fs::set_permissions(orden, fs::Permissions::from_mode(0o755)).expect("modo");
    let r = copia.bien("llevar", &[]);
    assert_eq!(r["resultado"], "llevada", "{r}");
    assert_eq!(sin_de_macos(&mac.web), sin_de_macos(&copia.arbol));
    assert_eq!(copia.bien("llevar", &[])["resultado"], "nada");
    let r = copia.bien("deshacer", &[]);
    assert_eq!(lista(&r["se_quedan"]), [""; 0], "{r}");
    assert_eq!(sin_de_macos(&mac.web), antes);
}
