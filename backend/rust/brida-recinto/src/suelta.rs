//! El cuidador de una tarea que hace un programa con la cuenta de la persona.
//!
//! Va sin el recinto de Brida: macOS no deja meter un recinto dentro de otro, y estos programas traen el suyo. Por lo demás es lo mismo que
//! [`crate::cuidador`]: vive lo que el programa, le da la puerta por la que habla con Brida, cuenta cómo va y guarda la copia en los
//! ratos quietos.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use brida_agentes::familia::Familia;
use brida_agentes::programa::Programa;
use brida_agentes::senales::Senales;
use brida_nucleo::{Entorno, Error};

use crate::canal::Puerta;
use crate::cuenta::{Dentro, Vigia, ahora};
use crate::cuidador::{self, Fallo, Pantalla, REPOSO};
use crate::secreto::Secreto;
use crate::{lanzar, paso, propios, puertos, reposo, textos};

/// Una tarea por abrir.
pub(crate) struct Suelta<'a> {
    pub(crate) programa: Programa,
    /// Dónde está el programa.
    pub(crate) ruta: PathBuf,
    /// La copia del proyecto, donde trabaja.
    pub(crate) arbol: PathBuf,
    /// La carpeta de su copia, donde se cuenta cómo va.
    pub(crate) copia: PathBuf,
    /// Dónde se reparten los puertos entre las tareas.
    pub(crate) turnos: PathBuf,
    /// La orden que acaba de cerrarla si a este proceso lo matan antes de poder hacerlo.
    pub(crate) relevo: Option<(PathBuf, Vec<String>)>,
    /// Sus argumentos, con el puerto por el que habla con Brida.
    pub(crate) argumentos: &'a dyn Fn(u16) -> Vec<String>,
}

/// La abre y devuelve el código con el que acaba, cuando ya no queda en la copia nada de lo que haya lanzado.
pub(crate) fn ejecutar(
    suelta: &Suelta<'_>,
    entorno: &Entorno,
    al_reposar: impl Fn() + Send + Sync + 'static,
) -> Result<u8, Fallo> {
    let Suelta { arbol, copia, .. } = suelta;
    let no_se_abre = |causa| Error::io(format!("abrir {}", arbol.display()), causa);
    // La carpeta la eligió Brida. Si el agente la cambiara por un enlace, trabajaría en la de la persona.
    if !fs::symlink_metadata(arbol).map_err(no_se_abre)?.is_dir() {
        let causa = std::io::Error::from(std::io::ErrorKind::NotADirectory);
        return Err(no_se_abre(causa).into());
    }
    // De un cuidador que murió puede quedar su programa: antes de abrir otro, se cierra.
    cerrar_lo_de_antes(copia, arbol);
    // Antes de abrir ningún hilo: a uno que naciera primero le llegaría la señal de cerrar, y este proceso moriría sin cerrar nada.
    let relevo = suelta.relevo.clone();
    let (suya, su_arbol) = (copia.clone(), arbol.clone());
    cuidador::vigilar_senales(relevo, move |_| cerrar_lo_de_antes(&suya, &su_arbol))?;
    let turno = puertos::tomar(&suelta.turnos)?;
    let puerto = turno.puertos.paso();
    let idioma = textos::idioma_de(entorno);
    let secreto =
        Secreto::nuevo().map_err(|causa| Error::io("hacer la clave de la tarea", causa))?;
    let mut variables = propios::entorno(entorno);
    variables.extend(propios::dar_clave(
        suelta.programa,
        copia,
        puerto,
        &secreto,
    )?);
    paso::abrir_puerta(
        turno.oyente,
        Arc::new(Puerta::nueva(copia.clone(), idioma)),
        secreto,
        idioma,
    );
    Senales::abrir(copia, suelta.programa, ahora())?;

    let vigilancia = reposo::vigilar(arbol, REPOSO, Arc::new(al_reposar))
        .map_err(|causa| Error::io("vigilar los cambios de la copia", causa))?;
    let antes = Pantalla::guardar(cuidador::terminal().as_deref());
    let mut orden = vec![suelta.ruta.to_string_lossy().into_owned()];
    orden.extend((suelta.argumentos)(puerto));
    let pid = lanzar::lanzar(&orden, &variables, arbol)
        .inspect_err(|_| propios::quitar_clave(copia))
        .map_err(|causa| Error::io("abrir el programa", causa))?;
    let familia = Familia::de(pid);
    familia.apuntar(copia);
    let cuenta = Arc::default();
    let vigia = Vigia::nuevo(
        copia.clone(),
        Dentro::Familia(familia),
        None,
        Arc::clone(&cuenta),
    );
    vigia.escribir();
    vigia.mirar();
    let codigo = lanzar::esperar(pid).map_err(|causa| Error::io("esperar al programa", causa));
    cerrar_lo_de_antes(copia, arbol);
    drop(antes);
    drop(vigilancia);
    let codigo = codigo?;
    Vigia::acabar(copia, None, codigo);
    Ok(codigo)
}

/// Cierra lo que quede en la copia del programa que se apuntó en ella, y le quita la clave de su puerta.
pub(crate) fn cerrar_lo_de_antes(copia: &Path, arbol: &Path) {
    propios::quitar_clave(copia);
    let familia = Familia::leer(copia);
    if familia != Familia::default() {
        familia.cerrar(arbol);
        Familia::olvidar(copia);
    }
}
