//! Si un modelo puede atender a alguien más ahora, sin encenderlo ni apuntar nada. Es la misma decisión que toma el gestor al
//! cargarlo: el [`Asiento`](super::asiento::Asiento) con lo que ya hay en memoria y la guardia con la de ahora.

use brida_nucleo::convivencia::{self, Estado};
use brida_nucleo::{RutasBrida, json_py, memoria, puertos_gestores, util};
use serde_json::{Map, Value};

use super::apagables::gib_que_libera;
use super::prever::{self, Deriva, Mundo, Techos};
use super::probar::{asiento_para, estimacion};
use super::usos::Usos;
use super::{ajustes, chat, importar, liberar};

/// El sitio de un modelo.
#[derive(Debug, Clone, PartialEq)]
#[non_exhaustive]
pub enum Cabida {
    /// Ya está encendido, con estas peticiones simultáneas y este contexto para todas.
    Encendido(u32, u64),
    /// Se puede encender, apagando si hace falta otros que no usa nadie. Quedaría así, y ocuparía estos GiB más que ahora.
    Cabe(u32, u64, f64),
    /// El gestor atiende un modelo cada vez y alguien usa este otro: encenderlo sería quitárselo.
    Turno(String),
    /// No cabe con los demás modelos, y por qué, en el idioma de la persona.
    Espera(String),
    /// Con lo que ahora ocupa el Mac no quedan los GiB que pide.
    SinMemoria(f64),
}

/// La instancia del gestor que atiende a OMP.
const INSTANCIA: &str = "omp";

/// Si `ident` puede atender a alguien más. `en_uso` son los modelos que no se pueden apagar para hacerle sitio. `None` si no se
/// sabe: no está en el catálogo, o algo solo lo calcula el original.
#[must_use]
pub fn caben(rutas: &RutasBrida, ident: &str, en_uso: &[&str]) -> Option<Cabida> {
    let home = std::path::PathBuf::from(rutas.home());
    importar::ajustes_validos(rutas, INSTANCIA)?;
    let catalogo = importar::catalogo_del_servidor(rutas, &home)?;
    let spec = catalogo.get(ident)?.as_object()?;
    let cargados = convivencia::vivas(rutas);
    let (_, motor) = puertos_gestores::de(&home, INSTANCIA)?;
    let en = |carga: &Value, puerto: u16| {
        carga.get("puerto").and_then(Value::as_u64) == Some(u64::from(puerto))
    };
    // Lo normal es que cada modelo tenga su servicio, y entonces lo usan todos los gestores y caben varios a la vez.
    let servicios = liberar::compartidos(&catalogo, "").ok()?;
    let servicio = servicios.iter().find(|s| s.ident == ident);
    let puerto = servicio.map_or(Some(motor), |s| u16::try_from(s.puerto).ok())?;
    // Encendido dentro de otro gestor no vale: este pondría en marcha el suyo.
    if let Some(Value::Object(carga)) = cargados.get(ident).filter(|c| en(c, puerto)) {
        // Lo que no apunta al encenderse es lo del catálogo.
        let mut suya = spec.clone();
        if let Some(Value::Object(con_que)) = carga.get("configuracion") {
            suya.extend(con_que.clone());
        }
        let (peticiones, contexto) = sitio(&suya)?;
        return Some(Cabida::Encendido(peticiones, contexto));
    }
    // Un servicio que no apuntó Brida al cargarlo también cuenta si contesta.
    if servicio.is_some_and(|s| liberar::encendido(s.puerto, s.ruta)) {
        let (peticiones, contexto) = sitio(spec)?;
        return Some(Cabida::Encendido(peticiones, contexto));
    }
    let mundo = Mundo {
        rutas,
        home: &home,
        catalogo: &catalogo,
        instancia: INSTANCIA,
    };
    let usos = Usos::de(&home);
    let retencion = util::leer_json(std::path::Path::new(&rutas.retencion())).unwrap_or_default();
    let en_uso = |otro: &str| en_uso.contains(&otro) || usos.reservado(otro, ident);
    if servicio.is_none()
        && let Some((otro, _)) = cargados
            .iter()
            .find(|(otro, carga)| en(carga, motor) && en_uso(otro))
    {
        return Some(Cabida::Turno(otro.clone()));
    }
    let protegidos = liberar::protegidos(&home).ok()?;
    let ociosos: Vec<(&str, f64)> = cargados
        .iter()
        .filter(|(otro, carga)| {
            let puerto = carga.get("puerto").and_then(Value::as_i64);
            let mantenido = retencion
                .get(otro.as_str())
                .and_then(|ficha| ficha.get("mantener"));
            !en_uso(otro)
                && mantenido != Some(&Value::Bool(true))
                && !puerto.is_some_and(|p| protegidos.contains(&p))
        })
        .map(|(otro, carga)| {
            let suya = catalogo.get(otro).and_then(Value::as_object);
            let pid = carga.get("pid").and_then(Value::as_i64);
            let gib = suya.map_or(0.0, |suya| gib_que_libera(suya, pid));
            (otro.as_str(), gib)
        })
        .collect();
    decidir(&mundo, ident, spec, &ociosos).ok()
}

fn decidir(
    mundo: &Mundo<'_>,
    ident: &str,
    spec: &Map<String, Value>,
    ociosos: &[(&str, f64)],
) -> Result<Cabida, Deriva> {
    let de_instancia = ajustes::efectivos(mundo.rutas, mundo.instancia).ok_or(Deriva)?;
    let (asiento, base) = asiento_para(mundo, &de_instancia, ident, spec)?;
    let (pedira, origen) = estimacion(mundo, ident, &base)?;
    let ahora = prever::wired_gib().ok_or(Deriva)?;
    let nombres: Vec<&str> = ociosos.iter().map(|(otro, _)| *otro).collect();
    let libera = memoria::suma(ociosos.iter().map(|(_, gib)| *gib));
    let mut no_cabe = Cabida::SinMemoria(pedira);
    // Primero sin tocar nada; si no, apagando los que no usa nadie.
    for (salientes, libera) in [(&nombres[..0], 0.0), (&nombres[..], libera)] {
        let reparto = asiento.consultar((salientes, libera))?;
        let guardia = prever::motivo_no_cabe(
            ident,
            ((ahora - libera).max(0.0), "ahora"),
            pedira,
            origen,
            Techos::de(&base),
        );
        // La guardia solo habla español, y le habla a quien enciende un modelo a mano.
        no_cabe = if guardia.is_some() {
            Cabida::SinMemoria(pedira)
        } else if reparto.estado == Estado::Espera {
            Cabida::Espera(reparto.motivo.unwrap_or_default())
        } else {
            let (peticiones, contexto) = sitio(&reparto.spec).ok_or(Deriva)?;
            let mas = (reparto.gib - libera).max(0.0);
            return Ok(Cabida::Cabe(peticiones, contexto, mas));
        };
    }
    Ok(no_cabe)
}

/// Las peticiones simultáneas de una configuración y los tokens que tienen entre todas.
fn sitio(spec: &Map<String, Value>) -> Option<(u32, u64)> {
    let peticiones = u32::try_from(memoria::peticiones(spec).ok()?.max(1)).ok()?;
    let contexto = spec
        .get("contexto")
        .filter(|c| json_py::verdadero(Some(c)))
        .and_then(Value::as_u64)?;
    // Unos motores reparten un contexto entre todas, y entonces el gestor hace esperar a las que no caben, y otros dan a cada una el
    // suyo.
    let compartido = chat::capacidad_kv(spec).ok()?;
    let entre_todas = match compartido {
        Some(tokens) => tokens,
        None if memoria::por_peticion(spec) => contexto.saturating_mul(u64::from(peticiones)),
        None => contexto,
    };
    Some((peticiones, entre_todas))
}

#[cfg(test)]
mod pruebas {
    use brida_nucleo::memoria_sistema;
    use serde_json::json;

    use super::*;
    use crate::servidor::banco::Banco;

    /// Un Mac con «uno» encendido por el gestor que lo tiene en `puerto`, y con «dos» apagado.
    fn con_uno_en(puerto: u16) -> Banco {
        let spec = json!({ "motor": "splash", "contexto": 65_536, "parallel_slots": 3 });
        encendido(puerto, &json!({ "uno": spec, "dos": spec }))
    }

    /// Con «uno» encendido en ese puerto.
    fn encendido(puerto: u16, catalogo: &Value) -> Banco {
        let banco = Banco::nuevo(catalogo, Vec::new());
        let yo = std::process::id();
        let inicio = memoria_sistema::inicio(i64::from(yo)).ok().flatten();
        let carga = json!({ "pid": yo, "inicio": inicio, "puerto": puerto, "gib": 1.0,
            "configuracion": { "contexto": 32_768, "parallel_slots": 2, "por_peticion": true, "contexto_por_peticion": true } });
        let cargas = json!({ "cargas": { "uno": carga }, "esperas": {} });
        let ruta = banco.gestor.rutas().estado("cargas.json");
        let ruta = std::path::Path::new(&ruta);
        std::fs::create_dir_all(ruta.parent().expect("carpeta")).expect("carpeta");
        std::fs::write(ruta, cargas.to_string()).expect("cargas");
        banco
    }

    fn motor_de_omp(banco: &Banco) -> u16 {
        let home = std::path::Path::new(banco.gestor.rutas().home()).to_path_buf();
        puertos_gestores::de(&home, INSTANCIA).expect("existe").1
    }

    #[test]
    fn el_encendido_da_el_sitio_con_el_que_arranco() {
        let banco = con_uno_en(8793);
        assert_eq!(motor_de_omp(&banco), 8793);
        let caben = caben(banco.gestor.rutas(), "uno", &["uno"]);
        // Cada petición tiene su contexto entero.
        assert_eq!(caben, Some(Cabida::Encendido(2, 65_536)));
    }

    #[test]
    fn no_se_le_quita_el_modelo_a_otra_tarea() {
        let banco = con_uno_en(8793);
        let caben = |en_uso: &[&str]| caben(banco.gestor.rutas(), "dos", en_uso);
        assert_eq!(caben(&["uno"]), Some(Cabida::Turno("uno".to_owned())));
        assert!(!matches!(caben(&[]), Some(Cabida::Turno(_))));
    }

    #[test]
    fn un_contexto_compartido_no_se_cuenta_por_cada_peticion() {
        let spec =
            json!({ "contexto": 65_536, "parallel_slots": 4, "contexto_por_peticion": true });
        let mut spec = spec.as_object().expect("objeto").clone();
        assert_eq!(sitio(&spec), Some((4, 262_144)));
        spec.insert("extra_args".into(), json!(["--kv-unified"]));
        assert_eq!(sitio(&spec), Some((4, 65_536)));
    }

    #[test]
    fn con_su_servicio_cada_modelo_va_por_su_lado() {
        let con = |puerto: u16| {
            json!({ "motor": "splash", "contexto": 65_536, "parallel_slots": 3,
                "compartido": { "puerto": puerto, "servicio": format!("ai.prueba.{puerto}") } })
        };
        let banco = encendido(7_001, &json!({ "uno": con(7_001), "dos": con(7_002) }));
        let caben = |modelo: &str| caben(banco.gestor.rutas(), modelo, &["uno"]);
        assert_eq!(caben("uno"), Some(Cabida::Encendido(2, 65_536)));
        assert!(!matches!(caben("dos"), Some(Cabida::Turno(_))));
    }

    #[test]
    fn el_que_encendio_otro_programa_no_sirve_a_las_tareas() {
        let banco = con_uno_en(8791);
        let caben = |modelo: &str| caben(banco.gestor.rutas(), modelo, &["uno"]);
        assert!(!matches!(caben("uno"), Some(Cabida::Encendido(..))));
        assert!(!matches!(caben("dos"), Some(Cabida::Turno(_))));
        assert_eq!(caben("no-esta"), None);
    }
}
