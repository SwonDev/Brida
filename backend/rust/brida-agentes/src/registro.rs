//! Lo que Brida recuerda de cada copia. Un archivo por copia, escrito de una vez: nunca queda a medias.

use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::almacen::nuevo_id;
use crate::fallo::{EnDisco as _, Fallo, Hecho};

/// La forma del archivo. Uno de una versión posterior no se toca: lo escribió una Brida más nueva.
const VERSION: u32 = 1;

/// En qué está una copia.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Estado {
    /// Tiene su carpeta y se puede trabajar en ella.
    Activa,
    /// Ya no tiene carpeta; quedan sus guardados.
    Descartada,
}

/// Por qué se hizo un guardado.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Motivo {
    /// Como estaba la carpeta de la persona.
    Inicio,
    /// Lo pidió quien lleva la tarea.
    Pedido,
    /// El agente dice que ha acabado: es lo que se repasa, o de donde sigue otra tarea.
    Terminado,
    /// El agente lleva un rato sin cambiar nada, o ha acabado.
    Reposo,
    AntesDeVolver,
    /// La copia volvió a un guardado anterior.
    Volver,
    AntesDeLlevar,
    AntesDeActualizar,
    /// Se le pasó lo que había cambiado en la carpeta de la persona.
    Actualizar,
    AntesDeDescartar,
}

/// Una foto de la copia a la que se puede volver.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Guardado {
    pub(crate) n: u32,
    pub(crate) commit: String,
    pub(crate) arbol: String,
    /// Segundos desde 1970.
    pub(crate) cuando: i64,
    pub(crate) motivo: Motivo,
    /// Desde qué commit se contaban los cambios al hacerlo.
    pub(crate) base: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) titulo: Option<String>,
    /// Repositorios que había dentro: se guardaron sus archivos, no su historial.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) con_repositorio: Vec<String>,
    /// Lo que git no admite por su nombre: no está en el guardado.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) sin_guardar: Vec<String>,
}

/// Cómo quedó lo que se llevó a la carpeta.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Como {
    /// Un cambio confirmado en la rama de la persona.
    Confirmado,
    /// Archivos cambiados, sin confirmar.
    SinConfirmar,
}

/// Una vez que se llevaron los cambios a la carpeta.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Llevada {
    pub(crate) cuando: i64,
    /// La carpeta antes y después: dos fotos del almacén.
    pub(crate) antes: String,
    pub(crate) despues: String,
    /// Desde qué commit se contaban los cambios antes de llevarlos.
    pub(crate) base: String,
    pub(crate) como: Como,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) commit: Option<String>,
    /// Por qué no se confirmó, si no estaba previsto.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) motivo: Option<String>,
    /// Archivos que la persona cambió mientras se ponían: están como ella los dejó, y siguen por llevar.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) saltados: Vec<String>,
    #[serde(default)]
    pub(crate) deshecha: bool,
}

/// Lo que se empezó a escribir en la carpeta de la persona. Si Brida se corta, se acaba al volver.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Pendiente {
    pub(crate) que: Que,
    /// Los commits del almacén entre los que se pasa.
    pub(crate) de: String,
    pub(crate) a: String,
    pub(crate) como: Como,
    pub(crate) mensaje: String,
    /// El guardado que se estaba llevando, que pasa a ser la base de lo siguiente.
    pub(crate) hasta: String,
    /// Dónde estaba el repositorio de la persona al empezar.
    pub(crate) rama: Option<String>,
    pub(crate) cabeza: Option<String>,
    /// El commit ya escrito, antes de que la rama llegue a él.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) commit: Option<String>,
}

/// Qué se estaba haciendo con la carpeta.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Que {
    Llevar,
    Deshacer,
}

/// La copia de la que salió otra, cuando una tarea sigue a otra que aún no está en la carpeta.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Madre {
    pub(crate) copia: String,
    /// El guardado de aquella con el que empezó esta.
    pub(crate) commit: String,
    /// La `base` con la que nació esta. Mientras no cambie, no se ha llevado nada suyo.
    pub(crate) base: String,
}

/// Todo lo que se sabe de una copia.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Copia {
    version: u32,
    pub(crate) id: String,
    pub(crate) titulo: String,
    pub(crate) estado: Estado,
    pub(crate) creada: i64,
    /// La carpeta que se pidió, dentro de la del proyecto. Vacía si es la misma.
    pub(crate) subcarpeta: String,
    /// Cuándo se le volvieron a poner las dependencias, si se ha recuperado.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) con_dependencias: Option<i64>,
    /// Las que ya venían cambiadas por la tarea de la que salió. `None` si no se sabe.
    #[serde(default = "ninguna")]
    pub(crate) heredadas: Option<Vec<String>>,
    /// La rama en la que estaba la persona.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) rama: Option<String>,
    /// El commit del almacén desde el que se cuentan los cambios de la copia que faltan por llevar.
    pub(crate) base: String,
    pub(crate) guardados: Vec<Guardado>,
    #[serde(default)]
    pub(crate) llevadas: Vec<Llevada>,
    /// Archivos que se le pasaron con las dos versiones dentro, para que las una.
    #[serde(default)]
    pub(crate) por_unir: Vec<String>,
    /// Los que chocaban esa vez y se le pasaron como los tiene la persona.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) de_la_carpeta: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) descartada: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) pendiente: Option<Pendiente>,
    /// Se cortó al escribir en la carpeta y no se ha acabado, porque la persona ha cambiado de rama o ha confirmado.
    #[serde(default)]
    pub(crate) interrumpida: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) madre: Option<Madre>,
}

#[expect(
    clippy::unnecessary_wraps,
    reason = "es el valor de un campo que puede no saberse"
)]
fn ninguna() -> Option<Vec<String>> {
    Some(Vec::new())
}

impl Copia {
    pub(crate) fn nueva(id: String, titulo: String, subcarpeta: String, inicio: Guardado) -> Self {
        Self {
            version: VERSION,
            id,
            titulo,
            estado: Estado::Activa,
            creada: inicio.cuando,
            subcarpeta,
            con_dependencias: None,
            heredadas: ninguna(),
            rama: None,
            base: inicio.commit.clone(),
            guardados: vec![inicio],
            llevadas: Vec::new(),
            por_unir: Vec::new(),
            de_la_carpeta: Vec::new(),
            descartada: None,
            pendiente: None,
            interrumpida: false,
            madre: None,
        }
    }

    /// El commit desde el que se cuenta lo que ha hecho su tarea, sin lo de la anterior de su cadena. Si después se le ha pasado algo
    /// de la carpeta, o ya se ha llevado, desde ahí.
    pub(crate) fn inicio(&self) -> Option<&str> {
        match &self.madre {
            Some(madre) if madre.base == self.base => {
                self.guardados.first().map(|g| g.commit.as_str())
            }
            _ => Some(&self.base),
        }
    }

    /// El último guardado. Una copia nace con uno y nunca se le quita.
    pub(crate) fn ultimo(&self) -> Hecho<&Guardado> {
        self.guardados
            .last()
            .ok_or_else(|| Fallo::nuevo("registro_danado").con("id", self.id.as_str()))
    }

    pub(crate) fn guardado(&self, n: u32) -> Hecho<&Guardado> {
        self.guardados
            .iter()
            .find(|g| g.n == n)
            .ok_or_else(|| Fallo::nuevo("no_hay_guardado").con("n", n))
    }

    pub(crate) fn leer(ruta: &Path) -> Hecho<Self> {
        leer(ruta)
    }

    pub(crate) fn escribir(&self, ruta: &Path) -> Hecho<()> {
        escribir(ruta, self)
    }
}

/// Lo que se recuerda de una carpeta.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Proyecto {
    version: u32,
    pub(crate) carpeta: String,
    /// `sha1` o `sha256`, como el repositorio de la persona.
    pub(crate) formato: String,
    /// Cómo empiezan los nombres de los archivos mientras se ponen en la carpeta. No se puede adivinar: nadie puede
    /// dejar ahí uno que lo estropee.
    pub(crate) marca: String,
    /// Los archivos ignorados que la persona ha dicho que se copien.
    #[serde(default)]
    pub(crate) copiar: Vec<String>,
}

impl Proyecto {
    pub(crate) fn nuevo(carpeta: String, formato: String) -> Self {
        Self {
            version: VERSION,
            carpeta,
            formato,
            marca: nuevo_id(),
            copiar: Vec::new(),
        }
    }

    pub(crate) fn leer(ruta: &Path) -> Hecho<Self> {
        leer(ruta)
    }

    pub(crate) fn escribir(&self, ruta: &Path) -> Hecho<()> {
        escribir(ruta, self)
    }
}

fn leer<T: for<'de> Deserialize<'de>>(ruta: &Path) -> Hecho<T> {
    let bytes = std::fs::read(ruta).en_disco("al leer el registro", ruta)?;
    let valor: serde_json::Value =
        serde_json::from_slice(&bytes).map_err(|_| Fallo::nuevo("registro_danado").en(ruta))?;
    if valor["version"]
        .as_u64()
        .is_some_and(|v| v > u64::from(VERSION))
    {
        return Err(Fallo::nuevo("registro_mas_nuevo"));
    }
    serde_json::from_value(valor).map_err(|_| Fallo::nuevo("registro_danado").en(ruta))
}

fn escribir<T: Serialize>(ruta: &Path, valor: &T) -> Hecho<()> {
    let mut bytes = serde_json::to_vec_pretty(valor)
        .map_err(|causa| Fallo::interno("al escribir el registro", causa))?;
    bytes.push(b'\n');
    Ok(brida_nucleo::escribir_privado(ruta, &bytes)?)
}
