//! `instalar` de `motores.py`: instala o actualiza un motor de gestión «registro». Descarga (o
//! crea el entorno) en una etapa, lo prueba de verdad y solo con «ok» lo pasa a su carpeta, lo
//! activa bajo el cerrojo de vetos y lo anota; después retira las versiones viejas que no usa
//! ningún proceso.

use std::collections::BTreeSet;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::time::Duration;

use serde_json::{Map, Value};

use super::binario::preparar_binario;
use super::decisiones;
use super::deteccion::{binario_instalado, carpeta, exigir_destino};
use super::entorno_python::instalar_entorno;
use super::error::ErrorMotor;
use super::estado::{
    OrigenRehabilitacion, UsoCandado, anotar_malo, asegurar_vetos, meta_propio,
    rehabilitar_interno, restaurar_pin, ruta_candado_vetos, ruta_instalados, version_verificada,
    versiones_malas, versiones_propias, vetada, veto_cve,
};
use super::externo::OrdenExterna;
use super::instalacion::{
    activar, exigir_congelada, exigir_requisitos, foto_enlaces, huella_destino, limpiar,
    restaurar_enlaces, revertir_pin_si_toca,
};
use super::instalar::{
    Contexto, ayuda, es_entorno_python, exigir_firma, fase_motor, origen_de, texto_de,
};
use super::legado::adoptar_legado;
use super::paquete::{descargar, extraer_paquete, verificar_atestacion_github};
use super::red::Consultas;
use super::versiones::{
    ModoCanal, canal_movil, clave_version, es_commit, estable_o_compilacion, exigir_pin_release,
    nombre_etiqueta, nombre_seguro, sin_v,
};
use crate::json_py::verdadero;
use crate::{Cerrojo, posix, util};

/// Qué hacer con la versión si su prueba falla.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SiFalla {
    /// El actualizador: el modelo de la prueba ya funcionaba con la versión instalada, así que el
    /// fallo es de la versión nueva y queda anotada como mala.
    MarcarMala,
    /// Una primera instalación: el fallo puede ser del modelo y no del motor.
    NoMarcar,
}

/// La prueba real del binario: `(estado, detalle)` con `ok`, `aplazada`, `rechazada` u otro.
pub type Probar<'a> = &'a dyn Fn(&str) -> (String, String);

/// Lo que se pide instalar.
pub struct Pedido<'a> {
    /// El motor.
    pub ident: &'a str,
    /// La versión a instalar; `None` (o vacía) pide la última del canal estable.
    pub version: Option<&'a Map<String, Value>>,
    /// La prueba que decide si se activa.
    pub probar: Probar<'a>,
    /// Qué hacer con la versión si la prueba falla.
    pub si_falla: SiFalla,
    /// El corte de fecha de las dependencias si la versión no trae el suyo
    /// (`%Y-%m-%dT%H:%M:%SZ`, normalmente el de ahora).
    pub corte_por_defecto: &'a str,
    /// Vuelve a instalar entera la versión que ya está (le falta una dependencia); la carpeta
    /// averiada solo se retira cuando la nueva pasa la prueba y se activa.
    pub rehacer: bool,
    /// Lo pide la persona: es lo único que instala un motor que ella desinstaló.
    pub persona: bool,
}

impl std::fmt::Debug for Pedido<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Pedido")
            .field("ident", &self.ident)
            .field("version", &self.version)
            .field("si_falla", &self.si_falla)
            .field("corte_por_defecto", &self.corte_por_defecto)
            .field("rehacer", &self.rehacer)
            .finish_non_exhaustive()
    }
}

/// El corte de fecha de ahora, en UTC.
pub fn corte_de_ahora() -> String {
    jiff::Timestamp::now()
        .strftime("%Y-%m-%dT%H:%M:%SZ")
        .to_string()
}

/// Borra una carpeta al soltarse salvo que se desarme: la etapa si algo falla antes de moverla y
/// la carpeta definitiva si falla su activación (si quedara, bloquearía los intentos siguientes
/// como si fuera ajena). Con `anterior`, repone en su sitio la carpeta que se apartó.
struct Guarda<'r> {
    ruta: &'r str,
    anterior: Option<&'r str>,
    armada: bool,
}

impl<'r> Guarda<'r> {
    const fn new(ruta: &'r str) -> Self {
        Self {
            ruta,
            anterior: None,
            armada: true,
        }
    }

    const fn desarmar(&mut self) {
        self.armada = false;
    }
}

impl Drop for Guarda<'_> {
    fn drop(&mut self) {
        if self.armada {
            let _ = std::fs::remove_dir_all(self.ruta);
            if let Some(anterior) = self.anterior.filter(|a| posix::es_directorio(a)) {
                let _ = std::fs::rename(anterior, self.ruta);
            }
        }
    }
}

/// Dónde se instala una versión.
struct Lugar {
    base: String,
    final_: String,
    etapa: String,
}

fn sistema(e: &std::io::Error) -> ErrorMotor {
    ErrorMotor::sistema(format!("OSError: {e}"))
}

fn falta(clave: &str) -> ErrorMotor {
    ErrorMotor::sistema(format!("KeyError: '{clave}'"))
}

/// `info[clave]` como texto (en el original, una clave que falta o no es texto rompe).
fn campo<'i>(info: &'i Map<String, Value>, clave: &str) -> Result<&'i str, ErrorMotor> {
    info.get(clave)
        .ok_or_else(|| falta(clave))?
        .as_str()
        .ok_or_else(|| ErrorMotor::sistema(format!("TypeError: {clave}")))
}

fn nombre<'m>(m: &'m Map<String, Value>, ident: &'m str) -> &'m str {
    m.get("nombre").and_then(Value::as_str).unwrap_or(ident)
}

fn resultado(version: &str, ruta: String, detalle: &str) -> Map<String, Value> {
    let mut r = Map::new();
    r.insert("version".to_owned(), Value::from(version));
    r.insert("ruta".to_owned(), Value::from(ruta));
    r.insert("detalle".to_owned(), Value::from(detalle));
    r
}

fn tomar_candado(ctx: &Contexto<'_>) -> Result<Cerrojo, ErrorMotor> {
    Cerrojo::tomar(Path::new(&ruta_candado_vetos(ctx.rutas)))
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))
}

/// El motor del registro, si se instala desde él.
fn admitido<'r>(
    reg: &'r Map<String, Value>,
    ident: &str,
) -> Result<&'r Map<String, Value>, ErrorMotor> {
    reg.get(ident)
        .and_then(Value::as_object)
        .filter(|m| texto_de(m, "gestion") == "registro")
        .ok_or_else(|| ErrorMotor::sin_motor(format!("«{ident}» no se instala desde el registro")))
}

/// Un motor bloqueado no se instala sin la decisión de la persona. Instalar una versión que ella
/// decidió usar pese a su veto sigue en el original.
fn exigir_sin_frenos(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    m: &Map<String, Value>,
    ident: &str,
    version: &str,
) -> Result<(), ErrorMotor> {
    if decisiones::vigente(ctx.rutas, ident, version) {
        return Err(ErrorMotor::no_portado(format!(
            "instalar {ident} {version} por decisión de la persona"
        )));
    }
    exigir_desbloqueado(reg, m, ident)
}

/// El bloqueo del registro impide instalar el motor.
fn exigir_desbloqueado(
    reg: &Map<String, Value>,
    m: &Map<String, Value>,
    ident: &str,
) -> Result<(), ErrorMotor> {
    let Some(bloqueo) = decisiones::bloqueo_vigente(reg, ident) else {
        return Ok(());
    };
    let issue = bloqueo.get("issue").map_or_else(
        || "su fallo".to_owned(),
        |v| v.as_str().map_or_else(|| v.to_string(), str::to_owned),
    );
    Err(ErrorMotor::sin_motor(format!(
        "{} está bloqueado hasta que el fabricante corrija {issue}",
        nombre(m, ident)
    )))
}

/// `instalar(ident, probar, version, al_progreso, marcar_mala)`: instala (o actualiza) un motor
/// de gestión «registro». Solo con la prueba en «ok» se activa. Devuelve `{version, ruta,
/// detalle}` (y `rehabilitada` si reprobó una versión vetada).
///
/// # Errors
///
/// `SinMotor` si no procede; `Aplazada` si la prueba no se pudo hacer ahora; `VetosIlegibles` si
/// los vetos no son fiables; `Red` o [`ErrorMotor::Sistema`] si falla la red o el disco.
pub fn instalar(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    pedido: &Pedido<'_>,
) -> Result<Map<String, Value>, ErrorMotor> {
    let ident = pedido.ident;
    let m = admitido(reg, ident)?;
    if !pedido.persona {
        super::desinstalados::exigir_no_desinstalado(ctx.rutas, reg, ident)?;
    }
    exigir_requisitos(m, ctx.plataforma)?;
    if decisiones::de(ctx.rutas, ident).is_empty() {
        // Sin nada decidido no hace falta consultar la red para saber que está bloqueado.
        exigir_desbloqueado(reg, m, ident)?;
    }
    let info = match pedido.version {
        Some(v) if !v.is_empty() => v.clone(),
        _ => Consultas::new(ctx.rutas, reg, ctx.red).ultima_version(ident, ModoCanal::Estable)?,
    };
    let version = campo(&info, "version")?;
    exigir_sin_frenos(ctx, reg, m, ident, version)?;
    exigir_congelada(ctx.rutas, ident, m, &info)?;
    exigir_pin_release(m, &info)?;
    nombre_seguro(version, "nombre de versión")?;
    nombre_seguro(campo(&info, "asset")?, "nombre de archivo")?;
    let base = carpeta(ctx.rutas, reg, ident)?;
    exigir_destino(
        ctx.rutas,
        reg,
        ident,
        "los runtimes dedicados solo se instalan allí; no se instala en ~",
    )?;
    if !pedido.persona
        && let Some(motivo) = super::procedencia::motivo_de(ctx.rutas, reg, ident)?
    {
        return Err(ErrorMotor::sin_motor(motivo));
    }
    let final_ = posix::unir(&base, &[version]);
    if let Some(cve) = veto_cve(ctx.rutas, reg, ident, version)? {
        let motivo = cve
            .get("motivo")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("CVE");
        return Err(ErrorMotor::sin_motor(format!(
            "{} {version} está vetada por seguridad ({motivo}); actualiza el motor, no se reinstala esta versión",
            nombre(m, ident)
        )));
    }
    let lugar = Lugar {
        etapa: format!("{final_}.incoming"),
        final_,
        base,
    };
    let propia = versiones_propias(ctx.rutas, ident)
        .iter()
        .any(|v| v == version);
    if propia && !pedido.rehacer && posix::es_archivo(&binario_instalado(m, &lugar.final_)) {
        return ya_instalada(ctx, reg, m, pedido, version, &lugar);
    }
    if posix::existe_sin_seguir(&lugar.final_) && !(propia && pedido.rehacer) {
        return carpeta_ajena(ctx, reg, ident, version, &lugar.base);
    }
    let fase = fase_motor(ctx, reg, ident, None)?;
    std::fs::create_dir_all(&lugar.base).map_err(|e| sistema(&e))?;
    if posix::es_directorio(&lugar.etapa) {
        // Restos de un intento anterior: solo nuestra carpeta de etapa.
        std::fs::remove_dir_all(&lugar.etapa).map_err(|e| sistema(&e))?;
    }
    std::fs::create_dir(&lugar.etapa).map_err(|e| sistema(&e))?;
    instalar_en_etapa(&fase, reg, m, &info, &lugar, pedido)
}

/// La carpeta de la versión ya existe sin ser propia: si es la activa que dejó un actualizador
/// legado, se adopta tras verificarla; si no, no se toca.
fn carpeta_ajena(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    base: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let activa = posix::unir(base, &["actual"]);
    if std::fs::read_link(&activa).is_ok_and(|r| r == Path::new(version))
        && let Some(adoptada) = adoptar_legado(ctx, reg, ident)?
    {
        return Ok(adoptada);
    }
    Err(ErrorMotor::sin_motor(format!(
        "ya hay una carpeta «{version}» en {base} que no instaló este registro; no la toco"
    )))
}

/// La versión ya la instaló y verificó este registro. Si está vetada no se vuelve a enlazar sin
/// humo: se prueba y solo entonces se activa y se rehabilita, todo bajo el mismo cerrojo y con el
/// destino que pasó la prueba.
fn ya_instalada(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    m: &Map<String, Value>,
    pedido: &Pedido<'_>,
    version: &str,
    lugar: &Lugar,
) -> Result<Map<String, Value>, ErrorMotor> {
    let (rutas, ident) = (ctx.rutas, pedido.ident);
    if !vetada(
        rutas,
        reg,
        version,
        &versiones_malas(rutas, ident)?,
        Some(ident),
    )? {
        activar(rutas, reg, ident, version, None, None, UsoCandado::Tomar)?;
        let ruta = binario_instalado(m, &posix::unir(&lugar.base, &["actual"]));
        return Ok(resultado(version, ruta, "ya estaba"));
    }
    let ruta = binario_instalado(m, &lugar.final_);
    let veto_previo = meta_propio(rutas, reg, ident, version)?;
    let huella = huella_destino(rutas, reg, ident, version)?;
    let (estado, detalle) = (pedido.probar)(&ruta);
    let nombre = nombre(m, ident);
    if estado == "aplazada" {
        return Err(ErrorMotor::aplazada(format!(
            "{nombre} {version}: prueba aplazada ({detalle})"
        )));
    }
    if estado != "ok" {
        let motivo = format!("la reprueba falló: {detalle}");
        anotar_malo(rutas, reg, ident, version, Some(&motivo), "version")?;
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: la prueba no pasó ({detalle})"
        )));
    }
    let _candado = tomar_candado(ctx)?;
    // El veto de seguridad se vuelve a mirar bajo el cerrojo: si apareció durante el humo, ni se
    // retira nada ni se enlaza.
    if veto_cve(rutas, reg, ident, version)?.is_some() {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: vetada por seguridad mientras se instalaba; no se rehabilita ni se activa"
        )));
    }
    let foto = foto_enlaces(&lugar.base);
    let hecho = activar(
        rutas,
        reg,
        ident,
        version,
        Some(&huella),
        veto_previo.as_ref(),
        UsoCandado::YaTomado,
    )
    .and_then(|()| {
        rehabilitar_interno(
            rutas,
            reg,
            ident,
            version,
            "reprobada: el humo pasó",
            OrigenRehabilitacion::Automatica,
            UsoCandado::YaTomado,
        )
    });
    if let Err(error) = hecho {
        restaurar_enlaces(&lugar.base, &foto)?;
        return Err(error);
    }
    let mut r = resultado(version, ruta, &detalle);
    r.insert("rehabilitada".to_owned(), Value::Bool(true));
    Ok(r)
}

/// Descarga (o crea el entorno) en la etapa y deja listo el ejecutable; devuelve lo que el entorno
/// añade a la anotación y la ruta del ejecutable.
fn preparar_etapa(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    pedido: &Pedido<'_>,
    etapa: &str,
) -> Result<(Map<String, Value>, String), ErrorMotor> {
    let origen = origen_de(m);
    let binario_rel = campo(m, "binario")?;
    let ejecutable = posix::unir(etapa, &[binario_rel]);
    if es_entorno_python(origen) {
        let extra = instalar_entorno(ctx, m, info, etapa, pedido.corte_por_defecto)?;
        if !posix::es_archivo(&ejecutable) {
            return Err(ErrorMotor::sin_motor(format!(
                "el entorno no trae {binario_rel}"
            )));
        }
        return Ok((extra, ejecutable));
    }
    ctx.progreso(&format!(
        "descargando {} {}",
        texto_de(m, "nombre"),
        campo(info, "version")?
    ));
    let paquete = posix::unir(etapa, &[campo(info, "asset")?]);
    let tam = info
        .get("tam")
        .ok_or_else(|| falta("tam"))?
        .as_u64()
        .unwrap_or_default();
    descargar(
        ctx.red,
        campo(info, "url")?,
        Path::new(&paquete),
        info.get("sha256").and_then(Value::as_str),
        tam,
    )?;
    if verdadero(origen.get("atestacion_github")) {
        verificar_atestacion_github(ctx.ejecutor, texto_de(origen, "repo"), Path::new(&paquete))?;
    }
    extraer_paquete(Path::new(&paquete), Path::new(etapa))?;
    std::fs::remove_file(&paquete).map_err(|e| sistema(&e))?;
    if verdadero(m.get("descriptor")) {
        preparar_binario(etapa, binario_rel)?;
    }
    if !posix::es_archivo(&ejecutable) {
        return Err(ErrorMotor::sin_motor(format!(
            "el paquete no trae {binario_rel}"
        )));
    }
    let mut permisos = std::fs::metadata(&ejecutable)
        .map_err(|e| sistema(&e))?
        .permissions();
    permisos.set_mode(permisos.mode() | 0o111);
    std::fs::set_permissions(&ejecutable, permisos).map_err(|e| sistema(&e))?;
    let extra = match origen.get("servidor").and_then(Value::as_object) {
        Some(servidor) if !servidor.is_empty() => {
            instalar_servidor(ctx, m, info, servidor, pedido.corte_por_defecto, etapa)?
        }
        _ => Map::new(),
    };
    Ok((extra, ejecutable))
}

/// Un programa que sirve su API con un servidor de Python del mismo repositorio (Atomic Engine). El
/// paquete ya comprobado dice de qué commit sale; de ese commit se trae el servidor y se resuelven
/// sus dependencias.
fn instalar_servidor(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    servidor: &Map<String, Value>,
    corte: &str,
    etapa: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let componente = posix::unir(etapa, &[campo(servidor, "componente")?]);
    let commit = std::fs::read_to_string(componente)
        .ok()
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .and_then(|v| v.get("build_id")?.as_str().map(str::to_owned))
        .and_then(|id| id.split('+').next().map(str::to_owned))
        .filter(|c| es_commit(c));
    let Some(commit) = commit else {
        return Err(ErrorMotor::sin_motor(format!(
            "{} {}: el paquete no dice de qué commit sale; no se instala",
            texto_de(m, "nombre"),
            campo(info, "version")?
        )));
    };
    let mut origen = Map::new();
    origen.insert("tipo".to_owned(), Value::from("github-tag"));
    origen.insert(
        "repo".to_owned(),
        Value::from(texto_de(origen_de(m), "repo")),
    );
    origen.extend(servidor.clone());
    let mut motor = m.clone();
    motor.insert("origen".to_owned(), Value::Object(origen));
    let mut datos = info.clone();
    datos.insert("commit".to_owned(), Value::from(commit));
    datos.insert(
        "version".to_owned(),
        Value::from(nombre_etiqueta(origen_de(m), campo(info, "version")?)),
    );
    let extra = instalar_entorno(ctx, &motor, &datos, etapa, corte)?;
    // Del repositorio solo se queda el servidor.
    let conserva = servidor.get("conserva").and_then(Value::as_array);
    let codigo = posix::unir(etapa, &[campo(servidor, "carpeta")?]);
    for entrada in std::fs::read_dir(codigo).map_err(|e| sistema(&e))? {
        let entrada = entrada.map_err(|e| sistema(&e))?;
        let nombre = entrada.file_name();
        if conserva.is_some_and(|c| c.iter().any(|v| v.as_str() == nombre.to_str())) {
            continue;
        }
        let es_carpeta = entrada.file_type().is_ok_and(|t| t.is_dir());
        if es_carpeta {
            std::fs::remove_dir_all(entrada.path())
        } else {
            std::fs::remove_file(entrada.path())
        }
        .map_err(|e| sistema(&e))?;
    }
    Ok(extra)
}

/// Firma, ayuda y la prueba real del ejecutable de la etapa; devuelve el detalle de la prueba.
fn probar_etapa(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    pedido: &Pedido<'_>,
    (etapa, ejecutable): (&str, &str),
) -> Result<String, ErrorMotor> {
    let version = campo(info, "version")?;
    let nombre = texto_de(m, "nombre");
    exigir_firma(ctx, m, ejecutable)?;
    if !verdadero(m.get("descriptor")) {
        // Un binario integrado solo se ejecuta en el sandbox de su prueba.
        ayuda(ctx, m, etapa, ejecutable)?;
    }
    let detalle_prueba = match m.get("humo") {
        Some(Value::String(h)) if h == "omlx" => "(arranque en loopback, sin modelo)",
        humo if verdadero(humo) => "(arranque y nodos, sin modelo)",
        _ => "con un modelo real",
    };
    ctx.progreso(&format!("probando {nombre} {detalle_prueba}"));
    let (estado, detalle) = (pedido.probar)(ejecutable);
    if estado == "aplazada" {
        return Err(ErrorMotor::aplazada(format!(
            "{nombre} {version}: prueba aplazada ({detalle})"
        )));
    }
    if estado != "ok" {
        if pedido.si_falla == SiFalla::MarcarMala {
            // «rechazada» es un rechazo de paridad (la versión rinde menos), no un fallo de humo.
            let humo = format!("la prueba de humo falló: {detalle}");
            let causa = if estado == "rechazada" {
                &detalle
            } else {
                &humo
            };
            anotar_malo(
                ctx.rutas,
                reg,
                pedido.ident,
                version,
                Some(causa),
                "version",
            )?;
        }
        revertir_pin_si_toca(ctx.rutas, reg, pedido.ident, m, info, &detalle)?;
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: la prueba no pasó ({detalle})"
        )));
    }
    Ok(detalle)
}

/// `_instalar_en_etapa(...)`: prepara y prueba en la etapa, la pasa a su carpeta, la activa y
/// deja anotada la instalación.
fn instalar_en_etapa(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    m: &Map<String, Value>,
    info: &Map<String, Value>,
    lugar: &Lugar,
    pedido: &Pedido<'_>,
) -> Result<Map<String, Value>, ErrorMotor> {
    let (rutas, ident) = (ctx.rutas, pedido.ident);
    let version = campo(info, "version")?;
    // El veto que aparezca mientras dura el humo se detecta comparando este estado con el de la
    // activación, que lo vuelve a mirar en la misma sección crítica.
    let veto_previo = meta_propio(rutas, reg, ident, version)?;
    let mut guarda_etapa = Guarda::new(&lugar.etapa);
    let (extra, ejecutable) = preparar_etapa(ctx, m, info, pedido, &lugar.etapa)?;
    let detalle = probar_etapa(ctx, reg, m, info, pedido, (&lugar.etapa, &ejecutable))?;
    let averiada = posix::unir(&lugar.base, &[&format!(".averiada-{version}")]);
    let _ = std::fs::remove_dir_all(&averiada);
    if posix::existe_sin_seguir(&lugar.final_) {
        // Solo al rehacerla: `instalar` no llega aquí con una carpeta que no sea suya.
        std::fs::rename(&lugar.final_, &averiada).map_err(|e| sistema(&e))?;
    }
    let mut guarda_final = Guarda {
        anterior: Some(&averiada),
        ..Guarda::new(&lugar.final_)
    };
    std::fs::rename(&lugar.etapa, &lugar.final_).map_err(|e| sistema(&e))?;
    guarda_etapa.desarmar();
    // La huella se toma con la versión ya en su carpeta y la activación vuelve a comprobar veto y
    // destino bajo el mismo cerrojo, sin ventana entre las dos.
    let huella = huella_destino(rutas, reg, ident, version)?;
    activar(
        rutas,
        reg,
        ident,
        version,
        Some(&huella),
        veto_previo.as_ref(),
        UsoCandado::Tomar,
    )?;
    guarda_final.desarmar();
    let _ = std::fs::remove_dir_all(&averiada);
    if texto_de(origen_de(m), "tipo") == "github-commit" {
        // El humo del pin nuevo pasó y ya está activo: la reversión anterior deja de mandar.
        restaurar_pin(rutas, ident)?;
    }
    anotar_instalada(ctx, reg, (ident, m), info, &detalle, extra)?;
    let malas = versiones_malas(rutas, ident)?;
    if malas.iter().any(|v| sin_v(v) == sin_v(version))
        || meta_propio(rutas, reg, ident, version)?.is_some()
    {
        // Una versión vetada que se instala y pasa el humo deja de estar vetada, también si el veto
        // lleva la «v» y la versión no.
        let _candado = tomar_candado(ctx)?;
        rehabilitar_interno(
            rutas,
            reg,
            ident,
            version,
            "el humo de la instalación pasó",
            OrigenRehabilitacion::Automatica,
            UsoCandado::YaTomado,
        )?;
    }
    let anterior = std::fs::read_link(posix::unir(&lugar.base, &["anterior"]))
        .map_or_else(|_| String::new(), |r| r.to_string_lossy().into_owned());
    let conservar = BTreeSet::from([version.to_owned(), anterior]);
    limpiar(
        rutas,
        reg,
        ident,
        &conservar,
        listar_procesos(ctx).as_deref(),
    )?;
    let ruta = binario_instalado(m, &posix::unir(&lugar.base, &["actual"]));
    Ok(resultado(version, ruta, &detalle))
}

/// La «última verificada» del canal móvil tras pasar el humo: sube si la nueva es estable y
/// mayor (nunca baja sola) y la anterior queda anotada para la vuelta atrás.
fn verificada(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    ident: &str,
    version: &str,
    fila_previa: Option<&Map<String, Value>>,
) -> Result<Vec<(&'static str, Value)>, ErrorMotor> {
    let previa = version_verificada(ctx.rutas, reg, ident)?.filter(|p| !p.is_empty());
    let nueva = sin_v(version);
    let como_valor = |v: Option<String>| v.map_or(Value::Null, Value::from);
    if estable_o_compilacion(&nueva)
        && previa
            .as_ref()
            .is_none_or(|p| clave_version(&nueva) > clave_version(p))
    {
        return Ok(vec![
            ("verificada", Value::from(nueva)),
            ("verificada_anterior", como_valor(previa)),
        ]);
    }
    Ok(previa.map_or_else(Vec::new, |p| {
        let anterior = fila_previa
            .and_then(|f| f.get("verificada_anterior"))
            .cloned()
            .unwrap_or(Value::Null);
        vec![
            ("verificada", Value::from(p)),
            ("verificada_anterior", anterior),
        ]
    }))
}

/// Anota la instalación en `motores-instalados.json` bajo el cerrojo común de vetos.
fn anotar_instalada(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    (ident, m): (&str, &Map<String, Value>),
    info: &Map<String, Value>,
    detalle: &str,
    extra: Map<String, Value>,
) -> Result<(), ErrorMotor> {
    let version = campo(info, "version")?;
    let ruta_inst = ruta_instalados(ctx.rutas);
    let mut inst = match util::leer_json(Path::new(&ruta_inst)) {
        Some(Value::Object(datos)) => datos,
        _ => Map::new(),
    };
    let fila_previa = inst.get(ident).and_then(Value::as_object);
    let mut propias: Vec<Value> = fila_previa
        .and_then(|f| f.get("versiones"))
        .and_then(Value::as_array)
        .map_or_else(Vec::new, |l| {
            l.iter()
                .filter(|v| v.as_str() != Some(version))
                .cloned()
                .collect()
        });
    propias.push(Value::from(version));
    let verificada = if canal_movil(m) {
        verificada(ctx, reg, ident, version, fila_previa)?
    } else {
        Vec::new()
    };
    let mut fila = Map::new();
    fila.insert("version".to_owned(), Value::from(version));
    fila.insert(
        "sha256".to_owned(),
        info.get("sha256").cloned().ok_or_else(|| falta("sha256"))?,
    );
    fila.insert("fecha".to_owned(), Value::from(super::fecha_utc()));
    fila.insert(
        "origen".to_owned(),
        info.get("url").cloned().ok_or_else(|| falta("url"))?,
    );
    fila.insert("prueba".to_owned(), Value::from(detalle));
    fila.insert("versiones".to_owned(), Value::Array(propias));
    fila.extend(extra);
    fila.extend(verificada.into_iter().map(|(k, v)| (k.to_owned(), v)));
    inst.insert(ident.to_owned(), Value::Object(fila));
    let _candado = tomar_candado(ctx)?;
    asegurar_vetos(ctx.rutas)?;
    util::guardar_json(Path::new(&ruta_inst), &Value::Object(inst), None)
        .map_err(|e| ErrorMotor::sin_motor(e.to_string()))
}

/// `_listar_procesos()`: las órdenes completas de los procesos vivos, una por línea, sin
/// recortar (`-ww`), para no retirar la carpeta de un servidor que sigue en marcha. `None` si no se
/// pudo mirar: entonces [`limpiar`] no retira nada.
fn listar_procesos(ctx: &Contexto<'_>) -> Option<String> {
    let orden = OrdenExterna::new(
        ["/bin/ps", "-axww", "-o", "command="]
            .map(str::to_owned)
            .to_vec(),
        Duration::from_secs(15),
    );
    ctx.ejecutor
        .ejecutar(&orden)
        .ok()
        .filter(super::externo::SalidaExterna::bien)
        .map(|s| s.stdout)
}

/// `reprobar_version(ident, version, probar, info=)`: reprueba en serio una versión vetada. Si ya
/// está en disco se repite el humo sobre su binario y, solo si pasa y el destino sigue siendo el
/// mismo, se retira el veto; si no, se instala entera marcando la versión como mala si falla. La
/// versión instalada no se toca mientras tanto. `pedido.version` es la `info` ya resuelta (si
/// falta, se pide al canal la versión exacta) y `pedido.si_falla` no se usa: siempre se marca.
///
/// # Errors
///
/// `SinMotor` si la versión resuelta es otra, tiene un veto de seguridad, el destino no vale o la
/// prueba no pasa; `Aplazada` si la prueba no se pudo hacer ahora; los de [`instalar`].
pub fn reprobar_version(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    version: &str,
    pedido: &Pedido<'_>,
) -> Result<Map<String, Value>, ErrorMotor> {
    let (rutas, ident) = (ctx.rutas, pedido.ident);
    let info = match pedido.version {
        Some(v) if !v.is_empty() => v.clone(),
        _ => Consultas::new(rutas, reg, ctx.red).version_exacta(ident, version)?,
    };
    let resuelta = info.get("version").and_then(Value::as_str);
    if resuelta.map(sin_v) != Some(sin_v(version)) {
        let otra = info.get("version").map_or_else(
            || "None".to_owned(),
            |v| v.as_str().map_or_else(|| v.to_string(), str::to_owned),
        );
        return Err(ErrorMotor::sin_motor(format!(
            "la reprueba de {ident} {version} resolvió otra versión ({otra}); no se hace"
        )));
    }
    let resuelta = campo(&info, "version")?;
    if let Some(cve) = veto_cve(rutas, reg, ident, resuelta)? {
        let motivo = cve
            .get("motivo")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("CVE");
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: vetada por seguridad ({motivo}); no se reprueba"
        )));
    }
    let vacio = Map::new();
    let m = reg
        .get(&super::catalogo::resolver(reg, ident))
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    exigir_destino(rutas, reg, ident, "no se reprueba allí")?;
    let instalada = posix::unir(
        &carpeta(rutas, reg, ident)?,
        &[resuelta, texto_de(m, "binario")],
    );
    if versiones_propias(rutas, ident)
        .iter()
        .any(|v| v == resuelta)
        && posix::es_archivo(&instalada)
    {
        return reprobar_en_disco(
            ctx,
            reg,
            (ident, m),
            (version, resuelta),
            (&instalada, pedido.probar),
        );
    }
    let marcando = Pedido {
        version: Some(&info),
        si_falla: SiFalla::MarcarMala,
        ..*pedido
    };
    let mut r = instalar(ctx, reg, &marcando)?;
    let sigue_vetada = versiones_malas(rutas, ident)?.contains(resuelta);
    r.insert("rehabilitada".to_owned(), Value::Bool(!sigue_vetada));
    Ok(r)
}

/// La reprueba de una versión que ya está en disco: el humo completo sobre su binario y, bajo el
/// cerrojo, la retirada del veto solo si no apareció uno de seguridad ni cambió el destino.
fn reprobar_en_disco(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    (ident, m): (&str, &Map<String, Value>),
    (version, resuelta): (&str, &str),
    (instalada, probar): (&str, Probar<'_>),
) -> Result<Map<String, Value>, ErrorMotor> {
    let rutas = ctx.rutas;
    let nombre = nombre(m, ident);
    let huella = huella_destino(rutas, reg, ident, resuelta)?;
    let (estado, detalle) = probar(instalada);
    if estado == "aplazada" {
        return Err(ErrorMotor::aplazada(format!(
            "{nombre} {version}: prueba aplazada ({detalle})"
        )));
    }
    if estado != "ok" {
        let motivo = format!("la reprueba falló: {detalle}");
        anotar_malo(rutas, reg, ident, resuelta, Some(&motivo), "version")?;
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: la reprueba no pasó ({detalle})"
        )));
    }
    let _candado = tomar_candado(ctx)?;
    if veto_cve(rutas, reg, ident, resuelta)?.is_some() {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: vetada por seguridad mientras se reprueba; no se rehabilita"
        )));
    }
    if huella_destino(rutas, reg, ident, resuelta)? != huella {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident} {version}: el destino cambió mientras se repruebaba; no se rehabilita"
        )));
    }
    rehabilitar_interno(
        rutas,
        reg,
        ident,
        resuelta,
        "reprobada: el humo pasó",
        OrigenRehabilitacion::Automatica,
        UsoCandado::YaTomado,
    )?;
    let mut r = resultado(resuelta, instalada.to_owned(), &detalle);
    r.insert("rehabilitada".to_owned(), Value::Bool(true));
    Ok(r)
}
