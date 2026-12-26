//! `mcode-servidor --probar-spec <ruta> --puerto <p>`: arranca un modelo que aún no está en el catálogo con la spec del JSON
//! `ruta`, la misma orden de arranque que un gestor (`comando_backend`) y las reglas de una prueba de motor: nunca libera memoria
//! ni apaga a nadie, y si no cabe tal cual o hay un exclusivo encendido sale con 75. Solo en el bloque de puertos de la suite.
//!
//! Las órdenes de cada motor salen de `comando`. Deriva los motores que no están ahí, los
//! perfiles de rendimiento distintos del predeterminado, los ajustes guardados de la instancia y todo valor de la spec que Python
//! convertiría de otra forma (`int()`, `str()` o `expanduser` de una cuenta ajena). Lo hace antes
//! de imprimir nada, y cada efecto que precede a la derivación (las carpetas que crean algunos
//! motores al preparar su orden) es el mismo que el original repite. El perfil del hardware y la
//! carpeta de trabajo se escriben en [`Lanzamiento::exec`], ya sin vuelta atrás.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::io::Write as _;
use std::os::fd::AsRawFd as _;
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _, PermissionsExt as _};
use std::os::unix::process::CommandExt as _;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

use brida_nucleo::convivencia::Estado;
use brida_nucleo::motores::catalogo::{python_control, raiz_backend};
use brida_nucleo::{RutasBrida, estado, hardware, idioma, json_py, montajes, perfiles};
use serde_json::{Map, Value};

use super::ajustes::{self, Aplicados, Presupuesto};
use super::asiento::{Asiento, sin_reparto};
use super::comando::{self, Motor, Orden, Spec, expandir};
use super::prever::{self, Deriva, Medidas, Mundo, Techos};
use super::{codigo_modelo, importar, simulado};
use crate::claves_motor;

/// Las piezas que `rechazar_si_no_responde` comprueba y cómo las nombra el aviso.
const PIEZAS: &[&str] = &[
    "binario",
    "ruta",
    "pesos",
    "modelo_dir",
    "draft",
    "mmproj",
    "datos",
    "draft_gguf",
    "vae",
    "raiz_imagen",
    "python",
    "wrapper",
];
/// La variable con que la puerta de rust-anything anota sus derivaciones: el original no la ve.
pub(crate) const DIARIO_PUERTA: &str = "RUST_ANYTHING_FALLBACK_JOURNAL";

/// Responde `--probar-spec` (o deriva con `None`).
pub(super) fn ejecutar(
    argumentos: &[String],
    rutas: &RutasBrida,
    (instancia, carpeta): (&str, &Path),
    ayuda: &str,
) -> Option<ExitCode> {
    let home = crate::casa::home()?;
    importar::ajustes_validos(rutas, instancia)?;
    let catalogo = importar::catalogo_del_servidor(rutas, &home)?;
    let _ = std::fs::create_dir_all(carpeta);
    let Some(i) = argumentos.iter().position(|a| a == "--puerto") else {
        aviso("mcode-servidor: --probar-spec necesita --puerto");
        let _ = writeln!(std::io::stdout().lock(), "{ayuda}");
        return Some(ExitCode::from(2));
    };
    let ruta = argumentos.get(argumentos.iter().position(|a| a == "--probar-spec")? + 1)?;
    let simulado::Entero::Valor(puerto) = simulado::int_py(argumentos.get(i + 1)?) else {
        return None;
    };
    let mut spec = match serde_json::from_slice::<Value>(&std::fs::read(ruta).ok()?).ok()? {
        Value::Object(spec) if json_py::fiel(&Value::Object(spec.clone())) => spec,
        _ => return None,
    };
    let ident = match spec.shift_remove("id") {
        Some(v) if json_py::verdadero(Some(&v)) => json_py::str_py(Some(&v))?,
        _ => String::new(),
    };
    if !id_valido(&ident) {
        aviso("la spec de prueba necesita un «id» válido");
        return Some(ExitCode::from(2));
    }
    let (desde, hasta) = simulado::rango_prueba()?;
    let Some(puerto) = u16::try_from(puerto)
        .ok()
        .filter(|p| (desde..hasta).contains(&i64::from(*p)))
    else {
        aviso(&format!(
            "las pruebas usan los puertos {desde}-{}",
            hasta - 1
        ));
        return Some(ExitCode::from(2));
    };
    spec.shift_remove("compartido");
    spec.insert("en_prueba".into(), true.into());
    // La spec de prueba de oMLX nombra el binario que prueba: gana al registro de motores.
    if spec.get("motor").and_then(Value::as_str) == Some("omlx")
        && let Some(binario) = spec
            .get("binario")
            .filter(|b| json_py::verdadero(Some(b)))
            .cloned()
    {
        spec.insert("binario_forzado".into(), binario);
    }
    let motor = Motor::de(&spec)?;
    if importar::hay_ajustes(rutas, instancia) {
        return None;
    }
    let mundo = Mundo {
        rutas,
        home: &home,
        catalogo: &catalogo,
        instancia,
    };
    if let Some(motivo) = guardia(&mundo, (&ident, &spec), "en la prueba").ok()? {
        aviso(&motivo);
        return Some(ExitCode::from(75));
    }
    let ttl = importar::gracia(rutas, instancia)?.ttl;
    let mut lanzar = Lanzamiento::preparar(&mundo, &ident, &spec, (motor, puerto))?;
    let ajustado = lanzar.reservar().ok()?;
    if let Some(aplicados) = lanzar.ajustes() {
        ajustes::anotar_preparacion(rutas, &home, instancia, &ident, &ttl, aplicados);
    }
    if let Some(motivo) = ajustado {
        mundo.log(&motivo);
    }
    lanzar.avisar();
    if let Some(motivo) = lanzar.asiento().espera() {
        aviso(&motivo);
        return Some(ExitCode::from(75));
    }
    let etiqueta = json_py::str_py(Some(spec.get("motor").unwrap_or(&Value::Null)))?;
    let hora = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    let _ = writeln!(
        std::io::stdout().lock(),
        "[{hora}] prueba sin publicar de {ident} con {etiqueta} en :{puerto}"
    );
    let _ = std::io::stdout().flush();
    lanzar.exec()
}

pub(super) fn aviso(linea: &str) {
    let _ = writeln!(std::io::stderr().lock(), "{linea}");
}

/// `re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident) and ".." not in ident`.
pub(super) fn id_valido(ident: &str) -> bool {
    let b = ident.as_bytes();
    let primero = |c: &u8| c.is_ascii_lowercase() || c.is_ascii_digit();
    !b.is_empty()
        && b.len() <= 64
        && b.first().is_some_and(primero)
        && b.iter()
            .all(|c| primero(c) || matches!(c, b'.' | b'_' | b'-'))
        && !ident.contains("..")
}

/// La guardia de memoria: `Some(motivo)` si no cabe tal cual o hay un exclusivo encendido.
/// `momento` es el de `motivo_no_cabe`: «en la prueba» o «al encender».
pub(super) fn guardia(
    mundo: &Mundo<'_>,
    (ident, spec): (&str, &Spec),
    momento: &str,
) -> Result<Option<String>, Deriva> {
    let base = prever::wired_gib().ok_or(Deriva)?;
    let techos = Techos::de(spec);
    let (pedira, origen) = estimacion(mundo, ident, spec)?;
    if let Some(motivo) = prever::motivo_no_cabe(ident, (base, momento), pedira, origen, techos) {
        return Ok(Some(motivo));
    }
    let exclusivo = mundo.hay_exclusivo(ident, spec).ok_or(Deriva)?;
    Ok(exclusivo.then(|| "hay un modelo exclusivo encendido".to_owned()))
}

/// `memoria_estimada_gib(ident, spec)`: lo que sumará el modelo al wired y de dónde sale.
pub(super) fn estimacion(
    mundo: &Mundo<'_>,
    ident: &str,
    spec: &Spec,
) -> Result<(f64, &'static str), Deriva> {
    // El `capacidad` lee `int(contexto or 32768)`; la estimación, el de la spec tal cual (un modelo
    // de imagen lo trae a 0), y solo si no hay ni `capacidad` ni medida.
    let contexto = match spec.get("contexto").filter(|c| json_py::verdadero(Some(c))) {
        None => 32_768,
        Some(Value::Number(n)) => n.as_i64().ok_or(Deriva)?,
        Some(_) => return Err(Deriva),
    };
    mundo
        .memoria_estimada(ident, spec, contexto, &mut Medidas::SinLeer)
        .ok_or(Deriva)
}

/// La orden y el entorno con que se sustituye el proceso (`exec_backend`). La carpeta de trabajo y
/// el perfil del hardware nuevo se escriben en [`Lanzamiento::exec`], justo antes del `exec`: así
/// preparar no escribe nada en los motores cuya orden no crea carpetas ni enlaces.
pub(super) struct Lanzamiento<'a> {
    /// Su sitio junto a los demás modelos cargados.
    asiento: Asiento<'a>,
    /// Con lo que se rehace la orden si el reparto cambia la spec.
    modelo: (Motor, String, u16, String),
    /// La spec de la orden preparada, una vez reservado su sitio.
    preparada: Option<Spec>,
    orden: Vec<String>,
    entorno: BTreeMap<OsString, OsString>,
    /// `rutas.BRIDA_TMP`, donde vive `cwd-seguro`.
    temporal: PathBuf,
    /// El perfil del hardware que el original guarda al preparar la orden, si caducó.
    hardware: Option<(PathBuf, Map<String, Value>)>,
    /// La orden de `privacidad.py --filtro` si la salida del motor pasa por él.
    filtro: Option<Vec<String>>,
    /// Lo que dejaron los ajustes de la instancia, para anotarlo al arrancar.
    ajustes: Option<Aplicados>,
    /// Las cachés y la carpeta de sesión de MTPLX, que se crean al arrancar (como `entorno_servidor`
    /// de Python dentro de `exec_backend`), no al preparar.
    mtplx_caches: Option<comando::MtplxCaches>,
    /// Avisos de `extra_args` retirados: se escriben después de anotar los ajustes.
    avisos: Vec<String>,
}

/// Por qué no se puede preparar la orden de un backend.
pub(super) enum NoPreparado {
    /// Lo que esta versión no reproduce: deriva.
    Deriva,
    /// `comando_backend` no da una orden que valga: el gestor responde el motivo.
    NoArranca(Box<SinOrden>),
}

/// Por qué un modelo no tiene orden (su binario no existe, trae código propio…), con lo que el original
/// ya escribió al prepararla.
pub(super) struct SinOrden {
    pub(super) motivo: String,
    /// El perfil del hardware que caducó, que `comando_backend` guarda antes de rechazarlo.
    hardware: Option<(PathBuf, Map<String, Value>)>,
    /// Lo que dejaron los ajustes de la instancia, que también se anota antes de mirarlo.
    ajustes: Option<Aplicados>,
}

impl SinOrden {
    /// Guarda el perfil del hardware, como el original al preparar la orden.
    pub(super) fn guardar_hardware(&self) {
        if let Some((ruta, perfil)) = &self.hardware {
            hardware::guardar(ruta, perfil);
        }
    }

    /// Lo que dejaron los ajustes de la instancia.
    pub(super) const fn ajustes(&self) -> Option<&Aplicados> {
        self.ajustes.as_ref()
    }
}

impl<'a> Lanzamiento<'a> {
    /// `comando_backend` y lo que `exec_backend` prepara antes del `exec`. `None` deriva.
    pub(super) fn preparar(
        mundo: &Mundo<'a>,
        ident: &str,
        spec: &Spec,
        motor_y_puerto: (Motor, u16),
    ) -> Option<Self> {
        let ajustes = ajustes::efectivos(mundo.rutas, mundo.instancia)?;
        Self::preparar_o_motivo((mundo, &ajustes), ident, spec, motor_y_puerto).ok()
    }

    /// Como [`preparar`](Self::preparar), con los ajustes de la instancia (`_AJUSTES_INSTANCIA`),
    /// y distingue el binario que no existe, que el gestor responde en lugar de derivar
    /// (`_arrancar`).
    pub(super) fn preparar_o_motivo(
        (mundo, ajustes_instancia): (&Mundo<'a>, &Map<String, Value>),
        ident: &str,
        spec: &Spec,
        (motor, puerto): (Motor, u16),
    ) -> Result<Self, NoPreparado> {
        let (rutas, instancia) = (mundo.rutas, mundo.instancia);
        let home = std::env::var("HOME").map_err(|_| NoPreparado::Deriva)?;
        rechazar_si_no_responde(spec, &home).ok_or(NoPreparado::Deriva)?;
        let base = con_perfil(rutas, ident, spec).ok_or(NoPreparado::Deriva)?;
        let (hardware, nuevo) =
            perfil_rendimiento_predeterminado(rutas).map_err(|_| NoPreparado::Deriva)?;
        if let Some(motivo) = impide_arrancar(rutas, ident, (motor, &base), &home) {
            return Err(NoPreparado::NoArranca(Box::new(SinOrden {
                motivo,
                hardware: nuevo.then(|| (PathBuf::from(rutas.estado("hardware.json")), hardware)),
                ajustes: None,
            })));
        }
        let presupuesto = Presupuesto::del_hardware(rutas, &hardware).ok_or(NoPreparado::Deriva)?;
        let (spec, ajustes) =
            ajustes::aplicar(&base, ajustes_instancia, presupuesto).ok_or(NoPreparado::Deriva)?;
        let asiento = Asiento::leer(
            *mundo,
            ident,
            (&spec, base),
            ajustes_instancia,
            (puerto, presupuesto.gib()),
        )
        .map_err(|_| NoPreparado::Deriva)?;
        // El entorno heredado de MTPLX se resuelve pronto para que una spec no portable derive; la
        // preparación ya no escribe cachés (se crean al arrancar), así que nada queda a medias.
        let entorno_mtplx = (motor == Motor::Mtplx)
            .then(|| heredado(&spec).ok_or(NoPreparado::Deriva))
            .transpose()?;
        let temporal = std::path::absolute(rutas.tmp()).map_err(|_| NoPreparado::Deriva)?;
        let Orden {
            args: orden,
            variables: extra,
            filtro,
            cerrado,
            avisos,
        } = comando::construir(motor, rutas, ident, instancia, &spec, (puerto, &home))
            .ok_or(NoPreparado::Deriva)?;
        let filtro = if filtro {
            let guion = format!("{}/gestor_modelos/privacidad.py", raiz_backend(rutas));
            let python = python_control(rutas);
            if !brida_nucleo::util::es_ejecutable(Path::new(&python)) {
                return Err(NoPreparado::Deriva);
            }
            Some(vec![
                python,
                "-I".into(),
                "-B".into(),
                guion,
                "--filtro".into(),
            ])
        } else {
            None
        };
        let mut entorno = BTreeMap::new();
        if !cerrado {
            entorno = match entorno_mtplx {
                Some(entorno) => entorno,
                None => heredado(&spec).ok_or(NoPreparado::Deriva)?,
            };
        }
        if motor == Motor::Mtplx {
            entorno.remove(&OsString::from("HF_HUB_OFFLINE"));
        }
        for (clave, valor) in extra {
            entorno.insert(clave.into(), valor.into());
        }
        let hardware = nuevo.then(|| (PathBuf::from(rutas.estado("hardware.json")), hardware));
        if !se_encuentra(&orden[0], &entorno) {
            // `if not os.path.isfile(args[0]) and "/" in args[0]`; un archivo que no se puede ejecutar
            // lanzaría después, al arrancarlo.
            let falta = orden[0].contains('/') && !Path::new(&orden[0]).is_file();
            return Err(if falta {
                NoPreparado::NoArranca(Box::new(SinOrden {
                    motivo: format!("no existe el binario {}", orden[0]),
                    hardware,
                    ajustes,
                }))
            } else {
                NoPreparado::Deriva
            });
        }
        // Las cachés de MTPLX se resuelven aquí pero se crean al arrancar (`exec`/`lanzar`).
        let mtplx_caches = if motor == Motor::Mtplx {
            Some(comando::caches_mtplx(rutas, ident).ok_or(NoPreparado::Deriva)?)
        } else {
            None
        };
        Ok(Self {
            asiento,
            modelo: (motor, ident.to_owned(), puerto, home),
            preparada: None,
            orden,
            entorno,
            temporal,
            hardware,
            filtro,
            ajustes,
            mtplx_caches,
            avisos,
        })
    }

    /// Lo que dejaron los ajustes de la instancia.
    pub(super) const fn ajustes(&self) -> Option<&Aplicados> {
        self.ajustes.as_ref()
    }

    /// `reparto_en_arranque`: apunta su sitio en memoria junto a los demás modelos cargados y, si se
    /// ajusta para caber, rehace la orden y devuelve el motivo.
    pub(super) fn reservar(&mut self) -> Result<Option<String>, Deriva> {
        let reparto = self.asiento.apuntar()?.clone();
        let (motor, ident, puerto, home) = &self.modelo;
        let (rutas, instancia) = self.asiento.quien();
        let orden = comando::construir(
            *motor,
            rutas,
            ident,
            instancia,
            &reparto.spec,
            (*puerto, home),
        )
        .ok_or(Deriva)?;
        self.orden = orden.args;
        self.avisos = orden.avisos;
        for (clave, valor) in orden.variables {
            self.entorno.insert(clave.into(), valor.into());
        }
        self.preparada = Some(reparto.spec);
        Ok(reparto.cambio.and(reparto.motivo))
    }

    /// `volver_a_repartir(ident)` y, si al hacer sitio cambió lo que le toca, la orden preparada con
    /// ello. Falso si sigue valiendo la que había.
    pub(super) fn repasar(&mut self) -> bool {
        let Ok(reparto) = self.asiento.apuntar() else {
            let motivo = sin_reparto(&self.modelo.1);
            self.asiento.log(&motivo);
            return false;
        };
        if reparto.estado != Estado::Espera && self.preparada.as_ref() == Some(&reparto.spec) {
            return false;
        }
        if let Some(motivo) = self.reservar_sin_derivar() {
            self.asiento.log(&motivo);
        }
        self.avisar();
        true
    }

    /// [`reservar`](Self::reservar) cuando ya no se puede derivar: si falla, decide la guardia.
    pub(super) fn reservar_sin_derivar(&mut self) -> Option<String> {
        self.reservar()
            .unwrap_or_else(|_| Some(sin_reparto(&self.modelo.1)))
    }

    /// Su sitio junto a los demás modelos cargados.
    pub(super) const fn asiento(&mut self) -> &mut Asiento<'a> {
        &mut self.asiento
    }

    /// Escribe en stderr los avisos de `extra_args` retirados, uno por línea y después de los ajustes.
    pub(super) fn avisar(&self) {
        for linea in &self.avisos {
            aviso(linea);
        }
    }

    /// La orden del motor (`args`).
    pub(super) fn orden(&self) -> &[String] {
        &self.orden
    }

    /// Lo que se escribe justo antes de arrancar: el perfil del hardware que caducó y la carpeta de
    /// trabajo segura. `None` si la carpeta no se puede preparar (el original lanzaría).
    fn antes_de_arrancar(&mut self) -> Option<String> {
        self.guardar_hardware();
        cwd_seguro(&self.temporal)
    }

    /// Persiste el perfil en el momento en que Python lo hace, antes de liberar servicios.
    pub(super) fn guardar_hardware(&mut self) {
        if let Some((ruta, perfil)) = self.hardware.take() {
            hardware::guardar(&ruta, &perfil);
        }
    }

    /// `claves_motor.proteger`: el motor arranca con su clave, o cerrado a este Mac.
    fn proteger(&mut self) -> std::io::Result<()> {
        let (rutas, _) = self.asiento.quien();
        let quien = (self.modelo.0.nombre(), self.modelo.2);
        claves_motor::proteger(rutas, quien, &mut self.orden, &mut self.entorno)
    }

    /// `os.chdir(cwd_seguro)` y `os.execvpe`. Si la carpeta o el `exec` fallan, el original
    /// lanzaría: sale con 1.
    pub(super) fn exec(mut self) -> ! {
        let Some(carpeta) = self.antes_de_arrancar() else {
            aviso("mcode-servidor: no se pudo preparar la carpeta de trabajo segura");
            std::process::exit(1);
        };
        // Como `exec_backend` de Python: las cachés de MTPLX se crean aquí (tras la carpeta segura);
        // un fallo de confinamiento responde con el mensaje del ValueError y sale con 2.
        if let Some(caches) = &self.mtplx_caches
            && comando::crear_caches_mtplx(caches).is_err()
        {
            aviso(comando::MENSAJE_CACHES_MTPLX);
            std::process::exit(2);
        }
        if let Err(error) = self.proteger() {
            aviso(&error.to_string());
            std::process::exit(1);
        }
        if let Some(filtro) = &self.filtro
            && let Err(error) = redirigir_al_filtro(filtro, &carpeta)
        {
            aviso(&format!(
                "mcode-servidor: no se pudo arrancar el filtro de privacidad: {error}"
            ));
            std::process::exit(1);
        }
        let error = Command::new(&self.orden[0])
            .args(&self.orden[1..])
            .env_clear()
            .envs(self.entorno)
            .current_dir(&carpeta)
            .exec();
        aviso(&format!(
            "mcode-servidor: no se pudo arrancar {}: {error}",
            self.orden[0]
        ));
        std::process::exit(1);
    }

    /// `popen_backend(args, spec, logf)`: el motor en su propia sesión, con la salida y los errores
    /// al registro del backend y la carpeta de trabajo segura. Con filtro (`MOTORES_CON_FILTRO`),
    /// el filtro arranca antes en su propia sesión, escribe en el registro y lee de una tubería que
    /// recibe la salida del motor; termina cuando el motor la cierra, y un hilo lo recoge.
    pub(super) fn lanzar(
        mut self,
        registro: &std::fs::File,
    ) -> std::io::Result<std::process::Child> {
        let carpeta = self.antes_de_arrancar().ok_or_else(|| {
            std::io::Error::other("no se pudo preparar la carpeta de trabajo segura")
        })?;
        // Las cachés de MTPLX se crean al arrancar; un fallo de confinamiento propaga el mensaje.
        if let Some(caches) = &self.mtplx_caches {
            comando::crear_caches_mtplx(caches)?;
        }
        self.proteger()?;
        let (salida, errores) = match &self.filtro {
            None => (
                Stdio::from(registro.try_clone()?),
                Stdio::from(registro.try_clone()?),
            ),
            Some(filtro) => {
                let (lectura, escritura) = std::io::pipe()?;
                let mut orden = Command::new(&filtro[0]);
                orden
                    .args(&filtro[1..])
                    .env_remove(DIARIO_PUERTA)
                    .current_dir(&carpeta)
                    .stdin(lectura)
                    .stdout(registro.try_clone()?)
                    .stderr(registro.try_clone()?);
                let mut hijo = en_su_sesion(&mut orden).spawn()?;
                std::thread::spawn(move || hijo.wait());
                (Stdio::from(escritura.try_clone()?), Stdio::from(escritura))
            }
        };
        let mut orden = Command::new(&self.orden[0]);
        orden
            .args(&self.orden[1..])
            .env_clear()
            .envs(self.entorno)
            .current_dir(&carpeta)
            .stdout(salida)
            .stderr(errores);
        let hijo = en_su_sesion(&mut orden).spawn()?;
        // Sin vigía el modelo funciona igual: solo se pierde la garantía de que no quede huérfano.
        if let Err(error) = super::atado::atar(&hijo) {
            aviso(&format!(
                "mcode-servidor: el motor arranca sin vigía: {error}"
            ));
        }
        Ok(hijo)
    }
}

/// Lo que `comando_backend` rechaza por seguridad: un modelo cuyo código ejecutaría el motor y, con `mlx`,
/// un `mlx_lm` que lo ejecuta sin preguntar.
fn impide_arrancar(
    rutas: &RutasBrida,
    ident: &str,
    (motor, spec): (Motor, &Spec),
    home: &str,
) -> Option<String> {
    let entorno = rutas.entorno();
    if let Some(motivo) = codigo_modelo::motivo(entorno, ident, spec, home) {
        return Some(motivo);
    }
    let python = spec.get("python").and_then(Value::as_str)?;
    let python =
        expandir(python, home).filter(|p| motor == Motor::Mlx && Path::new(p).is_file())?;
    let carpeta = cwd_seguro(Path::new(rutas.tmp()))?;
    (!codigo_modelo::mlx_lm_pregunta(&python, &carpeta)).then(|| {
        let valores = [("modelo", ident)];
        idioma::texto("mlx_sin_motor", idioma::resolver(entorno), &valores)
    })
}

/// El hijo en su propia sesión (`start_new_session=True`) y sin la máscara de señales del servidor.
pub(super) fn en_su_sesion(orden: &mut Command) -> &mut Command {
    let preparar_hijo = || {
        // SAFETY: `setsid` no tiene precondiciones.
        if unsafe { libc::setsid() } == -1 {
            return Err(std::io::Error::last_os_error());
        }
        // El servidor del gestor bloquea SIGTERM en todos sus hilos para esperarlo con `sigwait`, y
        // el hijo heredaría esa máscara: no se podría parar con SIGTERM. En macOS `sigset_t` es una
        // máscara de bits y 0, el conjunto vacío.
        let vacio: libc::sigset_t = 0;
        // SAFETY: deja vacía la máscara de señales del hijo con un conjunto válido y propio.
        if unsafe {
            libc::pthread_sigmask(libc::SIG_SETMASK, &raw const vacio, std::ptr::null_mut())
        } != 0
        {
            return Err(std::io::Error::last_os_error());
        }
        Ok(())
    };
    // SAFETY: el cierre solo llama a `setsid` y `pthread_sigmask`, que son async-signal-safe y no
    // tocan memoria del padre.
    unsafe { orden.pre_exec(preparar_hijo) }
}

/// `{**os.environ, **(spec.get("entorno") or {})}` sin la variable de la puerta.
fn heredado(spec: &Spec) -> Option<BTreeMap<OsString, OsString>> {
    let mut entorno: BTreeMap<OsString, OsString> = std::env::vars_os().collect();
    entorno.remove(&OsString::from(DIARIO_PUERTA));
    match spec.get("entorno").filter(|e| json_py::verdadero(Some(e))) {
        None => {}
        Some(Value::Object(propio)) => {
            for (clave, valor) in propio {
                entorno.insert(clave.into(), valor.as_str()?.into());
            }
        }
        Some(_) => return None,
    }
    Some(entorno)
}

/// La parte de `exec_backend` para `MOTORES_CON_FILTRO`: el filtro arranca en su propia sesión con
/// el registro como salida y la tubería como entrada, y la salida de este proceso (y, tras el
/// `exec`, la del motor) pasa a la tubería. El filtro termina cuando el motor la cierra.
fn redirigir_al_filtro(filtro: &[String], carpeta: &str) -> std::io::Result<()> {
    let (lectura, escritura) = std::io::pipe()?;
    let mut orden = Command::new(&filtro[0]);
    orden
        .args(&filtro[1..])
        .env_remove(DIARIO_PUERTA)
        .current_dir(carpeta)
        .stdin(lectura);
    let nueva_sesion = || {
        // SAFETY: `setsid` no tiene precondiciones.
        if unsafe { libc::setsid() } == -1 {
            return Err(std::io::Error::last_os_error());
        }
        Ok(())
    };
    // SAFETY: el cierre solo llama a `setsid`, que es async-signal-safe y no toca memoria del padre.
    unsafe {
        orden.pre_exec(nueva_sesion);
    }
    orden.spawn()?;
    let fd = escritura.as_raw_fd();
    for destino in [1, 2] {
        // SAFETY: `fd` es un descriptor abierto de `escritura`, vivo hasta el final de la función.
        if unsafe { libc::dup2(fd, destino) } == -1 {
            return Err(std::io::Error::last_os_error());
        }
    }
    Ok(())
}

/// `rechazar_si_no_responde(spec)`: deriva si alguna pieza está en un almacenamiento que no responde.
fn rechazar_si_no_responde(spec: &Spec, home: &str) -> Option<()> {
    let cwd = std::env::current_dir().ok()?;
    let cwd = cwd.to_str()?;
    for clave in PIEZAS {
        if let Some(Value::String(valor)) = spec.get(*clave)
            && !valor.is_empty()
            && montajes::inaccesible(&expandir(valor, home)?, home, cwd)
        {
            return None;
        }
    }
    Some(())
}

/// `Gestor._spec_con_perfil`: el perfil activo del modelo (contexto, muestreo, plantilla y tope
/// de salida). `None` deriva.
/// El asiento de un modelo para preguntar si cabe, con la misma configuración con la que se cargaría, y la del catálogo de la que
/// sale. No prepara su orden ni toca nada.
pub(super) fn asiento_para<'a>(
    mundo: &Mundo<'a>,
    ajustes_instancia: &Map<String, Value>,
    ident: &str,
    spec: &Spec,
) -> Result<(Asiento<'a>, Spec), Deriva> {
    let base = con_perfil(mundo.rutas, ident, spec).ok_or(Deriva)?;
    let (hardware, _) = perfil_rendimiento_predeterminado(mundo.rutas)?;
    let presupuesto = Presupuesto::del_hardware(mundo.rutas, &hardware).ok_or(Deriva)?;
    let (pedida, _) = ajustes::aplicar(&base, ajustes_instancia, presupuesto).ok_or(Deriva)?;
    let asiento = Asiento::leer(
        *mundo,
        ident,
        (&pedida, base.clone()),
        ajustes_instancia,
        (0, presupuesto.gib()),
    )?;
    Ok((asiento, base))
}

fn con_perfil(rutas: &RutasBrida, ident: &str, spec: &Spec) -> Option<Spec> {
    let catalogo = estado::catalogo(rutas).ok()?;
    let base = match catalogo.get(ident) {
        Some(Value::Object(c)) if !c.is_empty() => c,
        _ => spec,
    };
    let p = perfiles::parametros_para(rutas, ident, base).ok()?;
    if !json_py::verdadero(p.get("activo")) {
        return Some(spec.clone());
    }
    let mut resultado = spec.clone();
    if let Some(Value::Number(n)) = p.get("contexto")
        && let Some(contexto) = n.as_i64().filter(|c| *c > 0)
    {
        let tope = [spec.get("contexto_max"), spec.get("contexto")]
            .into_iter()
            .flatten()
            .find(|v| json_py::verdadero(Some(v)));
        let tope = match tope {
            None => contexto,
            Some(Value::Number(t)) => t.as_i64()?,
            Some(_) => return None,
        };
        resultado.insert("contexto".into(), tope.min(contexto).into());
    }
    let mut muestreo = match spec.get("sampling").filter(|s| json_py::verdadero(Some(s))) {
        None => Map::new(),
        Some(Value::Object(m)) => m.clone(),
        Some(_) => return None,
    };
    for (clave, destino) in [
        ("temperatura", "temperature"),
        ("top_p", "top_p"),
        ("top_k", "top_k"),
        ("min_p", "min_p"),
        ("repeticion", "repetition_penalty"),
        ("presencia", "presence_penalty"),
        ("frecuencia", "frequency_penalty"),
    ] {
        if let Some(v) = p.get(clave).filter(|v| !v.is_null()) {
            muestreo.insert(destino.into(), v.clone());
        }
    }
    muestreo.retain(|_, v| !v.is_null());
    resultado.insert("sampling".into(), Value::Object(muestreo));
    if p.get("origen_plantilla").and_then(Value::as_str) == Some("usuario")
        && json_py::verdadero(p.get("plantilla"))
    {
        resultado.insert("origen_plantilla".into(), "usuario".into());
        resultado.insert("plantilla".into(), p.get("plantilla")?.clone());
    }
    if let Some(Value::Number(n)) = p.get("max_tokens")
        && let Some(max) = n.as_i64().filter(|m| *m > 0)
    {
        let contexto = match resultado
            .get("contexto")
            .filter(|c| json_py::verdadero(Some(c)))
        {
            None => max,
            Some(Value::Number(c)) => c.as_i64()?,
            Some(_) => return None,
        };
        resultado.insert("max_tokens".into(), max.min(contexto).into());
    }
    Some(resultado)
}

/// `perfil_rendimiento_en_arranque` con el perfil predeterminado, que no cambia la spec. Lee el
/// perfil del hardware como el original y lo devuelve con si caducó, para guardarlo antes del
/// `exec`; deriva con otro perfil activo.
fn perfil_rendimiento_predeterminado(
    rutas: &RutasBrida,
) -> Result<(Map<String, Value>, bool), Deriva> {
    let (hardware, nuevo) = hardware::leer(rutas).ok_or(Deriva)?;
    match hardware.get("ram_gib") {
        Some(v) if json_py::verdadero(Some(v)) && !v.is_number() => return Err(Deriva),
        _ => {}
    }
    let ruta = rutas.estado("perfil-rendimiento.json");
    let activo = match std::fs::read(&ruta) {
        Err(_) => None,
        Ok(bytes) => match String::from_utf8(bytes) {
            Err(_) => None,
            Ok(texto) => match serde_json::from_str::<Value>(&texto) {
                Ok(datos) => datos.get("perfil").cloned(),
                Err(_) => return Err(Deriva),
            },
        },
    };
    match activo.as_ref().and_then(Value::as_str) {
        Some("economico" | "maximo") => Err(Deriva),
        _ => Ok((hardware, nuevo)),
    }
}

/// Si `os.execvpe` encontraría `programa`: con barra, un archivo ejecutable; sin ella, en el
/// `PATH` del entorno nuevo.
fn se_encuentra(programa: &str, entorno: &BTreeMap<OsString, OsString>) -> bool {
    if programa.contains('/') {
        return brida_nucleo::util::es_ejecutable(Path::new(programa));
    }
    let path = entorno
        .get(&OsString::from("PATH"))
        .cloned()
        .unwrap_or_else(|| OsString::from("/bin:/usr/bin"));
    std::env::split_paths(&path).any(|d| brida_nucleo::util::es_ejecutable(&d.join(programa)))
}

/// `rutas.cwd_seguro()`: `BRIDA_TMP/cwd-seguro`, privada del usuario. `None` donde el original
/// lanzaría.
pub(crate) fn cwd_seguro(base: &Path) -> Option<String> {
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(base)
        .ok()?;
    // SAFETY: `getuid` no tiene precondiciones.
    let uid = unsafe { libc::getuid() };
    let info = std::fs::symlink_metadata(base).ok()?;
    if !info.is_dir() || info.uid() != uid || info.permissions().mode() & 0o022 != 0 {
        return None;
    }
    let destino = base.join("cwd-seguro");
    match std::fs::DirBuilder::new().mode(0o700).create(&destino) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(_) => return None,
    }
    let info = std::fs::symlink_metadata(&destino).ok()?;
    (info.is_dir() && info.uid() == uid && info.permissions().mode() & 0o777 == 0o700)
        .then(|| destino.to_str().map(str::to_owned))?
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_id_se_valida_como_la_expresion_del_original() {
        assert!(id_valido("qwen4-35b.a3b_q4"));
        for malo in ["", "Qwen", "-a", "a..b", "a/b", &"a".repeat(65)] {
            assert!(!id_valido(malo), "{malo}");
        }
        assert!(id_valido(&"a".repeat(64)));
    }

    #[test]
    fn filtro_privacidad_usa_biblioteca_y_sin_bytecode() {
        struct Limpiar(PathBuf);
        impl Drop for Limpiar {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("reloj")
            .as_nanos();
        let base =
            std::env::temp_dir().join(format!("brida-filtro-lib-{}-{nonce}", std::process::id()));
        std::fs::create_dir_all(&base).expect("crear base");
        let _limpiar = Limpiar(base.clone());
        let home = base.join("home");
        let tmp = base.join("tmp");
        let prueba = tmp.join("pruebas-gestor/caso");
        let datos = prueba.join("datos");
        let motor = base.join("motor.sh");
        for dir in [&home, &prueba, &datos] {
            std::fs::create_dir_all(dir).expect("crear dir");
        }
        std::fs::write(&motor, "#!/bin/sh\nexit 0\n").expect("crear motor");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let mut perms = std::fs::metadata(&motor).expect("meta").permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&motor, perms).expect("chmod");
        }
        let home_s = home.to_string_lossy().into_owned();
        let entorno = brida_nucleo::Entorno::nuevo(
            BTreeMap::from([
                ("HOME".to_owned(), home_s.clone()),
                ("BRIDA_TMP".to_owned(), tmp.to_string_lossy().into_owned()),
                (
                    "GESTOR_PRUEBA".to_owned(),
                    prueba.to_string_lossy().into_owned(),
                ),
                (
                    "GESTOR_PRUEBA_RAIZ".to_owned(),
                    datos.to_string_lossy().into_owned(),
                ),
            ]),
            home_s.clone(),
        )
        .con_backend(concat!(env!("CARGO_MANIFEST_DIR"), "/../.."));
        let rutas = RutasBrida::resolver(&entorno).expect("rutas");
        let mut spec = Map::new();
        spec.insert("motor".into(), Value::String("mlx-serve".into()));
        spec.insert(
            "binario".into(),
            Value::String(motor.to_string_lossy().into_owned()),
        );
        spec.insert("ruta".into(), Value::String(home_s));
        spec.insert("contexto".into(), Value::from(2048));
        let lib = raiz_backend(&rutas);
        let mundo = Mundo {
            rutas: &rutas,
            home: &home,
            catalogo: &Map::new(),
            instancia: "mcode",
        };
        let lanzar = Lanzamiento::preparar_o_motivo(
            (&mundo, &Map::new()),
            "m1",
            &spec,
            (Motor::MlxServe, 47003),
        )
        .ok()
        .expect("preparar mlx-serve");
        assert_eq!(
            lanzar.filtro.as_deref(),
            Some(
                [
                    python_control(&rutas),
                    "-I".to_owned(),
                    "-B".to_owned(),
                    format!("{lib}/gestor_modelos/privacidad.py"),
                    "--filtro".to_owned(),
                ]
                .as_slice()
            )
        );
    }
}
