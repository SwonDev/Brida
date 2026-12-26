//! La rama uzu de `comando_backend` (`lanzador_uzu.comando`): `mirai server` en loopback, con el
//! entorno cerrado y sin más red que loopback (`brida_nucleo::motores::uzu`). uzu sirve cada
//! subcarpeta real de su `LOCAL_PATH` con el nombre de la carpeta, así que se publica
//! `<servir>/<id>/<id>/` con un enlace a cada archivo del checkpoint y un `encoding.json` con la
//! plantilla de chat.
//!
//! Todo lo que haría fallar al original se comprueba antes de tocar nada; entonces deriva y el
//! original lo rechaza con su mensaje. Los efectos (el HOME de uzu y la carpeta publicada) son los
//! del original y van al final.

use brida_nucleo::motores::{self, uzu};
use brida_nucleo::{RutasBrida, json_py, montajes, util};
use regex::Regex;
use serde_json::Value;

use super::comando::{Spec, expandir};
use super::prever::Deriva;

/// `HOST_LOCAL`.
const HOST_LOCAL: &str = "127.0.0.1";

/// `comando_backend` de uzu; `None` deriva.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let entorno = rutas.entorno();
    if puerto < 1024
        || montajes::inaccesible(
            &rutas.uzu_raiz(),
            entorno.home_para_expandir(),
            entorno.cwd(),
        )
    {
        return None;
    }
    let modelo = modelo_seguro(rutas, spec, home)?;
    let binario = binario(rutas, spec, home)?;
    if !motores::destino_instalable(rutas, &rutas.uzu_home()) || !ident_seguro(ident) {
        return None;
    }
    // `spec.get("plantilla") or plantilla_de(modelo)` se evalúa siempre, aunque luego sobre.
    let plantilla = match spec
        .get("plantilla")
        .filter(|p| json_py::verdadero(Some(p)))
    {
        Some(propia) => Some(propia.clone()),
        None => plantilla_de(rutas, &modelo).ok()?,
    };
    let registro_local = format!("{}/{ident}", rutas.uzu_servir());
    let destino = format!("{registro_local}/{ident}");
    let limpiar = Limpieza::prever(&registro_local, &destino)?;
    let espejo = Espejo::leer(&modelo)?;
    let codificacion = if espejo.trae_codificacion() {
        None
    } else {
        match plantilla {
            Some(Value::String(p)) if plantilla_valida(&p) => Some(p),
            _ => return None,
        }
    };
    let mut env = uzu::entorno_servidor(rutas, None).ok()?;
    limpiar.aplicar().ok()?;
    espejo.publicar(&destino).ok()?;
    if let Some(p) = codificacion {
        let json = format!(r#"[{{"name": "{p}", "type": "hanashi"}}]"#);
        std::fs::write(format!("{destino}/encoding.json"), json).ok()?;
    }
    env.push(("LOCAL_PATH".into(), registro_local));
    Some(uzu::encerrado(&env, &mirai_server(&binario, ident, puerto)))
}

/// `[binario, "server", "--model", id, "--host", "127.0.0.1", "--port", puerto]`.
fn mirai_server(binario: &str, ident: &str, puerto: u16) -> Vec<String> {
    [
        binario, "server", "--model", ident, "--host", HOST_LOCAL, "--port",
    ]
    .into_iter()
    .map(str::to_owned)
    .chain([puerto.to_string()])
    .collect()
}

/// `_modelo_seguro(str(spec.get("ruta") or ""))`: el checkpoint resuelto, con `config.json` y
/// dentro del almacenamiento de datos o del de pruebas.
fn modelo_seguro(rutas: &RutasBrida, spec: &Spec, home: &str) -> Option<String> {
    let Some(Value::String(ruta)) = spec.get("ruta").filter(|r| json_py::verdadero(Some(r))) else {
        return None;
    };
    let entorno = rutas.entorno();
    let real = entorno.real(&expandir(ruta, home)?);
    let dentro = [
        Some(rutas.nvme()),
        Some(rutas.nvme_pruebas()),
        rutas.prueba(),
    ]
    .into_iter()
    .flatten()
    .filter(|raiz| !raiz.is_empty())
    .any(|raiz| real.starts_with(&format!("{}/", entorno.real(raiz))));
    (dentro && std::path::Path::new(&format!("{real}/config.json")).is_file()).then_some(real)
}

/// `_binario(spec)`: `binario_forzado`, `binario` o el activo del registro, resuelto y ejecutable.
fn binario(rutas: &RutasBrida, spec: &Spec, home: &str) -> Option<String> {
    let propio = ["binario_forzado", "binario"]
        .into_iter()
        .find_map(|clave| spec.get(clave).filter(|v| json_py::verdadero(Some(v))));
    let candidato = match propio {
        Some(Value::String(c)) => c.clone(),
        Some(_) => return None,
        None => {
            let registro = motores::registro(rutas).ok()?;
            motores::binario_activo(rutas, &registro, "uzu")
                .ok()?
                .unwrap_or_default()
        }
    };
    let ruta = rutas.entorno().real(&expandir(&candidato, home)?);
    util::es_ejecutable(std::path::Path::new(&ruta)).then_some(ruta)
}

/// `IDENT`: `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`.
fn ident_seguro(ident: &str) -> bool {
    let b = ident.as_bytes();
    b.first().is_some_and(u8::is_ascii_alphanumeric)
        && b.len() <= 128
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

/// `PLANTILLA`: `[a-z0-9][a-z0-9.-]{0,63}`.
fn plantilla_valida(plantilla: &str) -> bool {
    let b = plantilla.as_bytes();
    let base = |c: &u8| c.is_ascii_lowercase() || c.is_ascii_digit();
    b.first().is_some_and(base)
        && b.len() <= 64
        && b.iter().all(|c| base(c) || matches!(c, b'.' | b'-'))
}

/// `plantilla_de(ruta)`: la plantilla del primer patrón de `plantillas` (registro de motores) que
/// casa con el repositorio del checkpoint. `Err` deriva donde el original lanzaría o donde un
/// patrón no se puede compilar aquí.
fn plantilla_de(rutas: &RutasBrida, ruta: &str) -> Result<Option<Value>, Deriva> {
    let repo = Regex::new("models--[^/]+--([^/]+)").map_err(|_| Deriva)?;
    let nombre = repo
        .captures(ruta)
        .and_then(|c| c.get(1))
        .map_or_else(|| nombre_base(ruta.trim_end_matches('/')), |m| m.as_str());
    let registro = motores::registro(rutas).map_err(|_| Deriva)?;
    let entrada = match registro.get("uzu").filter(|e| json_py::verdadero(Some(e))) {
        None => return Ok(None),
        Some(Value::Object(e)) => e,
        Some(_) => return Err(Deriva),
    };
    let lista = match entrada.get("plantillas") {
        None => return Ok(None),
        Some(Value::Array(l)) => l,
        Some(_) => return Err(Deriva),
    };
    for par in lista {
        let Some([Value::String(patron), plantilla]) = par.as_array().map(Vec::as_slice) else {
            return Err(Deriva);
        };
        let patron = Regex::new(&format!("^(?:{patron})")).map_err(|_| Deriva)?;
        if patron.is_match(nombre) {
            return Ok(Some(plantilla.clone()));
        }
    }
    Ok(None)
}

/// `os.path.basename`.
fn nombre_base(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// La limpieza de `publicar_modelo` antes de rehacer la carpeta: fuera los enlaces en el sitio
/// del registro local y de la carpeta publicada, y dentro de ella los enlaces, el `encoding.json`
/// propio y las carpetas que quedan vacías.
struct Limpieza {
    enlaces: Vec<String>,
    /// Enlaces y `encoding.json`, que se retiran con `unlink`.
    archivos: Vec<String>,
    /// Carpetas, de la más honda a la más alta.
    carpetas: Vec<String>,
}

impl Limpieza {
    /// `None` deriva si el original fallaría: un archivo ajeno dentro (lo retiraría con `rmdir`),
    /// un `encoding.json` que es una carpeta, algo que no es carpeta en el sitio de una carpeta o
    /// una carpeta que no se puede leer.
    fn prever(registro_local: &str, destino: &str) -> Option<Self> {
        let mut limpieza = Self {
            enlaces: Vec::new(),
            archivos: Vec::new(),
            carpetas: Vec::new(),
        };
        let tipo = |ruta: &str| std::fs::symlink_metadata(ruta).map(|m| m.file_type()).ok();
        // Sin el registro local, o con un enlace en su sitio que se retira, no queda carpeta
        // publicada que limpiar.
        match tipo(registro_local) {
            None => return Some(limpieza),
            Some(t) if t.is_symlink() => {
                limpieza.enlaces.push(registro_local.to_owned());
                return Some(limpieza);
            }
            Some(t) if t.is_dir() => {}
            Some(_) => return None,
        }
        match tipo(destino) {
            None => {}
            Some(t) if t.is_symlink() => limpieza.enlaces.push(destino.to_owned()),
            Some(t) if t.is_dir() => {
                limpieza.recorrer(destino, &format!("{destino}/encoding.json"))?;
            }
            Some(_) => return None,
        }
        Some(limpieza)
    }

    /// El `os.walk(destino, topdown=False)` de la limpieza.
    fn recorrer(&mut self, carpeta: &str, codificacion: &str) -> Option<()> {
        for entrada in std::fs::read_dir(carpeta).ok()? {
            let entrada = entrada.ok()?;
            let ruta = format!("{carpeta}/{}", entrada.file_name().to_str()?);
            let tipo = entrada.file_type().ok()?;
            if tipo.is_symlink() {
                self.archivos.push(ruta);
            } else if tipo.is_dir() {
                if ruta == codificacion {
                    return None;
                }
                self.recorrer(&ruta, codificacion)?;
                self.carpetas.push(ruta);
            } else if ruta == codificacion {
                self.archivos.push(ruta);
            } else {
                return None;
            }
        }
        Some(())
    }

    fn aplicar(&self) -> std::io::Result<()> {
        for ruta in self.enlaces.iter().chain(&self.archivos) {
            std::fs::remove_file(ruta)?;
        }
        for ruta in &self.carpetas {
            std::fs::remove_dir(ruta)?;
        }
        Ok(())
    }
}

/// Lo que `os.walk(modelo)` recorre: cada carpeta real legible, relativa al checkpoint, con los
/// nombres que no son carpetas (los enlaces a carpetas no se recorren ni se publican).
struct Espejo {
    modelo: String,
    carpetas: Vec<(String, Vec<String>)>,
}

impl Espejo {
    /// `None` deriva si el checkpoint no se puede leer (el original no crearía la carpeta) o un
    /// nombre no es UTF-8.
    fn leer(modelo: &str) -> Option<Self> {
        let mut espejo = Self {
            modelo: modelo.to_owned(),
            carpetas: Vec::new(),
        };
        espejo.recorrer("")?;
        Some(espejo)
    }

    /// Una carpeta hija que no se puede leer no se publica, como en `os.walk`.
    fn recorrer(&mut self, relativa: &str) -> Option<()> {
        let carpeta = format!("{}{relativa}", self.modelo);
        let entradas = match std::fs::read_dir(&carpeta) {
            Ok(e) => e,
            Err(_) if !relativa.is_empty() => return Some(()),
            Err(_) => return None,
        };
        let mut archivos = Vec::new();
        let mut hijas = Vec::new();
        for entrada in entradas {
            let entrada = entrada.ok()?;
            let nombre = entrada.file_name().to_str()?.to_owned();
            match entrada.file_type().ok()? {
                t if t.is_dir() => hijas.push(nombre),
                t if t.is_symlink() && entrada.path().is_dir() => {}
                _ => archivos.push(nombre),
            }
        }
        self.carpetas.push((relativa.to_owned(), archivos));
        for hija in hijas {
            self.recorrer(&format!("{relativa}/{hija}"))?;
        }
        Some(())
    }

    /// `lexists(<destino>/encoding.json)` tras publicar: un archivo o una carpeta legible con
    /// ese nombre en la raíz del checkpoint.
    fn trae_codificacion(&self) -> bool {
        self.carpetas.iter().any(|(relativa, archivos)| {
            relativa == "/encoding.json"
                || (relativa.is_empty() && archivos.iter().any(|a| a == "encoding.json"))
        })
    }

    /// Las carpetas (0700) y un enlace por archivo, como `publicar_modelo`.
    fn publicar(&self, destino: &str) -> std::io::Result<()> {
        for (relativa, archivos) in &self.carpetas {
            let espejo = format!("{destino}{relativa}");
            util::makedirs(&espejo, 0o700)?;
            for nombre in archivos {
                std::os::unix::fs::symlink(
                    format!("{}{relativa}/{nombre}", self.modelo),
                    format!("{espejo}/{nombre}"),
                )?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod pruebas {
    use super::{ident_seguro, mirai_server, nombre_base, plantilla_valida};
    use brida_nucleo::motores::uzu::{PERFIL_RED, encerrado};

    /// El diferencial no ve esta orden: `sandbox-exec` no puede anidarse en su aislamiento y falla
    /// igual en los dos lados. Aquí se fija entera.
    #[test]
    fn la_orden_encerrada_de_mirai_server() {
        let env = vec![
            ("HOME".to_owned(), "/u/home".to_owned()),
            ("LOCAL_PATH".to_owned(), "/u/servir/m1".to_owned()),
        ];
        assert_eq!(
            encerrado(&env, &mirai_server("/r/mirai", "m1", 47003)),
            [
                "/usr/bin/env",
                "-i",
                "HOME=/u/home",
                "LOCAL_PATH=/u/servir/m1",
                "/usr/bin/sandbox-exec",
                "-p",
                PERFIL_RED,
                "/r/mirai",
                "server",
                "--model",
                "m1",
                "--host",
                "127.0.0.1",
                "--port",
                "47003"
            ]
        );
    }

    #[test]
    fn identificadores_y_plantillas_como_las_expresiones_del_original() {
        assert!(ident_seguro("Qwen4-35B.a3b_m"));
        assert!(ident_seguro(&"a".repeat(128)));
        for malo in ["", "-a", "a/b", "á", &"a".repeat(129)] {
            assert!(!ident_seguro(malo), "{malo}");
        }
        assert!(plantilla_valida("lfm2.5-instruct"));
        for malo in ["", "Qwen4", "-x", "a_b", "{{x}}", &"a".repeat(65)] {
            assert!(!plantilla_valida(malo), "{malo}");
        }
    }

    #[test]
    fn nombre_base_como_basename() {
        assert_eq!(nombre_base("/a/b/Qwen4-M"), "Qwen4-M");
        assert_eq!(nombre_base("Qwen4"), "Qwen4");
    }
}
