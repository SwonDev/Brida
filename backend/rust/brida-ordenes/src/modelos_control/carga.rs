//! Las órdenes de carga de la barra (`modelos-control cargar|descargar|soltar|cerrar|liberar|
//! inkling|reposo`): encienden y apagan los servidores de modelos por launchd y por señales.
//!
//! Antes de cualquier efecto se comprueba todo lo que el original podría resolver de otra forma
//! (un catálogo, un registro de instancias o unas marcas de parada que solo Python lee igual, un
//! PID que solo `int()` entiende); si algo no encaja, la orden la responde él. Ya en marcha, donde
//! el original terminaría con una traza (un `ps` o un `launchctl` que no se pueden lanzar), aquí
//! se avisa en una línea con el mismo código 1.

use std::io::Write as _;
use std::process::ExitCode;
use std::thread;
use std::time::{Duration, SystemTime};

use brida_nucleo::motores::siempre_ultima;
use brida_nucleo::puertos::{self, Arranque, EnLaunchd};
use brida_nucleo::servicios::{self, CERROJO_ARRANQUE, Registro};
use brida_nucleo::tabla_procesos::OpcionesPs;
use brida_nucleo::{RutasBrida, convivencia, frases, idioma, json_py, libproc, panel};
use serde_json::{Map, Value, json};

use super::servidores::{
    self, Instancia, avisar, catalogo_imagen, dedicados_en_vuelo, modelo_de, nombre_dicho,
    nombre_visible, ocupado, pedir_json, propio, puerto, puerto_de_imagen, responde, salud,
    salud_o_tarda, servicio, servicio_activo, sueltos,
};
use super::{preparar, reposo};
use crate::http_local::{self, Peticion};
use crate::servidor::motivo::con_nombres;

/// El modelo del atajo `inkling on|off`.
const INKLING: &str = "inkling-2-mini";

/// Lo que el original dejaría como traza: se avisa en una línea y la orden sale con 1.
pub(super) struct Fallo(&'static str);

pub(super) type Resultado<T = ()> = Result<T, Fallo>;

/// Lo que comparten las órdenes: rutas, catálogo e instancias, leídos una vez.
pub(super) struct Barra {
    pub(super) rutas: RutasBrida,
    pub(super) catalogo: Map<String, Value>,
    instancias: Vec<Instancia>,
    pub(super) uid: libc::uid_t,
}

/// Responde una orden de carga o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let palabras: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    let orden = Orden::de(&palabras)?;
    let rutas = preparar(argumentos)?;
    if !servicios::paradas_fieles(&rutas) {
        return None;
    }
    // `cargar` y `reposo` no miran las instancias: un registro que solo el original lee no los
    // desvía.
    let instancias = match orden {
        Orden::Cargar(_) | Orden::Reposo(_) => Vec::new(),
        _ => servidores::instancias(&rutas)?,
    };
    let barra = Barra {
        catalogo: servidores::catalogo(&rutas)?,
        instancias,
        // SAFETY: `getuid` no tiene precondiciones y nunca falla.
        uid: unsafe { libc::getuid() },
        rutas,
    };
    if let Orden::Reposo(_) = orden {
        reposo::comprobar(&barra)?;
    }
    let resultado = match orden {
        Orden::Cargar(ident) => cargar(&barra, ident).map(|()| true),
        Orden::Descargar(ident) => descargar(&barra, ident).map(|()| true),
        Orden::Soltar(instancia) => soltar(&barra, instancia).map(|()| true),
        Orden::Cerrar(pid) => cerrar_suelto(&barra, pid),
        Orden::Liberar => liberar(&barra).map(|()| true),
        Orden::Reposo(minutos) => reposo::reposo(&barra, minutos).map(|()| true),
    };
    barra.rutas.limpiar_scratch_aislado();
    Some(resultado.map_or_else(
        |Fallo(motivo)| {
            let _ = writeln!(std::io::stderr().lock(), "modelos-control: {motivo}");
            ExitCode::FAILURE
        },
        // Lo que no se hizo ya lo ha dicho la orden: solo falta el código.
        |hecho| {
            if hecho {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        },
    ))
}

/// Las formas que responde este módulo, con las mismas condiciones que `main`.
enum Orden<'a> {
    Cargar(&'a str),
    Descargar(&'a str),
    Soltar(&'a str),
    Cerrar(i64),
    Liberar,
    Reposo(f64),
}

impl<'a> Orden<'a> {
    fn de(palabras: &[&'a str]) -> Option<Self> {
        let nombre = |texto: &'a str| Some(texto).filter(|t| !t.starts_with('-'));
        match *palabras {
            ["cargar", ident] => nombre(ident).map(Self::Cargar),
            ["descargar", ident] => nombre(ident).map(Self::Descargar),
            ["soltar", instancia] => nombre(instancia).map(Self::Soltar),
            ["cerrar", pid] => pid_de(pid).map(Self::Cerrar),
            ["liberar", "--todos"] => Some(Self::Liberar),
            ["reposo"] => Some(Self::Reposo(reposo::MINUTOS_DEFECTO)),
            ["reposo", texto] => reposo::minutos(texto).map(Self::Reposo),
            ["inkling", "on"] => Some(Self::Cargar(INKLING)),
            ["inkling", "off"] => Some(Self::Descargar(INKLING)),
            _ => None,
        }
    }
}

/// `int(texto)` para un PID escrito en cifras ASCII, con signo y espacios alrededor. Lo que
/// `int()` rechaza (el error de uso) o acepta de otra forma (`1_000`, cifras de otras escrituras)
/// lo responde el original.
fn pid_de(texto: &str) -> Option<i64> {
    let limpio = texto.trim();
    let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
    if cifras.is_empty() || !cifras.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    limpio.parse().ok()
}

/// Lo que la orden dice en texto, que la barra enseña tal cual, en el idioma de la persona.
fn decir(barra: &Barra, texto: &str) {
    let dicho = frases::dicho(barra.rutas.entorno(), texto);
    let _ = writeln!(std::io::stdout().lock(), "{dicho}");
}

/// `cargar(ident)`: enciende el servidor propio de un modelo y lo deja con el modelo en memoria.
fn cargar(barra: &Barra, ident: &str) -> Resultado {
    let Some(mut spec) = barra
        .catalogo
        .get(ident)
        .and_then(Value::as_object)
        .cloned()
    else {
        decir(barra, &format!("«{ident}» no está en el catálogo"));
        return Ok(());
    };
    let nombre = nombre_dicho(&barra.rutas, ident);
    if !propio(&spec) {
        decir(
            barra,
            &format!("{nombre} se carga solo cuando un programa lo usa"),
        );
        return Ok(());
    }
    let motivo = if servicio_activo(&spec) {
        None
    } else {
        arrancar(barra, (ident, &nombre), &mut spec)?
    };
    if let Some(motivo) = motivo {
        let nombre_de = |i: &str| nombre_visible(&barra.rutas, &barra.catalogo, i);
        decir(barra, &con_nombres(&motivo, nombre_de));
    } else {
        calentar(ident, &spec);
        panel::avisar(&barra.rutas, "modelo-cargado");
        decir(barra, &format!("{nombre} encendido"));
    }
    Ok(())
}

/// El arranque bajo el cerrojo del servicio, que cubre también la espera a que responda: el
/// sincronizador no le hace `bootout` mientras arranca. Si otro arranque o una recarga lo tienen,
/// se espera su respuesta. Devuelve por qué no se encendió, si no lo hizo.
fn arrancar(
    barra: &Barra,
    (ident, nombre): (&str, &str),
    spec: &mut Map<String, Value>,
) -> Resultado<Option<String>> {
    let desde = SystemTime::now();
    let etiqueta = servicio(spec).to_owned();
    let cerrojo = servicios::cerrojo_servicio(&barra.rutas, &etiqueta, CERROJO_ARRANQUE)
        .map_err(|_| Fallo("no se pudo tomar el cerrojo del servicio"))?;
    if cerrojo.is_none() {
        decir(
            barra,
            &format!("{nombre}: otro arranque o recarga en curso; espero su respuesta"),
        );
        return Ok(esperar_activo(&barra.rutas, (ident, nombre), spec, desde));
    }
    // El que ya está en marcha y tarda en contestar no se enciende: se le espera.
    let en_marcha = matches!(puertos::en_launchd(&etiqueta), EnLaunchd::Vivo(pid)
        if puerto(spec).and_then(|p| u16::try_from(p).ok())
            .is_some_and(|p| libproc::escucha_el_proceso(p, pid) == Ok(true)));
    if !en_marcha {
        kickstart(barra, &etiqueta)?;
    }
    let mut motivo = esperar_activo(&barra.rutas, (ident, nombre), spec, desde);
    // Si lo que falta es sitio, la versión de su motor no tiene la culpa.
    if !en_marcha
        && motivo.is_some()
        && convivencia::espera_desde(&barra.rutas, ident, desde).is_none()
    {
        let motor = spec
            .get("motor")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        let destino = format!("gui/{}/{etiqueta}", barra.uid);
        let anterior = siempre_ultima::recuperar(&barra.rutas, &motor, || {
            let ahora = SystemTime::now();
            launchctl(&["kickstart", "-k", &destino]).is_ok_and(|s| s.codigo == Some(0))
                && esperar_activo(&barra.rutas, (ident, nombre), spec, ahora).is_none()
        });
        if anterior {
            motivo = None;
        }
    }
    drop(cerrojo);
    Ok(motivo)
}

/// `kickstart(servicio)`: espera a que acabe un cierre en curso, lo arranca y, si launchd lo
/// acepta, olvida la parada deliberada (todo arranque pedido la olvida).
fn kickstart(barra: &Barra, etiqueta: &str) -> Resultado {
    for _ in 0..60 {
        if !corriendo(etiqueta) {
            break;
        }
        thread::sleep(Duration::from_millis(500));
    }
    let destino = format!("gui/{}/{etiqueta}", barra.uid);
    let lanzar = || Ok(launchctl(&["kickstart", &destino])?.codigo == Some(0));
    let aceptado = lanzar()?
        || (servicios::registrar_si_falta(&barra.rutas, barra.uid, etiqueta)
            .map_err(|_| Fallo("no se pudo registrar el servicio"))?
            == Registro::Hecho
            && lanzar()?);
    if aceptado {
        servicios::olvidar_parada_deliberada(&barra.rutas, etiqueta)
            .map_err(|_| Fallo("no se pudo olvidar la parada deliberada"))?;
    }
    Ok(())
}

/// `_esperar_activo(ident, spec, desde)`: hasta `espera_s` segundos (240 por omisión) a que responda; `None` si lo hace y,
/// si no, por qué. Lo dice en cuanto se sabe: el servicio publica su motivo antes de salir, y `desde` es cuándo se empezó
/// a encender. Si al arrancar cambia de puerto, `spec` queda con el nuevo.
fn esperar_activo(
    rutas: &RutasBrida,
    (ident, nombre): (&str, &str),
    spec: &mut Map<String, Value>,
    desde: SystemTime,
) -> Option<String> {
    let etiqueta = servicio(spec).to_owned();
    let mut arranque = Arranque::default();
    for _ in 0..espera(spec) {
        if let Some(puerto) = puertos::vigente(rutas, ident) {
            spec.insert("puerto".to_owned(), puerto.into());
        }
        if servicio_activo(spec) {
            return None;
        }
        let cerrado = arranque.cerrado(&etiqueta);
        if let Some(motivo) = convivencia::espera_desde(rutas, ident, desde) {
            return Some(motivo);
        }
        if cerrado {
            let codigo = idioma::resolver(rutas.entorno());
            return Some(idioma::texto(
                "modelo_se_cierra",
                codigo,
                &[("modelo", ident)],
            ));
        }
        thread::sleep(Duration::from_secs(1));
    }
    Some(format!("{nombre} no respondió a tiempo"))
}

/// `int(spec.get("espera_s") or 240)`.
fn espera(spec: &Map<String, Value>) -> u64 {
    let valor = spec.get("espera_s").filter(|v| json_py::verdadero(Some(v)));
    let Some(segundos) = valor.and_then(Value::as_f64) else {
        return 240;
    };
    format!("{:.0}", segundos.trunc()).parse().unwrap_or(0)
}

/// `calentar(ident, spec)`: una petición mínima para que el modelo quede de verdad en memoria
/// (oMLX y MLX lo cargan con la primera petición). La respuesta no importa.
fn calentar(ident: &str, spec: &Map<String, Value>) {
    let Some(puerto) = puerto(spec).and_then(|p| u16::try_from(p).ok()) else {
        return;
    };
    let modelo = if spec.get("motor").and_then(Value::as_str) == Some("mlx") {
        "default_model"
    } else {
        ident
    };
    let cuerpo =
        json!({"model": modelo, "messages": [{"role": "user", "content": "."}], "max_tokens": 1});
    let cuerpo = json_py::a_ascii(&json_py::volcar(&cuerpo));
    let peticion = Peticion {
        metodo: "POST",
        ruta: "/v1/chat/completions",
        plazo: Duration::from_secs(600),
        cabeceras: &[("Content-Type", "application/json")],
        cuerpo: cuerpo.as_bytes(),
    };
    let _ = http_local::pedir(puerto, &peticion);
}

/// `descargar(ident)`: lo suelta de todas las instancias que lo tengan y apaga su servidor propio,
/// marcando la parada como deliberada.
fn descargar(barra: &Barra, ident: &str) -> Resultado {
    let vacio = Map::new();
    let spec = barra
        .catalogo
        .get(ident)
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    for instancia in &barra.instancias {
        if modelo_de(salud(instancia.puerto).as_ref()) == Some(ident) {
            avisar(instancia.puerto, "/descargar", Duration::from_secs(60));
        }
    }
    if propio(spec) && !parar_servicio(barra, spec, Parada::Deliberada)? {
        return Ok(());
    }
    decir(
        barra,
        &format!("{} descargado", nombre_dicho(&barra.rutas, ident)),
    );
    Ok(())
}

/// `soltar(instancia)`: un harness se cierra; su instancia suelta lo suyo y se apagan los
/// servidores propios que ya no use ninguna otra.
fn soltar(barra: &Barra, nombre: &str) -> Resultado {
    if let Some(instancia) = barra.instancias.iter().find(|i| i.nombre == nombre) {
        avisar(instancia.puerto, "/descargar", Duration::from_secs(60));
    }
    let mut en_uso: Vec<String> = Vec::new();
    for instancia in &barra.instancias {
        // La que escucha y no contesta puede estar usando cualquiera: ya los apagará el reposo.
        let Ok(h) = salud_o_tarda(instancia.puerto) else {
            return Ok(());
        };
        if instancia.nombre != nombre {
            en_uso.extend(
                modelo_de(h.as_ref())
                    .filter(|m| !m.is_empty())
                    .map(str::to_owned),
            );
        }
        // Un chat en curso por el servidor dedicado sigue aunque su instancia suelte el
        // modelo, también el de la instancia que se cierra.
        en_uso.extend(dedicados_en_vuelo(h.as_ref()));
    }
    for (ident, spec) in &barra.catalogo {
        let Some(spec) = spec.as_object() else {
            continue;
        };
        if propio(spec) && !en_uso.contains(ident) && servicio_activo(spec) && !ocupado(spec) {
            parar_servicio(barra, spec, Parada::Automatica)?;
            decir(
                barra,
                &format!(
                    "{} descargado (ya nadie lo usa)",
                    nombre_dicho(&barra.rutas, ident)
                ),
            );
        }
    }
    Ok(())
}

/// `cerrar_suelto(pid)`: la lista del menú puede tener un minuto y un PID se reutiliza, así que
/// solo se cierra si ahora sigue siendo un servidor de modelos suelto. Devuelve si lo cerró.
fn cerrar_suelto(barra: &Barra, pid: i64) -> Resultado<bool> {
    let sueltos = sueltos(&barra.rutas, &barra.catalogo, &barra.instancias).ok_or(SIN_PS)?;
    if !sueltos.contains(&pid) {
        decir(
            barra,
            "Ese proceso ya no es un servidor de modelos suelto: no lo cierro",
        );
        return Ok(false);
    }
    cerrar(pid);
    decir(barra, "Proceso cerrado");
    Ok(true)
}

/// `liberar()`: descarga todos los modelos, también los de imagen, y cierra los residuos.
fn liberar(barra: &Barra) -> Resultado {
    for ident in barra.catalogo.keys() {
        descargar(barra, ident)?;
    }
    descargar_imagenes(barra)?;
    for pid in sueltos(&barra.rutas, &barra.catalogo, &barra.instancias).ok_or(SIN_PS)? {
        cerrar(pid);
    }
    decir(barra, "Memoria liberada: no queda ningún modelo cargado");
    Ok(())
}

/// Los modelos de imagen encendidos se apagan (`imagen.descargar`). Lo que en el original lanza
/// dentro de ese bloque se traga: aquí, simplemente se deja de recorrer.
fn descargar_imagenes(barra: &Barra) -> Resultado {
    let Some(modelos) = catalogo_imagen(&barra.rutas) else {
        return Ok(());
    };
    let mut ids: Vec<&String> = modelos.keys().collect();
    ids.sort();
    let mut encendidos = Vec::new();
    for ident in ids {
        let Some(m) = modelos.get(ident) else {
            continue;
        };
        let origen = m.get("origen");
        if json_py::verdadero(origen) && !origen.is_some_and(Value::is_object) {
            return Ok(());
        }
        match imagen_activa(m) {
            Some(true) => encendidos.push(ident),
            Some(false) => {}
            None => return Ok(()),
        }
    }
    for ident in encendidos {
        let Some(etiqueta) = modelos.get(ident).and_then(|m| m.get("servicio")) else {
            return Ok(());
        };
        if let Some(etiqueta) = etiqueta.as_str() {
            launchctl(&["kill", "TERM", &format!("gui/{}/{etiqueta}", barra.uid)])?;
        }
    }
    Ok(())
}

/// `imagen.activo(m)`: escucha en su puerto y `/v1/models` lista algo. `None` si el original
/// lanzaría (un puerto que no es un entero de 16 bits, una respuesta que no es un objeto).
pub(super) fn imagen_activa(modelo: &Value) -> Option<bool> {
    let puerto = puerto_de_imagen(modelo)?;
    if puerto == 0 {
        return Some(false);
    }
    let puerto = u16::try_from(puerto).ok()?;
    let direccion = std::net::SocketAddr::from(([127, 0, 0, 1], puerto));
    if std::net::TcpStream::connect_timeout(&direccion, Duration::from_millis(50)).is_err() {
        return Some(false);
    }
    match pedir_json(i64::from(puerto), "/v1/models", Duration::from_secs(2)) {
        None => Some(false),
        Some(Value::Object(respuesta)) => Some(json_py::verdadero(respuesta.get("data"))),
        Some(otro) => (!json_py::verdadero(Some(&otro))).then_some(false),
    }
}

const SIN_PS: Fallo = Fallo("no se pudo leer la tabla de procesos");
const SIN_LAUNCHD: Fallo = Fallo(
    "macOS no contesta y no se sabe si el modelo se ha apagado; vuelve a intentarlo en un momento",
);

/// Quién apaga un servicio: el usuario a propósito (descargar) o un automatismo (soltar, reposo).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Parada {
    Deliberada,
    Automatica,
}

/// `parar_servicio(servicio, puerto, marcar, motor)`: apaga el servicio de `spec` sin dejar residuos. `marcar`
/// (descargar) deja antes la parada deliberada; soltar y el reposo son automáticos y no marcan.
pub(super) fn parar_servicio(
    barra: &Barra,
    spec: &Map<String, Value>,
    parada: Parada,
) -> Resultado<bool> {
    let resultado = apagar_servicio(barra, spec, parada);
    // La app y la barra releen los modelos en cuanto este ya no está.
    panel::avisar(&barra.rutas, "modelo-descargado");
    resultado
}

fn apagar_servicio(barra: &Barra, spec: &Map<String, Value>, parada: Parada) -> Resultado<bool> {
    let (etiqueta, puerto) = (servicio(spec), puerto(spec));
    if parada == Parada::Deliberada {
        servicios::marcar_parada_deliberada(&barra.rutas, etiqueta)
            .map_err(|_| Fallo("no se pudo guardar la parada deliberada"))?;
    }
    launchctl(&["kill", "TERM", &format!("gui/{}/{etiqueta}", barra.uid)])?;
    for _ in 0..40 {
        if !responde(spec, Duration::from_secs(1)) {
            break;
        }
        thread::sleep(Duration::from_millis(500));
    }
    // Sin residuos: si algo sigue escuchando en su puerto, se cierra.
    let restos = servidores::servidores(&barra.rutas, &OpcionesPs::default()).unwrap_or_default();
    for s in restos {
        if puerto.is_some_and(|p| s.puertos.contains(&p)) {
            cerrar(s.pid);
        }
    }
    // Un apagado atascado deja el proceso vivo sin puerto: se cierra el árbol del servicio.
    for _ in 0..20 {
        if !corriendo(etiqueta) {
            return Ok(true);
        }
        thread::sleep(Duration::from_millis(500));
    }
    match puertos::en_launchd_con_calma(etiqueta) {
        EnLaunchd::Vivo(lanzador) => {
            for hijo in libproc::hijos(lanzador) {
                cerrar(hijo);
            }
            cerrar(lanzador);
        }
        EnLaunchd::Parado | EnLaunchd::Desconocido => {}
        // Puede seguir en marcha: no se dice que se ha apagado.
        EnLaunchd::SinRespuesta => return Err(SIN_LAUNCHD),
    }
    Ok(true)
}

/// `launchctl <argumentos>`; no poder lanzarlo es la traza del original.
pub(super) fn launchctl(argumentos: &[&str]) -> Resultado<brida_nucleo::Salida> {
    brida_nucleo::ejecutar("launchctl", argumentos, 1024 * 1024)
        .map_err(|_| Fallo("no se pudo ejecutar launchctl"))
}

/// `corriendo(servicio)`: si launchd tiene su proceso en marcha. Si no contesta, puede tenerlo.
fn corriendo(etiqueta: &str) -> bool {
    !matches!(
        puertos::en_launchd(etiqueta),
        EnLaunchd::Parado | EnLaunchd::Desconocido
    )
}

/// `cerrar(pid)`: TERM y hasta seis segundos de espera; si sigue vivo, KILL y dos más. Nunca
/// señala un PID que no sea positivo (eso iría a un grupo de procesos).
fn cerrar(pid: i64) {
    let Some(pid) = libc::pid_t::try_from(pid).ok().filter(|p| *p > 0) else {
        return;
    };
    for (senal, segundos) in [(libc::SIGTERM, 6), (libc::SIGKILL, 2)] {
        // SAFETY: `kill` recibe un PID positivo y una señal constante.
        if unsafe { libc::kill(pid, senal) } != 0 {
            return;
        }
        for _ in 0..segundos * 4 {
            // SAFETY: la señal 0 solo comprueba que el proceso existe.
            if unsafe { libc::kill(pid, 0) } != 0 {
                return;
            }
            thread::sleep(Duration::from_millis(250));
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_pid_se_lee_como_int_o_lo_responde_el_original() {
        assert_eq!(pid_de(" 42 "), Some(42));
        assert_eq!(pid_de("+7"), Some(7));
        assert_eq!(pid_de("-3"), Some(-3));
        assert_eq!(pid_de("abc"), None, "error de uso: lo responde el original");
        assert_eq!(pid_de("1_0"), None, "int() lo acepta de otra forma");
        assert_eq!(pid_de(""), None);
    }

    #[test]
    fn solo_se_responden_las_formas_que_main_atiende() {
        assert!(matches!(
            Orden::de(&["cargar", "a"]),
            Some(Orden::Cargar("a"))
        ));
        assert!(matches!(
            Orden::de(&["inkling", "off"]),
            Some(Orden::Descargar(INKLING))
        ));
        assert!(Orden::de(&["cargar", "--json"]).is_none());
        assert!(Orden::de(&["liberar"]).is_none(), "liberar exige --todos");
        // El permiso de la persona llega por la entrada estándar: lo mira el original.
        assert!(Orden::de(&["descargar", "a", "--json-stdin"]).is_none());
        assert!(Orden::de(&["soltar", "a", "b"]).is_none());
    }

    #[test]
    fn cerrar_lo_que_ya_no_es_un_servidor_suelto_no_cuenta_como_hecho() {
        let base = std::env::temp_dir().join(format!("brida-prueba-cerrar-{}", std::process::id()));
        let raiz = base.to_str().unwrap().to_owned();
        let prueba = format!("{raiz}/btmp/pruebas-gestor/p");
        std::fs::create_dir_all(format!("{prueba}/datos")).unwrap();
        std::fs::create_dir_all(format!("{raiz}/home")).unwrap();
        let vars = std::collections::BTreeMap::from([
            ("HOME".to_owned(), format!("{raiz}/home")),
            ("BRIDA_TMP".to_owned(), format!("{raiz}/btmp")),
            ("GESTOR_PRUEBA".to_owned(), prueba.clone()),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos")),
        ]);
        let entorno = brida_nucleo::Entorno::nuevo(vars, format!("{raiz}/home"));
        let barra = Barra {
            rutas: RutasBrida::resolver(&entorno).unwrap(),
            catalogo: Map::new(),
            instancias: Vec::new(),
            uid: 501,
        };
        // El propio proceso de la prueba existe, pero no es un servidor de modelos.
        let propio = i64::from(std::process::id());
        assert!(matches!(cerrar_suelto(&barra, propio), Ok(false)));
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn nunca_se_senala_un_pid_que_no_sea_positivo() {
        // `kill(0, …)` iría al grupo de procesos de la prueba: si `cerrar` lo hiciera, este
        // proceso recibiría TERM y la prueba no terminaría.
        cerrar(0);
        cerrar(-1);
        cerrar(i64::MAX);
    }
}
