//! `brida_mcp/modelos_control.py`: envoltorio fino de `modelos-control`. La orden la dicta el
//! catálogo de operaciones (fuente única), sin shell, con entorno de lista blanca y límites.
//!
//! Cada operación declara su orden, sus argumentos, su plazo y la forma de su respuesta:
//! [`ModelosControl::ejecutar`] las sirve a todas. Solo tienen función propia, en
//! [`resultado_propio`], las que calculan algo a partir de lo que devuelve el backend. Ninguna
//! salida cruda llega al modelo: los textos externos se sanean.

use std::borrow::Cow;
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, Read as _, Seek as _, Write as _};
use std::os::unix::ffi::OsStrExt as _;
use std::os::unix::process::{CommandExt as _, ExitStatusExt as _};
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::rc::Rc;
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::json_py::{self, texto_py, verdadero};
use serde_json::{Map, Value, json};

use super::confirmaciones::temporal_en;
use super::contrato::{self, ESTRUCTURA_INESPERADA};
use super::nucleo::{Argumentos, ErrorHerramienta, Fase};
use super::saneado::{sanear, sanear_valor, valor_saneado};
use crate::py;

const VARIABLES_PERMITIDAS: &[&str] = &["GESTOR_LIB", "HOME", "LANG", "LC_ALL", "TMPDIR", "USER"];
const PREFIJO_BRIDA: &[u8] = b"BRIDA_";
/// PATH fijo, nunca el del padre: un directorio escribible en el PATH podría reemplazar `lsof` u
/// otro comando.
const RUTA_SEGURA: &str = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
const TIEMPO_MAX: Duration = Duration::from_secs(30);
/// Cada cuánto se mira si terminó una orden que puede seguir sola.
const PASO_ESPERA: Duration = Duration::from_millis(50);
const LIMITE_SALIDA: usize = 1_000_000;
const LIMITE_CAMPO: usize = 16;
const LIMITE_RESUMEN: usize = 200;
const MAX_RECETAS: usize = 4;
const MAX_TRABAJOS: usize = 8;
const MAX_ADAPTADORES: usize = 8;

/// `Preparado`: lo que una orden enseñó antes de ejecutarse.
#[derive(Debug)]
pub(super) struct Preparado {
    /// La página que lee el modelo.
    pub(super) datos: Value,
    /// Lo mismo sin recortar, para la persona que lo aprueba.
    pub(super) completo: Value,
    crudo: Value,
    /// `None` si solo se leyó cómo estaban las cosas.
    pub(super) huella: Option<String>,
    /// La acción del backend que firma la app; sin ella no hace falta firma.
    pub(super) accion: Option<String>,
}

/// Qué se hace con un error que el backend declara en su JSON.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Declarado {
    Falla,
    SeDevuelve,
}

fn esperado(mensaje: &str) -> ErrorHerramienta {
    ErrorHerramienta::esperado(mensaje)
}

fn no_ejecuta() -> ErrorHerramienta {
    esperado("no se pudo ejecutar modelos-control")
}

/// La huella de lo preparado; si no la hay, el motivo que da el backend.
fn huella_en(crudo: &Value, ruta: &str) -> Result<String, ErrorHerramienta> {
    contrato::leer_ruta(crudo, ruta)
        .and_then(|huella| huella.as_str().map(str::to_owned))
        .filter(|huella| !huella.is_empty())
        .ok_or_else(|| {
            let detalle = crudo["detalle"].as_str().filter(|texto| !texto.is_empty());
            esperado(&detalle.map_or_else(
                || "Brida no preparó la operación: no hay nada que confirmar".to_owned(),
                |detalle| sanear(detalle, LIMITE_RESUMEN),
            ))
        })
}

/// `_abrir`: lanza la orden y le entrega `datos` por la entrada estándar. La orden se suelta al
/// volver y, con ella, el extremo de escritura del padre.
fn abrir(mut orden: Command, datos: Option<&Value>) -> Result<Child, ErrorHerramienta> {
    let mut hijo = orden.spawn().map_err(|_| no_ejecuta())?;
    if let (Some(mut entrada), Some(datos)) = (hijo.stdin.take(), datos) {
        let _ = entrada.write_all(json_py::a_ascii(&json_py::volcar(datos)).as_bytes());
    }
    Ok(hijo)
}

/// `tempfile.TemporaryFile()`: un archivo que desaparece al cerrarlo.
fn temporal_sin_nombre() -> io::Result<File> {
    let (ruta, archivo) = temporal_en(&std::env::temp_dir())?;
    fs::remove_file(ruta)?;
    Ok(archivo)
}

/// `_leer_json(texto)`: lo que solo Python lee (`NaN`, `Infinity`, enteros enormes) cuenta como JSON
/// no válido.
fn leer_json(texto: &str) -> Result<Value, ErrorHerramienta> {
    json_py::cargar(texto)
        .ok()
        .flatten()
        .ok_or_else(|| esperado("modelos-control no devolvió JSON válido"))
}

/// `entorno_limpio(origen)`: la lista blanca, las variables `BRIDA_*` y un PATH fijo; ni tokens
/// ni claves del usuario.
pub(super) fn entorno_limpio(
    origen: impl IntoIterator<Item = (OsString, OsString)>,
) -> Vec<(OsString, OsString)> {
    let origen: Vec<(OsString, OsString)> = origen.into_iter().collect();
    let mut entorno: Vec<(OsString, OsString)> = VARIABLES_PERMITIDAS
        .iter()
        .filter_map(|clave| origen.iter().find(|(k, _)| k == clave).cloned())
        .collect();
    entorno.extend(
        origen
            .into_iter()
            .filter(|(clave, _)| clave.as_bytes().starts_with(PREFIJO_BRIDA)),
    );
    entorno.push(("PATH".into(), RUTA_SEGURA.into()));
    entorno
}

/// `_causa(texto)`: la última línea no vacía de una salida; en una traza es la excepción.
fn causa(texto: &str) -> String {
    py::lineas(texto)
        .into_iter()
        .map(|linea| linea.trim_matches(py::espacio))
        .rfind(|linea| !linea.is_empty())
        .map_or_else(
            || "sin detalle".to_owned(),
            |linea| linea.chars().take(200).collect(),
        )
}

/// `len(valor or [])`; con un número o `True` Python lanza `TypeError`.
fn longitud(valor: Option<&Value>) -> Result<usize, ErrorHerramienta> {
    if !verdadero(valor) {
        return Ok(0);
    }
    match valor {
        Some(Value::String(s)) => Ok(s.chars().count()),
        Some(Value::Array(a)) => Ok(a.len()),
        Some(Value::Object(o)) => Ok(o.len()),
        _ => Err(ErrorHerramienta::Interno),
    }
}

/// `(valor or {})` cuando después se llama a `.get`: un valor verdadero que no es un objeto
/// lanza `AttributeError` en el original.
fn objeto_o_vacio(valor: Option<&Value>) -> Result<Map<String, Value>, ErrorHerramienta> {
    match valor {
        _ if !verdadero(valor) => Ok(Map::new()),
        Some(Value::Object(o)) => Ok(o.clone()),
        _ => Err(ErrorHerramienta::Interno),
    }
}

/// `valor or defecto`, ya convertido con `str()`.
fn texto_o(valor: Option<&Value>, defecto: &str) -> String {
    match valor {
        Some(v) if verdadero(valor) => texto_py(v),
        _ => defecto.to_owned(),
    }
}

/// `valor if isinstance(valor, dict) else {}`.
fn objeto(valor: Option<&Value>) -> Map<String, Value> {
    valor
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default()
}

/// Las filas de una lista del backend que son objetos, hasta `maximo`.
fn filas<'a>(
    crudo: &'a Map<String, Value>,
    clave: &str,
    maximo: usize,
) -> impl Iterator<Item = &'a Map<String, Value>> {
    crudo
        .get(clave)
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .take(maximo)
        .filter_map(Value::as_object)
}

/// Solo se da por hecho si el backend confirma el valor pedido.
fn modelo_mantener(
    crudo: &Map<String, Value>,
    valores: &Argumentos,
) -> Result<Value, ErrorHerramienta> {
    let error = objeto_o_vacio(crudo.get("error"))?;
    if !error.is_empty() {
        let mensaje = texto_o(error.get("mensaje"), "no se pudo cambiar la retención");
        return Err(esperado(&sanear(&mensaje, 200)));
    }
    let mantener = valores.get("mantener");
    let confirmado = crudo.get("retencion").and_then(|r| r.get("mantener"));
    if mantener.is_none() || confirmado != mantener {
        return Err(esperado("retencion no confirmó el valor solicitado"));
    }
    let pedido = texto_o(valores.get("modelo"), "");
    Ok(json!({
        "modelo": sanear(&texto_o(crudo.get("modelo"), &pedido), 64),
        "mantener": mantener,
    }))
}

/// El destino es el que resuelve el backend, sin parámetros que pudieran llevar un token.
fn licencia_preparar(
    crudo: &Map<String, Value>,
    valores: &Argumentos,
) -> Result<Value, ErrorHerramienta> {
    let error = objeto_o_vacio(crudo.get("error"))?;
    if !error.is_empty() {
        let mensaje = texto_o(error.get("mensaje"), "destino no admitido");
        return Err(esperado(&sanear(&mensaje, 160)));
    }
    let url = crudo
        .get("url")
        .and_then(Value::as_str)
        .filter(|u| !u.contains(['?', '#']))
        .ok_or_else(|| esperado("el backend no devolvió un destino canónico"))?;
    Ok(json!({
        "proveedor": valores.get("proveedor"),
        "recurso": sanear_valor(crudo.get("recurso"), 200),
        "url": url,
    }))
}

fn reparar_rutas(crudo: &Map<String, Value>) -> Result<Value, ErrorHerramienta> {
    let error = objeto_o_vacio(crudo.get("error"))?;
    Ok(json!({
        "estado": sanear_valor(crudo.get("estado"), LIMITE_CAMPO),
        "modo": sanear_valor(crudo.get("modo"), LIMITE_CAMPO),
        "muertas": longitud(crudo.get("muertas"))?,
        "reparadas": longitud(crudo.get("reparado"))?,
        "pendientes": longitud(crudo.get("pendientes"))?,
        "error": sanear(&texto_o(error.get("mensaje"), ""), LIMITE_RESUMEN),
    }))
}

/// Aplana la base de cada receta y resume la medición, que el backend anida.
fn entrenamiento_lora(crudo: &Map<String, Value>) -> Value {
    let opcional = |valor: Option<&Value>, limite| sanear(&texto_o(valor, ""), limite);
    let recetas: Vec<Value> = filas(crudo, "recetas", MAX_RECETAS)
        .map(|receta| {
            let base = objeto(receta.get("base"));
            json!({
                "id": sanear_valor(receta.get("id"), LIMITE_CAMPO),
                "nombre": sanear_valor(receta.get("nombre"), LIMITE_RESUMEN),
                "base_repo": sanear_valor(base.get("repo"), LIMITE_RESUMEN),
                "base_gated": verdadero(base.get("gated")),
                "base_licencia": opcional(base.get("licencia"), LIMITE_CAMPO),
                "base_bytes_aprox": valor_saneado(base.get("bytes_aprox"), LIMITE_CAMPO),
            })
        })
        .collect();
    let trabajos: Vec<Value> = filas(crudo, "trabajos", MAX_TRABAJOS)
        .map(|trabajo| {
            json!({
                "id": sanear_valor(trabajo.get("id"), LIMITE_CAMPO),
                "estado": sanear_valor(trabajo.get("estado"), LIMITE_CAMPO),
                "motivo": opcional(trabajo.get("motivo"), LIMITE_RESUMEN),
            })
        })
        .collect();
    let adaptadores: Vec<Value> = filas(crudo, "adaptadores", MAX_ADAPTADORES)
        .map(|adaptador| {
            json!({
                "id": sanear_valor(adaptador.get("id"), LIMITE_RESUMEN),
                "nombre": sanear_valor(adaptador.get("nombre"), LIMITE_RESUMEN),
                "licencia": opcional(adaptador.get("licencia"), LIMITE_CAMPO),
            })
        })
        .collect();
    let runtime = objeto(crudo.get("runtime"));
    let espacio = objeto(crudo.get("espacio"));
    let memoria = objeto(crudo.get("memoria"));
    json!({
        "recetas": recetas,
        "runtime": {
            "instalado": verdadero(runtime.get("instalado")),
            "entrenador": verdadero(runtime.get("entrenador")),
            "motivo": opcional(runtime.get("motivo"), LIMITE_RESUMEN),
        },
        "espacio": {
            "suficiente": verdadero(espacio.get("suficiente")),
            "necesario_bytes": valor_saneado(espacio.get("necesario_bytes"), LIMITE_CAMPO),
        },
        "memoria": {
            "estado": sanear(&texto_o(memoria.get("estado"), "sin_dato"), LIMITE_CAMPO),
            "medido": verdadero(memoria.get("medicion").filter(|m| m.is_object())),
        },
        "trabajos": trabajos,
        "adaptadores": adaptadores,
        "error": opcional(objeto(crudo.get("error")).get("mensaje"), LIMITE_RESUMEN),
    })
}

/// `RESULTADOS`: las respuestas que no son un recorte de lo que devuelve el backend, sino un
/// cálculo sobre ello.
fn resultado_propio(
    id: &str,
    crudo: &Map<String, Value>,
    valores: &Argumentos,
) -> Option<Result<Value, ErrorHerramienta>> {
    match id {
        "entrenamiento_lora" => Some(Ok(entrenamiento_lora(crudo))),
        "modelo_mantener" => Some(modelo_mantener(crudo, valores)),
        "licencia_preparar" => Some(licencia_preparar(crudo, valores)),
        "reparar_rutas" => Some(reparar_rutas(crudo)),
        _ => None,
    }
}

/// `_error_en_json(texto)`: el motivo que da el backend cuando termina con error pero responde con
/// su JSON de siempre.
fn error_en_json(texto: &str) -> Option<String> {
    let crudo = json_py::cargar(texto).ok()??;
    contrato::error_declarado(crudo.as_object()?)
}

/// El plazo que declara una fase de la orden.
fn plazo_de(fase: &Value, valores: &Argumentos) -> Result<Duration, ErrorHerramienta> {
    contrato::elegir(&fase["timeout_s"], valores)?
        .as_u64()
        .map(Duration::from_secs)
        .ok_or(ErrorHerramienta::Interno)
}

/// Quien quiere saber qué respondió el backend.
type AlLeer = Rc<dyn Fn(&Value)>;

/// `ModelosControl`: una orden del backend. `tope` acorta el plazo que declare cada operación.
#[derive(Clone)]
pub(super) struct ModelosControl {
    binario: String,
    tope: Option<Duration>,
    limite: usize,
    /// Recibe entera cada respuesta del backend: la vista la recorta, y ya no se reconocería lo que
    /// trae.
    al_leer: Option<AlLeer>,
}

impl std::fmt::Debug for ModelosControl {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ModelosControl")
            .field("binario", &self.binario)
            .finish_non_exhaustive()
    }
}

impl ModelosControl {
    pub(super) fn new(binario: impl Into<String>) -> Self {
        Self {
            binario: binario.into(),
            tope: None,
            limite: LIMITE_SALIDA,
            al_leer: None,
        }
    }

    pub(super) fn al_leer(self, avisar: impl Fn(&Value) + 'static) -> Self {
        Self {
            al_leer: Some(Rc::new(avisar)),
            ..self
        }
    }

    /// `_leer_json(texto)`, avisando de lo leído.
    fn leer_json(&self, texto: &str) -> Result<Value, ErrorHerramienta> {
        let crudo = leer_json(texto)?;
        self.avisar(&crudo);
        Ok(crudo)
    }

    fn avisar(&self, crudo: &Value) {
        if let Some(avisar) = &self.al_leer {
            avisar(crudo);
        }
    }

    /// El catálogo de operaciones del backend por la orden de solo lectura `operaciones --json`.
    /// Es la única fuente de verdad (VISION §6.1); este envoltorio no mantiene copia alguna.
    pub(super) fn catalogo_operaciones(&self) -> Result<Value, ErrorHerramienta> {
        self.json(
            &["operaciones".to_owned(), "--json".to_owned()],
            TIEMPO_MAX,
            None,
        )?
        .as_object()
        .cloned()
        .map(Value::Object)
        .ok_or_else(|| esperado(ESTRUCTURA_INESPERADA))
    }

    /// `preparar(operacion, argumentos)`: lanza la primera fase de una orden que solo ejecuta lo que
    /// antes enseñó.
    pub(super) fn preparar(
        &self,
        operacion: &Value,
        argumentos: &Argumentos,
    ) -> Result<Preparado, ErrorHerramienta> {
        let fase = &operacion["execution"]["prepare"];
        let valores = contrato::con_predeterminados(&operacion["inputSchema"], argumentos);
        let crudo = self.lanzar(operacion, fase, &valores, Declarado::SeDevuelve)?;
        if let Some(error) = contrato::error_declarado(&crudo)
            && !contrato::falta_confirmar(&crudo)
        {
            return Err(esperado(&error));
        }
        let mut crudo = Value::Object(crudo);
        if !fase["item"].is_null() {
            crudo = contrato::buscar_elemento(&fase["item"], &crudo, &valores)?;
        }
        let datos = contrato::aplicar_vista(&fase["view"], &crudo, &Argumentos::new())?;
        if let Some(motivo) = contrato::rechazo(&datos) {
            return Err(esperado(&motivo));
        }
        let huella = match contrato::elegir(&fase["fingerprint"], &valores)? {
            Value::Null => None,
            ruta => Some(huella_en(
                &crudo,
                ruta.as_str().ok_or(ErrorHerramienta::Interno)?,
            )?),
        };
        Ok(Preparado {
            datos: contrato::con_nombres(operacion, datos),
            completo: contrato::vista_completa(&fase["view"], &crudo)?,
            huella,
            accion: contrato::elegir(&fase["action"], &valores)?
                .as_str()
                .map(str::to_owned),
            crudo,
        })
    }

    /// `ejecutar(operacion, argumentos, fase)`: lanza la orden que declara la operación
    /// y devuelve lo que promete su esquema de salida.
    pub(super) fn ejecutar(
        &self,
        operacion: &Value,
        argumentos: &Argumentos,
        fase: Fase<'_>,
    ) -> Result<Value, ErrorHerramienta> {
        let ejecucion = &operacion["execution"];
        let valores = contrato::con_predeterminados(&operacion["inputSchema"], argumentos);
        if ejecucion["result"] == "resumen" {
            let argv = contrato::construir_argv(operacion, ejecucion, &valores)?;
            return self
                .programa_de(operacion)?
                .resumen(&argv, plazo_de(ejecucion, &valores)?);
        }
        let mut contexto = valores.clone();
        if let Some(preparado) = fase.preparado {
            let mut confirmacion = json!({"confirmado": true, "huella": preparado.huella});
            // A quién corta, tal como lo dijo la preparación: la persona lo ha leído en la tarjeta antes de que se firme.
            if let Some(permiso) = contrato::leer_ruta(&preparado.crudo, "confirmacion.interrumpir")
                .filter(|permiso| json_py::verdadero(Some(permiso.as_ref())))
            {
                confirmacion["interrumpir"] = permiso.into_owned();
            }
            if let Some(firma) = fase.firma {
                confirmacion["firma"] = firma.clone();
            }
            contexto.insert("preparado".to_owned(), preparado.crudo.clone());
            contexto.insert("confirmacion".to_owned(), confirmacion);
        }
        let crudo = if ejecucion["detached"] == true {
            match self.lanzar_suelta(operacion, ejecucion, &contexto)? {
                Some(crudo) => crudo,
                None => return Ok(json!({"en_marcha": true})),
            }
        } else {
            self.lanzar(operacion, ejecucion, &contexto, Declarado::Falla)?
        };
        Self::resultado(operacion, crudo, &valores)
            .map(|resultado| contrato::con_nombres(operacion, resultado))
    }

    /// `filas(catalogo, id)`: todos los elementos de una consulta con lista, sin páginas; con ellos se
    /// resuelve cómo se llama algo.
    pub(super) fn filas(&self, catalogo: &Value, id: &str) -> Result<Vec<Value>, ErrorHerramienta> {
        let operacion = catalogo["operaciones"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|una| una["id"] == id)
            .ok_or(ErrorHerramienta::Interno)?;
        let ejecucion = &operacion["execution"];
        let valores = contrato::con_predeterminados(&operacion["inputSchema"], &Map::new());
        let crudo = self.lanzar(operacion, ejecucion, &valores, Declarado::Falla)?;
        if let Some(error) = contrato::error_declarado(&crudo) {
            return Err(esperado(&error));
        }
        let vista = contrato::elegir(&ejecucion["view"], &valores)?;
        let completa = contrato::vista_completa(vista, &Value::Object(crudo))?;
        match contrato::con_nombres(operacion, completa)["elementos"].take() {
            Value::Array(filas) => Ok(filas),
            _ => Err(ErrorHerramienta::Interno),
        }
    }

    /// Lo que se enseña de la respuesta: su vista, lo que declara su esquema o un cálculo propio.
    fn resultado(
        operacion: &Value,
        mut crudo: Map<String, Value>,
        valores: &Argumentos,
    ) -> Result<Value, ErrorHerramienta> {
        let ejecucion = &operacion["execution"];
        let id = operacion["id"].as_str().unwrap_or_default();
        if let Some(resultado) = resultado_propio(id, &crudo, valores) {
            return resultado;
        }
        if ejecucion["result"] == "vista" || ejecucion["result"] == "texto" {
            if let Some(error) = contrato::error_declarado(&crudo) {
                return Err(esperado(&error));
            }
            let vista = contrato::elegir(&ejecucion["view"], valores)?;
            let mut pagina = contrato::aplicar_vista(vista, &Value::Object(crudo), valores)?;
            if operacion["inputSchema"]["properties"]["desde"].is_null()
                && let Value::Object(campos) = &mut pagina
            {
                // Una acción no se repite para leer otra página.
                campos.remove("siguiente");
            }
            return Ok(pagina);
        }
        let esquema = &operacion["outputSchema"]["properties"]["datos"];
        if let Some(propiedades) = esquema.get("properties")
            && let Some(error) = crudo.get("error").filter(|e| verdadero(Some(e)))
        {
            let mensaje = error.get("mensaje").cloned().unwrap_or(Value::Null);
            if propiedades.get("error").is_none() {
                return Err(esperado(&sanear(
                    &texto_o(Some(&mensaje), "la operación falló"),
                    LIMITE_RESUMEN,
                )));
            }
            crudo.insert("error".to_owned(), mensaje);
        }
        contrato::proyectar(esquema, Some(&Value::Object(crudo)))
    }

    /// Una fase de la orden. Una lista se sirve en `lista`, y una orden de texto, en `lineas`.
    fn lanzar(
        &self,
        operacion: &Value,
        fase: &Value,
        valores: &Argumentos,
        declarado: Declarado,
    ) -> Result<Map<String, Value>, ErrorHerramienta> {
        let programa = self.programa_de(operacion)?;
        let argv = contrato::construir_argv(operacion, fase, valores)?;
        let plazo = plazo_de(fase, valores)?;
        let datos = contrato::rellenar(&fase["stdin"], valores)?.filter(|datos| !datos.is_null());
        if fase["result"] == "texto" {
            let texto = programa.texto(&argv, plazo, datos.as_ref())?;
            programa.avisar(&Value::from(texto.as_str()));
            let mut crudo = Map::new();
            crudo.insert("lineas".to_owned(), json!(py::lineas(&texto)));
            return Ok(crudo);
        }
        let (estado, mut texto) = programa.leer(&argv, plazo, datos.as_ref())?;
        if declarado == Declarado::Falla || error_en_json(&texto).is_none() {
            texto = programa.comprobado(estado, texto)?;
        }
        match programa.leer_json(&texto)? {
            Value::Object(crudo) => Ok(crudo),
            lista @ Value::Array(_) if fase["result"] != "json" => {
                Ok(Map::from_iter([("lista".to_owned(), lista)]))
            }
            _ => Err(esperado(ESTRUCTURA_INESPERADA)),
        }
    }

    /// `_lanzar_suelta`: una orden que puede durar más que la conversación; pasado el plazo sigue
    /// sola y no hay respuesta.
    fn lanzar_suelta(
        &self,
        operacion: &Value,
        fase: &Value,
        valores: &Argumentos,
    ) -> Result<Option<Map<String, Value>>, ErrorHerramienta> {
        let programa = self.programa_de(operacion)?;
        let argv = contrato::construir_argv(operacion, fase, valores)?;
        let plazo = plazo_de(fase, valores)?;
        let datos = contrato::rellenar(&fase["stdin"], valores)?.filter(|datos| !datos.is_null());
        // Con un archivo, y no una tubería, la orden sigue escribiendo aunque este servidor se cierre.
        let mut salida = temporal_sin_nombre().map_err(|_| no_ejecuta())?;
        let copia = |archivo: &File| archivo.try_clone().map_err(|_| no_ejecuta());
        let mut orden = programa.orden(&argv, datos.as_ref());
        orden
            .stdout(copia(&salida)?)
            .stderr(copia(&salida)?)
            .process_group(0);
        let mut hijo = abrir(orden, datos.as_ref())?;
        let limite = Instant::now() + self.tope.map_or(plazo, |tope| plazo.min(tope));
        let estado = loop {
            if let Some(estado) = hijo.try_wait().map_err(|_| no_ejecuta())? {
                break estado;
            }
            if Instant::now() >= limite {
                thread::spawn(move || hijo.wait());
                return Ok(None);
            }
            thread::sleep(PASO_ESPERA);
        };
        let mut leido = Vec::new();
        salida
            .rewind()
            .and_then(|()| {
                let tope = u64::try_from(self.limite).unwrap_or(u64::MAX);
                salida.take(tope.saturating_add(1)).read_to_end(&mut leido)
            })
            .map_err(|_| no_ejecuta())?;
        if leido.len() > self.limite {
            return Err(programa.excedida());
        }
        let texto = programa.comprobado(estado, String::from_utf8_lossy(&leido).into_owned())?;
        match programa.leer_json(&texto)? {
            Value::Object(crudo) => Ok(Some(crudo)),
            _ => Err(esperado(ESTRUCTURA_INESPERADA)),
        }
    }

    fn programa_de(&self, operacion: &Value) -> Result<Self, ErrorHerramienta> {
        operacion["orden_cli"][0]
            .as_str()
            .map(|nombre| self.programa(nombre))
            .ok_or(ErrorHerramienta::Interno)
    }

    /// El backend trae otras órdenes junto a `modelos-control`; el catálogo las nombra sin ruta.
    fn programa(&self, nombre: &str) -> Self {
        if nombre == "modelos-control" {
            return self.clone();
        }
        let ruta = Path::new(&self.binario).with_file_name(nombre);
        Self {
            binario: ruta.to_string_lossy().into_owned(),
            ..self.clone()
        }
    }

    /// La última línea útil de una orden que responde con texto.
    fn resumen(&self, argumentos: &[String], plazo: Duration) -> Result<Value, ErrorHerramienta> {
        let texto = self.texto(argumentos, plazo, None)?;
        self.avisar(&Value::from(texto.as_str()));
        let ultima = py::lineas(&texto)
            .into_iter()
            .rfind(|linea| !linea.trim_matches(py::espacio).is_empty())
            .unwrap_or("sin respuesta");
        Ok(json!({"resumen": sanear(ultima, LIMITE_RESUMEN)}))
    }

    fn json(
        &self,
        argumentos: &[String],
        plazo: Duration,
        datos: Option<&Value>,
    ) -> Result<Value, ErrorHerramienta> {
        leer_json(&self.texto(argumentos, plazo, datos)?)
    }

    fn texto(
        &self,
        argumentos: &[String],
        plazo: Duration,
        datos: Option<&Value>,
    ) -> Result<String, ErrorHerramienta> {
        let (estado, texto) = self.leer(argumentos, plazo, datos)?;
        self.comprobado(estado, texto)
    }

    /// La orden sin shell, con su entorno y su entrada; falta decir adónde va la salida.
    fn orden(&self, argumentos: &[String], datos: Option<&Value>) -> Command {
        let mut orden = Command::new(&self.binario);
        orden
            .args(argumentos)
            .env_clear()
            .envs(entorno_limpio(std::env::vars_os()))
            .stdin(if datos.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            });
        orden
    }

    /// El nombre del programa, para los mensajes.
    fn nombre(&self) -> Cow<'_, str> {
        Path::new(&self.binario)
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
    }

    fn excedida(&self) -> ErrorHerramienta {
        esperado(&format!(
            "la respuesta de {} supera el límite",
            self.nombre()
        ))
    }

    /// `_comprobado(codigo, texto)`: la salida, si la orden terminó bien.
    fn comprobado(&self, estado: ExitStatus, texto: String) -> Result<String, ErrorHerramienta> {
        let codigo = estado
            .code()
            .unwrap_or_else(|| -estado.signal().unwrap_or_default());
        if codigo == 0 {
            return Ok(texto);
        }
        Err(esperado(&error_en_json(&texto).unwrap_or_else(|| {
            format!(
                "{} terminó con código {codigo}: {}",
                self.nombre(),
                causa(&texto)
            )
        })))
    }

    /// `_leer_acotado`: stdout y stderr por la misma tubería, leídos hasta el límite
    /// dentro del plazo; si se pasa de uno de los dos, el proceso muere. Con `datos` el JSON viaja
    /// por la entrada estándar (`--json-stdin`); si el hijo cierra antes de leer, se ignora.
    fn leer(
        &self,
        argumentos: &[String],
        plazo: Duration,
        datos: Option<&Value>,
    ) -> Result<(ExitStatus, String), ErrorHerramienta> {
        let (mut lector, escritor) = io::pipe().map_err(|_| no_ejecuta())?;
        let mut orden = self.orden(argumentos, datos);
        orden
            .stdout(escritor.try_clone().map_err(|_| no_ejecuta())?)
            .stderr(escritor);
        let mut hijo = abrir(orden, datos)?;
        let salida = Arc::new(Mutex::new(Vec::new()));
        let (avisar, terminado) = mpsc::channel();
        let limite = self.limite;
        let compartida = Arc::clone(&salida);
        thread::spawn(move || {
            let mut trozo = [0_u8; 4096];
            while compartida.lock().is_ok_and(|leido| leido.len() <= limite) {
                match lector.read(&mut trozo) {
                    Ok(n) if n > 0 => {
                        if let Ok(mut leido) = compartida.lock() {
                            leido.extend_from_slice(&trozo[..n]);
                        }
                    }
                    _ => break,
                }
            }
            let _ = avisar.send(());
        });
        let expirada = terminado
            .recv_timeout(self.tope.map_or(plazo, |tope| plazo.min(tope)))
            .is_err();
        let leido = || salida.lock().map_or_default(|s| s.clone());
        let excedida = leido().len() > self.limite;
        if expirada || excedida {
            let _ = hijo.kill();
            let _ = terminado.recv_timeout(Duration::from_secs(1));
        }
        let estado = hijo.wait().map_err(|_| no_ejecuta())?;
        if excedida {
            return Err(self.excedida());
        }
        if expirada {
            return Err(esperado(&format!("{} tardó demasiado", self.nombre())));
        }
        Ok((estado, String::from_utf8_lossy(&leido()).into_owned()))
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn entorno_de_lista_blanca_con_path_fijo() {
        let origen = [
            ("GH_TOKEN", "secreto"),
            ("BRIDA_X", "1"),
            ("GESTOR_LIB", "/backend"),
            ("HOME", "/h"),
            ("PATH", "/malo"),
            ("BRIDAX", "no"),
        ]
        .map(|(k, v)| (OsString::from(k), OsString::from(v)));
        let entorno = entorno_limpio(origen);
        let claves: Vec<_> = entorno
            .iter()
            .map(|(k, v)| (k.to_str(), v.to_str()))
            .collect();
        assert_eq!(
            claves,
            [
                (Some("GESTOR_LIB"), Some("/backend")),
                (Some("HOME"), Some("/h")),
                (Some("BRIDA_X"), Some("1")),
                (Some("PATH"), Some(RUTA_SEGURA)),
            ]
        );
    }

    #[test]
    fn causa_es_la_ultima_linea_con_texto() {
        assert_eq!(
            causa("Traceback\n  x\nValueError: malo\n \n"),
            "ValueError: malo"
        );
        assert_eq!(causa(" \n"), "sin detalle");
    }

    /// Un `modelos-control` de prueba en un temporal propio, que se borra al terminar.
    fn falso(nombre: &str, guion: &str) -> std::path::PathBuf {
        use std::os::unix::fs::PermissionsExt as _;
        let carpeta =
            std::env::temp_dir().join(format!("brida-mc-{nombre}-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&carpeta);
        let ruta = carpeta.join("modelos-control");
        let _ = std::fs::write(&ruta, format!("#!/bin/sh\n{guion}\n"));
        let _ = std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o755));
        ruta
    }

    fn mensaje(resultado: Result<Value, ErrorHerramienta>) -> Option<String> {
        match resultado {
            Err(ErrorHerramienta::Esperado(_, m)) => Some(m),
            _ => None,
        }
    }

    #[test]
    fn plazo_y_limite_de_la_salida() {
        let lento = falso("lento", "sleep 5");
        let con_topes = |ruta: &Path, tope| ModelosControl {
            tope: Some(tope),
            limite: 100,
            ..ModelosControl::new(ruta.to_string_lossy())
        };
        let mc = con_topes(&lento, Duration::from_millis(300));
        let inicio = std::time::Instant::now();
        assert_eq!(
            mensaje(mc.catalogo_operaciones()).as_deref(),
            Some("modelos-control tardó demasiado")
        );
        assert!(
            inicio.elapsed() < Duration::from_secs(3),
            "el plazo mata al hijo"
        );

        let largo = falso("largo", "printf '%0101d' 0; sleep 5");
        let mc = con_topes(&largo, Duration::from_secs(4));
        assert_eq!(
            mensaje(mc.catalogo_operaciones()).as_deref(),
            Some("la respuesta de modelos-control supera el límite")
        );
        let justo = falso("justo", "printf '{\"a\": \"%091d\"}' 0");
        let mc = con_topes(&justo, Duration::from_secs(4));
        assert!(
            mc.catalogo_operaciones().is_ok(),
            "100 bytes caben en un límite de 100"
        );
        for ruta in [lento, largo, justo] {
            if let Some(carpeta) = ruta.parent() {
                let _ = std::fs::remove_dir_all(carpeta);
            }
        }
    }

    #[test]
    fn catalogo_y_resumen_del_backend() {
        let bueno = falso("catalogo", "echo '{\"operaciones\": []}'");
        let mc = ModelosControl::new(bueno.to_string_lossy());
        assert_eq!(
            mc.catalogo_operaciones().ok(),
            Some(json!({"operaciones": []}))
        );
        let resumen = falso("resumen", "printf 'una\\nsin respuesta\\n \\n'");
        let mc = ModelosControl::new(resumen.to_string_lossy());
        assert_eq!(
            mc.resumen(&["algo".to_owned()], Duration::from_secs(2))
                .ok(),
            Some(json!({"resumen": "sin respuesta"}))
        );
        for ruta in [bueno, resumen] {
            if let Some(carpeta) = ruta.parent() {
                let _ = std::fs::remove_dir_all(carpeta);
            }
        }
    }

    #[test]
    fn dos_fases_con_la_firma_de_la_app() {
        let ruta = falso(
            "fases",
            r#"if [ "$3" = --json ]; then echo '{"huella": "h1", "efecto": "Ocupa 3 GB", "plan": "p1",
"confirmacion": {"interrumpir": [{"programa": "omp", "contesta": true}]}}'
else printf '{"lineas": %s}' "$(cat)"; fi"#,
        );
        let mc = ModelosControl::new(ruta.to_string_lossy());
        let operacion = json!({
            "id": "cargar", "orden_cli": ["modelos-control", "modelo"],
            "inputSchema": {"properties": {"modelo": {"type": "string"}}},
            "execution": {
                "args": ["{modelo}", "--json-stdin"], "result": "vista", "timeout_s": 5,
                "stdin": {"plan": "{preparado.plan}", "confirmacion": "{confirmacion}"},
                "view": {"data": {"plan": "lineas.plan", "huella": "lineas.confirmacion.huella",
                                  "nonce": "lineas.confirmacion.firma.nonce",
                                  "corta": "lineas.confirmacion.interrumpir.#"},
                         "list": null, "fields": {}},
                "prepare": {"args": ["{modelo}", "--json"], "stdin": null, "timeout_s": 5,
                            "view": {"data": {"efecto": "efecto"}, "list": null, "fields": {}},
                            "fingerprint": "huella", "action": "modelo.cargar"}}});
        let argumentos = Map::from_iter([("modelo".to_owned(), json!("krea"))]);
        let preparado = mc.preparar(&operacion, &argumentos).unwrap();
        assert_eq!(preparado.datos, json!({"efecto": "Ocupa 3 GB"}));
        assert_eq!(preparado.accion.as_deref(), Some("modelo.cargar"));
        let firma = json!({"nonce": "n"});
        let fase = Fase {
            preparado: Some(&preparado),
            firma: Some(&firma),
        };
        let hecho = mc.ejecutar(&operacion, &argumentos, fase);
        assert_eq!(
            hecho.unwrap(),
            json!({"plan": "p1", "huella": "h1", "nonce": "n", "corta": 1})
        );

        let roto = falso(
            "roto",
            r#"echo '{"error": {"mensaje": "sin sitio"}}'; exit 1"#,
        );
        let mc = ModelosControl::new(roto.to_string_lossy());
        let fallo = mc.preparar(&operacion, &argumentos).unwrap_err();
        assert_eq!(fallo.to_string(), "sin sitio");
        for ruta in [ruta, roto] {
            if let Some(carpeta) = ruta.parent() {
                let _ = std::fs::remove_dir_all(carpeta);
            }
        }
    }

    #[test]
    fn longitud_como_len_de_python() {
        assert_eq!(longitud(Some(&json!("añ"))).ok(), Some(2));
        assert_eq!(longitud(Some(&json!(0))).ok(), Some(0));
        assert!(longitud(Some(&json!(3))).is_err());
        assert!(longitud(Some(&json!(true))).is_err());
        assert!(objeto_o_vacio(Some(&json!("x"))).is_err());
        assert_eq!(objeto_o_vacio(Some(&json!([]))).ok(), Some(Map::new()));
    }
}
