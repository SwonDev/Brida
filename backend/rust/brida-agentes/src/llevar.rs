//! Llevar una copia a la carpeta de la persona, deshacerlo y pasarle a la copia lo que haya cambiado en ella.
//!
//! Se unen tres cosas: la carpeta de ahora, la copia, y el punto del que salió la copia. Si algo choca, no se toca nada.

use serde_json::{Value, json};

use crate::cambios::{self, Cambio, Union};
use crate::carpeta::Carpeta;
use crate::confirmar::{self, Decision, Notario};
use crate::copia::{Abierta, Taller, ahora, referencia};
use crate::disco;
use crate::fallo::{Fallo, Hecho};
use crate::foto::{self, Foto};
use crate::poner::{self, Ponedor};
use crate::registro::{Como, Estado, Llevada, Motivo, Pendiente, Que};

/// Si se lleva de verdad o solo se dice qué pasaría.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Modo {
    Probar,
    Hacer,
}

/// Si se está haciendo ahora o se acaba lo que se cortó: entre medias, la persona ha podido hacer cualquier cosa.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Momento {
    Ahora,
    TrasUnCorte,
}

/// Cómo acabó de verdad lo que se puso en la carpeta.
#[derive(Debug, Default)]
struct Remate {
    /// Los archivos que habían cambiado entre medias. Se han dejado como estaban.
    saltados: Vec<String>,
    commit: Option<String>,
    /// Por qué no se confirmó, si se iba a confirmar.
    motivo: Option<String>,
}

/// Todo lo que hace falta para llevar, ya calculado.
#[derive(Debug)]
struct Plan {
    carpeta: Carpeta,
    /// La carpeta de ahora, en el almacén.
    de: String,
    /// La copia de ahora, en el almacén.
    copia: String,
    union: Union,
    cambios: Vec<Cambio>,
}

impl Abierta<'_> {
    /// Lleva los cambios de la copia a la carpeta, o dice qué pasaría.
    ///
    /// `esperada`: la foto que ha visto la persona. Si la copia ya no está así, no se lleva nada: el programa puede seguir abierto y
    /// haber cambiado algo después de que ella mirara.
    pub(crate) fn llevar(&mut self, modo: Modo, esperada: Option<&str>) -> Hecho<Value> {
        self.activa()?;
        if self.copia.pendiente.is_some() {
            return Ok(json!({ "resultado": "a_medias" }));
        }
        let sin_unir = self.sin_unir();
        if !sin_unir.is_empty() {
            return Ok(json!({ "resultado": "sin_unir", "archivos": sin_unir }));
        }
        let copia = match modo {
            Modo::Hacer => {
                self.guardar(Motivo::AntesDeLlevar, None)?;
                let ultimo = self.copia.ultimo()?;
                if esperada.is_some_and(|foto| foto != ultimo.arbol) {
                    return Ok(json!({ "resultado": "cambiada" }));
                }
                ultimo.commit.clone()
            }
            Modo::Probar => self.sin_apuntar()?,
        };
        let plan = self.planear(copia)?;
        if !plan.union.choca.is_empty() {
            return Ok(json!({ "resultado": "choca", "archivos": plan.union.choca }));
        }
        if plan.cambios.is_empty() {
            return Ok(json!({ "resultado": "nada" }));
        }
        let mirada = self
            .ponedor(&plan.carpeta)
            .mirar(&plan.cambios, &plan.union.arbol)?;
        if !mirada.rechazados.is_empty() {
            let lista: Vec<Value> = mirada.rechazados.iter().map(poner::Rechazo::json).collect();
            return Ok(json!({ "resultado": "rechazada", "archivos": lista }));
        }
        if !mirada.taparia.is_empty() {
            return Ok(json!({ "resultado": "choca", "archivos": mirada.taparia }));
        }
        let decision = self.notario(&plan.carpeta).decidir(&plan.cambios)?;
        if modo == Modo::Probar {
            return Ok(contar("lista", &plan.cambios, &decision));
        }
        poner::que_se_pueda_escribir(&plan.carpeta.raiz)?;
        self.notario(&plan.carpeta).que_este_libre()?;
        let k = self.copia.llevadas.len();
        let id = self.copia.id.clone();
        let git = &self.taller.git;
        foto::nombrar(
            git,
            &self.almacen,
            &referencia(&id, &format!("llevar-{k}-antes")),
            &plan.de,
        )?;
        let despues = foto::guardar(
            git,
            &self.almacen,
            &Foto::de(plan.union.arbol.clone()),
            Some(&plan.de),
            &referencia(&id, &format!("llevar-{k}-despues")),
        )?;
        // Entre la foto y ahora ha podido pasar algo: se mira la rama por última vez.
        let otra_vez = self.carpeta()?;
        confirmar::que_siga_igual(&plan.carpeta, &otra_vez)?;
        let (rama, cabeza) = otra_vez.punto();
        self.copia.pendiente = Some(Pendiente {
            que: Que::Llevar,
            de: plan.de,
            a: despues,
            como: decision.como,
            mensaje: self.copia.titulo.clone(),
            hasta: plan.copia,
            rama,
            cabeza,
            commit: None,
        });
        self.recordar()?;
        let remate = self.rematar(&plan.carpeta, Momento::Ahora)?;
        let mut respuesta = contar("llevada", &plan.cambios, &decision);
        remate.contar(&mut respuesta);
        respuesta["copia"] = self.json();
        Ok(respuesta)
    }

    fn notario<'a>(&'a self, carpeta: &'a Carpeta) -> Notario<'a> {
        Notario {
            git: &self.taller.git,
            almacen: &self.almacen,
            carpeta,
        }
    }

    fn ponedor<'a>(&'a self, carpeta: &'a Carpeta) -> Ponedor<'a> {
        Ponedor {
            git: &self.taller.git,
            almacen: &self.almacen,
            carpeta: &carpeta.raiz,
            sin_permisos: disco::sin_permisos(&carpeta.raiz),
        }
    }

    /// Los archivos que se le dieron con las dos versiones dentro y siguen así.
    fn sin_unir(&self) -> Vec<String> {
        self.copia
            .por_unir
            .iter()
            .filter(|r| {
                disco::leer_normal(&self.lugar.arbol.join(r))
                    .is_some_and(|b| cambios::con_marcas(&b))
            })
            .cloned()
            .collect()
    }

    /// Los archivos que la copia ha cambiado desde que se llevó o, si se llevó dentro de otra, desde el guardado `desde` del que
    /// salió aquella. Una ya retirada no tiene ninguno: se comprobó al quitarle los suyos.
    pub(crate) fn sin_llevar(&self, desde: Option<&str>) -> Hecho<Vec<String>> {
        if self.copia.estado == Estado::Descartada {
            return Ok(Vec::new());
        }
        let desde = desde.map_or_else(|| self.base(), |commit| Ok(commit.to_owned()))?;
        let (git, foto) = (&self.taller.git, self.foto()?);
        let cambios = cambios::entre(git, &self.almacen, &desde, &foto.arbol)?;
        Ok(cambios.into_iter().map(|c| c.ruta).collect())
    }

    /// Un commit con lo que hay ahora, sin apuntarlo como guardado.
    fn sin_apuntar(&self) -> Hecho<String> {
        let foto = self.foto()?;
        let ultimo = self.copia.ultimo()?;
        if foto.arbol == ultimo.arbol {
            return Ok(ultimo.commit.clone());
        }
        foto::guardar(
            &self.taller.git,
            &self.almacen,
            &foto,
            Some(&ultimo.commit),
            &referencia(&self.copia.id, "ahora"),
        )
    }

    fn planear(&self, copia: String) -> Hecho<Plan> {
        let carpeta = self.carpeta()?;
        let git = &self.taller.git;
        let (foto, de) = self.taller.fotografiar_carpeta(
            &self.almacen,
            &carpeta,
            &referencia(&self.copia.id, "carpeta"),
        )?;
        let mut union = cambios::unir(git, &self.almacen, &self.base()?, &de, &copia)?;
        let mut cambios = cambios::entre(git, &self.almacen, &foto.arbol, &union.arbol)?;
        if disco::sin_permisos(&carpeta.raiz) {
            union.arbol = cambios::sin_ejecutables(git, &self.almacen, &union.arbol, cambios)?;
            cambios = cambios::entre(git, &self.almacen, &foto.arbol, &union.arbol)?;
        }
        Ok(Plan {
            carpeta,
            de,
            copia,
            union,
            cambios,
        })
    }

    /// Hace lo que dice el pendiente, desde donde se quedara, y lo apunta.
    fn rematar(&mut self, carpeta: &Carpeta, cuando: Momento) -> Hecho<Remate> {
        let Some(pendiente) = self.copia.pendiente.clone() else {
            return Ok(Remate::default());
        };
        let git = &self.taller.git;
        let arbol = foto::arbol_de(git, &self.almacen, &pendiente.a)?;
        let cambios = cambios::entre(git, &self.almacen, &pendiente.de, &pendiente.a)?;
        let (rama, cabeza) = carpeta.punto();
        let punto = |donde: &Option<String>| rama == pendiente.rama && cabeza == *donde;
        let ponedor = self.ponedor(carpeta);
        ponedor.recoger(&cambios);
        let ya_confirmado = pendiente.commit.is_some() && punto(&pendiente.commit);
        if !ya_confirmado && !punto(&pendiente.cabeza) {
            // Ha cambiado de rama o ha confirmado: escribir ahora mezclaría la tarea con otra cosa. No se pierde nada,
            // porque lo que falte sigue contando como cambio de la copia.
            self.copia.pendiente = None;
            self.copia.interrumpida = true;
            self.recordar()?;
            return Ok(Remate::default());
        }
        // Con el commit hecho, los archivos ya se pusieron enteros: lo que haya cambiado desde entonces es de la persona.
        let saltados = if ya_confirmado {
            Vec::new()
        } else {
            ponedor.poner(&cambios, &arbol)?
        };
        let mut remate = Remate {
            saltados,
            ..Remate::default()
        };
        if ya_confirmado {
            remate.commit.clone_from(&pendiente.commit);
        } else if pendiente.como == Como::Confirmado {
            // Los archivos ya están. Si no se puede confirmar, se quedan así y se dice por qué.
            match self.confirmar(carpeta, &pendiente.mensaje, &cambios, &remate, cuando) {
                Ok(commit) => remate.commit = Some(commit),
                Err(motivo) => remate.motivo = Some(motivo),
            }
        }
        self.apuntar_remate(pendiente, &remate)?;
        Ok(remate)
    }

    /// Confirma lo que se acaba de poner, o dice por qué no.
    fn confirmar(
        &mut self,
        carpeta: &Carpeta,
        mensaje: &str,
        cambios: &[Cambio],
        remate: &Remate,
        cuando: Momento,
    ) -> Result<String, String> {
        if !remate.saltados.is_empty() {
            return Err("con_cambios".to_owned());
        }
        let motivo = |fallo: Fallo| fallo.codigo().to_owned();
        if cuando == Momento::TrasUnCorte
            && !self
                .notario(carpeta)
                .sigue_limpio(cambios)
                .map_err(motivo)?
        {
            return Err("con_cambios".to_owned());
        }
        let commit = self
            .notario(carpeta)
            .escribir_commit(cambios, mensaje)
            .map_err(motivo)?;
        // El commit se escribe con lo que hay en la carpeta. Si la persona ha guardado algo entre medias, lleva algo suyo.
        if !self.ponedor(carpeta).siguen(cambios).map_err(motivo)? {
            return Err("con_cambios".to_owned());
        }
        // Se apunta antes de mover la rama: si se corta en medio, se sabe que ese commit es de Brida.
        if let Some(pendiente) = &mut self.copia.pendiente {
            pendiente.commit = Some(commit.clone());
        }
        self.recordar().map_err(motivo)?;
        self.notario(carpeta)
            .mover_la_rama(&commit, cambios)
            .map_err(motivo)?;
        Ok(commit)
    }

    fn apuntar_remate(&mut self, pendiente: Pendiente, remate: &Remate) -> Hecho<()> {
        match pendiente.que {
            Que::Llevar => {
                // Lo que no se ha puesto no se ha llevado: ni se deshace después, ni deja de estar por llevar.
                let sin_poner = |a: &str, como_en: &str, nombre: &str| {
                    if remate.saltados.is_empty() {
                        return Ok(a.to_owned());
                    }
                    let (git, almacen) = (&self.taller.git, &self.almacen);
                    let arbol = cambios::con_las_de(git, almacen, a, como_en, &remate.saltados)?;
                    let foto = Foto::de(arbol);
                    let k = self.copia.llevadas.len();
                    let nombre = referencia(&self.copia.id, &format!("llevar-{k}-{nombre}"));
                    foto::guardar(git, almacen, &foto, Some(a), &nombre)
                };
                let despues = sin_poner(&pendiente.a, &pendiente.de, "puesto")?;
                let base = sin_poner(&pendiente.hasta, &self.base()?, "base")?;
                self.copia.llevadas.push(Llevada {
                    cuando: ahora(),
                    antes: pendiente.de,
                    despues,
                    base: std::mem::replace(&mut self.copia.base, base),
                    como: if remate.commit.is_some() {
                        Como::Confirmado
                    } else {
                        Como::SinConfirmar
                    },
                    commit: remate.commit.clone(),
                    motivo: remate.motivo.clone(),
                    saltados: remate.saltados.clone(),
                    deshecha: false,
                });
                self.copia.por_unir.clear();
                self.copia.de_la_carpeta.clear();
            }
            Que::Deshacer => {
                if let Some(llevada) = self.copia.llevadas.iter_mut().rfind(|l| !l.deshecha) {
                    llevada.deshecha = true;
                    // Los cambios de la copia vuelven a estar por llevar.
                    self.copia.base.clone_from(&llevada.base);
                }
            }
        }
        self.copia.pendiente = None;
        self.copia.interrumpida = false;
        self.recordar()
    }

    /// Deja la carpeta como estaba antes de la última vez. Lo que se tocara después se queda, y se dice.
    pub(crate) fn deshacer(&mut self) -> Hecho<Value> {
        let Some(k) = self.copia.llevadas.iter().rposition(|l| !l.deshecha) else {
            return Err(Fallo::nuevo("nada_que_deshacer"));
        };
        let llevada = self
            .copia
            .llevadas
            .get(k)
            .cloned()
            .ok_or_else(|| Fallo::nuevo("nada_que_deshacer"))?;
        let carpeta = self.carpeta()?;
        let id = self.copia.id.clone();
        let git = &self.taller.git;
        let (foto, de) = self.taller.fotografiar_carpeta(
            &self.almacen,
            &carpeta,
            &referencia(&id, &format!("deshacer-{k}-antes")),
        )?;
        let union = cambios::unir(git, &self.almacen, &llevada.despues, &de, &llevada.antes)?;
        let arbol =
            cambios::con_las_de(git, &self.almacen, &union.arbol, &foto.arbol, &union.choca)?;
        let cambios = cambios::entre(git, &self.almacen, &foto.arbol, &arbol)?;
        let mirada = self.ponedor(&carpeta).mirar(&cambios, &arbol)?;
        if !mirada.rechazados.is_empty() || !mirada.taparia.is_empty() {
            let mut archivos: Vec<String> = mirada.rechazados.into_iter().map(|r| r.ruta).collect();
            archivos.extend(mirada.taparia);
            return Ok(json!({ "resultado": "choca", "archivos": archivos }));
        }
        self.notario(&carpeta).que_este_libre()?;
        let mut decision = self.notario(&carpeta).decidir(&cambios)?;
        if llevada.como == Como::SinConfirmar {
            decision.como = Como::SinConfirmar;
        }
        let a = foto::guardar(
            git,
            &self.almacen,
            &Foto::de(arbol),
            Some(&de),
            &referencia(&id, &format!("deshacer-{k}-despues")),
        )?;
        // Como al llevar: entre la foto y ahora ha podido cambiar de rama.
        let otra_vez = self.carpeta()?;
        confirmar::que_siga_igual(&carpeta, &otra_vez)?;
        let (rama, cabeza) = otra_vez.punto();
        self.copia.pendiente = Some(Pendiente {
            que: Que::Deshacer,
            de,
            a,
            como: decision.como,
            mensaje: format!("Deshacer: {}", self.copia.titulo),
            hasta: String::new(),
            rama,
            cabeza,
            commit: None,
        });
        self.recordar()?;
        let mut remate = self.rematar(&carpeta, Momento::Ahora)?;
        let mut se_quedan = std::mem::take(&mut remate.saltados);
        se_quedan.extend(union.choca);
        let mut respuesta = contar("deshecha", &cambios, &decision);
        remate.contar(&mut respuesta);
        respuesta["se_quedan"] = json!(se_quedan);
        respuesta["copia"] = self.json();
        Ok(respuesta)
    }

    /// Le pasa a la copia lo que ha cambiado en la carpeta. Donde choca, el archivo queda con las dos versiones.
    pub(crate) fn actualizar(&mut self) -> Hecho<Value> {
        let _ocupada = self.lugar.ocupar()?;
        self.activa()?;
        self.guardar(Motivo::AntesDeActualizar, None)?;
        let carpeta = self.carpeta()?;
        let git = &self.taller.git;
        let ultimo = self.copia.ultimo()?.clone();
        let sin_unir = self.sin_unir();
        // Si desde la última vez no ha cambiado nada en la copia, nadie ha trabajado con lo que se le pasó.
        let sin_decir = if ultimo.motivo == Motivo::Actualizar {
            self.copia.de_la_carpeta.clone()
        } else {
            Vec::new()
        };
        // El nombre de la referencia es lo que git escribe junto a cada versión donde chocan.
        let suyo = "tu-carpeta";
        let mio = "esta-tarea";
        let (foto, de) = self
            .taller
            .fotografiar_carpeta(&self.almacen, &carpeta, suyo)?;
        foto::que_no_se_junten(git, &self.almacen, &carpeta.raiz, &de)?;
        foto::nombrar(git, &self.almacen, mio, &ultimo.commit)?;
        // La nueva base tiene que seguir en el almacén aunque la carpeta cambie.
        let n = ultimo.n + 1;
        foto::nombrar(
            git,
            &self.almacen,
            &referencia(&self.copia.id, &format!("base-{n}")),
            &de,
        )?;
        let union = cambios::unir(
            git,
            &self.almacen,
            &self.base()?,
            &format!("brida/{mio}"),
            &format!("brida/{suyo}"),
        )?;
        // Lo que no se puede escribir con las dos versiones dentro (una imagen, un archivo borrado por uno) queda como
        // lo tiene la persona: si se quedara el de la tarea, al llevarla taparía el suyo sin avisar.
        let hallados = cambios::entre(git, &self.almacen, &ultimo.arbol, &union.arbol)?;
        let (mut por_unir, mut de_la_carpeta) = (Vec::new(), Vec::new());
        for ruta in &union.choca {
            let version = hallados
                .iter()
                .find(|c| c.ruta == *ruta)
                .and_then(|c| c.despues.as_ref());
            let con_las_dos = match version {
                Some(v) => cambios::con_marcas(&cambios::contenido(git, &self.almacen, &v.objeto)?),
                None => false,
            };
            if con_las_dos {
                por_unir.push(ruta.clone());
            } else {
                de_la_carpeta.push(ruta.clone());
            }
        }
        let arbol = cambios::con_las_de(
            git,
            &self.almacen,
            &union.arbol,
            &foto.arbol,
            &de_la_carpeta,
        )?;
        self.guardar_lo_que_taparia(&arbol, Motivo::AntesDeActualizar)?;
        self.pasar(&self.copia.ultimo()?.arbol, &arbol)?;
        self.copia.base = de;
        // Lo que se le pasó antes y sigue con marcas aún está por unir, aunque esta vez no choque: si esto se cortó justo después de
        // hacerlo, el agente no llegó a saberlo.
        for (antes, suyas) in [(sin_unir, &mut por_unir), (sin_decir, &mut de_la_carpeta)] {
            suyas.extend(antes);
            suyas.sort();
            suyas.dedup();
        }
        self.copia.por_unir.clone_from(&por_unir);
        self.copia.de_la_carpeta.clone_from(&de_la_carpeta);
        self.apuntar(
            Foto {
                con_repositorio: ultimo.con_repositorio,
                ..Foto::de(arbol)
            },
            Motivo::Actualizar,
            None,
        )?;
        Ok(json!({
            "resultado": "actualizada",
            "por_unir": por_unir,
            "de_la_carpeta": de_la_carpeta,
            "copia": self.json(),
        }))
    }
}

impl Taller {
    /// Para cada copia de una carpeta, qué pasaría al llevarla ahora.
    pub(crate) fn comprobar(&self, ruta: &std::path::Path) -> Hecho<Value> {
        let carpeta = Carpeta::mirar(&self.rutas, &self.git, ruta)?;
        let raiz = crate::almacen::Almacen::raiz_de(&self.rutas, &carpeta.raiz);
        let mut copias = Vec::new();
        for hallada in crate::almacen::carpetas(&raiz.join("copias")) {
            let Some(id) = hallada.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            // Una que no se puede mirar no impide saber de las demás.
            let probada = self.abrir(id).and_then(|mut abierta| {
                if abierta.copia.estado == Estado::Activa {
                    abierta.llevar(Modo::Probar, None).map(Some)
                } else {
                    Ok(None)
                }
            });
            let mut una = match probada {
                Ok(Some(una)) => una,
                Ok(None) => continue,
                Err(fallo) => json!({ "resultado": "fallo", "codigo": fallo.codigo() }),
            };
            una["id"] = json!(id);
            copias.push(una);
        }
        Ok(json!({ "copias": copias }))
    }
}

/// Si una orden se cortó mientras escribía en la carpeta, acaba lo que faltaba.
pub(crate) fn acabar_pendiente(abierta: &mut Abierta<'_>) -> Hecho<()> {
    if abierta.copia.pendiente.is_none() {
        return Ok(());
    }
    let carpeta = abierta.carpeta()?;
    abierta.rematar(&carpeta, Momento::TrasUnCorte).map(drop)
}

impl Remate {
    /// Corrige lo que se había decidido con lo que ha pasado.
    fn contar(&self, respuesta: &mut Value) {
        respuesta["saltados"] = json!(self.saltados);
        if let Some(motivo) = &self.motivo {
            respuesta["como"] = json!(Como::SinConfirmar);
            respuesta["motivo"] = json!(motivo);
        }
    }
}

fn contar(resultado: &str, cambios: &[Cambio], decision: &Decision) -> Value {
    let mut respuesta = decision.json();
    respuesta["resultado"] = json!(resultado);
    respuesta["archivos"] = json!(cambios.iter().map(|c| c.ruta.as_str()).collect::<Vec<_>>());
    respuesta
}
