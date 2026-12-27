//
//  SelectoresX.swift — selectores del DOM de X y script de captura
//
//  Todo lo que depende de la maquetación de X vive aquí y lleva versión. El script añade un botón
//  «Guardar en Brida» a cada publicación visible, y solo en páginas de X; guarda únicamente con un
//  clic del usuario (`isTrusted`). Cuando la persona pide traer sus marcadores, Brida llama a `paso`,
//  que lee lo que hay en esa página, despliega los textos largos y baja; no toca nada de su cuenta.
//  Cuando la persona guarda una publicación en los marcadores de X, el script la entrega en cuanto X la da por marcada.
//
//  X quitó sus `data-testid` en diciembre de 2026, así que manda la estructura (`article`, el grupo de
//  acciones, el enlace permanente) y las marcas de las dos maquetaciones solo la afinan. Si vuelve a
//  cambiar, se avisa: ValidadorCapturaX lo reporta como «captura de X no disponible» y el script avisa
//  cuando hay publicaciones y no consigue poner ningún botón.
//

import Foundation

public enum SelectoresX {
    /// Versión de los selectores. Viaja con cada captura para la procedencia.
    public static let version = "x-dom-6"

    /// Nombres de los manejadores del puente JS→Swift.
    public static let mensajeCaptura = "bridaXCaptura"
    public static let mensajeError = "bridaXError"

    /// Un paso por los marcadores de la persona; lo llama Brida, en el mundo aislado, cuando ella lo pide.
    public static let llamadaPaso = "return window.__bridaX ? await window.__bridaX.paso() : null;"
    /// La publicación con ese identificador, si está en la página: es la que se acaba de copiar.
    public static let llamadaCaptura = "return window.__bridaX ? window.__bridaX.captura(id) : null;"
    /// La cabecera del perfil abierto, o `null` si la página no es un perfil o aún no ha llegado.
    public static let llamadaPerfil = "return window.__bridaX ? window.__bridaX.perfil() : null;"
    /// Lo que lleva una captura que viene de marcar en X, y no del botón de Brida.
    public static let gestoMarcador = "marcador"
    /// Dice al script qué publicaciones están ya guardadas, para que su botón lo diga.
    public static let llamadaMarcar = "if (window.__bridaX) { window.__bridaX.marcar(ids); }"

    /// Mundo de contenido de WebKit donde corre el script. El JavaScript de la página no lo ve:
    /// no puede falsificar capturas ni leer los manejadores del puente.
    public static let nombreMundo = "brida-x"

    /// Selectores, nombres y hosts que usa el script. Se serializan a JSON y se incrustan en él.
    private static func configuracion(permiteMuestraLocal: Bool) -> [String: Any] {
        [
            "version": version,
            "mensajeCaptura": mensajeCaptura,
            "mensajeError": mensajeError,
            "etiquetaBoton": TextosZona02e.t("core.selectores-x.guardar-brida"),
            "hosts": PoliticaOrigenX.hostsDePagina,
            "muestraLocal": permiteMuestraLocal,
            "etiquetaGuardada": TextosZona02e.t("core.selectores-x.guardada"),
            "articulo": "article",
            "texto": #"[data-testid="tweetText"], [lang] [id$="-text"]"#,
            // La publicación abierta no lleva identificadores: su texto es el primero con idioma.
            "textoSinMarca": #"[dir="auto"][lang]"#,
            "autor": #"[data-testid="User-Name"] a[href], [id$="-author"] a[href]"#,
            "enlacePublicacion": #"a[href*="/status/"]"#,
            "enlaceFecha": #"a[id$="-time"]"#,
            "acciones": #"[role="group"]"#,
            // Lo que distingue la barra de acciones de un reproductor de vídeo, que también es un grupo.
            "accion": #"[data-engagement-action], [data-testid="reply"], [data-testid="like"]"#,
            // X no dice cuál es el de guardar en marcadores: es el último de la barra que se queda pulsado.
            "conEstado": "button[aria-pressed]:not([aria-haspopup])",
            "marcador": #"[data-testid="bookmark"]"#,
            "marcado": #"[data-testid="removeBookmark"]"#,
            "gestoMarcador": gestoMarcador,
            // Cada acción dice su cifra entera en su etiqueta accesible, aunque a la vista ponga «30 mil».
            "cifras": [
                "respuestas": #"[data-engagement-action="reply"] button, [data-testid="reply"]"#,
                "reposts": #"[data-engagement-action="retweet"] button, [data-testid="retweet"], [data-testid="unretweet"]"#,
                "meGusta": #"[data-engagement-action="like"] button, [data-testid="like"], [data-testid="unlike"]"#,
                "vistas": #"[data-engagement-action="generic"] button, a[href$="/analytics"]"#,
            ],
            "biografia": #"[data-testid="UserDescription"]"#,
            "lugar": #"[data-testid="UserLocation"]"#,
            "fecha": "time[datetime]",
            "fotos": #"[data-testid="tweetPhoto"] img, img[src^="https://pbs.twimg.com/media/"]"#,
            "videos": "video[poster]",
            "tarjetas": #"img[src^="https://pbs.twimg.com/card_img/"]"#,
            "enlaces": "a[href]",
            "acortador": "t.co",
            "esperando": #"[role="progressbar"]"#,
            // Estado de la sesión: cuenta visible arriba y botón de acceso en la página pública.
            "cuentaConectada": #"[data-testid="SideNav_AccountSwitcher_Button"]"#,
            "entrar": #"[data-testid="loginButton"], a[href="/login"], a[href="/i/flow/login"], a[href*="/onboarding/web?mode=login"]"#,
            "rutasSinSesion": ["/login", "/i/flow/login", "/i/jf/onboarding"],
        ]
    }

    /// Estado de la sesión según la propia página de X, leído en su mundo aislado. Devuelve
    /// `conSesion`, `sinSesion` o `desconocido`; no lee ni envía cookies ni datos de la cuenta.
    /// El aviso de reentrada solo aparece con `sinSesion` y una sesión que ya existía.
    public static func scriptEstadoSesion(permiteMuestraLocal: Bool) -> String {
        let datos = (try? JSONSerialization.data(
            withJSONObject: configuracion(permiteMuestraLocal: permiteMuestraLocal),
            options: [.sortedKeys]
        )) ?? Data("{}".utf8)
        let selectores = String(decoding: datos, as: UTF8.self)
        return #"""
        (function () {
          const S = \#(selectores);
          const enX = location.protocol === "https:" && S.hosts.some(function (d) {
            return location.hostname === d || location.hostname.endsWith("." + d);
          });
          const enMuestra = S.muestraLocal && location.protocol === "file:";
          if (!enX && !enMuestra) { return "desconocido"; }
          const ruta = location.pathname.replace(/\/+$/, "") || "/";
          const enAcceso = S.rutasSinSesion.some(function (r) {
            return ruta === r || ruta.indexOf(r + "/") === 0;
          });
          if (enAcceso) { return "sinSesion"; }
          if (document.querySelector(S.cuentaConectada)) { return "conSesion"; }
          if (document.querySelector(S.entrar)) { return "sinSesion"; }
          return "desconocido";
        })()
        """#
    }

    /// Script inyectado en las páginas de X, con los selectores incrustados. Se comprueba el host
    /// dentro del script: en cualquier otra página no hace nada, ni siquiera marca el DOM.
    public static func scriptCaptura(permiteMuestraLocal: Bool) -> String {
        let datos = (try? JSONSerialization.data(
            withJSONObject: configuracion(permiteMuestraLocal: permiteMuestraLocal),
            options: [.sortedKeys]
        )) ?? Data("{}".utf8)
        let selectores = String(decoding: datos, as: UTF8.self)
        return #"""
        (function () {
          const S = \#(selectores);
          const enX = location.protocol === "https:" && S.hosts.some(function (d) {
            return location.hostname === d || location.hostname.endsWith("." + d);
          });
          const enMuestra = S.muestraLocal && location.protocol === "file:";
          if (!enX && !enMuestra) { return; }
          // En la muestra local, la ruta del archivo no es la de X: se usa la lógica que termina en
          // /usuario/status/<id> (el nombre del archivo), para que el hilo y los enlaces sean como en X.
          const baseLogica = enMuestra ? "https://x.com" : location.origin;
          const coincideMuestra = enMuestra
            ? location.pathname.match(/\/([A-Za-z0-9_]{1,15}\/status\/[0-9]{1,25})(?:\.html?)?$/)
            : null;
          const rutaPagina = coincideMuestra ? "/" + coincideMuestra[1] : location.pathname;
          if (window.__bridaX) { return; }
          const MARCA = "data-brida-x";
          const MAX_RESPUESTAS = 24;
          const MAX_ENLACES = 40;
          const MAX_MEDIOS = 8;
          const RE_PERMALINK = /^\/([A-Za-z0-9_]{1,15})\/status\/([0-9]{1,25})/;
          const RE_USUARIO = /^\/([A-Za-z0-9_]{1,15})\/?$/;
          const guardadas = new Set();

          function enviar(nombre, cuerpo) {
            try { window.webkit.messageHandlers[nombre].postMessage(cuerpo); } catch (error) { }
          }

          function esperar(ms) { return new Promise(function (seguir) { setTimeout(seguir, ms); }); }

          // Una publicación citada es otro artículo dentro del primero: ni se cuenta ni presta sus datos.
          function articulosDePagina() {
            return Array.from(document.querySelectorAll(S.articulo)).filter(function (articulo) {
              return !articulo.parentElement || !articulo.parentElement.closest(S.articulo);
            });
          }

          function propios(articulo, selector) {
            return Array.from(articulo.querySelectorAll(selector)).filter(function (elemento) {
              return elemento.closest(S.articulo) === articulo;
            });
          }

          function rutaDe(enlace) {
            try { return new URL(enlace.href, baseLogica).pathname; } catch (error) { return ""; }
          }

          function usuarioDelAutor(articulo) {
            const marcados = propios(articulo, S.autor);
            const enlaces = marcados.length ? marcados : propios(articulo, S.enlaces).filter(function (enlace) {
              return enlace.textContent.trim().indexOf("@") === 0;
            });
            for (const enlace of enlaces) {
              const m = RE_USUARIO.exec(rutaDe(enlace));
              if (m) { return m[1]; }
            }
            return "";
          }

          function publicacionDe(articulo) {
            const candidatas = propios(articulo, S.enlacePublicacion).map(function (enlace) {
              const m = RE_PERMALINK.exec(rutaDe(enlace));
              return m ? { enlace: enlace, ruta: m[0], usuario: m[1].toLowerCase(), id: m[2] } : null;
            }).filter(Boolean);
            const autor = usuarioDelAutor(articulo).toLowerCase();
            const abierta = RE_PERMALINK.exec(rutaPagina);
            return candidatas.find(function (c) { return c.enlace.matches(S.enlaceFecha); })
              || candidatas.find(function (c) { return abierta && c.id === abierta[2]; })
              || candidatas.find(function (c) { return c.usuario === autor; })
              || candidatas[0] || null;
          }

          function permalink(articulo) {
            const publicacion = publicacionDe(articulo);
            return publicacion ? "https://x.com" + publicacion.ruta : null;
          }

          // X acorta cada enlace, pero dice la dirección entera en su título o, antes, escrita dentro de él con el
          // principio y el final ocultos a la vista. Con eso se sabe adónde va sin visitarlo.
          function destino(enlace) {
            if (enlace.hostname !== S.acortador) { return enlace.href; }
            const escritos = [enlace.title.trim(), enlace.textContent.trim().replace(/…$/, "")];
            return escritos.find(function (escrito) { return /^https?:\/\/[^\s…]+$/.test(escrito); }) || enlace.href;
          }

          function enlacesDe(articulo) {
            const enlaces = propios(articulo, S.enlaces);
            // La tarjeta de un enlace repite el acortado sin decir su destino: vale el que se leyó en el texto.
            const conocidos = new Map();
            for (const enlace of enlaces) {
              const real = destino(enlace);
              if (real !== enlace.href) { conocidos.set(enlace.href, real); }
            }
            return Array.from(new Set(enlaces
              .map(function (enlace) { return conocidos.get(enlace.href) || destino(enlace); })
              .filter(function (href) { return /^https?:\/\//.test(href); })
            )).slice(0, MAX_ENLACES);
          }

          function mediosDe(articulo) {
            const medios = propios(articulo, S.fotos).map(function (imagen) { return imagen.src; })
              .concat(propios(articulo, S.videos).map(function (video) { return video.poster; }));
            const todos = medios.length ? medios : propios(articulo, S.tarjetas).map(function (imagen) { return imagen.src; });
            return Array.from(new Set(todos))
              .filter(function (src) { return src.indexOf("https://") === 0; })
              .slice(0, MAX_MEDIOS);
          }

          function textoDe(articulo) {
            return propios(articulo, S.texto)[0] || propios(articulo, S.textoSinMarca)[0] || null;
          }

          // La publicación que cita: va dentro, como otro artículo o como un enlace a ella con su texto.
          function citaDe(articulo) {
            const dentro = articulo.querySelector(S.articulo);
            const mia = publicacionDe(articulo);
            const publicacion = dentro ? publicacionDe(dentro) : null;
            if (!publicacion || (mia && publicacion.id === mia.id)) { return null; }
            const texto = textoDe(dentro);
            return { url: "https://x.com" + publicacion.ruta, texto: texto ? texto.innerText : "" };
          }

          function leer(articulo) {
            const url = permalink(articulo);
            if (!url) { return null; }
            const texto = textoDe(articulo);
            const fecha = propios(articulo, S.fecha)[0];
            return {
              url: url,
              usuario: usuarioDelAutor(articulo),
              texto: texto ? texto.innerText : "",
              fecha: fecha ? fecha.getAttribute("datetime") : null,
              medios: mediosDe(articulo),
              enlaces: enlacesDe(articulo),
              cita: citaDe(articulo),
              cifras: cifrasDe(articulo)
            };
          }

          // «4255 Respuestas. Responder» → 4255. Los separadores de miles cambian con el idioma. Sin cifra es que no hay ninguna.
          function cifrasDe(articulo) {
            const cifras = {};
            const acciones = accionesDe(articulo);
            if (!acciones) { return cifras; }
            for (const nombre of Object.keys(S.cifras)) {
              const boton = acciones.querySelector(S.cifras[nombre]);
              if (!boton) { continue; }
              const m = /^\s*([0-9][0-9.,\s\u00a0\u202f]*)/.exec(boton.getAttribute("aria-label") || "");
              cifras[nombre] = m ? Number(m[1].replace(/[^0-9]/g, "")) : 0;
            }
            return cifras;
          }

          // La cabecera de un perfil: el bloque más pequeño que tiene a la vez el nombre y a cuántos sigue.
          function perfil() {
            const m = RE_USUARIO.exec(rutaPagina);
            if (!m) { return null; }
            const usuario = m[1];
            const propio = function (final) {
              return Array.from(document.querySelectorAll(S.enlaces)).find(function (enlace) {
                return !enlace.closest(S.articulo) && rutaDe(enlace).toLowerCase() === "/" + usuario.toLowerCase() + final;
              }) || null;
            };
            const siguiendo = propio("/following");
            if (!siguiendo) { return null; }
            let bloque = siguiendo.parentElement;
            const nombra = function (nodo) {
              return Array.from(nodo.querySelectorAll("span, div")).some(function (e) {
                return !e.children.length && e.textContent.trim().toLowerCase() === "@" + usuario.toLowerCase();
              });
            };
            while (bloque && !nombra(bloque)) { bloque = bloque.parentElement; }
            if (!bloque) { return null; }
            const textoCorto = function (nodo) { return nodo ? (nodo.innerText || nodo.textContent).trim() : ""; };
            const titulo = bloque.querySelector("h1") || bloque.querySelector('[data-testid="UserName"] [dir]');
            const cantidad = function (enlace) {
              const dato = enlace ? Array.from(enlace.querySelectorAll("span")).find(function (e) {
                return !e.children.length && /[0-9]/.test(e.textContent);
              }) : null;
              return textoCorto(dato);
            };
            const biografia = bloque.querySelector(S.biografia)
              || Array.from(bloque.querySelectorAll('[dir="auto"]')).find(function (nodo) {
                return nodo !== titulo && !nodo.contains(titulo) && !(titulo && titulo.contains(nodo))
                  && !nodo.closest("a, button") && textoCorto(nodo) !== "";
              }) || null;
            const alta = propio("/about") || bloque.querySelector('[data-testid="UserJoinDate"]');
            const fuera = Array.from(bloque.querySelectorAll(S.enlaces)).filter(function (enlace) {
              return enlace.hostname === S.acortador && !(biografia && biografia.contains(enlace));
            })[0];
            const foto = Array.from(bloque.querySelectorAll('img[src*="/profile_images/"]')).find(function (imagen) {
              const enlace = imagen.closest("a");
              return !enlace || rutaDe(enlace).toLowerCase() === "/" + usuario.toLowerCase() + "/photo";
            });
            return JSON.stringify({
              version: S.version,
              usuario: usuario,
              nombre: textoCorto(titulo),
              biografia: textoCorto(biografia),
              lugar: textoCorto(bloque.querySelector(S.lugar)),
              alta: textoCorto(alta),
              enlace: fuera ? destinoVisible(fuera) : "",
              siguiendo: cantidad(siguiendo),
              seguidores: cantidad(propio("/verified_followers") || propio("/followers")),
              foto: foto ? foto.src : ""
            });
          }

          // En la cabecera, X escribe la dirección sin «https://».
          function destinoVisible(enlace) {
            const real = destino(enlace);
            if (real !== enlace.href) { return real; }
            const escrito = enlace.textContent.trim();
            return /^[^\s…]+\.[^\s…]+$/.test(escrito) ? "https://" + escrito.replace(/^https?:\/\//, "") : real;
          }

          function diagnostico(articulos) {
            return {
              articulos: articulos.length,
              conPermalink: articulos.filter(function (a) { return permalink(a) !== null; }).length
            };
          }

          function accionesDe(articulo) {
            const grupos = propios(articulo, S.acciones);
            return grupos.find(function (grupo) { return grupo.querySelector(S.accion); }) || grupos[grupos.length - 1] || null;
          }

          function rotular(boton, articulo) {
            const publicacion = publicacionDe(articulo);
            const guardada = publicacion !== null && guardadas.has(publicacion.id);
            const etiqueta = guardada ? S.etiquetaGuardada : S.etiquetaBoton;
            if (boton.textContent === etiqueta) { return; }
            boton.textContent = etiqueta;
            boton.setAttribute("aria-label", etiqueta);
          }

          function inyectar() {
            for (const articulo of articulosDePagina()) {
              const puesto = propios(articulo, "[" + MARCA + "]")[0];
              if (puesto) { rotular(puesto, articulo); continue; }
              const acciones = accionesDe(articulo);
              if (!acciones) { continue; }
              const boton = document.createElement("button");
              boton.type = "button";
              boton.setAttribute(MARCA, S.version);
              // X borra el aspecto de los botones: sin esto sale texto negro sobre negro.
              Object.assign(boton.style, {
                flex: "none", marginInlineStart: "8px", padding: "2px 10px", border: "1px solid currentColor",
                borderRadius: "999px", background: "transparent", color: "inherit", cursor: "pointer",
                font: "600 12px/16px system-ui, sans-serif", whiteSpace: "nowrap"
              });
              rotular(boton, articulo);
              acciones.appendChild(boton);
            }
          }

          let pendiente = 0;
          new MutationObserver(function () {
            clearTimeout(pendiente);
            pendiente = setTimeout(inyectar, 200);
          }).observe(document.body || document.documentElement, { childList: true, subtree: true });
          inyectar();

          // Que falte el botón no puede pasar en silencio: hay publicaciones enlazadas y ninguna se reconoce.
          setTimeout(function () {
            if (document.querySelector("[" + MARCA + "]")) { return; }
            if (document.querySelectorAll(S.enlacePublicacion).length >= 3) { enviar(S.mensajeError, "estructura"); }
          }, 10000);

          const entregadas = new Set();

          function sinEntregar() {
            return articulosDePagina().filter(function (articulo) {
              const publicacion = publicacionDe(articulo);
              return publicacion !== null && !entregadas.has(publicacion.id);
            });
          }

          // «Mostrar más» despliega el resto del texto ahí mismo; los enlaces suelen estar al final.
          async function desplegar(articulos) {
            const botones = articulos.map(function (articulo) {
              const texto = propios(articulo, S.texto)[0];
              const bloque = texto ? texto.closest("[lang]") : null;
              // Solo dentro de la publicación: si no, el primer botón podría ser uno que actúa en la cuenta.
              if (!bloque || bloque === articulo || !articulo.contains(bloque)) { return null; }
              const boton = bloque.querySelector("button:not([aria-haspopup]):not([aria-pressed])");
              return boton && !boton.closest("[role=group]") ? boton : null;
            }).filter(Boolean);
            for (const boton of botones) { boton.click(); }
            if (botones.length) { await esperar(600); }
          }

          // Lo que se desplaza: la página o, si X la mete en una caja, esa caja.
          function caja() {
            let nodo = articulosDePagina().pop() || null;
            while (nodo && nodo !== document.body && nodo !== document.documentElement) {
              const estilo = getComputedStyle(nodo).overflowY;
              if ((estilo === "auto" || estilo === "scroll") && nodo.scrollHeight > nodo.clientHeight + 4) { return nodo; }
              nodo = nodo.parentElement;
            }
            return document.scrollingElement || document.documentElement;
          }

          function alFinal() {
            const c = caja();
            return c.scrollTop + c.clientHeight >= c.scrollHeight - 4;
          }

          // Un paso por los marcadores: lo que hay a la vista y aún no se ha entregado; después baja y espera a que
          // X traiga más, con un plazo.
          async function paso() {
            const articulos = sinEntregar();
            await desplegar(articulos);
            const publicaciones = [];
            for (const articulo of articulos) {
              if (!articulo.isConnected) { continue; }
              const leida = leer(articulo);
              if (!leida) { continue; }
              publicaciones.push(leida);
              entregadas.add(RE_PERMALINK.exec(new URL(leida.url).pathname)[2]);
            }
            const todos = articulosDePagina();
            const resumen = diagnostico(todos);
            if (publicaciones.length) {
              todos[todos.length - 1].scrollIntoView({ block: "start" });
            } else {
              const c = caja();
              c.scrollTop = c.scrollHeight;
            }
            // Por reloj y no por vueltas: con la ventana tapada, macOS espacia los temporizadores.
            const limite = Date.now() + 4000;
            do { await esperar(200); } while (!sinEntregar().length && Date.now() < limite);
            return JSON.stringify({
              version: S.version,
              paginaOrigen: location.href,
              diagnostico: resumen,
              publicaciones: publicaciones,
              alFinal: alFinal() && sinEntregar().length === 0,
              cargando: document.querySelector(S.esperando) !== null
            });
          }

          // Lo que se guarda de una publicación de la página. La conversación existe en la página de una publicación. En el
          // inicio o en un perfil, dos publicaciones seguidas del mismo autor son dos publicaciones, no un hilo.
          function capturaDe(actual) {
            const articulos = articulosDePagina();
            const principal = actual ? leer(actual) : null;
            const publicaciones = principal ? [principal] : [];
            if (principal && RE_PERMALINK.test(rutaPagina)) {
              for (let i = articulos.indexOf(actual) + 1; i < articulos.length && publicaciones.length <= MAX_RESPUESTAS; i++) {
                const siguiente = leer(articulos[i]);
                if (!siguiente || siguiente.usuario !== principal.usuario) { break; }
                publicaciones.push(siguiente);
              }
            }
            return {
              version: S.version,
              paginaOrigen: location.href,
              diagnostico: diagnostico(articulos),
              publicaciones: publicaciones
            };
          }

          function marcada(boton) {
            return boton.isConnected && (boton.getAttribute("aria-pressed") === "true" || boton.matches(S.marcado));
          }

          function botonMarcador(articulo) {
            const puesto = propios(articulo, S.marcador + ", " + S.marcado)[0];
            if (puesto) { return puesto; }
            const acciones = accionesDe(articulo);
            const conEstado = acciones ? Array.from(acciones.querySelectorAll(S.conEstado)) : [];
            // Con uno solo no se sabe si es ese o el de «me gusta».
            return conEstado.length > 1 ? conEstado[conEstado.length - 1] : null;
          }

          // Se mira qué ha quedado: sin sesión, o si X lo rechaza, el botón no se queda pulsado y no se guarda nada.
          document.addEventListener("click", function (evento) {
            if (!evento.isTrusted && !S.muestraLocal) { return; }
            const tocado = evento.target && evento.target.closest ? evento.target.closest("button") : null;
            const articulo = tocado ? tocado.closest(S.articulo) : null;
            if (!articulo || botonMarcador(articulo) !== tocado || marcada(tocado)) { return; }
            const id = (publicacionDe(articulo) || {}).id;
            setTimeout(function () {
              if (!articulo.isConnected || (publicacionDe(articulo) || {}).id !== id) { return; }
              const ahora = botonMarcador(articulo);
              if (!ahora || !marcada(ahora)) { return; }
              const captura = capturaDe(articulo);
              if (!captura.publicaciones.length) { return; }
              captura.gesto = S.gestoMarcador;
              enviar(S.mensajeCaptura, captura);
            }, 700);
          }, true);

          window.__bridaX = {
            paso: paso,
            perfil: perfil,
            captura: function (id) {
              const articulo = articulosDePagina().find(function (a) { return (publicacionDe(a) || {}).id === id; });
              return articulo ? JSON.stringify(capturaDe(articulo)) : null;
            },
            marcar: function (ids) {
              for (const id of ids) { guardadas.add(id); }
              inyectar();
            }
          };

          // Un clic que la página dispara por script no puede abrir un enlace saliente: WebKit lo trata
          // como enlace pulsado, así que se cancela aquí, antes de que llegue a la política de navegación.
          document.addEventListener("click", function (evento) {
            if (evento.isTrusted) { return; }
            const enlace = evento.target && evento.target.closest ? evento.target.closest("a[href]") : null;
            if (!enlace) { return; }
            let destino = null;
            try { destino = new URL(enlace.href, location.href); } catch (error) { return; }
            if (destino.protocol !== "https:" && destino.protocol !== "http:") { return; }
            const host = destino.hostname.toLowerCase();
            const esDeX = S.hosts.some(function (d) { return host === d || host.endsWith("." + d); });
            if (!esDeX) { evento.preventDefault(); }
          }, true);

          document.addEventListener("click", function (evento) {
            // Solo el gesto del usuario guarda: un clic que la página dispara por script no cuenta.
            if (!evento.isTrusted) { return; }
            const boton = evento.target && evento.target.closest ? evento.target.closest("[" + MARCA + "]") : null;
            if (!boton) { return; }
            evento.preventDefault();
            evento.stopPropagation();
            try {
              enviar(S.mensajeCaptura, capturaDe(boton.closest(S.articulo)));
            } catch (error) {
              enviar(S.mensajeError, String(error && error.message ? error.message : error).slice(0, 120));
            }
          }, true);
        })();
        """#
    }
}
